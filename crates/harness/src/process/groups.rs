//! Agents first, the work they start second, every chat equal (Linux, cgroup v2).
//!
//! ```text
//! <service>/engine             the engine
//! <service>/agents/<chat>      an agent CLI and, at first, everything it starts
//! <service>/work/<chat>/<job>  commands that turned out heavy: builds, checks, tests
//! ```
//!
//! The engine and the agents weigh a hundred times as much as `work`, which takes
//! every core they leave. A thread looks a few times a second and
//!
//! - moves a command that uses real CPU, with all it started, into a job, and
//!   back once it has been quiet for a while;
//! - shares the cores between the chats that are working. Compilers and test
//!   runners read that share and start as many workers, so there is no fixed cap;
//! - pauses the newest job when memory runs short, and resumes it once there is
//!   room or a few minutes have passed, so jobs finish one after another instead
//!   of being killed together.
//!
//! It is on when the service manager hands the engine its own subtree
//! (`Delegate=yes` and `DelegateSubgroup=engine`), and does nothing otherwise.

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use super::Command;

const LOOK: Duration = Duration::from_millis(250);
/// A command is work once it has used `WORTH` seconds of CPU and uses this many
/// cores over a look. Starting an MCP server or `git status` is neither.
const HEAVY: f64 = 0.5;
const WORTH: f64 = 1.0;
/// Work that has been this quiet for this long goes back to its agent's group:
/// a dev server or an MCP server that is done with its heavy part.
const QUIET: f64 = 0.05;
const QUIET_FOR: Duration = Duration::from_secs(30);
/// `cpu.max` period; the quota is this many microseconds per core.
const PERIOD: f64 = 100_000.0;
/// The fewest cores an agent's own group is held to.
const AGENT_CORES: f64 = 4.0;
/// `zeron-check` copies the agents' share onto a new job for its tools to read
/// as they start; past this age only the chat's share counts.
const WIDTH_READ: Duration = Duration::from_secs(5);
/// A paused job gets a turn after this long even if it does not fit: what takes
/// its room may never end, such as a busy dev server.
const TURN: Duration = Duration::from_secs(180);
/// How long a resumed job is given to come back from swap.
const COMING_BACK: Duration = Duration::from_secs(30);
/// How long a group must stay empty before it is removed.
const EMPTY_JOB: Duration = Duration::from_secs(2);
const EMPTY_CHAT: Duration = Duration::from_secs(30);
/// The kernel's out-of-memory killer takes work before agents (200 by default).
const WORK_OOM_SCORE: &str = "500";

struct Groups {
    root: PathBuf,
    cores: f64,
    memory: u64,
    /// The service and the groups around it that have a memory limit.
    limited: Vec<(PathBuf, u64)>,
    /// When each chat's group was last handed out, so an empty one is not
    /// removed under a process about to join it.
    entered: Mutex<HashMap<String, Instant>>,
}

static GROUPS: OnceLock<Option<Groups>> = OnceLock::new();

/// For tests: a plain folder stands in for the service's groups.
#[doc(hidden)]
pub fn stand_in(root: &Path) -> bool {
    let groups = Groups {
        root: root.to_path_buf(),
        cores: 1.0,
        memory: 0,
        limited: Vec::new(),
        entered: Mutex::default(),
    };
    GROUPS.set(Some(groups)).is_ok()
}

/// The agents themselves (pid and birth time), as opposed to what they start.
static AGENTS: Mutex<Vec<(i32, u64)>> = Mutex::new(Vec::new());

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Sets the groups up and starts watching them. Only the first call acts.
pub fn start() {
    let mut first = false;
    let groups = GROUPS.get_or_init(|| {
        first = true;
        match Groups::open() {
            Ok(groups) => Some(groups),
            Err(reason) => {
                tracing::info!(%reason, "agents and their work share one resource group");
                None
            }
        }
    });
    let (true, Some(groups)) = (first, groups) else {
        return;
    };
    tracing::info!(root = %groups.root.display(), cores = groups.cores,
        memory_mb = groups.memory >> 20, "agents run ahead of the work they start");
    let watcher = std::thread::Builder::new()
        .name("zeron-groups".into())
        .spawn(move || Watcher::new(groups).run());
    if let Err(error) = watcher {
        tracing::warn!(%error, "could not watch the resource groups");
    }
}

/// Makes `command` start in the group of its chat (or terminal).
pub fn enter(command: &mut Command, origin: Option<&str>) {
    use std::os::fd::AsRawFd as _;
    let Some(groups) = GROUPS.get().and_then(Option::as_ref) else {
        return;
    };
    let opened = groups.chat(&name_of(origin)).and_then(|dir| {
        std::fs::OpenOptions::new()
            .write(true)
            .open(dir.join("cgroup.procs"))
    });
    match opened {
        // A failed write leaves the command in the engine's group: slower
        // neighbours are better than an agent that does not start.
        Ok(procs) => unsafe {
            command.pre_exec(move || {
                libc::write(procs.as_raw_fd(), c"0".as_ptr().cast(), 1);
                Ok(())
            });
        },
        Err(error) => tracing::warn!(%error, ?origin, "no resource group for this command"),
    }
}

/// For a process something else spawned (a terminal's shell): moves it, and
/// remembers it as the agent of its group.
pub fn adopt(pid: i32, origin: &str) {
    let Some(groups) = GROUPS.get().and_then(Option::as_ref) else {
        return;
    };
    remember(pid);
    let moved = groups
        .chat(&name_of(Some(origin)))
        .and_then(|dir| write(&dir, "cgroup.procs", pid));
    if let Err(error) = moved {
        tracing::warn!(%error, origin, "no resource group for this terminal");
    }
}

pub(super) fn remember(pid: i32) {
    if GROUPS.get().is_some_and(Option::is_some)
        && let Some(process) = Process::read(pid)
    {
        lock(&AGENTS).push((pid, process.start));
    }
}

fn name_of(origin: Option<&str>) -> String {
    origin
        .unwrap_or("other")
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .take(100)
        .collect()
}

fn write(dir: &Path, file: &str, value: impl ToString) -> io::Result<()> {
    std::fs::write(dir.join(file), value.to_string())
}

fn read(dir: &Path, file: &str) -> String {
    std::fs::read_to_string(dir.join(file)).unwrap_or_default()
}

/// `key` in a flat keyed file such as `cpu.stat` or `/proc/meminfo`.
fn field(text: &str, key: &str) -> Option<u64> {
    text.lines().find_map(|line| {
        line.strip_prefix(key)?
            .split_whitespace()
            .next()?
            .parse()
            .ok()
    })
}

fn number(dir: &Path, file: &str) -> u64 {
    read(dir, file).trim().parse().unwrap_or(0)
}

/// Memory in use, without the file cache: the kernel can drop that at any time.
fn used(dir: &Path) -> u64 {
    let stat = read(dir, "memory.stat");
    let cache =
        field(&stat, "inactive_file ").unwrap_or(0) + field(&stat, "active_file ").unwrap_or(0);
    number(dir, "memory.current").saturating_sub(cache)
}

/// How long some of `dir` has waited for what `file` is about, in microseconds.
fn stalled(dir: &Path, file: &str) -> u64 {
    read(dir, file)
        .split_once("total=")
        .and_then(|(_, total)| total.split_whitespace().next()?.parse().ok())
        .unwrap_or(0)
}

fn children(dir: &Path) -> Vec<PathBuf> {
    std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path())
        .collect()
}

fn members(dir: &Path) -> Vec<i32> {
    read(dir, "cgroup.procs")
        .split_whitespace()
        .filter_map(|pid| pid.parse().ok())
        .collect()
}

fn populated(dir: &Path) -> bool {
    field(&read(dir, "cgroup.events"), "populated ") != Some(0)
}

/// A `cpu.max` of `cores`, in steps of `step`.
fn quota(cores: f64, step: f64) -> String {
    let cores = ((cores / step).round() * step).max(1.0);
    format!("{:.0} {PERIOD:.0}", cores * PERIOD)
}

fn create(dir: &Path) -> io::Result<()> {
    match std::fs::create_dir(dir) {
        Err(error) if error.kind() != io::ErrorKind::AlreadyExists => Err(error),
        _ => Ok(()),
    }
}

/// Asks systemd-oomd, which kills whole groups, to pick another one first.
fn prefer_to_keep(dir: &Path) {
    use std::os::unix::ffi::OsStrExt as _;
    if let Ok(path) = std::ffi::CString::new(dir.as_os_str().as_bytes()) {
        unsafe {
            libc::setxattr(
                path.as_ptr(),
                c"user.oomd_avoid".as_ptr(),
                c"1".as_ptr().cast(),
                1,
                0,
            );
        }
    }
}

impl Groups {
    fn open() -> Result<Self, String> {
        let own = std::fs::read_to_string("/proc/self/cgroup").map_err(|e| e.to_string())?;
        let own = own
            .lines()
            .find_map(|line| line.strip_prefix("0::/"))
            .ok_or("no cgroup v2")?;
        let engine = Path::new("/sys/fs/cgroup").join(own);
        if engine.file_name() != Some("engine".as_ref()) {
            return Err("the service does not delegate its resource group".into());
        }
        let root = engine.parent().ok_or("no parent group")?.to_path_buf();
        let tried = |what: &str, done: io::Result<()>| done.map_err(|e| format!("{what}: {e}"));
        tried(
            "controllers",
            write(&root, "cgroup.subtree_control", "+cpu +memory"),
        )?;
        let (agents, work) = (root.join("agents"), root.join("work"));
        for dir in [&agents, &work] {
            tried("create", create(dir))?;
            tried(
                "controllers",
                write(dir, "cgroup.subtree_control", "+cpu +memory"),
            )?;
        }
        // What an earlier engine of this service left.
        for chat in children(&work) {
            for job in children(&chat) {
                let _ = write(&job, "cgroup.freeze", 0);
                let _ = std::fs::remove_dir(&job);
            }
            let _ = std::fs::remove_dir(&chat);
        }
        for chat in children(&agents) {
            let _ = std::fs::remove_dir(&chat);
        }
        // `work` keeps the usual 100, so builds hold their own against programs
        // outside the service. With `cpu.idle` they lose half their cores to those.
        for dir in [&engine, &agents] {
            tried("priority", write(dir, "cpu.weight", 10_000))?;
            prefer_to_keep(dir);
        }
        let machine = std::fs::read_to_string("/proc/meminfo").unwrap_or_default();
        let machine = field(&machine, "MemTotal:").ok_or("no memory total")? * 1024;
        let limited: Vec<(PathBuf, u64)> = root
            .ancestors()
            .filter_map(|dir| {
                Some((
                    dir.to_path_buf(),
                    read(dir, "memory.max").trim().parse().ok()?,
                ))
            })
            .collect();
        let memory = limited
            .iter()
            .fold(machine, |least, (_, limit)| least.min(*limit));
        // The last resort, for one job that outgrows the machine: the kernel then
        // kills inside `work`, never an agent. Pausing acts well before this.
        tried("memory", write(&work, "memory.max", ceiling(memory)))?;
        // Paused jobs live there. Without room in it a pause frees nothing.
        let _ = write(&work, "memory.swap.max", memory / 2);
        let cores = std::thread::available_parallelism().map_or(1, |n| n.get());
        Ok(Self {
            root,
            cores: cores as f64,
            memory,
            limited,
            entered: Mutex::default(),
        })
    }

    /// The chat's group, with its place for work ready beside it.
    fn chat(&self, name: &str) -> io::Result<PathBuf> {
        lock(&self.entered).insert(name.to_owned(), Instant::now());
        let work = self.root.join("work").join(name);
        create(&work)?;
        write(&work, "cgroup.subtree_control", "+cpu +memory")?;
        let agents = self.root.join("agents").join(name);
        create(&agents)?;
        prefer_to_keep(&agents);
        Ok(agents)
    }

    fn memory(&self, work_stall: f64) -> Memory {
        let machine = std::fs::read_to_string("/proc/meminfo").unwrap_or_default();
        let mut available = field(&machine, "MemAvailable:").unwrap_or(0) * 1024;
        for (dir, limit) in &self.limited {
            available = available.min(limit.saturating_sub(used(dir)));
        }
        let (work, ceiling) = (self.root.join("work"), ceiling(self.memory));
        Memory {
            work: used(&work),
            full: number(&work, "memory.current") > ceiling / 100 * 95,
            ceiling,
            available,
            reserve: self.memory / 12,
            stall: work_stall,
        }
    }
}

/// What all work together may hold: two thirds of memory.
fn ceiling(memory: u64) -> u64 {
    memory / 3 * 2
}

#[derive(Clone, Debug)]
struct Process {
    parent: i32,
    start: u64,
    /// CPU time in clock ticks, with that of the children it has waited for.
    ticks: u64,
}

impl Process {
    fn read(pid: i32) -> Option<Self> {
        Self::parse(&std::fs::read_to_string(format!("/proc/{pid}/stat")).ok()?)
    }

    fn parse(stat: &str) -> Option<Self> {
        let rest: Vec<&str> = stat.get(stat.rfind(')')? + 2..)?.split(' ').collect();
        let at = |index: usize| rest.get(index)?.parse::<u64>().ok();
        Some(Self {
            parent: rest.get(1)?.parse().ok()?,
            start: at(19)?,
            ticks: at(11)? + at(12)? + at(13)? + at(14)?,
        })
    }
}

type Table = HashMap<i32, Process>;

fn table(dir: &Path) -> Table {
    members(dir)
        .into_iter()
        .filter_map(|pid| Some((pid, Process::read(pid)?)))
        .collect()
}

/// The agent's own processes: those the engine started, and the launchers and
/// restarts between them and the real program, which keep the engine's pipe as
/// their input. A command's input is never that pipe. An agent without an input
/// goes by its output: OpenCode, which npm's launcher starts up to 1.15.0.
fn agent_parts(
    table: &Table,
    started: &[(i32, u64)],
    open: impl Fn(i32, u8) -> Option<PathBuf>,
) -> HashSet<i32> {
    let pipe_of = |pid: i32| {
        [0, 1]
            .into_iter()
            .filter_map(|fd| open(pid, fd))
            .find(|path| {
                path.to_str()
                    .is_some_and(|path| path.starts_with("pipe:") || path.starts_with("socket:"))
            })
    };
    let mut parts: HashSet<i32> = started
        .iter()
        .filter(|(pid, start)| table.get(pid).is_some_and(|p| p.start == *start))
        .map(|(pid, _)| *pid)
        .collect();
    let mut last: Vec<i32> = parts.iter().copied().collect();
    while let Some(parent) = last.pop() {
        let Some(pipe) = pipe_of(parent) else {
            continue;
        };
        for (pid, _) in table.iter().filter(|(_, p)| p.parent == parent) {
            if !parts.contains(pid) && pipe_of(*pid).as_ref() == Some(&pipe) {
                parts.insert(*pid);
                last.push(*pid);
            }
        }
    }
    parts
}

/// The command each process belongs to: the agent's direct child above it, or
/// the topmost process left when what started it has gone.
fn commands(table: &Table, agent: &HashSet<i32>) -> HashMap<i32, Vec<i32>> {
    let mut commands: HashMap<i32, Vec<i32>> = HashMap::new();
    for pid in table.keys().filter(|pid| !agent.contains(pid)) {
        let mut top = *pid;
        for _ in 0..table.len() {
            let parent = table[&top].parent;
            if agent.contains(&parent) || !table.contains_key(&parent) {
                break;
            }
            top = parent;
        }
        commands.entry(top).or_default().push(*pid);
    }
    commands
}

/// Cores for each working chat, by how many it wants: small wishes are met
/// first and the others share the rest equally. The kernel alone would give a
/// single-threaded check beside three wide builds a quarter of one core, as it
/// shares every core among the groups on it. The second value is for a chat
/// that starts work now.
fn shares(cores: f64, wants: &[f64]) -> (Vec<f64>, f64) {
    let split = |wants: &[f64]| {
        let mut order: Vec<usize> = (0..wants.len()).collect();
        order.sort_by(|a, b| wants[*a].total_cmp(&wants[*b]));
        let mut each = vec![0.0; wants.len()];
        let mut left = cores;
        for (met, i) in order.into_iter().enumerate() {
            each[i] = wants[i].min(left / (wants.len() - met) as f64);
            left -= each[i];
        }
        (each, left)
    };
    let fair = cores / wants.len().max(1) as f64;
    let (each, left) = split(wants);
    // Room to grow at once: what nobody wants now, and never less than a fair share.
    let each = each.iter().map(|own| (own + left).max(fair)).collect();
    let (with_next, _) = split(&[wants, &[f64::INFINITY]].concat());
    (each, with_next[wants.len()])
}

#[derive(Clone, Debug)]
struct Memory {
    work: u64,
    ceiling: u64,
    /// Work is at the ceiling when its file cache counts too.
    full: bool,
    available: u64,
    /// Kept free for agents, the engine and the desktop.
    reserve: u64,
    /// Share of the last look in which some work waited for memory.
    stall: f64,
}

impl Memory {
    fn short(&self) -> bool {
        self.available < self.reserve
            || self.work > self.ceiling / 100 * 85
            || (self.stall > 0.1 && (self.full || self.available < self.reserve * 2))
    }

    /// No time to see what the last pause freed.
    fn critical(&self) -> bool {
        self.available < self.reserve || self.work > self.ceiling / 100 * 92
    }

    fn fits(&self, held: u64) -> bool {
        self.available > held.saturating_add(self.reserve)
            && self.work + held < self.ceiling / 100 * 80
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Step {
    Pause(usize),
    Resume(usize),
}

#[derive(Clone, Debug)]
struct Job {
    dir: PathBuf,
    chat: String,
    since: Instant,
    empty_since: Option<Instant>,
    width_lifted: bool,
    busy_at: Instant,
    memory: u64,
    cores: f64,
    used_us: u64,
    /// Share of the last look in which something of it waited for a core.
    waited: f64,
    waited_us: u64,
    /// What it held when it was paused.
    paused: Option<u64>,
    /// The same, once it has been resumed.
    before: u64,
    /// When it was last paused or resumed.
    turned: Instant,
    /// How often it was. Each time it waits longer for the room to last.
    pauses: u32,
}

impl Job {
    /// Made by `zeron-check`, which also ends it.
    fn is_check(&self) -> bool {
        self.dir
            .file_name()
            .is_some_and(|name| name.to_string_lossy().starts_with("check-"))
    }

    /// A job that has just been resumed is mostly in swap still. It counts in
    /// full meanwhile: it yields before older ones do, and then waits for all of
    /// its room again.
    fn holds(&mut self, seen: u64) {
        let coming_back = self.paused.is_none() && self.turned.elapsed() < COMING_BACK;
        self.memory = seen.max(if coming_back { self.before } else { 0 });
    }

    fn pause(&mut self) {
        self.paused = Some(self.memory);
        self.pauses += 1;
        self.turned = Instant::now();
    }

    fn resume(&mut self) {
        self.before = self.paused.take().unwrap_or(0);
        self.turned = Instant::now();
    }
}

/// `jobs` is oldest first. The newest yields and the oldest always runs, so
/// something finishes; `calm` is how long nothing has been paused or resumed.
fn step(jobs: &[Job], memory: &Memory, calm: Duration) -> Option<Step> {
    let running = |job: &&Job| job.paused.is_none();
    let largest = jobs
        .iter()
        .filter(running)
        .map(|job| job.memory)
        .max()
        .unwrap_or(0);
    // Pausing something small frees nothing.
    let mut candidates =
        (0..jobs.len()).filter(|i| jobs[*i].paused.is_none() && jobs[*i].memory >= largest / 10);
    if memory.short() && (memory.critical() || calm >= Duration::from_secs(1)) {
        candidates.next();
        // A person is looking at their terminal, or using what it serves.
        if let Some(newest) = candidates
            .rev()
            .find(|i| !jobs[*i].chat.starts_with("terminal"))
        {
            return Some(Step::Pause(newest));
        }
    }
    let (oldest, held) = jobs
        .iter()
        .enumerate()
        .find_map(|(i, job)| Some((i, job.paused?)))?;
    // Whatever still runs may be waiting itself, even for a paused job.
    let stuck = !jobs.iter().filter(running).any(|job| job.cores > 0.1);
    let room = !memory.short() && memory.fits(held);
    let lasting = Duration::from_secs(1 << jobs[oldest].pauses.clamp(1, 6) >> 1);
    if (room && calm >= lasting) || (stuck && calm >= Duration::from_secs(2)) {
        return Some(Step::Resume(oldest));
    }
    // One turn at a time, and the one that has waited longest first. If memory
    // runs short again the next looks pause the newest, as above. That needs some
    // room to act in, so no turns at the edge.
    let (next, since) = jobs
        .iter()
        .enumerate()
        .filter(|(_, job)| job.paused.is_some())
        .map(|(i, job)| (i, job.turned))
        .min_by_key(|(_, since)| *since)?;
    (since.elapsed() >= TURN && calm >= COMING_BACK && !memory.critical())
        .then_some(Step::Resume(next))
}

struct Watcher {
    groups: &'static Groups,
    looked: Instant,
    /// CPU time of each agents group at the last look, in microseconds.
    used: HashMap<PathBuf, u64>,
    /// CPU ticks of each command (pid and birth time) at the last look.
    commands: HashMap<(i32, u64), u64>,
    jobs: Vec<Job>,
    stalled_us: u64,
    changed: Instant,
    limits: HashMap<PathBuf, String>,
    reclaiming: Option<std::thread::JoinHandle<()>>,
    looks: u32,
}

impl Watcher {
    fn new(groups: &'static Groups) -> Self {
        Self {
            groups,
            looked: Instant::now(),
            used: HashMap::new(),
            commands: HashMap::new(),
            jobs: Vec::new(),
            stalled_us: 0,
            changed: Instant::now(),
            limits: HashMap::new(),
            reclaiming: None,
            looks: 0,
        }
    }

    fn run(mut self) {
        loop {
            std::thread::sleep(LOOK);
            self.look();
        }
    }

    fn look(&mut self) {
        let seconds = self.looked.elapsed().as_secs_f64();
        self.looked = Instant::now();
        self.looks = self.looks.wrapping_add(1);
        self.sort(seconds);
        self.count(seconds);
        self.share();
        self.pause(seconds);
        if self.looks.is_multiple_of(8) {
            self.tidy();
        }
    }

    /// Moves heavy commands out of the agents' groups.
    fn sort(&mut self, seconds: f64) {
        let hertz = unsafe { libc::sysconf(libc::_SC_CLK_TCK) }.max(1) as f64;
        let mut seen = HashMap::new();
        for dir in children(&self.groups.root.join("agents")) {
            let used = field(&read(&dir, "cpu.stat"), "usage_usec ").unwrap_or(0);
            let before = self.used.insert(dir.clone(), used).unwrap_or(used);
            if (used.saturating_sub(before) as f64) < HEAVY * seconds * 1e6 {
                continue;
            }
            let processes = table(&dir);
            let started = lock(&AGENTS).clone();
            let agent = agent_parts(&processes, &started, |pid, fd| {
                std::fs::read_link(format!("/proc/{pid}/fd/{fd}")).ok()
            });
            for (top, all) in commands(&processes, &agent) {
                let key = (top, processes[&top].start);
                let ticks: u64 = all.iter().map(|pid| processes[pid].ticks).sum();
                let recent = match self.commands.get(&key) {
                    Some(before) => ticks.saturating_sub(*before) as f64,
                    // New since the group was last quiet: judge its rate so far.
                    None => {
                        let age = (uptime() - key.1 as f64 / hertz).max(seconds);
                        ticks as f64 * seconds / age
                    }
                };
                if ticks as f64 / hertz >= WORTH && recent / hertz >= HEAVY * seconds {
                    self.to_work(&dir, top, key.1);
                } else {
                    seen.insert(key, ticks);
                }
            }
        }
        self.commands = seen;
    }

    fn to_work(&self, from: &Path, top: i32, start: u64) {
        let Some(chat) = from.file_name() else { return };
        let job = self
            .groups
            .root
            .join("work")
            .join(chat)
            .join(format!("{top}-{start}"));
        if let Err(error) = create(&job) {
            tracing::warn!(%error, "no group for a heavy command");
            return;
        }
        // Parents first, so what they start from here on is already inside.
        // Again until none is left: a child may be born between two reads.
        let mut moved = HashSet::new();
        let mut next = vec![top];
        while !next.is_empty() && moved.len() < 10_000 {
            for pid in next.drain(..) {
                moved.insert(pid);
                let _ = std::fs::write(format!("/proc/{pid}/oom_score_adj"), WORK_OOM_SCORE);
                let _ = write(&job, "cgroup.procs", pid);
            }
            next.extend(
                table(from)
                    .iter()
                    .filter(|(pid, p)| moved.contains(&p.parent) && !moved.contains(*pid))
                    .map(|(pid, _)| *pid),
            );
        }
        tracing::debug!(job = %job.display(), processes = moved.len(), "heavy command moved to work");
    }

    /// Hands quiet work back to its agent. A check's group is its own to end.
    fn hand_back(&self, job: &Job) {
        let agents = self.groups.root.join("agents").join(&job.chat);
        for _ in 0..5 {
            for pid in members(&job.dir) {
                let _ = write(&agents, "cgroup.procs", pid);
            }
        }
        tracing::debug!(job = %job.dir.display(), "quiet work moved back");
    }

    /// Reads every job, including those `zeron-check` made itself.
    fn count(&mut self, seconds: f64) {
        let now = Instant::now();
        let mut present = HashSet::new();
        for chat in children(&self.groups.root.join("work")) {
            let name = chat
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            for dir in children(&chat) {
                present.insert(dir.clone());
                if !self.jobs.iter().any(|job| job.dir == dir) {
                    self.jobs.push(Job {
                        used_us: field(&read(&dir, "cpu.stat"), "usage_usec ").unwrap_or(0),
                        waited: 0.0,
                        waited_us: stalled(&dir, "cpu.pressure"),
                        dir,
                        chat: name.clone(),
                        since: now,
                        empty_since: None,
                        width_lifted: false,
                        busy_at: now,
                        memory: 0,
                        cores: 0.0,
                        paused: None,
                        before: 0,
                        turned: now,
                        pauses: 0,
                    });
                }
            }
        }
        self.jobs.retain(|job| present.contains(&job.dir));
        for job in &mut self.jobs {
            let used_us = field(&read(&job.dir, "cpu.stat"), "usage_usec ").unwrap_or(0);
            job.cores = used_us.saturating_sub(job.used_us) as f64 / 1e6 / seconds;
            job.used_us = used_us;
            let waited_us = stalled(&job.dir, "cpu.pressure");
            job.waited = (waited_us.saturating_sub(job.waited_us) as f64 / 1e6 / seconds).min(1.0);
            job.waited_us = waited_us;
            if job.cores > QUIET || job.paused.is_some() {
                job.busy_at = now;
            }
            job.holds(used(&job.dir));
            job.empty_since = match populated(&job.dir) {
                true => None,
                false => job.empty_since.or(Some(now)),
            };
            if !job.width_lifted && job.since.elapsed() > WIDTH_READ {
                job.width_lifted = write(&job.dir, "cpu.max", "max").is_ok();
            }
        }
        for job in &self.jobs {
            if job.busy_at.elapsed() > QUIET_FOR && job.empty_since.is_none() && !job.is_check() {
                self.hand_back(job);
            }
        }
        self.jobs.retain(|job| {
            let gone = job
                .empty_since
                .is_some_and(|since| since.elapsed() > EMPTY_JOB)
                && std::fs::remove_dir(&job.dir).is_ok();
            !gone
        });
    }

    fn share(&mut self) {
        let mut chats: Vec<(String, f64, usize)> = Vec::new();
        for job in &self.jobs {
            if job.paused.is_some() || job.empty_since.is_some() {
                continue;
            }
            let busy = usize::from(job.cores > HEAVY);
            match chats.iter_mut().find(|(chat, ..)| *chat == job.chat) {
                Some((_, wants, jobs)) => {
                    *wants += job.cores + job.waited;
                    *jobs += busy;
                }
                None => chats.push((job.chat.clone(), job.cores + job.waited, busy)),
            }
        }
        let wants: Vec<f64> = chats.iter().map(|(_, wants, _)| *wants).collect();
        let (each, next) = shares(self.groups.cores, &wants);
        let least = AGENT_CORES.min(self.groups.cores);
        for dir in children(&self.groups.root.join("agents")) {
            let name = dir
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let working = chats.iter().position(|(chat, ..)| *chat == name);
            let (own, coming) = match working {
                Some(i) => (each[i], each[i] / (chats[i].2 + 1) as f64),
                None => (next, next),
            };
            self.limit(self.groups.root.join("work").join(&name), quota(own, 0.1));
            // What a tool the agent starts now reads as its number of cores,
            // and rounds to whole ones.
            self.limit(dir, quota(coming.max(least), 1.0));
        }
    }

    fn limit(&mut self, dir: PathBuf, quota: String) {
        if self.limits.get(&dir) != Some(&quota) && write(&dir, "cpu.max", &quota).is_ok() {
            self.limits.insert(dir, quota);
        }
    }

    fn pause(&mut self, seconds: f64) {
        if self.jobs.is_empty() {
            return;
        }
        let stalled = stalled(&self.groups.root.join("work"), "memory.pressure");
        let stall = stalled.saturating_sub(self.stalled_us) as f64 / 1e6 / seconds;
        self.stalled_us = stalled;
        // The last pause is still giving its memory back.
        if self
            .reclaiming
            .as_ref()
            .is_some_and(|thread| !thread.is_finished())
        {
            return;
        }
        let memory = self.groups.memory(stall);
        match step(&self.jobs, &memory, self.changed.elapsed()) {
            Some(Step::Pause(i)) => {
                let job = &mut self.jobs[i];
                if write(&job.dir, "cgroup.freeze", 1).is_err() {
                    return;
                }
                job.pause();
                tracing::info!(job = %job.dir.display(), held_mb = job.memory >> 20,
                    available_mb = memory.available >> 20, "paused: memory is short");
                let dir = job.dir.clone();
                self.reclaiming = std::thread::Builder::new()
                    .name("zeron-reclaim".into())
                    .spawn(move || {
                        let _ = write(&dir, "memory.reclaim", number(&dir, "memory.current"));
                    })
                    .ok();
                self.changed = Instant::now();
            }
            Some(Step::Resume(i)) => {
                let job = &mut self.jobs[i];
                if write(&job.dir, "cgroup.freeze", 0).is_ok() {
                    job.resume();
                    tracing::info!(job = %job.dir.display(), "resumed");
                }
                self.changed = Instant::now();
            }
            None => {}
        }
    }

    /// Removes the groups of chats whose agent and work have ended.
    fn tidy(&mut self) {
        lock(&AGENTS).retain(|(pid, start)| Process::read(*pid).is_some_and(|p| p.start == *start));
        let mut entered = lock(&self.groups.entered);
        for dir in children(&self.groups.root.join("agents")) {
            let name = dir
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
                .into_owned();
            let work = self.groups.root.join("work").join(&name);
            if populated(&dir) || populated(&work) {
                entered.insert(name, Instant::now());
            } else if entered
                .get(&name)
                .is_none_or(|at| at.elapsed() > EMPTY_CHAT)
                && std::fs::remove_dir(&work).is_ok()
                && std::fs::remove_dir(&dir).is_ok()
            {
                entered.remove(&name);
                self.used.remove(&dir);
                self.limits.remove(&dir);
                self.limits.remove(&work);
            }
        }
    }
}

/// Nothing may stay paused or held back once nobody is watching.
impl Drop for Watcher {
    fn drop(&mut self) {
        for job in &self.jobs {
            let _ = write(&job.dir, "cgroup.freeze", 0);
        }
        for dir in self.limits.keys() {
            let _ = write(dir, "cpu.max", "max");
        }
    }
}

fn uptime() -> f64 {
    std::fs::read_to_string("/proc/uptime")
        .ok()
        .and_then(|text| text.split_whitespace().next()?.parse().ok())
        .unwrap_or(0.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn process(parent: i32) -> Process {
        Process {
            parent,
            start: 1,
            ticks: 0,
        }
    }

    #[test]
    fn a_stat_line_with_spaces_and_brackets_in_the_name_parses() {
        let stat = "42 (a b) c) S 7 42 42 0 -1 4194560 1 2 3 4 100 20 30 4 20 0 1 0 5555 1 2";
        let read = Process::parse(stat).unwrap();
        assert_eq!((read.parent, read.start, read.ticks), (7, 5555, 154));
    }

    #[test]
    fn launchers_belong_to_the_agent_and_commands_do_not() {
        // 10 launcher -> 11 agent -> 20 shell -> 21 compiler; 30 MCP server; 40 a daemon cut loose.
        let table: Table = [(10, 1), (11, 10), (20, 11), (21, 20), (30, 11), (40, 1)]
            .map(|(pid, parent)| (pid, process(parent)))
            .into();
        let open = |pid: i32, fd: u8| {
            Some(PathBuf::from(match (pid, fd) {
                (10 | 11, 0) => "pipe:[1]",
                (30, 0) => "socket:[2]",
                _ => "/dev/null",
            }))
        };
        let agent = agent_parts(&table, &[(10, 1)], open);
        assert_eq!(agent, HashSet::from([10, 11]));
        let mut found = commands(&table, &agent);
        found.values_mut().for_each(|all| all.sort());
        assert_eq!(
            found,
            HashMap::from([(20, vec![20, 21]), (30, vec![30]), (40, vec![40])])
        );
    }

    #[test]
    fn an_agent_without_an_input_is_known_by_its_output() {
        // 10 npm's launcher -> 11 opencode -> 20 shell -> 21 compiler; 30 MCP server.
        let table: Table = [(10, 1), (11, 10), (20, 11), (21, 20), (30, 11)]
            .map(|(pid, parent)| (pid, process(parent)))
            .into();
        let open = |pid: i32, fd: u8| {
            Some(PathBuf::from(match (pid, fd) {
                (10 | 11, 1) => "pipe:[1]",
                (20 | 21, 1) => "pipe:[2]",
                (30, 0) => "pipe:[3]",
                (30, 1) => "pipe:[4]",
                _ => "/dev/null",
            }))
        };
        assert_eq!(
            agent_parts(&table, &[(10, 1)], open),
            HashSet::from([10, 11])
        );
    }

    #[test]
    fn a_reused_pid_and_a_terminals_commands_are_not_the_agent() {
        let table: Table = [(10, 1), (11, 10)]
            .map(|(pid, parent)| (pid, process(parent)))
            .into();
        let tty = |_: i32, _: u8| Some(PathBuf::from("/dev/pts/3"));
        assert!(agent_parts(&table, &[(10, 99)], tty).is_empty());
        assert_eq!(agent_parts(&table, &[(10, 1)], tty), HashSet::from([10]));
    }

    #[test]
    fn a_lone_chat_gets_every_core_and_busy_chats_get_equal_ones() {
        assert_eq!(shares(22.0, &[]), (vec![], 22.0));
        assert_eq!(shares(22.0, &[20.0]), (vec![22.0], 11.0));
        assert_eq!(shares(20.0, &[20.0, 20.0]).0, [10.0, 10.0]);
        // One that uses little leaves the rest to the other, and keeps its claim.
        assert_eq!(shares(20.0, &[19.0, 1.0]).0, [19.0, 10.0]);
        // One thread that wants its core gets it, however wide the others are.
        assert_eq!(shares(22.0, &[8.0, 1.0, 8.0, 8.0]).0, [7.0, 5.5, 7.0, 7.0]);
        assert_eq!(shares(22.0, &[8.0, 1.0, 8.0, 8.0]).1, 5.25);
        assert_eq!(quota(7.3, 1.0), "700000 100000");
        assert_eq!(quota(1.67, 0.1), "170000 100000");
        assert_eq!(quota(0.2, 0.1), "100000 100000");
    }

    fn job(memory: u64, cores: f64, paused: Option<u64>) -> Job {
        Job {
            dir: PathBuf::new(),
            chat: "chat-a".into(),
            since: Instant::now(),
            empty_since: None,
            width_lifted: false,
            busy_at: Instant::now(),
            memory,
            cores,
            used_us: 0,
            waited: 0.0,
            waited_us: 0,
            paused,
            before: 0,
            turned: Instant::now(),
            pauses: 1,
        }
    }

    fn memory(work: u64, available: u64) -> Memory {
        Memory {
            work,
            ceiling: 1000,
            full: false,
            available,
            reserve: 100,
            stall: 0.0,
        }
    }

    const CALM: Duration = Duration::from_secs(10);

    #[test]
    fn short_memory_pauses_the_newest_that_matters_and_never_the_last() {
        let jobs = [job(400, 4.0, None), job(300, 4.0, None), job(5, 0.0, None)];
        assert_eq!(step(&jobs, &memory(705, 50), CALM), Some(Step::Pause(1)));
        assert_eq!(step(&jobs, &memory(705, 500), CALM), None);
        // The last pause gets a moment to free its memory, unless it is too late for that.
        assert_eq!(step(&jobs, &memory(870, 500), Duration::ZERO), None);
        assert_eq!(step(&jobs, &memory(870, 500), CALM), Some(Step::Pause(1)));
        assert_eq!(
            step(&jobs, &memory(930, 500), Duration::ZERO),
            Some(Step::Pause(1))
        );
        assert_eq!(step(&jobs[..1], &memory(900, 50), CALM), None);
        // Compilers stalling on files thrown out of a full cache.
        let thrashing = Memory {
            full: true,
            stall: 0.5,
            ..memory(500, 500)
        };
        assert_eq!(step(&jobs, &thrashing, CALM), Some(Step::Pause(1)));
        let mut typed = jobs.clone();
        typed[1].chat = "terminal-1".into();
        assert_eq!(step(&typed, &memory(705, 50), CALM), None);
    }

    #[test]
    fn a_paused_job_resumes_when_it_fits_or_when_nothing_else_moves() {
        let jobs = [
            job(400, 4.0, None),
            job(0, 0.0, Some(300)),
            job(0, 0.0, Some(100)),
        ];
        assert_eq!(step(&jobs, &memory(400, 600), CALM), Some(Step::Resume(1)));
        assert_eq!(step(&jobs, &memory(400, 600), Duration::ZERO), None);
        let mut often = jobs.clone();
        often[1].pauses = 5;
        assert_eq!(step(&often, &memory(400, 600), CALM), None);
        assert_eq!(
            step(&often, &memory(400, 600), CALM * 2),
            Some(Step::Resume(1))
        );
        assert_eq!(step(&jobs, &memory(600, 600), CALM), None);
        let waiting = [job(400, 0.0, None), jobs[1].clone()];
        assert_eq!(
            step(&waiting, &memory(700, 50), CALM),
            Some(Step::Resume(1))
        );
    }

    /// Ten minutes of looks at busy jobs that never end and need `full`. A
    /// resumed one comes back from swap by 10 a look. Gives the look and the
    /// job of each pause and each resume.
    fn ten_minutes(jobs: &mut [Job], full: &[u64]) -> (Vec<(u32, usize)>, Vec<(u32, usize)>) {
        let mut seen = full.to_vec();
        let mut calm = Duration::ZERO;
        let (mut paused, mut resumed) = (Vec::new(), Vec::new());
        for look in 0..600 * 4 {
            calm += LOOK;
            for (i, job) in jobs.iter_mut().enumerate() {
                job.turned -= LOOK;
                let stopped = job.paused.is_some();
                seen[i] = if stopped {
                    0
                } else {
                    full[i].min(seen[i] + 10)
                };
                job.cores = if stopped { 0.0 } else { 4.0 };
                job.holds(seen[i]);
            }
            let work: u64 = seen.iter().sum();
            match step(jobs, &memory(work, 2000 - work), calm) {
                Some(Step::Pause(i)) => {
                    jobs[i].pause();
                    paused.push((look, i));
                }
                Some(Step::Resume(i)) => {
                    jobs[i].resume();
                    resumed.push((look, i));
                }
                None => continue,
            }
            calm = Duration::ZERO;
        }
        (paused, resumed)
    }

    #[test]
    fn a_paused_job_that_never_fits_gets_a_turn_every_few_minutes() {
        let minutes = |looks: u32| f64::from(looks) / 240.0;

        // Beside a server that stays at 500 of 1000 there is never room for 450.
        let mut jobs = [job(500, 4.0, None), job(450, 4.0, None)];
        let (paused, resumed) = ten_minutes(&mut jobs, &[500, 450]);
        assert_eq!(resumed.len(), 3, "{resumed:?}");
        assert_eq!(paused.len(), 4, "{paused:?}");
        assert!(paused.iter().chain(&resumed).all(|(_, i)| *i == 1));
        // Paused again, it waits the whole time again.
        for ((from, _), (to, _)) in paused.iter().zip(&resumed) {
            assert!(minutes(to - from) > 2.9, "{paused:?} {resumed:?}");
        }

        // One that turns out to need less than it held stays.
        let mut jobs = [job(500, 4.0, None), job(450, 4.0, None)];
        jobs[1].pause();
        let (paused, resumed) = ten_minutes(&mut jobs, &[500, 300]);
        assert_eq!((paused.len(), resumed.len()), (0, 1));

        // Two of them take turns, and the job that did fit is left alone.
        let mut jobs = [
            job(600, 4.0, None),
            job(230, 4.0, None),
            job(300, 4.0, None),
            job(300, 4.0, None),
        ];
        jobs[3].pause();
        jobs[2].pause();
        let (paused, resumed) = ten_minutes(&mut jobs, &[600, 230, 300, 300]);
        assert!(paused.iter().all(|(_, i)| *i > 1), "{paused:?}");
        for i in [2, 3] {
            assert_eq!(resumed.iter().filter(|(_, job)| *job == i).count(), 3);
        }
        for pair in resumed.windows(2) {
            assert!(minutes(pair[1].0 - pair[0].0) > 0.4, "{resumed:?}");
        }

        // At the edge there is no room to try it in.
        let mut jobs = [job(500, 4.0, None), job(450, 4.0, None)];
        jobs[1].pause();
        jobs[1].turned -= TURN;
        assert_eq!(step(&jobs, &memory(500, 50), CALM * 6), None);
        assert_eq!(
            step(&jobs, &memory(500, 500), CALM * 6),
            Some(Step::Resume(1))
        );
    }

    #[test]
    fn a_job_coming_back_from_swap_counts_in_full() {
        let mut jobs = [
            job(600, 4.0, None),
            job(230, 4.0, None),
            job(300, 4.0, None),
        ];
        jobs[2].pause();
        jobs[2].resume();
        jobs[2].holds(20);
        // It yields, not the job before it, and waits for all of its room again.
        assert_eq!(step(&jobs, &memory(860, 500), CALM), Some(Step::Pause(2)));
        jobs[2].pause();
        assert_eq!(jobs[2].paused, Some(300));
        // Later it counts as what it really holds.
        jobs[2].resume();
        jobs[2].turned -= COMING_BACK;
        jobs[2].holds(20);
        assert_eq!(jobs[2].memory, 20);
    }
}
