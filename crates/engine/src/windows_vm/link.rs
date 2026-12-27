//! Which chat uses the VM: one at a time. An agent has it from its first use
//! until Windows goes off, or until another chat needs it while this one is
//! idle: that is in memory only, so an engine never starts with it taken.
//! What the person gives a chat is saved with the registry, and stays until
//! they give it to another or take it back.
use std::sync::{Mutex, MutexGuard};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{change, load};
use crate::EngineError;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Link {
    pub chat: String,
    #[serde(default)]
    pub title: Option<String>,
    /// Its harness.
    #[serde(default)]
    pub agent: Option<String>,
    /// Unix seconds.
    pub since: i64,
    /// The person gave it to this chat.
    pub kept: bool,
}

struct Using {
    link: Option<Link>,
    /// Windows was on since it was last found off. One who starts it has it
    /// before that.
    on: bool,
}

static USING: Mutex<Using> = Mutex::new(Using {
    link: None,
    on: false,
});

fn using() -> MutexGuard<'static, Using> {
    USING.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn current() -> Result<Option<Link>, EngineError> {
    let using = using();
    Ok(load()?.link.or_else(|| using.link.clone()))
}

/// What another chat's link means for one that asks.
pub enum Held {
    /// It is refused.
    Alone,
    /// It may use the VM too; the link stays with the other.
    Shared,
    /// It gets the link.
    Free,
}

/// The VM for the chat of `mine`, or the link of the one it is refused for
/// (`held` says what another's means). `on`: it needs Windows running.
pub fn take(
    mine: Link,
    on: bool,
    held: impl FnOnce(&Link) -> Held,
) -> Result<Option<Link>, EngineError> {
    let mut using = using();
    match load()?.link.or_else(|| using.link.clone()) {
        None => using.link = Some(mine),
        Some(link) if link.chat == mine.chat => {}
        Some(link) => match held(&link) {
            Held::Alone => return Ok(Some(link)),
            Held::Shared => {}
            Held::Free => {
                if link.kept {
                    change(|registry| Ok(registry.link = None))?;
                }
                using.link = Some(mine);
            }
        },
    }
    using.on |= on;
    Ok(None)
}

/// What the person decides: `link`'s chat has it from now on, or nobody.
/// Returns who had it.
pub fn give(link: Option<Link>) -> Result<Option<Link>, EngineError> {
    let mut using = using();
    let kept = change(|registry| Ok(std::mem::replace(&mut registry.link, link)))?;
    Ok(using.link.take().or(kept))
}

/// The VM's state, wherever it is learned: found off, an agent's link ends.
pub(super) fn seen(status: &Value) {
    let mut using = using();
    match status["state"].as_str() {
        Some("stopped") if using.on => {
            using.on = false;
            using.link = None;
        }
        Some("starting" | "running") => using.on = true,
        _ => {}
    }
}
