# Browser automation

Agents can use Zeron’s browser through MCP when the Linux desktop is open on
the computer running the chat. The window can be covered or on another workspace.

## Starting a browser

From a full-access chat outside a project sandbox, an agent can start a session
by calling `browser_new_tab` with just a URL. For example, an agent testing a
local app on port 3000 can run

```sh
zeron tool call browser_new_tab '{"url":"http://localhost:3000/"}'
```

The result contains a `browserId`. Pass it to `browser_wait` with the expected
text or element, then use the returned element references to interact with the page.

- **Agent tabs** have a bot icon. They open in the background and can reach
  local services. Tabs opened this way in the same chat and window share cookies
  and storage. They start separately from personal tabs and other chats. Zeron
  omits them from personal history and restored tabs. Closing the app ends the
  session. WebKit stores data on disk until a subsequent launch cleans up
  profiles belonging to processes that have exited.
- **Personal tabs** require permission. Turn on the bot button on a browser tab
  in this chat to share its logged-in session. Passing that tab’s `browserId` to
  `browser_new_tab` opens another tab in the shared session. A supervised agent
  can use a tab explicitly shared this way.

The agent can open up to eight controllable tabs in a chat. Popups inherit the
source tab’s session and control setting. Use **Take over** or switch off the
bot button to stop new commands on that tab. Closing it ends the grant. An
agent can only list and control tabs belonging to its chat.

## Tools

| Tool | Purpose |
| --- | --- |
| `browser_list_tabs` | Discover this chat's tabs and whether control is enabled. |
| `browser_new_tab` | Open a background tab: the agent's own, or in the session of an enabled source tab. |
| `browser_navigate`, `browser_back`, `browser_forward`, `browser_reload` | Navigate without changing the user's focus. |
| `browser_snapshot` | Read visible DOM roles, names, field values and element references. |
| `browser_click` | Click with native pointer input after checking visibility and obstruction. |
| `browser_fill`, `browser_type`, `browser_keypress`, `browser_select` | Edit fields, insert text, press keys, and select options. |
| `browser_scroll` | Scroll by CSS pixels. |
| `browser_wait` | Wait for page text or an element by role, accessible name and enabled state. |
| `browser_evaluate` | Run a synchronous JavaScript assertion and return JSON. |
| `browser_screenshot` | Return the current viewport as an MCP PNG image. |
| `browser_close_tab` | Close a tab. |

Use `text` alone for a substring of the page title, element names or field
values. For a search result, wait for a specific element. This call waits
for a link even when the search field already contains Amsterdam.

```sh
zeron tool call browser_wait '{"browserId":"<id>","role":"link","name":"Amsterdam","enabled":true}'
```

Supply `role`, `name` or both. Each must match the same visible snapshot
element exactly, including case. Optional `enabled` requires an interactive
reference in the requested state. The wait returns the first matching
snapshot within 30 seconds. A click still checks for obstructions.

References come from the latest snapshot and expire on the next snapshot,
navigation, element replacement, or a changed target. A stale reference returns
an error, so the agent must inspect again. Password field values are excluded
from snapshots; agent control still grants access to the page and its session.

Snapshots describe the DOM. They include open shadow roots and omit closed
shadow roots and frame contents. To inspect a frame separately, open its URL
in a tab. URLs are limited to 16,384 bytes and PNG screenshots to 8 MiB.
A timeout can occur after an action took effect. Inspect the page before
retrying a click or navigation.

## Implementation

When opening an agent tab without a source, the engine prefers a Linux window
where the chat already has agent tabs. Next it looks for a window with personal
tabs for the chat. It chooses the most recently attached window to break ties
or when the chat has no tabs.
Without a connected window, opening a session returns `browser_no_host`.
The engine does not launch a standalone browser or forward requests to a
different computer.

Each window publishes a versioned inventory. Older updates cannot restore
revoked consent. The desktop checks chat ownership and the control setting
again before executing a request. Disconnecting removes the window’s tabs
from the inventory and fails outstanding requests.

The Linux app uses [WebKitGTK via ZGX](reference/linux-browser.md).
`apps/zgx/src/browser_agents.rs` connects the engine to
`ui/screens/panel/browser_agents.luau`. Background pages start with a
1280 × 800 viewport until displayed. The engine advertises
`browser-control-v1`.

## Validation

From the repository root, exercise the protocol, broker, MCP tools and
desktop host with the focused tests below.

```sh
node --test apps/zgx/tests/browser_automation.test.mjs
cargo test --locked -p zeron-proto -p zeron-mcp -p zeron-engine --lib browser
cargo test --locked -p zeron-engine --test browser_automation --test sandbox
(cd apps/zgx && cargo test --locked --features beta --bin zeron-zgx -- browser_agents)
(cd apps/zgx && zgx test ui 'browser:')
```

For a desktop check, open a local test page in a new agent tab, set a test
cookie through its form, then check a second tab and a popup. Both should
see the cookie. A different chat should start with an empty session. Verify
that a supervised chat cannot start a separate session and that revoking
control prevents the next command.
