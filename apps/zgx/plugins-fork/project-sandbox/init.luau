--!strict
-- Project Sandbox: run a project's agents, services and terminals in a
-- container built from its devcontainer. The engine builds and runs it
-- (crates/engine/src/sandbox.rs); this is its settings and its status.
local zeron = require("./fork_sdk")(require("./zeron")("project-sandbox"), "project-sandbox")
local environment = require("./fork_environment")

environment(zeron, {
	kind = "sandbox", title = "Sandbox", icon = "shield-check", key = "X",
})

-- Open terminal's ask where Linux Workbench isn't there to take it (the
-- stock panel opens it as a tab of ours): where the chat's terminal is.
zeron.tab("shell-terminal", function(): Node
	return ui.column {
		w_full = true,
		p = "$space.4",
		ui.text { "Ctrl+J opens this chat's terminal.", color = "$text.tertiary", text_size = "$font.size.sm" },
	}
end)
