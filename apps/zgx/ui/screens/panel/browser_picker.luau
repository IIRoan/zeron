-- The rail opens an existing page by identity. Opening its URL would put
-- another copy in the person's session, losing the preview's page state.
local Menu = require("@ds/menu")
local FadeText = require("@ds/fade_text")
local state = require("@app/screens/panel/state")
local Agents = require("@app/screens/panel/browser_agents")
local api = require("@app/screens/panel/browser_api")
local Panel = require("@app/screens/panel")

return ui.component(function(props: { session: any, anchor: (click: () -> ()) -> Node }): Node
	local open = ui.use_state(false)
	local tabs = ui.computed(function(): { state.Tab }
		local list = {}
		for _, t in state.of(state.key(props.session:get(), nil)).tabs do
			if t.kind == "browser" and (t.profile or Agents.enabled(t.id)) then
				table.insert(list, t)
			end
		end
		return list
	end)
	local function new_tab()
		open:set(false)
		Panel.open_url(props.session:peek(), nil)
	end
	local function click()
		if #tabs:peek() == 0 then
			new_tab()
		else
			open:toggle()
		end
	end
	local function row(tab: state.Tab, _i: number, now: State<any>): Node
		local function title(): string
			local t = now:get()
			return (if t.named then t.title else nil) or Agents.hooks.title(t) or ui.t("panel.tab.browser"):get()
		end
		local function domain(): string
			return api.host_of(now:get().url) or ""
		end
		local function activity(): string
			if not Agents.enabled(tab.id) then
				return ui.t("panel.browser.agent.manual"):get()
			end
			local web = Agents.hooks.page(tab.id)
			if web and web.loading then
				return ui.t("panel.browser.agent.loading"):get()
			end
			return ui.t(if Agents.driving(tab.id) then "panel.browser.agent.active" else "panel.browser.agent.idle"):get()
		end
		return ui.row(Menu.look({
			id = `browser-pick-{tab.id}`,
			role = "menuitem",
			label = function(): string
				return `{title()}, {domain()}, {activity()}`
			end,
			on_click = function()
				open:set(false)
				Panel.show_browser_tab(props.session:peek(), tab.id)
			end,
			items = "center",
			Menu.glyph(if tab.profile then "bot" else "global"),
			ui.column {
				grow = 1, min_w = 0,
				FadeText { title, text_size = "$font.size.md", color = "$text.primary" },
				FadeText { domain, text_size = "$font.size.sm", color = "$text.tertiary" },
			},
			ui.text { activity, shrink = 0, text_size = "$font.size.sm", color = "$text.secondary" },
		}, true))
	end
	return ui.menu(Menu.panel {
		open = open,
		anchor = props.anchor(click),
		placement = { side = "right", align = "start", offset = 4 },
		w = 300,
		Menu.Group {
			heading = ui.t("panel.browser.agent.tabs"),
			ui.scroll {
				w_full = true, max_h = 320, overscroll = "contain",
				ui.each(tabs, row, { key = function(t: state.Tab): string
					return t.id
				end }),
			},
		},
		Menu.Rule {},
		Menu.Group {
			Menu.Row { icon = "plus", label = ui.t("panel.browser.command.new_tab"), on_click = new_tab },
		},
	})
end)
