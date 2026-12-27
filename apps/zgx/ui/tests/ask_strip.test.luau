-- The strip over the message box names the file first, so a long path can't push it out of sight.
local ask_file = require("@ds/ask_file")

local function said(detail: string, cwd: string?, command: string?): string
	local name, folder = ask_file({ detail = detail, cwd = cwd, command = command })
	return `{name or "-"}|{folder or "-"}`
end

test("a change is said by its file, then its folder within the chat's own", function()
	expect(said("Claude wants to modify /home/dev/.zeron/worktrees/api/src/webhooks/payments.ts. Allow it?", "/home/dev/.zeron/worktrees/api")).to_be("payments.ts|src/webhooks")
	expect(said("Claude wants to modify C:\\work\\src\\a.rs. Allow it?", "C:\\work")).to_be("a.rs|src")
	expect(said("Claude wants to modify /work/readme.md. Allow it?", "/work")).to_be("readme.md|-")
end)

test("a file outside the chat's folder keeps its whole path", function()
	expect(said("Claude wants to modify /work-old/src/a.rs. Allow it?", "/work")).to_be("a.rs|/work-old/src")
	expect(said("Claude wants to modify /passwd. Allow it?", "/work")).to_be("passwd|/")
end)

test("anything more than one file stays the agent's sentence", function()
	expect(said("Claude wants to modify /w/a.rs, /w/b.rs. Allow it?", "/w")).to_be("-|-")
	expect(said("Claude wants to modify files. Allow it?", "/w")).to_be("-|-")
	expect(said("Grok wants to modify /w/a.rs. Auto review flagged this: Risky", "/w")).to_be("-|-")
	expect(said("Claude wants to use search. Allow it?", "/w")).to_be("-|-")
	expect(said("Claude wants to modify /w/a.rs", "/w", "rm a.rs")).to_be("-|-")
end)
