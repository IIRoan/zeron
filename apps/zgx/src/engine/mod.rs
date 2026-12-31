pub mod lists;
pub mod manager;
pub mod rpc;

use std::{
    cell::{Cell, RefCell},
    rc::Rc,
    time::{Duration, Instant},
};

use serde_json::{Value as Json, json};
use zgx_desktop::{TaskSpawner, WindowContext};

use manager::{Config, Spawner};
use rpc::{DialError, Rpc};

const CONNECT_WAIT: Duration = Duration::from_secs(20);

type Listener = Rc<dyn Fn(&Rpc)>;

pub async fn local_device(rpc: &Rpc) -> Option<String> {
    ask_until_answered(
        || rpc.call("LocalDevice", json!({})),
        || rpc.is_closed(),
        |wait| Box::pin(zgx::timer::sleep(wait)),
    )
    .await
}

async fn ask_until_answered<A, AF>(
    ask: A,
    closed: impl Fn() -> bool,
    sleep: impl Fn(Duration) -> std::pin::Pin<Box<dyn std::future::Future<Output = ()>>>,
) -> Option<String>
where
    A: Fn() -> AF,
    AF: std::future::Future<Output = Result<Json, String>>,
{
    let mut wait = Duration::from_millis(250);
    loop {
        if closed() {
            return None;
        }
        if let Ok(answer) = ask().await
            && let Some(id) = answer["deviceId"].as_str()
        {
            return Some(id.to_owned());
        }
        sleep(wait).await;
        wait = (wait * 2).min(Duration::from_secs(5));
    }
}

/// Only a rejected viewer credential needs the user's intervention. A failed
/// or cancelled pairing leaves the supervisor parked until a new key is saved.
#[derive(Default)]
pub struct PairingRecovery {
    pending: RefCell<Option<tokio::sync::oneshot::Sender<()>>>,
    rejected: RefCell<Option<zgx_script::Shared>>,
}

impl PairingRecovery {
    pub fn bind(&self, rejected: zgx_script::Shared) {
        rejected.set(zgx_script::Value::Bool(self.waiting()));
        *self.rejected.borrow_mut() = Some(rejected);
    }

    pub fn waiting(&self) -> bool {
        self.pending.borrow().is_some()
    }

    fn pause(&self, direct: bool, error: &DialError) -> Option<tokio::sync::oneshot::Receiver<()>> {
        if !direct || !matches!(error, DialError::Unauthorized) {
            return None;
        }
        let (resume, wait) = tokio::sync::oneshot::channel();
        self.pending.replace(Some(resume));
        if let Some(flag) = self.rejected.borrow().as_ref() {
            flag.set(zgx_script::Value::Bool(true));
        }
        Some(wait)
    }

    pub fn saved(&self) {
        if let Some(resume) = self.pending.take() {
            if let Some(flag) = self.rejected.borrow().as_ref() {
                flag.set(zgx_script::Value::Bool(false));
            }
            let _ = resume.send(());
        }
    }
}

pub struct Engine {
    config: Result<Config, manager::Refusal>,
    rpc: RefCell<Option<Rpc>>,
    scope: RefCell<Option<String>>,
    signed_in: Cell<bool>,
    restarting: Cell<bool>,
    listeners: RefCell<Vec<Listener>>,
    answered: Cell<bool>,
    down_since: Cell<Instant>,
    unreachable_listeners: RefCell<Vec<Rc<dyn Fn()>>>,
    tasks: RefCell<Option<TaskSpawner>>,
    supervising: Cell<bool>,
    spawner: RefCell<Spawner>,
    pub pairing: PairingRecovery,
}

thread_local! {
    static ENGINE: Rc<Engine> = Rc::new(Engine::new());
}

pub fn data_dir() -> Option<std::path::PathBuf> {
    get().data_dir()
}

pub fn get() -> Rc<Engine> {
    ENGINE.with(Rc::clone)
}

pub fn install(cx: &mut WindowContext) {
    let engine = get();
    *engine.tasks.borrow_mut() = Some(cx.tasks.clone());
    if !engine.supervising.get() {
        engine.supervising.set(true);
        cx.tasks.spawn(engine.clone().supervise());
    }
}

pub fn start_ahead() {
    let engine = get();
    if let Ok(config) = &engine.config
        && !zeron_launch::data_dir_held(&config.data_dir)
    {
        engine.spawner.borrow_mut().start_if_due(config);
    }
}

struct Supervising(Rc<Engine>);

impl Drop for Supervising {
    fn drop(&mut self) {
        self.0.supervising.set(false);
        self.0.rpc.borrow_mut().take();
        self.0.down_since.set(Instant::now());
    }
}

impl Engine {
    fn new() -> Self {
        let account = crate::auth::endpoint();
        let config = if crate::direct_instance::ENABLED {
            Err("This window connects to its paired Linux engine".into())
        } else {
            Config::from_env(&account.edge, &account.client, account.port)
        };
        match &config {
            Ok(config) => eprintln!("zeron-zgx: engine: {}", config.describe()),
            Err(_) if crate::direct_instance::ENABLED => eprintln!(
                "zeron-zgx: engine: paired Linux gateway at {}",
                crate::direct_instance::address()
            ),
            Err(why) => eprintln!("zeron-zgx: engine: refused ({why}); nothing that needs it works"),
        }
        Self {
            config,
            rpc: RefCell::default(),
            scope: RefCell::default(),
            signed_in: Cell::new(false),
            restarting: Cell::new(false),
            listeners: RefCell::default(),
            answered: Cell::new(false),
            down_since: Cell::new(Instant::now()),
            unreachable_listeners: RefCell::default(),
            tasks: RefCell::default(),
            supervising: Cell::new(false),
            spawner: RefCell::new(Spawner::new()),
            pairing: PairingRecovery::default(),
        }
    }

    pub fn started_engine(&self) -> bool {
        self.spawner.borrow().starting()
    }

    pub fn ipc_endpoint(&self) -> Option<(u16, std::path::PathBuf)> {
        self.config.as_ref().ok().map(|c| (c.port, c.data_dir.clone()))
    }

    pub fn config(&self) -> Option<&Config> {
        self.config.as_ref().ok()
    }

    pub async fn stop(&self) -> Result<(), String> {
        let Some(rpc) = self.rpc.borrow().clone() else {
            return Err("offline".into());
        };
        match rpc.call("StopEngine", json!({})).await {
            Ok(_) => Ok(()),
            Err(error) if error == "closed" => Ok(()),
            Err(error) => Err(error),
        }
    }

    pub fn current(&self) -> Option<Rpc> {
        self.rpc.borrow().clone()
    }

    pub fn data_dir(&self) -> Option<std::path::PathBuf> {
        if crate::direct_instance::ENABLED {
            return zgx_script::app_data_dir(crate::APP_ID);
        }
        self.config.as_ref().ok().map(|c| c.data_dir.clone())
    }

    pub fn spawn(&self, work: impl std::future::Future<Output = ()> + 'static) {
        if let Some(tasks) = &*self.tasks.borrow() {
            tasks.spawn(work);
        }
    }

    pub fn on_connect(&self, listener: impl Fn(&Rpc) + 'static) {
        let listener: Listener = Rc::new(listener);
        self.listeners.borrow_mut().push(listener.clone());
        let current = self.rpc.borrow().clone();
        if let Some(rpc) = current {
            listener(&rpc);
        }
    }

    pub fn on_unreachable(&self, listener: impl Fn() + 'static) {
        self.unreachable_listeners.borrow_mut().push(Rc::new(listener));
    }

    pub fn unreachable(&self) -> bool {
        self.pairing.waiting() || says_unreachable(!self.has_endpoint(), self.answered.get(), self.can_start(), self.down_since.get().elapsed())
    }

    pub fn can_start(&self) -> bool {
        self.config.as_ref().is_ok_and(|config| config.startable().is_some())
    }

    fn has_endpoint(&self) -> bool {
        self.config.is_ok() || crate::direct_instance::ENABLED
    }

    /// The connection, waiting up to `wait` for one.
    pub async fn connection(&self, wait: Duration) -> Option<Rpc> {
        let until = Instant::now() + wait;
        loop {
            if let Some(rpc) = self.rpc.borrow().clone().filter(|rpc| !rpc.is_closed()) {
                return Some(rpc);
            }
            if !self.has_endpoint() || Instant::now() >= until {
                return None;
            }
            zgx::timer::sleep(Duration::from_millis(100)).await;
        }
    }

    async fn connection_for_call(&self) -> Option<Rpc> {
        let until = Instant::now() + CONNECT_WAIT;
        loop {
            if let Some(rpc) = self.rpc.borrow().clone().filter(|rpc| !rpc.is_closed()) {
                return Some(rpc);
            }
            let waiting = keeps_waiting(self.answered.get(), self.can_start());
            if !self.has_endpoint() || (!waiting && Instant::now() >= until) {
                return None;
            }
            zgx::timer::sleep(Duration::from_millis(100)).await;
        }
    }

    pub async fn call(&self, method: &str, params: Json) -> Result<Json, String> {
        let Some(rpc) = self.connection_for_call().await else {
            return Err("offline".into());
        };
        rpc.call(method, params).await
    }

    pub async fn call_soon(&self, method: &str, params: Json) -> Result<Json, String> {
        let Some(rpc) = self.connection(CONNECT_WAIT).await else {
            return Err("offline".into());
        };
        rpc.call(method, params).await
    }

    pub fn session(&self, signed_in: bool) {
        self.signed_in.set(signed_in);
        self.follow_session();
    }

    pub fn keeps_chats_local(&self) -> bool {
        self.data_dir().is_some_and(|dir| zeron_proto::keeps_chats_local(&dir))
    }

    pub fn keep_chats_local(&self, on: bool) -> Result<(), String> {
        let dir = self.data_dir().ok_or("offline")?;
        zeron_proto::set_keep_chats_local(&dir, on).map_err(|error| error.to_string())?;
        self.follow_session();
        Ok(())
    }

    fn follow_session(&self) {
        if crate::direct_instance::ENABLED {
            return;
        }
        let scope = self.scope.borrow().clone();
        let keep_local = self.keeps_chats_local();
        if self.restarting.get() || !manager::needs_restart(scope.as_deref(), self.signed_in.get(), keep_local) {
            return;
        }
        let Some(rpc) = self.rpc.borrow().clone() else {
            return;
        };
        self.restarting.set(true);
        if keep_local {
            eprintln!("zeron-zgx: engine: chats kept on this device; starting it again on the local workspace");
        } else {
            eprintln!("zeron-zgx: engine: signed in on a local workspace; starting it again to sync");
        }
        self.spawn(async move {
            if let Err(error) = rpc.call("StopEngine", json!({})).await
                && error != "closed"
            {
                eprintln!("zeron-zgx: engine: didn't stop: {error}");
            }
        });
    }

    async fn supervise(self: Rc<Self>) {
        let _supervising = Supervising(self.clone());
        if !self.has_endpoint() {
            return;
        }
        let local = self.config.as_ref().ok();
        let mut delay = Duration::from_millis(250);
        let mut said = None::<String>;
        let mut said_unreachable = false;
        let mut refused = None::<Option<String>>;
        loop {
            let token = local.and_then(|config| rpc::read_token(&config.data_dir));
            // Refused again with the same token: nothing will change by
            // dialling as often (a data dir with a copy of an engine's token,
            // which that engine replaced as it started again).
            let stale = refused.as_ref() == Some(&token);
            let mut refused_now = false;
            if let Some(config) = local && !zeron_launch::data_dir_held(&config.data_dir) {
                self.spawner.borrow_mut().start_if_due(config);
            }
            let connection = match local {
                Some(config) => rpc::connect(config.port, token.clone()).await,
                None => crate::direct_instance::connect().await,
            };
            let pairing = connection.as_ref().err().and_then(|error| self.pairing.pause(local.is_none(), error));
            match connection {
                Ok(rpc) => {
                    delay = Duration::from_millis(250);
                    said = None;
                    said_unreachable = false;
                    refused = None;
                    self.answered.set(true);
                    eprintln!("zeron-zgx: engine: connected");
                    *self.rpc.borrow_mut() = Some(rpc.clone());
                    if crate::direct_instance::ENABLED {
                        crate::about::viewer_changed(None);
                    }
                    self.scope.borrow_mut().take();
                    self.restarting.set(false);
                    let (me, info) = (self.clone(), rpc.clone());
                    self.spawn(async move {
                        if let Ok(answer) = info.call("EngineInfo", json!({})).await {
                            if crate::direct_instance::ENABLED && !info.is_closed() {
                                crate::about::viewer_changed(answer["build"].as_str());
                            }
                            *me.scope.borrow_mut() = answer["workspaceScope"].as_str().map(Into::into);
                            me.follow_session();
                        }
                    });
                    let listeners = self.listeners.borrow().clone();
                    for listener in listeners {
                        listener(&rpc);
                    }
                    let reason = rpc.pump().await;
                    self.rpc.borrow_mut().take();
                    if crate::direct_instance::ENABLED {
                        crate::about::viewer_changed(None);
                    }
                    self.down_since.set(Instant::now());
                    eprintln!("zeron-zgx: engine: connection ended ({reason})");
                }
                Err(DialError::Refused) => {
                    refused = None;
                    let mut spawner = self.spawner.borrow_mut();
                    if local.is_some_and(|config| spawner.start_if_due(config) || spawner.held() || spawner.starting()) {
                        delay = Duration::from_millis(100);
                    }
                }
                Err(DialError::Unauthorized) => {
                    if let Some(config) = local
                        && stale && said.as_deref() != Some(STALE_TOKEN)
                    {
                        eprintln!(
                            "zeron-zgx: engine: {STALE_TOKEN} ({}): trying it again less often",
                            config.data_dir.join("ipc-token").display()
                        );
                        said = Some(STALE_TOKEN.to_string());
                    }
                    refused = local.map(|_| token);
                    refused_now = true;
                }
                Err(DialError::Other(error)) => {
                    refused = None;
                    if said.as_deref() != Some(&error) {
                        eprintln!("zeron-zgx: engine: can't connect: {error}");
                        said = Some(error);
                    }
                }
            }
            if !said_unreachable && self.rpc.borrow().is_none() && self.unreachable() {
                said_unreachable = true;
                let listeners = self.unreachable_listeners.borrow().clone();
                for listener in listeners {
                    listener();
                }
            }
            if let Some(wait) = pairing {
                let _ = wait.await;
                delay = Duration::from_millis(250);
                continue;
            }
            let waited = Instant::now();
            loop {
                zgx::timer::sleep(delay.min(TOKEN_LOOK)).await;
                let changed = local.zip(refused.as_ref()).is_some_and(|(config, was)| *was != rpc::read_token(&config.data_dir));
                if changed || waited.elapsed() >= delay {
                    break;
                }
            }
            delay = next_delay(delay, stale && refused_now);
        }
    }
}

const STALE_TOKEN: &str = "the engine refuses this window's token";
const TOKEN_LOOK: Duration = Duration::from_secs(3);
const STALE_TOKEN_WAIT: Duration = Duration::from_secs(60);

fn next_delay(delay: Duration, stale_token: bool) -> Duration {
    (delay * 2).min(if stale_token { STALE_TOKEN_WAIT } else { Duration::from_secs(3) })
}

fn keeps_waiting(answered: bool, startable: bool) -> bool {
    !answered && startable
}

fn says_unreachable(refused: bool, answered: bool, startable: bool, down_for: Duration) -> bool {
    refused || (!keeps_waiting(answered, startable) && down_for >= CONNECT_WAIT)
}

pub fn outcome(error: &str) -> &'static str {
    let lower = error.to_ascii_lowercase();
    if error == "offline" || error == "closed" || lower.contains("unreachable") {
        "offline"
    } else if lower.contains("signed out") || lower.contains("signed-in") || lower.contains("sign in") {
        "signed_out"
    } else {
        "failed"
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_rejected_direct_pairing_pauses_until_a_replacement_is_saved() {
        let recovery = PairingRecovery::default();
        assert!(recovery.pause(false, &DialError::Unauthorized).is_none());
        assert!(recovery.pause(true, &DialError::Refused).is_none());
        assert!(recovery.pause(true, &DialError::Other("timeout".into())).is_none());
        assert!(!recovery.waiting());
        let mut wait = recovery.pause(true, &DialError::Unauthorized).unwrap();
        assert!(recovery.waiting());
        assert_eq!(wait.try_recv(), Err(tokio::sync::oneshot::error::TryRecvError::Empty));
        recovery.saved();
        assert_eq!(wait.try_recv(), Ok(()));
        assert!(!recovery.waiting());
    }

    const LONG: Duration = Duration::from_secs(3600);

    fn run<T>(future: impl std::future::Future<Output = T>) -> T {
        let mut future = std::pin::pin!(future);
        let mut cx = std::task::Context::from_waker(std::task::Waker::noop());
        loop {
            if let std::task::Poll::Ready(out) = future.as_mut().poll(&mut cx) {
                return out;
            }
        }
    }

    #[test]
    fn this_device_is_asked_for_until_the_engine_answers() {
        let asks = Cell::new(0);
        let waits = RefCell::new(Vec::new());
        let here = run(ask_until_answered(
            || {
                asks.set(asks.get() + 1);
                let answer = match asks.get() {
                    1 => Err("closed".to_owned()),
                    2 => Ok(json!({})),
                    3 => Err("timed out".to_owned()),
                    _ => Ok(json!({ "deviceId": "mac" })),
                };
                std::future::ready(answer)
            },
            || false,
            |wait| {
                waits.borrow_mut().push(wait);
                Box::pin(std::future::ready(()))
            },
        ));
        assert_eq!(here.as_deref(), Some("mac"));
        assert_eq!(asks.get(), 4);
        assert_eq!(
            *waits.borrow(),
            [250, 500, 1000].map(Duration::from_millis).to_vec()
        );

        let closed = run(ask_until_answered(
            || std::future::ready(Err("closed".to_owned())),
            || true,
            |_| Box::pin(std::future::ready(())),
        ));
        assert_eq!(closed, None);
    }

    #[test]
    fn a_token_refused_again_is_dialled_less_often() {
        let dials_in_ten_minutes = |stale: bool| {
            let (mut delay, mut at, mut dials) = (Duration::from_millis(250), Duration::ZERO, 0);
            while at < Duration::from_secs(600) {
                dials += 1;
                at += delay;
                delay = next_delay(delay, stale);
            }
            dials
        };
        assert!(dials_in_ten_minutes(false) >= 195, "an engine starting is retried as before");
        assert!(dials_in_ten_minutes(true) <= 20, "{} dials", dials_in_ten_minutes(true));
        assert_eq!(next_delay(Duration::from_secs(3), false), Duration::from_secs(3));
        assert_eq!(next_delay(Duration::from_secs(40), true), STALE_TOKEN_WAIT);
    }

    #[test]
    fn a_launch_keeps_waiting_for_an_engine_it_can_start() {
        assert!(keeps_waiting(false, true));
        assert!(!says_unreachable(false, false, true, LONG));
    }

    #[test]
    fn nothing_waits_for_an_engine_that_can_t_come() {
        assert!(!keeps_waiting(false, false));
        assert!(!says_unreachable(false, false, false, Duration::ZERO));
        assert!(says_unreachable(false, false, false, CONNECT_WAIT));
        assert!(says_unreachable(true, false, true, Duration::ZERO));
    }

    #[test]
    fn losing_an_engine_that_answered_is_said_after_a_while() {
        assert!(!keeps_waiting(true, true));
        assert!(!says_unreachable(false, true, true, Duration::from_secs(1)));
        assert!(says_unreachable(false, true, true, CONNECT_WAIT));
    }
}
