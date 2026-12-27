//! The VM as it is now, for someone who watches it: `winvm watch` runs while
//! the app asks and keeps the latest answer here, so a panel's reads cost
//! nothing; and its screen, straight from QEMU, small and only when it
//! changed.
use std::process::Stdio;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt as _, BufReader};
use tokio::sync::watch;

use crate::EngineError;

/// The watch ends this long after the last question.
const UNASKED: Duration = Duration::from_secs(30);
/// How wide the panel's picture is, at most.
const WIDE: u32 = 960;

struct Asked {
    last: Instant,
    running: bool,
    /// A `winvm` that can't watch (an older one) isn't tried again before.
    not_before: Option<Instant>,
}

fn latest() -> &'static watch::Sender<Option<Value>> {
    static LATEST: OnceLock<watch::Sender<Option<Value>>> = OnceLock::new();
    LATEST.get_or_init(|| watch::channel(None).0)
}

static ASKED: Mutex<Option<Asked>> = Mutex::new(None);

fn asked() -> std::sync::MutexGuard<'static, Option<Asked>> {
    ASKED.lock().unwrap_or_else(|e| e.into_inner())
}

/// The VM's state, with its health while it runs: at once from the running
/// watch, which this starts.
pub async fn state() -> Result<Value, EngineError> {
    let now = Instant::now();
    let watching = {
        let mut asked = asked();
        let asked = asked.get_or_insert(Asked {
            last: now,
            running: false,
            not_before: None,
        });
        asked.last = now;
        if !asked.running && asked.not_before.is_none_or(|at| now >= at) {
            asked.running = true;
            tokio::spawn(follow());
        }
        asked.running
    };
    if watching {
        let mut said = latest().subscribe();
        let first =
            tokio::time::timeout(Duration::from_secs(3), said.wait_for(Option::is_some)).await;
        if let Ok(Ok(state)) = first {
            return Ok(state.clone().unwrap_or_default());
        }
    }
    super::status().await
}

/// What an action just found, ahead of the watch's own next word.
pub fn found(status: &Value) {
    super::link::seen(status);
    latest().send_if_modified(|latest| match latest {
        Some(now) if now["state"] != status["state"] => {
            *now = status.clone();
            true
        }
        _ => false,
    });
}

async fn follow() {
    let began = Instant::now();
    let mut spoke = false;
    if let Ok(mut child) = super::command()
        .arg("watch")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true)
        .spawn()
    {
        let mut lines = child.stdout.take().map(|out| BufReader::new(out).lines());
        while let Some(lines) = &mut lines {
            tokio::select! {
                line = lines.next_line() => {
                    let Ok(Some(line)) = line else { break };
                    if let Ok(state) = serde_json::from_str::<Value>(&line) {
                        spoke = true;
                        super::link::seen(&state);
                        latest().send_replace(Some(state));
                    }
                }
                () = tokio::time::sleep(Duration::from_secs(5)) => {}
            }
            if asked()
                .as_ref()
                .is_none_or(|asked| asked.last.elapsed() > UNASKED)
            {
                break;
            }
        }
        // It ends itself, and its connection to Windows, as its input closes.
        drop(child.stdin.take());
        let _ = tokio::time::timeout(Duration::from_secs(2), child.wait()).await;
    }
    let mut asked = asked();
    latest().send_replace(None);
    if let Some(asked) = asked.as_mut() {
        asked.running = false;
        let wait = match spoke {
            false => 60,
            true if began.elapsed() < Duration::from_secs(2) => 3,
            true => 0,
        };
        asked.not_before = Some(Instant::now() + Duration::from_secs(wait));
    }
}

/// The screen for the panel, as a small JPEG with a `mark` of what it shows;
/// `{unchanged: true}` when that is still `seen`. Works whenever the machine
/// is on, also while Windows starts or hangs.
pub async fn picture(seen: Option<&str>) -> Result<Value, EngineError> {
    use base64::Engine as _;
    let state = state().await?;
    if state["state"] == "stopped" {
        return Err(EngineError::Other("the VM is not running".into()));
    }
    let Some(run) = state["run"].as_str() else {
        // An older `winvm` doesn't say where its machine is reached.
        let (png, _) = super::screenshot().await?;
        return Ok(json!({
            "mimeType": "image/png",
            "data": base64::engine::general_purpose::STANDARD.encode(png),
        }));
    };
    let bytes = screendump(std::path::Path::new(run)).await?;
    let seen = seen.map(str::to_owned);
    tokio::task::spawn_blocking(move || {
        use std::hash::Hasher as _;
        let mut hash = std::hash::DefaultHasher::new();
        hash.write(&bytes);
        let mark = format!("{:x}", hash.finish());
        if seen.as_deref() == Some(&mark) {
            return Ok(json!({"unchanged": true, "mark": mark}));
        }
        let screen = ppm(&bytes)
            .ok_or_else(|| EngineError::Other("QEMU's picture can't be read".into()))?;
        let jpeg = jpeg(screen.into(), WIDE)?;
        Ok(json!({
            "mimeType": "image/jpeg",
            "mark": mark,
            "data": base64::engine::general_purpose::STANDARD.encode(jpeg),
        }))
    })
    .await
    .map_err(|e| EngineError::Other(e.to_string()))?
}

/// `picture` no wider than `wide`, as a JPEG.
pub fn jpeg(picture: image::DynamicImage, wide: u32) -> Result<Vec<u8>, EngineError> {
    let picture = if picture.width() > wide {
        picture.thumbnail(wide, u32::MAX)
    } else {
        picture
    };
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 75)
        .encode_image(&picture.to_rgb8())
        .map_err(|e| EngineError::Other(e.to_string()))?;
    Ok(out)
}

/// A binary PPM as QEMU writes it: `P6 <width> <height> 255`, then the pixels.
fn ppm(bytes: &[u8]) -> Option<image::RgbImage> {
    let mut at = 0;
    let mut word = || {
        let from = at + bytes[at..].iter().position(|b| !b.is_ascii_whitespace())?;
        let to = from + bytes[from..].iter().position(u8::is_ascii_whitespace)?;
        at = to + 1;
        std::str::from_utf8(&bytes[from..to]).ok()
    };
    if word()? != "P6" {
        return None;
    }
    let (width, height) = (word()?.parse().ok()?, word()?.parse().ok()?);
    if word()? != "255" {
        return None;
    }
    image::RgbImage::from_raw(width, height, bytes[at..].to_vec())
}

#[cfg(not(unix))]
async fn screendump(_run: &std::path::Path) -> Result<Vec<u8>, EngineError> {
    Err(EngineError::Other("the VM runs on Linux only".into()))
}

/// The raw screen, asked of QEMU itself (its monitor's socket in `run`).
#[cfg(unix)]
async fn screendump(run: &std::path::Path) -> Result<Vec<u8>, EngineError> {
    use tokio::io::AsyncWriteExt as _;
    let file = run.join("panel.ppm");
    let ask = async {
        let stream = tokio::net::UnixStream::connect(run.join("qmp.sock")).await?;
        let (read, mut write) = stream.into_split();
        let mut lines = BufReader::new(read).lines();
        for ask in [
            json!({"execute": "qmp_capabilities"}),
            json!({"execute": "screendump", "arguments": {"filename": file, "format": "ppm"}}),
        ] {
            write.write_all(format!("{ask}\n").as_bytes()).await?;
            // (Its greeting and events come between.)
            loop {
                let line = lines
                    .next_line()
                    .await?
                    .ok_or_else(|| std::io::Error::other("QEMU closed its monitor"))?;
                let said: Value = serde_json::from_str(&line).unwrap_or_default();
                if let Some(error) = said["error"]["desc"].as_str() {
                    return Err(std::io::Error::other(error.to_owned()));
                }
                if said.get("return").is_some() {
                    break;
                }
            }
        }
        tokio::fs::read(&file).await
    };
    tokio::time::timeout(Duration::from_secs(5), ask)
        .await
        .map_err(|_| EngineError::Other("the VM's screen didn't answer".into()))?
        .map_err(|e| EngineError::Other(format!("no picture of the VM's screen: {e}")))
}

/// Of `ports`, the ones something on this machine listens on: read from the
/// kernel's list, so nothing is connected to.
pub fn answering(ports: &[u16]) -> Vec<u16> {
    let listening: std::collections::HashSet<u16> = ["/proc/net/tcp", "/proc/net/tcp6"]
        .iter()
        .filter_map(|table| std::fs::read_to_string(table).ok())
        .flat_map(|table| table.lines().filter_map(listener).collect::<Vec<_>>())
        .collect();
    ports
        .iter()
        .copied()
        .filter(|port| listening.contains(port))
        .collect()
}

/// The local port of a line of `/proc/net/tcp`, if it is a listener (0A).
fn listener(line: &str) -> Option<u16> {
    let mut words = line.split_ascii_whitespace();
    let local = words.nth(1)?;
    (words.nth(1)? == "0A").then_some(())?;
    u16::from_str_radix(local.rsplit_once(':')?.1, 16).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qemus_picture_is_read_and_made_small() {
        let mut bytes = b"P6\n1920 1200\n255\n".to_vec();
        bytes.extend(std::iter::repeat_n([10, 200, 30], 1920 * 1200).flatten());
        let small = jpeg(ppm(&bytes).unwrap().into(), WIDE).unwrap();
        let back = image::load_from_memory(&small).unwrap().to_rgb8();
        assert_eq!(back.dimensions(), (960, 600));
        assert!(back.get_pixel(480, 300).0[1] > 150);
        for bad in [&b"P6\n2 2\n255\nshort"[..], b"P5\n1 1\n255\nx", b"", b"P6"] {
            assert!(ppm(bad).is_none());
        }
    }

    #[test]
    fn a_listener_is_told_from_a_connection() {
        let listens = "   0: 0100007F:0D18 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000";
        assert_eq!(listener(listens), Some(3352));
        assert_eq!(listener(&listens.replace(" 0A ", " 01 ")), None);
        assert_eq!(listener("  sl  local_address rem_address   st tx_queue"), None);
        let here = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = here.local_addr().unwrap().port();
        if cfg!(target_os = "linux") {
            assert_eq!(answering(&[port]), [port]);
        }
    }
}
