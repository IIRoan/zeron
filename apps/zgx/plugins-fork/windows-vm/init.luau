--!strict
-- Windows VM: give a project a Windows machine (scripts/winvm, one VM on
-- this computer). The engine connects the project's ports, starts and stops
-- the VM, reads its health and runs commands in it
-- (crates/engine/src/windows_vm.rs); this is its settings and its panel.
local zeron = require("./fork_sdk")(require("./zeron")("windows-vm"), "windows-vm")
local environment = require("./fork_environment")

environment(zeron, {
	kind = "windows-vm", title = "Windows VM", icon = "monitor", key = "W",
})
