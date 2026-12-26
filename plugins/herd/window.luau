--!strict
-- Host-originated window actions use the inert surface mailbox, not URL effects.
-- The host grants each request to one window, even with multiple replicas.
-- This half also owns the palette commands, key and status segment.

local common = require("./common")
local viewers = require("./viewers")
local artifacts = require("./artifacts")

local KIND = common.KIND
local ACTION = common.OPEN_ACTION
local STATUS_MS = 3000

-- PaneInfo has no session field for parked panes. Remember ownership while
-- visible, never guess across sessions; keep only 32 recently used consoles.
type Console = {
	session: number, used: number, feedback: string?, feedback_at: number?,
	claim_since: number?, claim_at: number?,
}
local consoles: { [number]: Console } = {}
local console_count = 0
local use_serial = 0
local last_focused: number? = nil
local nonce = tostring({}) .. ":" .. tostring(tern.now())

local function is_herd(pane: PaneInfo): boolean
	return pane.block == KIND or pane.block == "plugin." .. KIND
end

local function remember_console(pane: number, session: number): Console
	local entry = consoles[pane]
	if entry then entry.session = session; return entry end
	if console_count == 32 then
		local oldest: number? = nil
		local age = math.huge
		for id, known in consoles do
			if known.used < age or (known.used == age and (oldest == nil or id > oldest)) then
				oldest, age = id, known.used
			end
		end
		if oldest then consoles[oldest] = nil; console_count -= 1 end
	end
	local created: Console = { session = session, used = 0 }
	consoles[pane] = created
	console_count += 1
	return created
end

local function inspect_consoles(cx: WindowCx): ({ PaneInfo }, number?, { [number]: number })
	local tabs: { [number]: number } = {}
	local sessions: { [number]: boolean } = {}
	local current: number? = nil
	local only: number? = nil
	local session_count = 0
	for _, session in cx.session:sessions() do
		sessions[session.id] = true
		session_count += 1
		only = session.id
		if session.current then current = session.id end
		for _, tab in session.tabs do tabs[tab] = session.id end
	end
	local panes = cx.session:panes()
	local present: { [number]: boolean } = {}
	for _, pane in panes do
		if is_herd(pane) then present[pane.pane] = true end
	end
	for id, entry in consoles do
		if not present[id] or not sessions[entry.session] then
			consoles[id] = nil
			console_count -= 1
		end
	end
	local focused = cx.session:focused()
	for _, pane in panes do
		if is_herd(pane) then
			local session = if pane.tab then tabs[pane.tab] else nil
			if session == nil and pane.parked and session_count == 1 then session = only end
			if session then
				local entry = remember_console(pane.pane, session)
				if pane.pane == focused and focused ~= last_focused then
					use_serial += 1
					entry.used = use_serial
				end
			end
		end
	end
	last_focused = focused
	return panes, current, tabs
end

-- Current session only: focused console, then most recently focused/used,
-- then lowest pane id. Its host state, including saved run scope, stays intact.
local function find_herd(cx: WindowCx): PaneInfo?
	local panes, current, tabs = inspect_consoles(cx)
	if current == nil then return nil end
	local focused = cx.session:focused()
	local best: PaneInfo? = nil
	local latest = -1
	for _, pane in panes do
		if is_herd(pane) then
			local known = consoles[pane.pane]
			local session = if pane.tab then tabs[pane.tab] elseif known then known.session else nil
			if session == current then
				if pane.pane == focused then return pane end
				local used = if known then known.used else 0
				if best == nil or used > latest or (used == latest and pane.pane < best.pane) then
					best, latest = pane, used
				end
			end
		end
	end
	return best
end

local function open_herd(cx: WindowCx, initial_action: string?): number?
	local pane = find_herd(cx)
	if pane then
		if pane.parked then
			local ok, why = cx.layout:unpark(pane.pane)
			if not ok then
				cx:toast("error", "Could not unpark the Herd console", why)
				return nil
			end
		end
		cx.layout:focus(pane.pane)
		local known = consoles[pane.pane]
		if known then use_serial += 1; known.used = use_serial end
		if initial_action then
			cx.session:event(pane.pane, { ev = "action", id = "main", act = initial_action })
		end
		return pane.pane
	end
	-- Events sent immediately after new_block can precede host initialization.
	-- Launch args carry this one-shot action reliably, without a readiness poll.
	local args = if initial_action then { "initial_action=" .. initial_action } else nil
	local created = cx:new_block(KIND, args, "beside")
	if created == nil then
		cx:toast("error", "Herd is not loaded on this host", "Install the plugin where your panes run.")
	end
	return created
end

tern.command({
	id = "open",
	title = "Open herd console",
	icon = "users",
	run = open_herd,
})

tern.bind(if tern.runtime.os == "macos" then "cmd+alt+shift+h" else "ctrl+alt+shift+h", ACTION)

tern.command({
	id = "scope", title = "Choose Herd run scope", icon = "users",
	run = function(cx: WindowCx)
		open_herd(cx, "scope")
	end,
})

tern.command({
	id = "start_agent",
	title = "Start herd agent…",
	icon = "users",
	run = function(cx: WindowCx)
		open_herd(cx, "start_agent")
	end,
})

local function refocus(cx: WindowCx?, fallback: WindowCx, block: number)
	local fcx = cx or fallback
	pcall(function() fcx.layout:focus(block) end)
end

local function split_argv(input: string): ({ string }?, string?)
	local out: { string } = {}
	local cur = ""
	local quote: string? = nil
	local has_token = false
	local i = 1
	local len = #input
	while i <= len do
		local ch = string.sub(input, i, i)
		if quote ~= nil then
			if ch == quote then
				quote = nil
			elseif ch == "\\" and quote == '"' and i < len then
				local next_ch = string.sub(input, i + 1, i + 1)
				if next_ch == '"' or next_ch == "\\" then
					i += 1
					cur ..= next_ch
				else
					cur ..= ch
				end
			else
				cur ..= ch
			end
		elseif ch == '"' or ch == "'" then
			quote = ch
			has_token = true
		elseif string.match(ch, "%s") then
			if has_token or #cur > 0 then
				table.insert(out, cur)
				cur = ""
				has_token = false
			end
		else
			cur ..= ch
			has_token = true
		end
		i += 1
	end
	if quote ~= nil then
		return nil, "Unclosed quote in command"
	end
	if has_token or #cur > 0 then
		table.insert(out, cur)
	end
	return out, nil
end

local function tile_watchers(cx: WindowCx)
	local herd = find_herd(cx)
	if herd == nil then
		cx:toast("info", "No Herd console open in this session", nil)
		return
	end
	if herd.parked then
		local uok, uerr = cx.layout:unpark(herd.pane, { focus = false })
		if not uok then
			cx:toast("error", "Could not unpark the Herd console", uerr)
			return
		end
	end
	local panes, why = viewers.list_session(cx, herd.pane, "read")
	if why then
		cx:toast("error", "Could not list Herd Watch viewers", why)
		return
	end
	if panes == nil or #panes == 0 then
		cx:toast("info", "No open Herd Watch viewers to tile", "Open Watch on one or more terminals first.")
		return
	end
	if #panes == 1 then
		local only = panes[1]
		local info = cx.session:pane(only)
		if info and info.parked then
			local ok, err = cx.layout:unpark(only)
			if not ok then
				cx:toast("error", "Could not unpark Herd Watch viewer", err)
				return
			end
		end
		cx.layout:focus(only)
		cx:toast("info", "Focused the only open Herd Watch viewer", nil)
		return
	end
	local blocks: { number | string } = {}
	for _, id in panes do
		table.insert(blocks, id)
	end
	local arranged, err = cx.layout:arrange({
		tabs = { { name = "Herd Watch", color = "blue", blocks = blocks, split = "grid" } },
		rest = "keep",
	})
	if arranged == nil then
		cx:toast("error", "Could not tile Herd Watch viewers", err)
	else
		cx:toast("success", "Tiled " .. #panes .. " Herd Watch viewers", nil)
	end
end

tern.command({
	id = "tile_watchers",
	title = "Tile Herd Watch viewers",
	icon = "users",
	run = tile_watchers,
})

if tern.files and tern.files.button then
	tern.files.button({
		id = "start_agent",
		title = "Start Herd agent in this folder",
		icon = "users",
		run = function(files: FilesInfo, cx: WindowCx)
			local root = files.root
			if root == nil or root == "" or not common.is_absolute(root) then
				cx:toast("info", "No folder is open in the Files pane", nil)
				return
			end
			local current = cx.hosts:current()
			if files.host ~= "" and current and files.host ~= current.name
				and not (current.kind == "local" and files.host == "local") then
				cx:toast("error", "Files folder belongs to a different host", "Switch to " .. files.host .. " or open a local folder.")
				return
			end
			if current and current.kind == "local" and tern.runtime.os == "windows" and not common.is_windows_path(root) then
				cx:toast("error", "Files folder is not a local Windows path", root)
				return
			end
			open_herd(cx, "herd_start_in_dir=" .. tern.json.encode({ cwd = root }))
		end,
	})
end

tern.command({
	id = "next_needs", title = "Next Herd terminal that needs you", icon = "users",
	run = function(cx: WindowCx) open_herd(cx, "herd_next=1") end,
})
tern.command({
	id = "previous_needs", title = "Previous Herd terminal that needs you", icon = "users",
	run = function(cx: WindowCx) open_herd(cx, "herd_next=-1") end,
})
local needs_prefix = if tern.runtime.os == "macos" then "cmd+alt+shift+" else "ctrl+alt+shift+"
tern.bind(needs_prefix .. "j", "plugin.herd.next_needs")
tern.bind(needs_prefix .. "y", "plugin.herd.previous_needs")

local function choose_scope(cx: WindowCx, block: number, request: common.WindowRequest)
	local items: { PickItem } = {
		{ label = "All terminals", run = "", current = request.address == "" },
		{ label = "Custom label…", typed = true, detail = "Type a run label" },
	}
	local scopes: { string } = request.scopes or {}
	for _, run in scopes do
		table.insert(items, { label = "Run: " .. run, run = run, current = request.address == run })
	end
	cx:pick({ items = items, placeholder = "Choose run scope", icon = "users" })
		:next(function(choice: PickItem?, _err: string?, wcx: WindowCx?)
			if not choice or not wcx then
				local fcx = wcx or cx
				pcall(function() fcx.layout:focus(block) end)
				return
			end
			if choice.typed then
				wcx:prompt({ placeholder = "Run label", action = "switch" })
					:next(function(value: string?, _why: string?, current: WindowCx?)
						if value and current then
							current.session:event(block, { ev = "action", id = "main", act = "herd_scope=" .. tern.json.encode(value) })
						else
							local fcx = current or wcx
							pcall(function() fcx.layout:focus(block) end)
						end
					end)
			else
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_scope=" .. tern.json.encode(choice.run) })
			end
		end)
end

local function pick_agent(cx: WindowCx, block: number, request: common.WindowRequest)
	local items: { PickItem } = {}
	local templates = request.templates
	if templates and #templates > 0 then
		for _, tpl in templates do
			table.insert(items, {
				label = tpl.name,
				detail = tpl.detail or tpl.command or "hc template",
				icon = "terminal",
				group = "Templates",
				template = tpl.name,
			})
		end
	end
	local agents = request.agents
	if agents then
		for _, option in agents do
			table.insert(items, {
				label = option.label,
				detail = option.detail,
				icon = option.icon,
				group = "Agents",
				id = option.id,
			})
		end
	end
	table.insert(items, {
		label = "Shell",
		detail = "Interactive login shell in hc",
		icon = "terminal",
		group = "Other",
		shell = true,
	})
	table.insert(items, {
		label = "Custom command…",
		detail = "Run an argv command in hc",
		icon = "code",
		group = "Other",
		custom = true,
	})
	local target_cwd = request.cwd
	local placeholder = if target_cwd and target_cwd ~= ""
		then "Start in " .. common.leaf(target_cwd)
		else "Start agent"
	cx:pick({ items = items, placeholder = placeholder, icon = "users", action = "start" })
		:next(function(choice: PickItem?, _err: string?, wcx: WindowCx?)
			if not choice or not wcx then
				refocus(wcx, cx, block)
				return
			end
			if type(choice.template) == "string" then
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_start=" .. tern.json.encode({ template = choice.template, cwd = target_cwd }) })
			elseif type(choice.id) == "string" then
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_start=" .. tern.json.encode({ id = choice.id, cwd = target_cwd }) })
			elseif choice.shell == true then
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_start=" .. tern.json.encode({ shell = true, cwd = target_cwd }) })
			elseif choice.custom == true then
				wcx:prompt({ placeholder = "Command (e.g. python -m http.server)", icon = "code", action = "start" })
					:next(function(value: string?, _why: string?, current: WindowCx?)
						if value and current then
							local argv, err = split_argv(value)
							if argv == nil then
								current:toast("error", "Invalid command", err)
							elseif #argv > 0 then
								current.session:event(block, { ev = "action", id = "main", act = "herd_start=" .. tern.json.encode({ command = argv, cwd = target_cwd }) })
								return
							end
						end
						refocus(current, wcx, block)
					end)
			else
				refocus(wcx, cx, block)
			end
		end)
end

local function preview(text: string): string
	local one = string.gsub(text, "%s+", " ")
	return if #one > 80 then string.sub(one, 1, 79) .. "…" else one
end

local function herd_props(cx: WindowCx, source: number): { [string]: any }?
	local pane = cx.session:pane(source)
	if pane == nil or not is_herd(pane) then return nil end
	local surface = cx.session:surface(source, { root = "main", depth = 0, nodes = 1 })
	local root = if type(surface) == "table" then surface.main else nil
	return if root then root.p else nil
end

local function viewer_notice(cx: WindowCx, source: number, request: common.WindowRequest, text: string)
	cx.session:event(source, { ev = "action", id = "main", act = "herd_viewer_notice=" .. tern.json.encode({
		generation = request.generation, selection = request.selection,
		address = request.address, hc = request.hc, text = text,
		owner = request.viewer_owner,
	}) })
end

-- Writable Attach always creates a split. Only registered read-only viewers
-- participate in Watch reuse and its float/dock/park controls.
local function create_viewer(cx: WindowCx, beside: number, address: string, mode: viewers.Mode, binary: string, agent: boolean?): number?
	local win = tern.runtime.os == "windows"
	local line = common.quote(binary, win) .. " attach "
	if mode == "read" then
		line ..= "--observe --history 200 "
	end
	line ..= common.quote(address, win)
	local pane
	if mode == "read" and agent then
		-- A full-screen agent TUI needs its own tab; a half-width split
		-- reflows and garbles the newest frame.
		pane = cx.layout:new_tab({ command = line }, { focus = true })
	else
		pane = cx.layout:split(beside, "right", { command = line }, { focus = true })
	end
	if pane == nil then
		cx:toast("error", "Could not open a viewer for " .. address, line)
		return nil
	end
	if mode == "read" and agent then
		local info = cx.session:pane(pane)
		if info and info.tab then
			local tab_id = info.tab :: number
			cx.layout:name_tab(tab_id, "Watch " .. address)
			pcall(function() cx.layout:color_tab(tab_id, "blue") end)
		end
	end
	local recorded, why = viewers.record(cx, beside, binary, address, mode, pane)
	if not recorded then cx:toast("error", "Viewer opened but could not be remembered", why) end
	return pane
end

local function use_viewer(cx: WindowCx, source: number, request: common.WindowRequest)
	local verb, address, label = request.verb, request.address, request.label
	local props = herd_props(cx, source)
	if props == nil or props.herd_generation ~= request.generation
		or props.herd_selection ~= request.selection or props.herd_cursor ~= address
		or props.herd_hc ~= request.hc
		or (request.mode == "read" and (props.herd_viewer_owner ~= request.viewer_owner
			or request.viewer_owner ~= cx:window_key() .. ":" .. nonce)) then
		viewer_notice(cx, source, request, "The selected terminal or run scope changed.")
		return
	end
	local mode: viewers.Mode = if verb == "attach" then "write" else "read"
	if request.mode ~= mode then
		cx:toast("error", "Viewer mode does not match its action", label)
		return
	end
	if mode == "write" then
		create_viewer(cx, source, address, mode, request.hc, request.agent)
		return
	end
	local pane, why = viewers.find(cx, source, request.hc, address, "read")
	if why then
		cx:toast("error", "Could not find a Watch viewer", why)
		viewer_notice(cx, source, request, "Could not find a Watch viewer: " .. why)
		return
	end
	if pane == nil then
		if verb ~= "watch" and verb ~= "float" then
			cx:toast("info", "No Watch viewer for " .. label, "Open Watch first.")
			viewer_notice(cx, source, request, "No Watch viewer for " .. label .. ". Open Watch first.")
			return
		end
		pane = create_viewer(cx, source, address, "read", request.hc, request.agent)
		if pane == nil or verb == "watch" then return end
	end
	local viewer = pane :: number
	local info = cx.session:pane(viewer)
	if info == nil then
		cx:toast("error", "Watch viewer is no longer available", label)
		return
	end
	if verb == "park" then
		if info.parked then
			viewer_notice(cx, source, request, "Watch viewer is already parked.")
			return
		end
		local ok, err = cx.layout:park(viewer)
		if not ok then cx:toast("error", "Could not park Watch viewer", err) end
		return
	end
	if info.parked then
		if verb ~= "watch" then
			viewer_notice(cx, source, request, "Watch viewer is parked. Use Watch to unpark it.")
			return
		end
		-- Unpark deals beside the focused block: anchor it to the source
		-- console's tab and host, not whichever pane this replica last used.
		cx.layout:focus(source)
		local ok, err = cx.layout:unpark(viewer, { focus = false })
		if not ok then
			cx:toast("error", "Could not unpark Watch viewer", err)
			return
		end
		if cx.session:pane(viewer) == nil then
			cx:toast("error", "Watch viewer is no longer available", label)
			return
		end
		if request.agent then
			cx.layout:move_to_new_tab(viewer, nil, { focus = false })
		end
		cx.layout:focus(viewer)
		return
	end
	if verb == "float" then
		if info.floating then
			viewer_notice(cx, source, request, "Watch viewer is already floating.")
			return
		end
		local ok, err = cx.layout:float(viewer, source, "br", { focus = false })
		if ok then
			cx.layout:focus(source)
		else
			cx:toast("error", "Could not float Watch viewer", err)
		end
	elseif verb == "dock" then
		if not info.floating then
			viewer_notice(cx, source, request, "Watch viewer is already docked.")
			return
		end
		local ok, err = cx.layout:dock(viewer, source, "right", { focus = false })
		if ok then
			cx.layout:focus(source)
		else
			cx:toast("error", "Could not dock Watch viewer", err)
		end
	else
		cx.layout:focus(viewer)
	end
end

local function ask_send(cx: WindowCx, block: number, address: string, label: string, generation: number?)
	cx:prompt({ placeholder = "Prompt for " .. label, icon = "send", action = "review" })
		:next(function(text: string?, _err: string?, cx2: WindowCx?)
			if text == nil or string.match(text :: string, "^%s*$") or cx2 == nil then
				local fcx = cx2 or cx
				pcall(function() fcx.layout:focus(block) end)
				return
			end
			local wcx = cx2 :: WindowCx
			wcx:pick({
				items = {
					{ label = "Send to " .. label, detail = preview(text :: string), icon = "send", go = true },
					{ label = "Cancel", icon = "x", go = false },
				},
				placeholder = "Send this prompt with hc send?",
				icon = "send",
				action = "choose",
			}):next(function(choice: PickItem?, _err2: string?, cx3: WindowCx?)
				if choice and choice.go == true and cx3 then
					local wcx3: WindowCx = cx3
					local value = tern.json.encode({ address = address, text = text, generation = generation })
					wcx3.session:event(block, { ev = "action", id = "main", act = "herd_send=" .. value })
				end
				local fcx = cx3 or wcx
				pcall(function() fcx.layout:focus(block) end)
			end)
		end)
end

local function ask_interrupt(cx: WindowCx, block: number, address: string, label: string, generation: number?)
	cx:pick({
		items = {
			{ label = "Interrupt " .. label, detail = "Sends Ctrl+C to " .. address .. "; the current turn stops.", icon = "stop", go = true },
			{ label = "Cancel", icon = "x", go = false },
		},
		placeholder = "Interrupt " .. label .. "?",
		icon = "stop",
		action = "choose",
	}):next(function(choice: PickItem?, _err: string?, cx2: WindowCx?)
		if choice and choice.go == true and cx2 then
			local wcx: WindowCx = cx2
			wcx.session:event(block, { ev = "action", id = "main", act = "herd_interrupt=" .. tern.json.encode({ address = address, generation = generation }) })
		end
		refocus(cx2, cx, block)
	end)
end

local function ask_keys(cx: WindowCx, block: number, address: string, label: string, generation: number?)
	local items: { PickItem } = {
		{ label = "Enter", detail = "Send Return key", icon = "terminal", keys = { "enter" } },
		{ label = "y + Enter", detail = "Confirm yes", icon = "terminal", keys = { "y", "enter" } },
		{ label = "n + Enter", detail = "Decline no", icon = "terminal", keys = { "n", "enter" } },
		{ label = "Esc", detail = "Send Escape", icon = "terminal", keys = { "escape" } },
		{ label = "Tab", detail = "Send Tab", icon = "terminal", keys = { "tab" } },
		{ label = "Ctrl+C", detail = "Send Ctrl+C key", icon = "stop", keys = { "ctrl+c" } },
		{ label = "Custom keys…", detail = "Space-separated hc keys tokens (e.g. ctrl+d or up enter)", icon = "terminal", custom = true },
	}
	cx:pick({ items = items, placeholder = "Send keys to " .. label, icon = "terminal", action = "send" })
		:next(function(choice: PickItem?, _err: string?, wcx: WindowCx?)
			if not choice or not wcx then
				refocus(wcx, cx, block)
				return
			end
			if choice.custom == true then
				wcx:prompt({ placeholder = "Keys (space-separated, e.g. ctrl+d or y enter)", icon = "terminal", action = "send" })
					:next(function(value: string?, _why: string?, current: WindowCx?)
						if value and current then
							local tokens: { string } = {}
							for token in string.gmatch(value, "%S+") do
								table.insert(tokens, token)
							end
							if #tokens > 0 then
								current.session:event(block, { ev = "action", id = "main", act = "herd_keys=" .. tern.json.encode({
									address = address, keys = tokens, generation = generation,
								}) })
							end
						end
						refocus(current, wcx, block)
					end)
				return
			end
			if type(choice.keys) == "table" then
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_keys=" .. tern.json.encode({
					address = address, keys = choice.keys, generation = generation,
				}) })
			end
			refocus(wcx, cx, block)
		end)
end

local function ask_kill(cx: WindowCx, block: number, address: string, label: string, generation: number?)
	cx:pick({
		items = {
			{ label = "Kill " .. label, detail = "Terminates " .. address .. " via hc kill.", icon = "stop", go = true },
			{ label = "Cancel", icon = "x", go = false },
		},
		placeholder = "Kill " .. label .. "?",
		icon = "stop",
		action = "choose",
	}):next(function(choice: PickItem?, _err: string?, cx2: WindowCx?)
		if choice and choice.go == true and cx2 then
			local wcx: WindowCx = cx2
			wcx.session:event(block, { ev = "action", id = "main", act = "herd_kill=" .. tern.json.encode({
				address = address, generation = generation,
			}) })
		end
		refocus(cx2, cx, block)
	end)
end

local function ask_prune_finished(cx: WindowCx, block: number, request: common.WindowRequest)
	local count = request.count or 0
	local noun = if count == 1 then "1 finished terminal" else count .. " finished terminals"
	cx:pick({
		items = {
			{ label = "Prune " .. noun, detail = "Removes finished records via hc rm.", icon = "x", go = true },
			{ label = "Cancel", icon = "x", go = false },
		},
		placeholder = "Prune " .. noun .. "?",
		icon = "x",
		action = "choose",
	}):next(function(choice: PickItem?, _err: string?, cx2: WindowCx?)
		if choice and choice.go == true and cx2 then
			local wcx: WindowCx = cx2
			wcx.session:event(block, { ev = "action", id = "main", act = "herd_prune_finished=" .. tern.json.encode({
				count = count, generation = request.generation,
			}) })
		end
		refocus(cx2, cx, block)
	end)
end

local function format_label_pair(k: string, v: string): string
	if string.find(v, '[%s"\'\\]') then
		local escaped = string.gsub(v, "\\", "\\\\")
		escaped = string.gsub(escaped, '"', '\\"')
		return k .. '="' .. escaped .. '"'
	end
	return k .. "=" .. v
end

local function ask_label(cx: WindowCx, block: number, request: common.WindowRequest)
	local preset: { string } = {}
	if type(request.labels) == "table" then
		local keys: { string } = {}
		for k in request.labels do
			table.insert(keys, k)
		end
		table.sort(keys)
		for _, k in keys do
			table.insert(preset, format_label_pair(k, request.labels[k]))
		end
	end
	cx:prompt({
		value = if #preset > 0 then table.concat(preset, " ") else nil,
		placeholder = "Labels for " .. request.label .. " (k=v pairs; k= removes)",
		icon = "funnel",
		action = "apply",
	}):next(function(value: string?, _why: string?, wcx: WindowCx?)
		if value and wcx then
			local pairs_list, err = split_argv(value)
			if pairs_list == nil then
				wcx:toast("error", "Invalid labels", err)
			elseif #pairs_list > 0 then
				wcx.session:event(block, { ev = "action", id = "main", act = "herd_label=" .. tern.json.encode({
					address = request.address, pairs = pairs_list, generation = request.generation,
				}) })
			end
		end
		refocus(wcx, cx, block)
	end)
end

local function ask_carly_help(cx: WindowCx, request: common.WindowRequest)
	local text = request.summary_text
	if type(text) ~= "string" or text == "" then
		cx:toast("error", "Could not ask Carly", "No terminal summary was provided.")
		return
	end
	local ok, err = pcall(function()
		cx:ask_carly(text)
	end)
	if not ok then
		cx:toast("error", "Could not ask Carly", tostring(err))
	end
end

-- Opens a git block on a terminal's working directory (a worktree). The
-- git API is desktop-only and local: the host half sends only local
-- terminals' directories, and anything that isn't a repository fails here.
local function open_worktree(cx: WindowCx, path: string, label: string)
	local ok, err = pcall(function()
		cx.git:open(path, { how = "beside" }):next(function(pane: number?, why: string?, cx2: WindowCx?)
			if pane == nil and cx2 then
				local wcx: WindowCx = cx2
				wcx:toast("error", "Could not open a git block for " .. label, why or path)
			end
		end)
	end)
	if not ok then
		cx:toast("error", "Could not open a git block for " .. label, tostring(err))
	end
end


-- A local-looking hc address is insufficient: the console itself can belong
-- to a remote Tern host. Require exact source membership and a current choice.
local function artifact_context(cx: WindowCx, source: number, request: common.WindowRequest): (ManagedHost?, string?)
	if request.address == "" or string.find(request.address, "/", 1, true) then
		return nil, "Artifact paths require a local hc terminal."
	end
	local props = herd_props(cx, source)
	if props == nil then return nil, "The source Herd console is no longer available." end
	if type(request.generation) ~= "number" or type(request.selection) ~= "number"
		or props.herd_generation ~= request.generation or props.herd_selection ~= request.selection
		or props.herd_cursor ~= request.address then
		return nil, "The selected terminal or run scope changed."
	end
	local observed = props.herd_artifacts
	if type(request.config) ~= "string" or type(observed) ~= "table"
		or observed.signature ~= request.config or request.config ~= artifacts.signature(artifacts.config()) then
		return nil, "Artifact configuration changed."
	end
	local owner: ManagedHost? = nil
	local memberships = 0
	for _, host in cx.hosts:list() do
		for _, pane in host.panes do
			if pane == source then
				owner = host
				memberships += 1
			end
		end
	end
	if memberships ~= 1 or owner == nil then return nil, "The source Herd host is unknown or ambiguous." end
	if owner.kind ~= "local" then return nil, "Artifact paths require a local Herd host." end
	return owner, nil
end

local function configure_artifacts(cx: WindowCx)
	cx:prompt({
		value = tern.json.encode(artifacts.config()),
		placeholder = "Artifact specs (JSON array; [] disables)", action = "save",
	}):next(function(value: string?, why: string?, current: WindowCx?)
		if current == nil then return end
		if value == nil then
			if why then current:toast("error", "Could not configure Herd artifacts", why) end
			return
		end
		local decoded, specs = pcall(tern.json.decode, value)
		if not decoded then
			current:toast("error", "Artifact specs must be a JSON array of label/path objects.", nil)
			return
		end
		local saved, err = artifacts.configure(specs)
		if not saved then
			current:toast("error", err or "Could not configure Herd artifacts", nil)
			return
		end
		current:toast("success", "Artifact links saved.", nil)
		-- Configuration is global to this local plugin, independent of focus
		-- or console lifetime. Notify one proven-local console when present;
		-- its host broadcasts invalidation to the other live console states.
		local local_sources: { [number]: boolean } = {}
		for _, host in current.hosts:list() do
			for _, pane in host.panes do
				local_sources[pane] = if local_sources[pane] == nil then host.kind == "local" else false
			end
		end
		for _, pane in current.session:panes() do
			if is_herd(pane) and local_sources[pane.pane] then
				current.session:event(pane.pane, { ev = "action", id = "main", act = "herd_artifact_specs_changed" })
				return
			end
		end
	end)
end

tern.command({
	id = "artifacts", title = "Configure Herd artifacts", icon = "file",
	run = configure_artifacts,
})

local function open_artifact(cx: WindowCx, source: number, request: common.WindowRequest)
	local owner, why = artifact_context(cx, source, request)
	if owner == nil then
		cx:toast("error", "Cannot open Herd artifact", why)
		return
	end
	local path = request.path
	if path == nil or not common.is_absolute(path) then
		cx:toast("error", "Cannot open Herd artifact", "The artifact path must be absolute.")
		return
	end
	cx.layout:focus(source)
	local current = cx.hosts:current()
	if cx.session:focused() ~= source or current.kind ~= "local" or current.id ~= owner.id then
		cx:toast("error", "Cannot open Herd artifact", "The focused host does not match the local Herd source.")
		return
	end
	-- Focusing can run lifecycle callbacks. Do not open a path whose source,
	-- ownership or selected terminal changed while that happened.
	local fresh, changed = artifact_context(cx, source, request)
	if fresh == nil or fresh.id ~= owner.id then
		cx:toast("error", "Cannot open Herd artifact", changed or "The source Herd host changed.")
		return
	end
	local ok, opened = pcall(function(): number
		return cx.docs:open(path, { how = "beside" })
	end)
	if not ok then cx:toast("error", "Could not open Herd artifact", tostring(opened)) end
end

local function dispatch(cx: WindowCx, pane: number, request: common.WindowRequest)
	local verb, address, name = request.verb, request.address, request.label
	if verb == "watch" or verb == "attach" or verb == "float" or verb == "dock" or verb == "park" then
		use_viewer(cx, pane, request)
	elseif verb == "start_agent" then
		pick_agent(cx, pane, request)
	elseif verb == "attach_new" then
		create_viewer(cx, pane, address, "write", request.hc, request.agent)
	elseif verb == "send" then
		ask_send(cx, pane, address, name, request.generation)
	elseif verb == "keys" then
		ask_keys(cx, pane, address, name, request.generation)
	elseif verb == "interrupt" then
		ask_interrupt(cx, pane, address, name, request.generation)
	elseif verb == "kill" then
		ask_kill(cx, pane, address, name, request.generation)
	elseif verb == "prune_finished" then
		ask_prune_finished(cx, pane, request)
	elseif verb == "label" then
		ask_label(cx, pane, request)
	elseif verb == "ask_carly" then
		ask_carly_help(cx, request)
	elseif verb == "worktree" then
		open_worktree(cx, address, name)
	elseif verb == "scope" then
		choose_scope(cx, pane, request)
	elseif verb == "artifact_check" then
		local owner = artifact_context(cx, pane, request)
		local value = tern.json.encode({
			address = request.address, generation = request.generation, selection = request.selection, ["local"] = owner ~= nil,
			config = request.config,
		})
		cx.session:event(pane, { ev = "action", id = "main", act = "herd_artifact_context=" .. value })
	elseif verb == "artifact_open" then
		open_artifact(cx, pane, request)
	end
end

-- A fresh VM identity prevents a reload from executing its old grant again.
-- Window keys alone are not unique across machines; include this VM's nonce.
local completed: { [string]: boolean } = {}
local waiting: { [string]: number } = {}
local request_timer: TimerHandle? = nil
local REQUEST_MS = 100
local BACKGROUND_MS = 500
local polling = false
local wake_pending = false

-- One small, deduplicated snapshot per remembered console (at most 32).
-- Inspect native layout on the existing mailbox clock: no hc work, title
-- matching, descendants, extra timer or host-render side effects.
local function report_viewer(cx: WindowCx, source: number, props: { [string]: any }, owner: string)
	local known = consoles[source]
	if known == nil or type(props.herd_cursor) ~= "string" or props.herd_cursor == ""
		or type(props.herd_hc) ~= "string" or type(props.herd_generation) ~= "number"
		or type(props.herd_selection) ~= "number" then return end
	local now = tern.now()
	if props.herd_viewer_owner ~= owner then
		known.feedback = nil
		if props.herd_viewer_owner == "" then
			local since = known.claim_since or now
			known.claim_since = since
			if (cx.session:focused() == source or now - since >= 200)
				and (known.claim_at == nil or now - (known.claim_at :: number) >= 500) then
				known.claim_at = now
				cx.session:event(source, { ev = "action", id = "main", act = "herd_viewer_claim=" .. tern.json.encode({
					generation = props.herd_generation, selection = props.herd_selection,
					address = props.herd_cursor, hc = props.herd_hc, owner = owner,
				}) })
			end
		else
			known.claim_since, known.claim_at = nil, nil
		end
		return
	end
	known.claim_since, known.claim_at = nil, nil
	local ok, state, pane = pcall(viewers.state, cx, source, props.herd_hc, props.herd_cursor)
	if not ok then
		known.feedback = nil
		return
	end
	local snapshot = tern.json.encode({
		generation = props.herd_generation, selection = props.herd_selection,
		address = props.herd_cursor, hc = props.herd_hc, state = state, pane = pane,
		owner = owner,
	})
	-- Unchanged metadata renews only once a second, not on the 10 Hz clock.
	if known.feedback == snapshot and known.feedback_at and now - (known.feedback_at :: number) < 1000 then return end
	known.feedback, known.feedback_at = snapshot, now
	cx.session:event(source, { ev = "action", id = "main", act = "herd_viewer_state=" .. snapshot })
end

local function poll_requests(cx: WindowCx?)
	if polling then wake_pending = true; return end
	request_timer = nil
	if cx == nil then return end
	polling = true
	local wcx: WindowCx = cx
	local panes, current, tabs = inspect_consoles(wcx)
	local found = false
	local focused = wcx.session:focused()
	local herd_focused = false
	local present: { [string]: boolean } = {}
	local owner = wcx:window_key() .. ":" .. nonce
	for _, pane in panes do
		if current ~= nil and is_herd(pane) and pane.tab and tabs[pane.tab] == current then
			found = true
			if pane.pane == focused then herd_focused = true end
			-- Root props only: no descendants, rendered text or full-table read.
			local surface = wcx.session:surface(pane.pane, { root = "main", depth = 0, nodes = 1 })
			local root = if type(surface) == "table" then surface.main else nil
			local requests = if root and root.p then root.p.herd_requests else nil
			if root and root.p then report_viewer(wcx, pane.pane, root.p, owner) end
			if type(requests) == "table" then
				for _, request in requests do
					present[request.id] = true
					local claim = tern.json.encode({ id = request.id, owner = owner })
					if request.owner == owner and not completed[request.id] then
						completed[request.id] = true
						wcx.session:event(pane.pane, { ev = "action", id = "main", act = "herd_ack=" .. claim })
						dispatch(wcx, pane.pane, request)
					elseif request.owner == nil and (request.mode ~= "read"
						or (root and root.p and (root.p.herd_viewer_owner == "" or root.p.herd_viewer_owner == owner))) then
						local since = waiting[request.id]
						if since == nil then
							since = tern.now()
							waiting[request.id] = since
						end
						-- Prefer a window with the console focused. No API
						-- identifies which replica originated the host input.
						if pane.pane == focused or tern.now() - since >= 200 then
							wcx.session:event(pane.pane, { ev = "action", id = "main", act = "herd_claim=" .. claim })
						end
					end
				end
			end
		end
	end
	for id in completed do if not present[id] then completed[id] = nil end end
	for id in waiting do if not present[id] then waiting[id] = nil end end
	polling = false
	local wake = wake_pending
	wake_pending = false
	if found then request_timer = tern.timer(if wake then 0 elseif herd_focused or next(waiting) ~= nil then REQUEST_MS else BACKGROUND_MS, poll_requests) end
end

local function wake_requests(_ev: any, cx: WindowCx)
	if polling then wake_pending = true; return end
	local _, why = viewers.prune(cx)
	if why then cx:toast("error", "Could not update Watch viewers", why) end
	if request_timer then request_timer:cancel(); request_timer = nil end
	poll_requests(cx)
end

-- No action polling without a Herd block in this session. Focus/lifecycle
-- changes restart the clock immediately. Use 10 Hz while focused or while
-- a seen request remains pending; otherwise idle at 2 Hz.
tern.on("pane_created", wake_requests)
tern.on("focus", wake_requests)
tern.on("tab_created", wake_requests)
tern.on("pane_closed", function(ev: { pane: number }, cx: WindowCx)
	local _, why = viewers.forget(cx, ev.pane)
	if why then cx:toast("error", "Could not forget a closed viewer", why) end
	wake_requests(ev, cx)
end)
tern.on("tab_closed", wake_requests)
tern.on("float_moved", wake_requests)
tern.on("session_ended", wake_requests)
request_timer = tern.timer(0, poll_requests)

-- Status segment: the chosen console's scoped root summary, cached on a
-- timer so the formatter stays pure and fast even with only unread activity.
type AttentionEntry = { addr: string, name: string?, status: string }
type Summary = {
	working: number,
	blocked: number,
	errors: number,
	unread: number,
	run: string,
	attention: { AttentionEntry }?,
}
local summary: Summary? = nil

local function same_attention(a: { AttentionEntry }?, b: { AttentionEntry }?): boolean
	if a == nil or b == nil then return a == b end
	if #a ~= #b then return false end
	for i = 1, #a do
		if a[i].addr ~= b[i].addr or a[i].name ~= b[i].name or a[i].status ~= b[i].status then
			return false
		end
	end
	return true
end

local function same(a: Summary?, b: Summary?): boolean
	if a == nil or b == nil then
		return a == b
	end
	return a.working == b.working and a.blocked == b.blocked and a.errors == b.errors
		and a.unread == b.unread and a.run == b.run and same_attention(a.attention, b.attention)
end

local function parse_attention(raw: any): { AttentionEntry }?
	if type(raw) ~= "table" then return nil end
	local out: { AttentionEntry } = {}
	for _, item in raw do
		if type(item) == "table" and type(item.addr) == "string" and type(item.status) == "string" then
			table.insert(out, {
				addr = item.addr,
				name = if type(item.name) == "string" and item.name ~= "" then item.name else nil,
				status = item.status,
			})
			if #out == 5 then break end
		end
	end
	return if #out > 0 then out else nil
end

local function tick(cx: WindowCx?)
	local next: Summary? = nil
	local pane = if cx then find_herd(cx) else nil
	if cx and pane then
		local surface = cx.session:surface(pane.pane, { root = "main", depth = 0, nodes = 1 })
		local root = if type(surface) == "table" then surface.main else nil
		local s = if root and root.p then root.p.herd_summary else nil
		if type(s) == "table" and type(s.working) == "number" then
			local n: Summary = {
				working = s.working,
				blocked = tonumber(s.blocked) or 0,
				errors = tonumber(s.errors) or 0,
				unread = tonumber(s.unread) or 0,
				run = if type(s.run) == "string" then s.run else "",
				attention = parse_attention(s.attention),
			}
			if n.working + n.blocked + n.errors + n.unread > 0 then
				next = n
			end
		end
	end
	if not same(next, summary) then
		summary = next
		tern.chrome.refresh()
	end
	tern.timer(STATUS_MS, tick)
end

tern.timer(STATUS_MS, tick)

tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local s = summary
	if s == nil then
		return nil
	end
	local text = "herd" .. (if s.run ~= "" then " [" .. s.run .. "]" else "") .. " " .. s.working .. " working"
	if s.blocked > 0 then
		text ..= " · " .. s.blocked .. " blocked"
	end
	if s.errors > 0 then
		text ..= " · " .. s.errors .. " error"
	end
	if s.unread > 0 then
		text ..= " · " .. s.unread .. " unread"
	end
	local tone = if s.errors > 0 then "error" elseif s.blocked > 0 then "warning" elseif s.working > 0 then "accent" else "muted"
	return { { text = text, icon = "users", tone = tone, command = ACTION } }
end)

if tern.carly then
	tern.carly.context(function(_cx: WindowCx): string?
		local s = summary
		if s == nil or (s.working + s.blocked + s.errors + s.unread == 0) then
			return nil
		end
		local parts: { string } = {}
		if s.working > 0 then table.insert(parts, s.working .. " working") end
		if s.blocked > 0 then table.insert(parts, s.blocked .. " blocked") end
		if s.errors > 0 then table.insert(parts, s.errors .. " error") end
		if s.unread > 0 then table.insert(parts, s.unread .. " unread") end
		local text = "Herd" .. (if s.run ~= "" then " [" .. s.run .. "]" else "") .. ": " .. table.concat(parts, ", ") .. "."
		if s.attention and #s.attention > 0 then
			local named: { string } = {}
			for i = 1, math.min(3, #s.attention) do
				local item = s.attention[i]
				table.insert(named, (item.name or item.addr) .. " (" .. item.status .. ")")
			end
			text ..= " Attention: " .. table.concat(named, ", ") .. "."
		end
		if #text > 350 then
			text = string.sub(text, 1, 347) .. "..."
		end
		return text
	end)

	tern.carly.export("summary", {
		sig = "() -> Summary?",
		doc = "Return the active Herd console's live terminal status counts and attention list.",
	}, function(...: any): Summary?
		local s = summary
		if s == nil then return nil end
		local att: { AttentionEntry }? = nil
		if s.attention then
			local copy: { AttentionEntry } = {}
			for _, item in s.attention do
				table.insert(copy, { addr = item.addr, name = item.name, status = item.status })
			end
			att = copy
		end
		return {
			working = s.working,
			blocked = s.blocked,
			errors = s.errors,
			unread = s.unread,
			run = s.run,
			attention = att,
		}
	end)

	tern.carly.export("open", {
		sig = "() -> number?",
		doc = "Open or focus the Herd console pane in the current Tern session.",
	}, function(...: any): number?
		local n = select("#", ...)
		local cx = if n >= 2 then (select(n - 1, ...) :: WindowCx) else nil
		if cx == nil then return nil end
		return open_herd(cx)
	end)
end

-- Interactive status-bar popover (Tern >= 0.9.61), falling back to open_herd on older Tern.
local POPUP_MOUNT_ID = "herd-popup"
local POPUP_POLL_MS = 2000
local POPUP_TIMEOUT_MS = 8000

local popup_open = false
local popup_timer: TimerHandle? = nil
local popup_gen = 0
local popup_inflight = false
local popup_model: { [string]: any }? = nil

local function has_popup_ui(): boolean
	local u: any = (tern :: any).ui
	return (type(u) == "table" or type(u) == "userdata")
		and type(u.mount) == "function"
		and type(u.update) == "function"
		and type(u.unmount) == "function"
end

local function stop_popup_timer()
	if popup_timer then
		popup_timer:cancel()
		popup_timer = nil
	end
end

local function close_popup(do_unmount: boolean)
	popup_open = false
	popup_gen += 1
	popup_inflight = false
	stop_popup_timer()
	if do_unmount and has_popup_ui() then
		pcall(function()
			((tern :: any).ui).unmount(POPUP_MOUNT_ID)
		end)
	end
end

local function initial_popup_model(): { [string]: any }
	local s = summary
	return {
		loading = true,
		run = if s then s.run else "",
		unread = if s then s.unread else 0,
		counts = {
			all = if s then s.working + s.blocked + s.errors else 0,
			working = if s then s.working else 0,
			blocked = if s then s.blocked else 0,
			errors = if s then s.errors else 0,
			idle = 0,
		},
		terms = {},
		error = nil,
	}
end

local function push_popup_model(model: { [string]: any })
	if not popup_open then
		return
	end
	popup_model = model
	local ok = pcall(function()
		((tern :: any).ui).update(POPUP_MOUNT_ID, model)
	end)
	if not ok then
		close_popup(false)
	end
end

local function send_popup_host(
	cx: WindowCx,
	payload: { [string]: any },
	done: (res: any, err: string?, wcx: WindowCx?) -> ()
)
	local hosts: any = cx.hosts
	if type(hosts) ~= "table" and type(hosts) ~= "userdata" then
		done(nil, "Host messaging is unavailable.", cx)
		return
	end
	local ok, awaitable = pcall(function(): any
		return hosts:send(nil, payload, { timeout_ms = POPUP_TIMEOUT_MS })
	end)
	if not ok or awaitable == nil then
		done(nil, if not ok then tostring(awaitable) else "Host messaging is unavailable.", cx)
		return
	end
	awaitable:next(function(res: any, err: string?, wcx: WindowCx?)
		done(res, err, wcx)
	end)
end

local function apply_popup_snapshot(gen: number, res: any, err: string?)
	if not popup_open or gen ~= popup_gen then
		return
	end
	local prev = popup_model or initial_popup_model()
	local fallback_counts = prev.counts or { all = 0, working = 0, blocked = 0, errors = 0, idle = 0 }
	if err ~= nil or type(res) ~= "table" then
		push_popup_model({
			loading = false,
			run = prev.run or "",
			unread = prev.unread or 0,
			counts = fallback_counts,
			terms = prev.terms or {},
			error = err or "No response from Herd host.",
		})
		return
	end
	if res.ok ~= true then
		push_popup_model({
			loading = false,
			run = if type(res.run) == "string" then res.run else (prev.run or ""),
			unread = if type(res.unread) == "number" then res.unread else (prev.unread or 0),
			counts = if type(res.counts) == "table" then res.counts else fallback_counts,
			terms = if type(res.terms) == "table" then res.terms else (prev.terms or {}),
			error = if type(res.error) == "string" and res.error ~= "" then res.error else "Could not load Herd terminals.",
		})
		return
	end
	push_popup_model({
		loading = res.loading == true,
		run = if type(res.run) == "string" then res.run else "",
		unread = if type(res.unread) == "number" then res.unread else 0,
		counts = if type(res.counts) == "table" then res.counts else fallback_counts,
		terms = if type(res.terms) == "table" then res.terms else {},
		error = if type(res.error) == "string" and res.error ~= "" then res.error else nil,
	})
end

local function fetch_popup_snapshot(cx: WindowCx, op: string)
	if not popup_open then
		return
	end
	if op == "popup_snapshot" and popup_inflight then
		return
	end
	popup_inflight = true
	local gen = popup_gen
	send_popup_host(cx, { op = op }, function(res: any, err: string?, _wcx: WindowCx?)
		if gen == popup_gen then
			popup_inflight = false
		end
		apply_popup_snapshot(gen, res, err)
	end)
end

local function schedule_popup_poll()
	stop_popup_timer()
	if not popup_open then
		return
	end
	local gen = popup_gen
	popup_timer = tern.timer(POPUP_POLL_MS, function(tcx: WindowCx?)
		popup_timer = nil
		if not popup_open or gen ~= popup_gen then
			return
		end
		if tcx then
			fetch_popup_snapshot(tcx, "popup_snapshot")
		end
		schedule_popup_poll()
	end)
end

local function popup_term_is_agent(addr: string): boolean
	local model = popup_model
	if model == nil or type(model.terms) ~= "table" then
		return false
	end
	for _, t in model.terms do
		if type(t) == "table" and t.address == addr then
			if type(t.turn) == "number" and t.turn > 0 then
				return true
			end
			if type(t.agent) == "string" then
				local key = common.agent_key(t.agent)
				if common.AGENT_NAMES[key] then
					return true
				end
				for _, prefix in { "claude-", "codex-", "hermes-", "antigravity-", "opencode-", "gemini-" } do
					if string.sub(key, 1, #prefix) == prefix then
						return true
					end
				end
			end
			return false
		end
	end
	return false
end

local function open_standalone_watch(cx: WindowCx, addr: string, binary: string, agent: boolean)
	local win = tern.runtime.os == "windows"
	local line = common.quote(binary, win) .. " attach --observe --history 200 " .. common.quote(addr, win)
	local pane: number?
	if agent then
		pane = cx.layout:new_tab({ command = line }, { focus = true })
	else
		local focused = cx.session:focused()
		if focused then
			pane = cx.layout:split(focused, "right", { command = line }, { focus = true })
		else
			pane = cx.layout:new_tab({ command = line }, { focus = true })
		end
	end
	if pane == nil then
		cx:toast("error", "Could not open Watch for " .. addr, line)
		return
	end
	if agent then
		local info = cx.session:pane(pane)
		if info and info.tab then
			local tab_id = info.tab :: number
			cx.layout:name_tab(tab_id, "Watch " .. addr)
			pcall(function() cx.layout:color_tab(tab_id, "blue") end)
		end
	end
end

local function on_popup_event(ev: { key: string, ev: string, value: string, [string]: any }, cx: WindowCx)
	local act = if type(ev) == "table" and type(ev.ev) == "string" then ev.ev else ""
	local val = if type(ev) == "table" and type(ev.value) == "string" then ev.value else ""
	if act == "close" then
		close_popup(true)
	elseif act == "open-console" then
		close_popup(true)
		open_herd(cx)
	elseif act == "start-agent" then
		close_popup(true)
		open_herd(cx, "start_agent")
	elseif act == "refresh" then
		fetch_popup_snapshot(cx, "popup_refresh")
	elseif act == "watch" then
		if val == "" then
			return
		end
		local addr = val
		local is_agent = popup_term_is_agent(addr)
		send_popup_host(cx, { op = "popup_watch", address = addr }, function(res: any, err: string?, wcx: WindowCx?)
			local acx = wcx or cx
			if err ~= nil or type(res) ~= "table" or res.ok ~= true then
				local why = err or (if type(res) == "table" and type(res.error) == "string" then res.error else nil)
				acx:toast("error", "Could not open Watch for " .. addr, why)
				return
			end
			if res.delegated == true then
				wake_requests(nil, acx)
			else
				local binary = if type(res.hc) == "string" and res.hc ~= "" then res.hc else (common.HC[1] or "hc")
				open_standalone_watch(acx, addr, binary, is_agent)
			end
			close_popup(true)
		end)
	elseif act == "interrupt" then
		if val == "" then
			return
		end
		local addr = val
		local gen = popup_gen
		send_popup_host(cx, { op = "popup_interrupt", address = addr }, function(res: any, err: string?, wcx: WindowCx?)
			local acx = wcx or cx
			if err ~= nil or type(res) ~= "table" or res.ok ~= true then
				local why = err or (if type(res) == "table" and type(res.error) == "string" then res.error else "Interrupt failed.")
				acx:toast("error", "Could not interrupt " .. addr, why)
			else
				acx:toast("success", "Interrupted " .. addr, nil)
			end
			if popup_open and gen == popup_gen then
				fetch_popup_snapshot(acx, "popup_refresh")
			end
		end)
	end
end

local function toggle_popup(cx: WindowCx)
	local hosts: any = cx.hosts
	local can_send = (type(hosts) == "table" or type(hosts) == "userdata") and type(hosts.send) == "function"
	if not has_popup_ui() or not can_send then
		open_herd(cx)
		return
	end
	if popup_open then
		close_popup(true)
		return
	end
	popup_open = true
	popup_gen += 1
	popup_inflight = false
	local model = initial_popup_model()
	popup_model = model
	local ok = pcall(function()
		((tern :: any).ui).mount(POPUP_MOUNT_ID, {
			ui = "popup",
			slot = "statusbar.popover",
			model = model,
			event = on_popup_event,
			closed = function(_reason: any, _err: string?, _wcx: WindowCx)
				close_popup(false)
			end,
		})
	end)
	if not ok then
		close_popup(false)
		open_herd(cx)
		return
	end
	fetch_popup_snapshot(cx, "popup_snapshot")
	schedule_popup_poll()
end

tern.command({
	id = "toggle_popup",
	title = "Toggle Herd popup",
	icon = "users",
	run = toggle_popup,
})

tern.on("unload", function()
	close_popup(false)
end)