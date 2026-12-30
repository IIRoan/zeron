//! Reclaim shells whose window disappeared without interrupting detached work.
use super::*;
use std::time::Instant;

const DETACHED_IDLE_TTL: Duration = Duration::from_secs(120);

// A foreground-process check alone misses background jobs. Read all live
// session members once per sweep, and fail closed if /proc is unavailable.
#[cfg(target_os = "linux")]
fn sessions_with_jobs() -> std::io::Result<std::collections::HashSet<u32>> {
    let mut busy = std::collections::HashSet::new();
    for entry in std::fs::read_dir("/proc")? {
        let entry = entry?;
        let Ok(pid) = entry.file_name().to_string_lossy().parse::<u32>() else {
            continue;
        };
        let stat = match std::fs::read_to_string(entry.path().join("stat")) {
            Ok(stat) => stat,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            Err(error) => return Err(error),
        };
        let Some((_, fields)) = stat.rsplit_once(") ") else {
            continue;
        };
        let fields: Vec<_> = fields.split_whitespace().take(4).collect();
        if fields.len() == 4 && !matches!(fields[0], "Z" | "X") {
            if let Ok(session) = fields[3].parse::<u32>() {
                if pid != session {
                    busy.insert(session);
                }
            }
        }
    }
    Ok(busy)
}

fn sweep(inner: &TerminalsInner, now: Instant) {
    #[cfg(target_os = "linux")]
    let jobs = sessions_with_jobs();
    let mut removed = Vec::new();
    lock(&inner.sessions).retain(|_, terminal| {
        let mut session = lock(terminal);
        if session.exited {
            let keep = now.saturating_duration_since(session.last_active_at) <= EXITED_TTL;
            if !keep {
                removed.push(terminal.clone());
            }
            return keep;
        }
        session
            .subscribers
            .retain(|(sender, _)| !sender.is_closed());
        if session.service || !session.subscribers.is_empty() {
            session.detached_at = None;
            return true;
        }
        #[cfg(target_os = "linux")]
        let idle = match (&jobs, session.shell_pid, session.master.as_ref()) {
            (Ok(jobs), Some(shell), Some(master)) => {
                !jobs.contains(&shell)
                    && session.shell_executable.as_ref().is_some_and(|expected| {
                        std::fs::read_link(format!("/proc/{shell}/exe"))
                            .is_ok_and(|current| current == *expected)
                    })
                    && master
                        .process_group_leader()
                        .is_some_and(|leader| leader > 0 && leader as u32 == shell)
            }
            _ => false,
        };
        // Other platforms need an equally reliable background-job check.
        #[cfg(not(target_os = "linux"))]
        let idle = false;
        if !idle {
            session.detached_at = None;
            return true;
        }
        let detached = *session.detached_at.get_or_insert(now);
        if now.saturating_duration_since(detached) < DETACHED_IDLE_TTL {
            return true;
        }
        removed.push(terminal.clone());
        false
    });
    for terminal in removed {
        dispose(&terminal, true);
    }
    inner.publish_activity();
}

pub(super) async fn reaper_task(inner: Weak<TerminalsInner>) {
    let mut opened = match inner.upgrade() {
        Some(inner) => inner.opened_tx.subscribe(),
        None => return,
    };
    let mut tick = zeron_sync::wake::beat_interval(REAPER_INTERVAL);
    loop {
        opened.borrow_and_update();
        let Some(none) = inner
            .upgrade()
            .map(|inner| lock(&inner.sessions).is_empty())
        else {
            break;
        };
        if none {
            if opened.changed().await.is_err() {
                break;
            }
            continue;
        }
        tick.tick().await;
        let Some(inner) = inner.upgrade() else { break };
        if !lock(&inner.history).is_empty() {
            let terminals = Terminals { inner: inner.clone() };
            let _ = tokio::task::spawn_blocking(move || terminals.refresh_history()).await;
        }
        sweep(&inner, Instant::now());
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::*;

    async fn shell(terminals: &Terminals, root: &std::path::Path) -> TerminalSession {
        let session = terminals
            .open_with_shell(root.to_str().unwrap(), 80, 24, Some("/bin/sh"))
            .unwrap();
        let mut output = terminals.subscribe(&session.id, None).unwrap();
        terminals
            .write(&session.id, "printf 'SHELL_%s\\n' READY\n")
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            while let Some(TerminalEvent::Data { data, .. }) = output.recv().await {
                if String::from_utf8_lossy(&BASE64.decode(data).unwrap()).contains("SHELL_READY") {
                    break;
                }
            }
        })
        .await
        .unwrap();
        session
    }

    #[tokio::test]
    async fn detached_idle_shell_expires_but_attached_shell_and_service_survive() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let idle = shell(&terminals, root.path()).await;
        let attached = shell(&terminals, root.path()).await;
        let _viewer = terminals.subscribe(&attached.id, None).unwrap();
        let service = terminals
            .open_service(root.path().to_str().unwrap(), &HashMap::new(), "sleep 30")
            .unwrap();
        let now = Instant::now();
        sweep(&terminals.inner, now);
        assert!(
            terminals.status(&idle.id).is_ok(),
            "detach gets a reconnect grace period"
        );
        sweep(&terminals.inner, now + DETACHED_IDLE_TTL);
        assert!(terminals.status(&idle.id).is_err());
        assert!(!terminals.status(&attached.id).unwrap().exited);
        assert!(!terminals.status(&service.id).unwrap().exited);
        terminals.shutdown();
    }

    #[tokio::test]
    async fn reconnect_resets_the_grace_period() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let session = shell(&terminals, root.path()).await;
        let now = Instant::now();
        sweep(&terminals.inner, now);
        let viewer = terminals.subscribe(&session.id, None).unwrap();
        sweep(&terminals.inner, now + DETACHED_IDLE_TTL);
        drop(viewer);
        sweep(&terminals.inner, now + DETACHED_IDLE_TTL);
        sweep(
            &terminals.inner,
            now + DETACHED_IDLE_TTL + DETACHED_IDLE_TTL / 2,
        );
        assert!(terminals.status(&session.id).is_ok());
        sweep(&terminals.inner, now + DETACHED_IDLE_TTL * 2);
        assert!(terminals.status(&session.id).is_err());
    }

    #[tokio::test]
    async fn detached_foreground_and_background_jobs_survive_until_they_finish() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        for command in ["/bin/sleep 30\n", "/bin/sleep 30 &\n"] {
            let session = shell(&terminals, root.path()).await;
            terminals.write(&session.id, command).unwrap();
            let pid = lock(&terminals.session(&session.id).unwrap())
                .shell_pid
                .unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while !service_session_processes(pid as i32)
                    .unwrap()
                    .iter()
                    .any(|child| {
                        std::fs::read_to_string(format!("/proc/{child}/comm"))
                            .is_ok_and(|name| name.trim() == "sleep")
                    })
                {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            let now = Instant::now();
            sweep(&terminals.inner, now);
            sweep(&terminals.inner, now + DETACHED_IDLE_TTL * 2);
            assert!(
                terminals.status(&session.id).is_ok(),
                "a job must survive viewer detach"
            );
            for child in service_session_processes(pid as i32)
                .unwrap()
                .into_iter()
                .filter(|p| *p != pid as i32)
            {
                unsafe {
                    libc::kill(child, libc::SIGKILL);
                }
            }
            tokio::time::timeout(Duration::from_secs(5), async {
                while sessions_with_jobs().unwrap().contains(&pid)
                    || terminals.status(&session.id).unwrap().busy
                {
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .unwrap();
            sweep(&terminals.inner, now + DETACHED_IDLE_TTL * 3);
            assert!(
                terminals.status(&session.id).is_ok(),
                "finishing a job starts a fresh grace period"
            );
            sweep(&terminals.inner, now + DETACHED_IDLE_TTL * 4);
            assert!(terminals.status(&session.id).is_err());
        }
        terminals.shutdown();
    }

    #[tokio::test]
    async fn a_program_that_replaces_the_shell_survives_detach() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        let session = shell(&terminals, root.path()).await;
        let pid = lock(&terminals.session(&session.id).unwrap())
            .shell_pid
            .unwrap();
        terminals
            .write(&session.id, "exec /bin/sleep 30\n")
            .unwrap();
        let sleep = std::fs::canonicalize("/bin/sleep").unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            while !std::fs::read_link(format!("/proc/{pid}/exe"))
                .is_ok_and(|current| current == sleep)
            {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        let now = Instant::now();
        sweep(&terminals.inner, now);
        sweep(&terminals.inner, now + DETACHED_IDLE_TTL * 2);
        assert!(!terminals.status(&session.id).unwrap().exited);
        terminals.shutdown();
    }

    #[tokio::test]
    async fn exited_replay_buffers_do_not_exhaust_terminal_capacity() {
        let root = tempfile::tempdir().unwrap();
        let terminals = Terminals::new();
        for _ in 0..MAX_TERMINALS {
            let session = terminals
                .open_with_shell(root.path().to_str().unwrap(), 80, 24, Some("/bin/sh"))
                .unwrap();
            let mut output = terminals.subscribe(&session.id, None).unwrap();
            terminals.write(&session.id, "exit\n").unwrap();
            tokio::time::timeout(Duration::from_secs(5), async {
                while let Some(event) = output.recv().await {
                    if matches!(event, TerminalEvent::Exit { .. }) {
                        return;
                    }
                }
                panic!("shell exited without its exit event");
            })
            .await
            .unwrap();
        }
        assert_eq!(lock(&terminals.inner.sessions).len(), MAX_TERMINALS);
        let fresh = terminals
            .open_with_shell(root.path().to_str().unwrap(), 80, 24, Some("/bin/sh"))
            .unwrap();
        assert!(!terminals.status(&fresh.id).unwrap().exited);
        assert_eq!(lock(&terminals.inner.sessions).len(), 1);
        terminals.shutdown();
    }
}
