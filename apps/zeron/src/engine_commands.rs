//! The subcommands that run the engine's own code ([`zeron_cli::EngineCommand`]),
//! in a binary that links it: `zeron` itself, and `zeron-engine`, the helper
//! an interface without the engine hands them to. Logging is set up by
//! [`zeron_cli::run`] before these run.

use zeron_cli::EngineCommand;

use crate::{auth_cli, engine_config_from_env, ipc_cli, mcp_cli, plugin_cli};

pub fn run_engine_command(command: EngineCommand) -> anyhow::Result<()> {
    match command {
        EngineCommand::Headless => {
            crate::crash::install_panic_hook();
            let config = engine_config_from_env();
            let runtime = tokio::runtime::Runtime::new()?;
            runtime.block_on(async {
                crate::crash::maybe_spawn_startup_upload(
                    config.data_dir.clone(),
                    config.edge_url.clone(),
                );
                let engine = zeron_engine::Engine::new(config);
                engine.run().await
            })
        }
        EngineCommand::Login => {
            let runtime = tokio::runtime::Runtime::new()?;
            runtime.block_on(auth_cli::login(engine_config_from_env()))
        }
        EngineCommand::Logout => {
            let runtime = tokio::runtime::Runtime::new()?;
            runtime.block_on(auth_cli::logout(engine_config_from_env()))
        }
        EngineCommand::Status => {
            let runtime = tokio::runtime::Runtime::new()?;
            runtime.block_on(auth_cli::status(engine_config_from_env()))
        }
        EngineCommand::Sync => {
            let runtime = tokio::runtime::Runtime::new()?;
            let config = engine_config_from_env();
            runtime.block_on(ipc_cli::sync_cli(config.ipc_port, &config.data_dir))
        }
        EngineCommand::Quiesce => {
            let runtime = tokio::runtime::Runtime::new()?;
            let config = engine_config_from_env();
            runtime.block_on(ipc_cli::quiesce_cli(config.ipc_port, &config.data_dir))
        }
        EngineCommand::Mcp => crate::run_mcp(),
        EngineCommand::McpPool(args) => zeron_mcp::cli::run_mcp_command(&args),
        EngineCommand::Tool(args) => zeron_mcp::cli::run_tool_command(&args),
        EngineCommand::McpServers(command) => {
            let runtime = tokio::runtime::Runtime::new()?;
            let config = engine_config_from_env();
            runtime.block_on(mcp_cli::run(command, config.ipc_port, &config.data_dir))
        }
        EngineCommand::Plugin(command) => {
            let runtime = tokio::runtime::Runtime::new()?;
            let config = engine_config_from_env();
            runtime.block_on(plugin_cli::run(command, config.ipc_port, &config.data_dir))
        }
        EngineCommand::Template(command) => {
            let runtime = tokio::runtime::Runtime::new()?;
            let config = engine_config_from_env();
            runtime.block_on(plugin_cli::run_template(
                command,
                config.ipc_port,
                &config.data_dir,
            ))
        }
        EngineCommand::Sandbox(command) => {
            use zeron_engine::sandbox;
            match command {
                zeron_cli::SandboxCommand::Enable {
                    path,
                    config,
                    host_ports,
                    publish_ports,
                    read_only,
                    share_github,
                    sign_commits,
                    worktrees,
                } => {
                    let ports = |list: Vec<String>| sandbox::parse_ports(&list.join(","));
                    let (host_ports, publish_ports) = (
                        ports(host_ports).map_err(|e| anyhow::anyhow!("--host-port: {e}"))?,
                        ports(publish_ports).map_err(|e| anyhow::anyhow!("--publish: {e}"))?,
                    );
                    sandbox::enable(
                        sandbox::Sandbox {
                            worktrees: worktrees.unwrap_or_else(|| sandbox::default_worktrees(&path)),
                            root: path,
                            config,
                            host_ports,
                            publish_ports,
                            read_only,
                            share_github,
                            sign_commits,
                        },
                        false,
                    )
                }
                .map(|status| {
                    println!("Sandboxed {} in container {}.", status.sandbox.root.display(), status.container);
                    println!("{}", sandbox::LOGIN_NOTE);
                }),
                zeron_cli::SandboxCommand::Disable { path } => sandbox::disable(&path).map(|()| {
                    println!("{} runs on this machine again. Its image and home volume were kept.", path.display());
                }),
                zeron_cli::SandboxCommand::Status => sandbox::statuses().map(|statuses| {
                    if statuses.is_empty() {
                        println!("No sandboxed projects.");
                    }
                    for s in statuses {
                        println!(
                            "{}\n  config: {}\n  container: {} ({}{})\n  worktrees: {}\n  host ports: {:?}, published: {:?}, read-only: {:?}, GitHub login shared: {}, commits signed: {}",
                            s.sandbox.root.display(),
                            s.sandbox.config.display(),
                            s.container,
                            s.state,
                            if s.image_built { "" } else { ", image not built" },
                            s.sandbox.worktrees.display(),
                            sandbox::port_ranges(&s.sandbox.host_ports),
                            sandbox::port_ranges(&s.sandbox.publish_ports),
                            s.sandbox.read_only,
                            s.sandbox.share_github,
                            s.sandbox.sign_commits,
                        );
                    }
                }),
            }
            .map_err(|error| anyhow::anyhow!("{error}"))
        }
        EngineCommand::Vm(command) => {
            use zeron_engine::{sandbox, windows_vm};
            let ports = |list: Vec<String>, flag: &str| {
                sandbox::parse_ports(&list.join(",")).map_err(|e| anyhow::anyhow!("{flag}: {e}"))
            };
            match command {
                zeron_cli::VmCommand::Enable { path, to_vm, from_vm, viewer, start_with, no_auto_ports } => {
                    let vm = windows_vm::enable(windows_vm::WindowsVm {
                        root: path,
                        to_vm: ports(to_vm, "--to-vm")?,
                        from_vm: ports(from_vm, "--from-vm")?,
                        viewer,
                        start_with,
                        auto_ports: !no_auto_ports,
                    })
                    .map_err(|error| anyhow::anyhow!("{error}"))?;
                    println!(
                        "{} is connected to the Windows VM (into the VM: {:?}, from the VM: {:?}). It takes effect the next time the VM starts for this project.",
                        vm.root.display(),
                        sandbox::port_ranges(&vm.to_vm),
                        sandbox::port_ranges(&vm.from_vm),
                    );
                    if !windows_vm::available() {
                        println!("winvm is not installed here yet: see docs/windows-vm.md.");
                    }
                }
                zeron_cli::VmCommand::Disable { path } => {
                    windows_vm::disable(&path).map_err(|error| anyhow::anyhow!("{error}"))?;
                    println!("{} is no longer connected to the Windows VM.", path.display());
                }
                zeron_cli::VmCommand::Status => {
                    let projects = windows_vm::projects().map_err(|error| anyhow::anyhow!("{error}"))?;
                    if projects.is_empty() {
                        println!("No project is connected to the Windows VM.");
                    }
                    for vm in projects {
                        println!(
                            "{}\n  into the VM: {:?}, from the VM: {:?}, viewer: {}, starts with: {}, ports of its servers: {}",
                            vm.root.display(),
                            sandbox::port_ranges(&vm.to_vm),
                            sandbox::port_ranges(&vm.from_vm),
                            if vm.viewer { "opens with the VM" } else { "not opened" },
                            if vm.start_with.is_empty() { "no service".to_owned() } else { vm.start_with.join(", ") },
                            if vm.auto_ports { "connected automatically" } else { "only the listed ones" },
                        );
                    }
                    let runtime = tokio::runtime::Runtime::new()?;
                    match runtime.block_on(windows_vm::status()) {
                        Ok(status) => println!("VM: {}", status["state"].as_str().unwrap_or("unknown")),
                        Err(error) => println!("VM: unavailable ({error})"),
                    }
                }
            }
            Ok(())
        }
        EngineCommand::Engine => crate::background::run(),
        EngineCommand::DiscoverModels(harness) => {
            let runtime = tokio::runtime::Runtime::new()?;
            runtime.block_on(zeron_engine::sign_in_catalog::print_discovered(&harness))
        }
    }
}
