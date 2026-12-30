#![cfg_attr(windows, windows_subsystem = "windows")]

use zeron_cli::{Engines, Launch};

fn main() -> anyhow::Result<()> {
    if let Some(result) = zeron_mcp::cli::try_fast_path() {
        return result;
    }
    match std::env::args().nth(1).as_deref() {
        Some("--noop-browser") => Ok(()),
        Some("mcp-proxy") => zeron_mcp::proxy::run(),
        Some("--version" | "-V") => {
            println!("zeron-engine {}", zeron_update::current_version());
            Ok(())
        }
        #[cfg(target_os = "linux")]
        Some("--update-idle") => tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?
            .block_on(async {
                let data = zeron_cli::paths::data_dir();
                let client = zeron_rpc::connect_ipc(zeron_cli::ipc_port_from_env(), Some(&data)).await?;
                let reply = client
                    .call(zeron_rpc::methods::ENGINE_READY, serde_json::json!({"forLocalUpdate": true}))
                    .await?;
                let Some(idle) = reply["updateIdle"].as_bool() else {
                    anyhow::bail!("The running engine does not support idle updates yet.");
                };
                println!("{idle}");
                Ok(())
            }),
        Some("--build-id") => {
            println!("{}", zeron_engine::build_id());
            Ok(())
        }
        Some("--builtin-plugins-digest") => {
            println!("{}", zeron_engine::builtin_plugins_digest());
            Ok(())
        }
        None => zeron_app::background::run(),
        Some(_) => match zeron_cli::run(zeron_update::current_version(), Engines::InProcess) {
            Launch::Done(result) => result,
            Launch::Engine(command) => zeron_app::run_engine_command(command),
            Launch::Window { .. } => {
                anyhow::bail!("zeron-engine has no window: open the Zeron app")
            }
            #[cfg(target_os = "linux")]
            Launch::Appshot => anyhow::bail!("zeron-engine has no window: open the Zeron app"),
        },
    }
}
