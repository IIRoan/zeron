use super::*;
use zeron_proto::ActiveProjectService;

impl ProjectTerminals {
    /// Enumerate actual runs without activating a checkout or reading commands.
    /// Shared databases appear once, under the main project folder. `failed`:
    /// with those that failed since the engine started.
    pub fn active_runs(
        &self,
        space: &str,
        root: &Path,
        failed: bool,
    ) -> Result<Vec<ActiveProjectService>, EngineError> {
        let root = canonical_root(root)?;
        let projects = self
            .inner
            .projects
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut rows = Vec::new();
        for (_, project) in projects
            .iter()
            .filter(|(id, p)| id.as_str() == space || p.parent.as_deref() == Some(space))
        {
            check_root(project, &root)?;
            for run in &project.runs {
                if !matches!(run.status, Status::Running | Status::Restarting)
                    && !(run.status == Status::Exited
                        && run.exit_code == Some(0)
                        && run.readiness == Some(Readiness::Ready))
                    && !(failed && run.status == Status::Failed)
                {
                    continue;
                }
                let Some(service) = project
                    .config
                    .services
                    .iter()
                    .find(|s| s.id == run.service_id)
                else {
                    continue;
                };
                if run.terminal.is_none() {
                    continue;
                }
                rows.push(ActiveProjectService {
                    name: service.name.clone(),
                    checkout_path: if service.is_database() {
                        root.clone()
                    } else {
                        project.checkout.clone().unwrap_or_else(|| root.clone())
                    },
                    shared: service.is_database(),
                    run: run.clone(),
                });
            }
        }
        rows.sort_by(|a, b| {
            (&a.checkout_path, &a.name, &a.run.service_id).cmp(&(
                &b.checkout_path,
                &b.name,
                &b.run.service_id,
            ))
        });
        Ok(rows)
    }

    /// The terminals services run in now, each with its folder.
    pub(crate) fn run_terminals(&self) -> Vec<(String, String)> {
        let projects = self
            .inner
            .projects
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        projects
            .values()
            .flat_map(|project| &project.runs)
            .filter(|run| matches!(run.status, Status::Running | Status::Restarting))
            .filter_map(|run| run.terminal.as_ref())
            .map(|terminal| (terminal.id.clone(), terminal.cwd.clone()))
            .collect()
    }

    /// Stop the run the person saw, even when a different checkout is selected.
    /// A stale click must never stop its replacement after a restart.
    pub fn stop_active_run(
        &self,
        space: &str,
        root: &Path,
        terminal_id: &str,
    ) -> Result<(), EngineError> {
        let canonical = canonical_root(root)?;
        let locate = || -> Result<(String, String, String), EngineError> {
            let projects = self
                .inner
                .projects
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            for (id, project) in projects
                .iter()
                .filter(|(id, p)| id.as_str() == space || p.parent.as_deref() == Some(space))
            {
                check_root(project, &canonical)?;
                if let Some(run) = project
                    .runs
                    .iter()
                    .find(|r| r.terminal.as_ref().is_some_and(|t| t.id == terminal_id))
                {
                    return Ok((
                        id.clone(),
                        run.service_id.clone(),
                        project
                            .checkout
                            .clone()
                            .unwrap_or_else(|| canonical.clone()),
                    ));
                }
            }
            Err(EngineError::Other(
                "This service run changed; refresh and try again".into(),
            ))
        };
        let (group, service, checkout) = locate()?;
        let operation = self.operation(&group);
        let _guard = operation.lock().unwrap_or_else(|e| e.into_inner());
        // A start may have replaced the run while we waited for its operation.
        locate()?;
        self.stop_matching(
            &group,
            &service,
            Some(terminal_id),
            Some((space, Path::new(&checkout))),
        )
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn service(name: &str) -> ProjectTerminalConfig {
        ProjectTerminalConfig {
            services: vec![ProjectTerminalService {
                id: "api".into(),
                name: name.into(),
                command: "sleep 60".into(),
                directory: ".".into(),
                restart_on_failure: false,
                depends_on: Some(vec![]),
                setup_prerequisite: None,
            }],
        }
    }

    #[tokio::test]
    async fn inventory_and_stop_address_the_exact_project_checkout_and_run() {
        let root = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let one = root.path().join("one");
        let two = root.path().join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();
        let store = ProjectTerminals::open(state.path()).unwrap();
        let terminals = Terminals::new();
        store
            .save_checkout("project", root.path(), &one, service("One API"))
            .unwrap();
        store
            .save_checkout("project", root.path(), &two, service("Two API"))
            .unwrap();
        let a = ProjectTerminals::group_key("project", &one).unwrap();
        let b = ProjectTerminals::group_key("project", &two).unwrap();
        store
            .control_in_checkout(&terminals, &a, root.path(), Some(&one), None, "start")
            .unwrap();
        store
            .control_in_checkout(&terminals, &b, root.path(), Some(&two), None, "start")
            .unwrap();
        let rows = store.active_runs("project", root.path(), false).unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(
            store
                .active_runs("other-project", root.path(), false)
                .unwrap()
                .len(),
            0
        );
        let first = rows
            .iter()
            .find(|r| r.name == "One API")
            .unwrap()
            .run
            .terminal
            .as_ref()
            .unwrap()
            .id
            .clone();
        assert!(
            store
                .stop_active_run("other-project", root.path(), &first)
                .is_err()
        );
        assert_eq!(store.active_runs("project", root.path(), false).unwrap().len(), 2);
        store
            .stop_active_run("project", root.path(), &first)
            .unwrap();
        let rows = store.active_runs("project", root.path(), false).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].name, "Two API");
        store
            .control_in_checkout(&terminals, &a, root.path(), Some(&one), None, "start")
            .unwrap();
        assert!(
            store
                .stop_active_run("project", root.path(), &first)
                .is_err(),
            "a stale click must not stop a replacement"
        );
        assert!(
            store.stop_matching(&a, "api", Some(&first), None).is_err(),
            "the removal lock must also reject an old terminal id"
        );
        assert_eq!(store.active_runs("project", root.path(), false).unwrap().len(), 2);
        store.shutdown();
        terminals.shutdown();
    }

    #[tokio::test]
    async fn a_failed_run_is_listed_only_when_asked_with_its_reason_and_since_when() {
        let root = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let store = ProjectTerminals::open(state.path()).unwrap();
        let terminals = Terminals::new();
        let mut config = service("Worker");
        config.services[0].command = "echo 'Error: REDIS_URL not set'; exit 3".into();
        store.save_checkout("project", root.path(), root.path(), config).unwrap();
        let group = ProjectTerminals::group_key("project", root.path()).unwrap();
        store
            .control_in_checkout(&terminals, &group, root.path(), Some(root.path()), None, "start")
            .unwrap();
        let mut rows = Vec::new();
        for _ in 0..200 {
            rows = store.active_runs("project", root.path(), true).unwrap();
            if rows.iter().any(|r| r.run.status == Status::Failed) {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].run.exit_code, Some(3));
        assert_eq!(rows[0].run.cause.as_deref(), Some("Error: REDIS_URL not set"));
        assert!(rows[0].run.since.is_some_and(|at| at > 1_700_000_000));
        assert!(store.active_runs("project", root.path(), false).unwrap().is_empty());
        store.shutdown();
        terminals.shutdown();
    }
}
