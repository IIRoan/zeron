local function node(app: any, scope: string, kind: string?, label: string): string?
	local pattern = if kind then ` {kind} "{label}"` else ` "{label}"`
	for line in app:tree(scope):gmatch("[^\n]+") do
		if line:find(pattern, 1, true) then
			return line:match("@(%d+)")
		end
	end
	return nil
end

local function settle(app: any)
	app:frames(30)
end

local function open(app: any, path: string, status: string?)
	app:set_state("test_viewer_doc", { path = path, state = "ready", text = "x\n", status = status })
	settle(app)
end

test("another file keeps the header, its shared folders in place", function()
	local app = mount("viewer_fixture.luau")
	app:resize(700, 400)
	settle(app)
	local root = node(app, "#line", "button", "Show zeron in the tree")
	local src = node(app, "#line", "button", "Show src in the tree")
	local ds = node(app, "#line", "button", "Show ds in the tree")
	local name = node(app, "#line", "text", "button.luau")
	local stacked = node(app, "#stack", "button", "Show src in the tree")
	expect(src).never.to_be_nil()
	expect(name).never.to_be_nil()

	open(app, "src/ds/card.luau", "added")
	expect(`name @{node(app, "#line", "text", "card.luau")}`).to_be(`name @{name}`)
	expect(`src @{node(app, "#line", "button", "Show src in the tree")}`).to_be(`src @{src}`)
	expect(`stacked src @{node(app, "#stack", "button", "Show src in the tree")}`).to_be(`stacked src @{stacked}`)
	expect(node(app, "#stack", "text", "Added")).never.to_be_nil()
	open(app, "src/ds/parts/card.luau", nil)
	expect(`zeron @{node(app, "#line", "button", "Show zeron in the tree")}`).to_be(`zeron @{root}`)
	expect(`src @{node(app, "#line", "button", "Show src in the tree")}`).to_be(`src @{src}`)
	expect(`ds @{node(app, "#line", "button", "Show ds in the tree")}`).to_be(`ds @{ds}`)
	expect(node(app, "#line", "button", "Show parts in the tree")).never.to_be_nil()
	expect(node(app, "#stack", "text", "Added")).to_be_nil()
	expect(app:has('#path >> "zeron/src/ds/parts/card.luau"')).to_be(true)
end)

test("a drawing is its own size, from its width and height or its viewBox, and drawn whole", function()
	local app = mount("viewer_fixture.luau")
	app:resize(700, 700)
	local function said(svg: string): string
		app:set_state("test_viewer_doc", { path = "logo.svg", state = "ready", text = svg })
		settle(app)
		return app:tree("#line")
	end
	expect(said('<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 320"><rect width="9" height="9"/></svg>')).to_contain("640 × 320")
	expect(said('<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="600px"><rect width="1200" height="600"/></svg>')).to_contain("1200 × 600")
	expect(said('<svg xmlns="http://www.w3.org/2000/svg" width="100" viewBox="0 0 40 20"></svg>')).to_contain("100 × 50")
	expect(said('<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="0 0 48 24"></svg>')).to_contain("48 × 24")
end)
