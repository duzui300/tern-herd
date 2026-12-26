--!strict

type PopupConfirmOpts = {
	title: string,
	message: string?,
	confirm: string,
	cancel: string?,
	destructive: boolean?,
	default: ("confirm" | "cancel")?,
}

type PopupUI = {
	el: (key: string, parent: string, tag: string) -> (),
	text: (key: string, value: string) -> (),
	attr: (key: string, name: string, value: string) -> (),
	classes: (key: string, classes: string) -> (),
	bind: (key: string, event: string) -> (),
	shortcut: (key: string, chord: string, action: string?, opts: { label: string?, category: string? }?) -> (),
	confirm: (key: string, opts: PopupConfirmOpts) -> (),
	send: (key: string, event: string, value: string) -> (),
	remove: (key: string) -> (),
}

type PopupEvent = {
	key: string,
	ev: string,
	value: string,
	target: string?,
}

type PopupCounts = {
	all: number?,
	working: number?,
	blocked: number?,
	errors: number?,
	idle: number?,
}

type PopupTerm = {
	address: string,
	label: string?,
	agent: string?,
	status: string?,
	tone: string?,
	desc: string?,
	cwd: string?,
	turn: number?,
	canStop: boolean?,
}

type PopupModel = {
	loading: boolean?,
	run: string?,
	unread: number?,
	counts: PopupCounts?,
	terms: { PopupTerm }?,
	error: string?,
}

type FilterId = "all" | "attention" | "idle"

type RowAction = {
	act: "watch" | "stop",
	address: string,
	label: string,
}

local current_filter: FilterId = "all"
local last_model: PopupModel? = nil
local last_list_fp: string? = nil
local list_epoch = 0
local has_list_inner = false
local row_actions: { [string]: RowAction } = {}
local pending_stop: { address: string, label: string }? = nil

local function is_attention(status: string): boolean
	return status == "working" or status == "blocked" or status == "error"
end

local function is_idle(status: string): boolean
	return status == "done" or status == "idle" or status == "finished"
end

local function matches_filter(filter: FilterId, t: PopupTerm): boolean
	local s = t.status or "running"
	if filter == "attention" then
		return is_attention(s)
	elseif filter == "idle" then
		return is_idle(s)
	end
	return true
end

local function safe_num(v: any): number
	return if type(v) == "number" then v else 0
end

local function safe_str(v: any): string
	return if type(v) == "string" then v else ""
end

local function compute_list_fp(
	model: PopupModel,
	filter: FilterId,
	filtered: { PopupTerm },
	total_terms: number
): string
	local parts: { string } = {
		filter,
		if model.loading == true then "L1" else "L0",
		safe_str(model.error),
		tostring(total_terms),
	}
	for _, t in filtered do
		table.insert(parts, table.concat({
			safe_str(t.address),
			safe_str(t.label),
			safe_str(t.agent),
			safe_str(t.status),
			safe_str(t.tone),
			safe_str(t.desc),
			safe_str(t.cwd),
			if type(t.turn) == "number" then tostring(t.turn) else "",
			if t.canStop == true then "1" else "0",
		}, "\31"))
	end
	return table.concat(parts, "\30")
end

local function set_pill(ui: PopupUI, key: string, count: number, label: string, tone: string)
	ui.text(key, tostring(count) .. " " .. label)
	ui.attr(key, "data-tone", tone)
	ui.classes(key, if count > 0 then "hd-pill" else "hd-pill is-zero")
end

local function render_list(ui: PopupUI, model: PopupModel)
	local terms: { PopupTerm } = if type(model.terms) == "table" then model.terms else {}
	local filtered: { PopupTerm } = {}
	for _, t in terms do
		if type(t) == "table" and type(t.address) == "string" and matches_filter(current_filter, t) then
			table.insert(filtered, t)
		end
	end

	local fp = compute_list_fp(model, current_filter, filtered, #terms)
	if fp == last_list_fp then
		return
	end
	last_list_fp = fp

	if has_list_inner then
		ui.remove("list_inner")
		has_list_inner = false
	end
	row_actions = {}
	list_epoch += 1
	local prefix = "e" .. tostring(list_epoch) .. "_"

	ui.el("list_inner", "list", "div")
	ui.classes("list_inner", "hd-list-inner")
	has_list_inner = true

	local err_text = safe_str(model.error)
	if model.loading == true and #terms == 0 then
		local k = prefix .. "state"
		ui.el(k, "list_inner", "div")
		ui.classes(k, "hd-state")
		ui.el(k .. "_t", k, "div")
		ui.classes(k .. "_t", "hd-state-title")
		ui.text(k .. "_t", "Loading Herd terminals…")
		ui.el(k .. "_s", k, "div")
		ui.classes(k .. "_s", "hd-state-sub")
		ui.text(k .. "_s", "Querying herdr-core status.")
		return
	end

	if err_text ~= "" and #terms == 0 then
		local k = prefix .. "err"
		ui.el(k, "list_inner", "div")
		ui.classes(k, "hd-state is-error")
		ui.el(k .. "_t", k, "div")
		ui.classes(k .. "_t", "hd-state-title")
		ui.text(k .. "_t", "Could not load Herd terminals")
		ui.el(k .. "_s", k, "div")
		ui.classes(k .. "_s", "hd-state-sub")
		ui.text(k .. "_s", err_text)
		return
	end

	if #terms == 0 then
		local k = prefix .. "empty"
		ui.el(k, "list_inner", "div")
		ui.classes(k, "hd-state")
		ui.el(k .. "_t", k, "div")
		ui.classes(k .. "_t", "hd-state-title")
		ui.text(k .. "_t", "No active hc terminals")
		ui.el(k .. "_s", k, "div")
		ui.classes(k .. "_s", "hd-state-sub")
		ui.text(k .. "_s", "Click Start to launch an agent, or Console for full view.")
		return
	end

	if #filtered == 0 then
		local k = prefix .. "fempty"
		ui.el(k, "list_inner", "div")
		ui.classes(k, "hd-state")
		ui.el(k .. "_t", k, "div")
		ui.classes(k .. "_t", "hd-state-title")
		ui.text(k .. "_t", if current_filter == "attention" then "Nothing needs attention" else "No idle terminals")
		ui.el(k .. "_s", k, "div")
		ui.classes(k .. "_s", "hd-state-sub")
		ui.text(k .. "_s", "Switch to All to see every listed terminal.")
		return
	end

	for i, t in filtered do
		local rk = prefix .. "r" .. tostring(i)
		local addr = t.address
		local label = if type(t.label) == "string" and t.label ~= "" then t.label else addr
		local agent = safe_str(t.agent)
		local status = if type(t.status) == "string" and t.status ~= "" then t.status else "running"
		local tone = if type(t.tone) == "string" and t.tone ~= "" then t.tone else "muted"
		local desc = safe_str(t.desc)
		local cwd = safe_str(t.cwd)
		local can_stop = t.canStop == true

		ui.el(rk, "list_inner", "div")
		ui.classes(rk, "hd-row")
		ui.attr(rk, "data-tone", tone)
		if cwd ~= "" then
			ui.attr(rk, "title", cwd)
		end

		local dot = rk .. "_dot"
		ui.el(dot, rk, "span")
		ui.classes(dot, "hd-dot")
		ui.attr(dot, "data-tone", tone)

		local info = rk .. "_info"
		ui.el(info, rk, "div")
		ui.classes(info, "hd-info")

		local top = rk .. "_top"
		ui.el(top, info, "div")
		ui.classes(top, "hd-top")

		local name_el = rk .. "_name"
		ui.el(name_el, top, "span")
		ui.classes(name_el, "hd-name")
		ui.text(name_el, label)

		if label ~= addr then
			local addr_el = rk .. "_addr"
			ui.el(addr_el, top, "span")
			ui.classes(addr_el, "hd-addr")
			ui.text(addr_el, addr)
		end

		if agent ~= "" then
			local agent_el = rk .. "_agent"
			ui.el(agent_el, top, "span")
			ui.classes(agent_el, "hd-chip")
			ui.text(agent_el, agent)
		end

		if type(t.turn) == "number" then
			local turn_el = rk .. "_turn"
			ui.el(turn_el, top, "span")
			ui.classes(turn_el, "hd-turn")
			ui.text(turn_el, "T" .. tostring(t.turn))
		end

		local sub = rk .. "_sub"
		ui.el(sub, info, "div")
		ui.classes(sub, "hd-sub")

		local st_el = rk .. "_st"
		ui.el(st_el, sub, "span")
		ui.classes(st_el, "hd-status")
		ui.attr(st_el, "data-tone", tone)
		ui.text(st_el, status)

		local detail_text = if desc ~= "" then desc else cwd
		if detail_text ~= "" then
			local desc_el = rk .. "_desc"
			ui.el(desc_el, sub, "span")
			ui.classes(desc_el, "hd-desc")
			ui.text(desc_el, " · " .. detail_text)
		end

		local acts = rk .. "_acts"
		ui.el(acts, rk, "div")
		ui.classes(acts, "hd-acts")

		local watch_key = rk .. "_watch"
		ui.el(watch_key, acts, "button")
		ui.classes(watch_key, "hd-btn hd-btn-row")
		ui.attr(watch_key, "type", "button")
		ui.attr(watch_key, "title", "Open read-only Watch viewer for " .. label)
		ui.text(watch_key, "Watch")
		ui.bind(watch_key, "click")
		row_actions[watch_key] = { act = "watch", address = addr, label = label }

		if can_stop then
			local stop_key = rk .. "_stop"
			ui.el(stop_key, acts, "button")
			ui.classes(stop_key, "hd-btn hd-btn-row hd-btn-danger")
			ui.attr(stop_key, "type", "button")
			ui.attr(stop_key, "title", "Interrupt " .. label .. " (asks to confirm)")
			ui.text(stop_key, "Stop")
			ui.bind(stop_key, "click")
			row_actions[stop_key] = { act = "stop", address = addr, label = label }
		end
	end
end

local function render(ui: PopupUI, model: PopupModel)
	last_model = model
	local run = safe_str(model.run)
	if run ~= "" then
		ui.text("scope", "[" .. run .. "]")
		ui.classes("scope", "hd-scope")
	else
		ui.text("scope", "")
		ui.classes("scope", "hd-scope is-hidden")
	end

	local unread = safe_num(model.unread)
	if unread > 0 then
		ui.text("unread", tostring(unread) .. " unread")
		ui.classes("unread", "hd-unread")
	else
		ui.text("unread", "")
		ui.classes("unread", "hd-unread is-hidden")
	end

	local counts: PopupCounts = if type(model.counts) == "table" then model.counts else {}
	local working = safe_num(counts.working)
	local blocked = safe_num(counts.blocked)
	local errors = safe_num(counts.errors)
	local idle = safe_num(counts.idle)

	set_pill(ui, "pill_working", working, "working", "accent")
	set_pill(ui, "pill_blocked", blocked, "blocked", "warn")
	set_pill(ui, "pill_error", errors, "error", "error")
	set_pill(ui, "pill_idle", idle, "idle", "muted")

	local terms: { PopupTerm } = if type(model.terms) == "table" then model.terms else {}
	local n_all = #terms
	local n_att = 0
	local n_idle = 0
	for _, t in terms do
		if type(t) == "table" then
			local s = safe_str(t.status)
			if is_attention(s) then
				n_att += 1
			elseif is_idle(s) then
				n_idle += 1
			end
		end
	end

	ui.text("tab_all", "All (" .. tostring(n_all) .. ")")
	ui.text("tab_attention", "Attention (" .. tostring(n_att) .. ")")
	ui.text("tab_idle", "Idle (" .. tostring(n_idle) .. ")")

	ui.attr("tab_all", "data-active", if current_filter == "all" then "true" else "false")
	ui.attr("tab_attention", "data-active", if current_filter == "attention" then "true" else "false")
	ui.attr("tab_idle", "data-active", if current_filter == "idle" then "true" else "false")

	local err_text = safe_str(model.error)
	if err_text ~= "" and n_all > 0 then
		ui.text("banner", err_text)
		ui.classes("banner", "hd-banner")
	else
		ui.text("banner", "")
		ui.classes("banner", "hd-banner is-hidden")
	end

	render_list(ui, model)
end

local function make_button(ui: PopupUI, key: string, parent: string, label: string, cls: string, title: string)
	ui.el(key, parent, "button")
	ui.classes(key, cls)
	ui.attr(key, "type", "button")
	ui.attr(key, "title", title)
	ui.text(key, label)
	ui.bind(key, "click")
end

return {
	mount = function(ui: PopupUI, model: PopupModel)
		current_filter = "all"
		last_list_fp = nil
		has_list_inner = false
		row_actions = {}
		pending_stop = nil

		ui.el("pop", "", "div")
		ui.classes("pop", "hd-pop")
		ui.shortcut("pop", "escape", "close")

		ui.el("head", "pop", "div")
		ui.classes("head", "hd-head")

		ui.el("head_left", "head", "div")
		ui.classes("head_left", "hd-head-left")

		ui.el("title", "head_left", "span")
		ui.classes("title", "hd-title")
		ui.text("title", "Herd")

		ui.el("scope", "head_left", "span")
		ui.classes("scope", "hd-scope is-hidden")

		ui.el("unread", "head_left", "span")
		ui.classes("unread", "hd-unread is-hidden")

		ui.el("head_actions", "head", "div")
		ui.classes("head_actions", "hd-head-actions")

		make_button(ui, "btn_refresh", "head_actions", "Refresh", "hd-btn", "Refresh terminal list now")
		make_button(ui, "btn_start", "head_actions", "Start", "hd-btn hd-btn-accent", "Start a new Herd agent")
		make_button(ui, "btn_console", "head_actions", "Console", "hd-btn", "Open or focus the full Herd console")
		make_button(ui, "btn_close", "head_actions", "Close", "hd-btn hd-btn-quiet", "Close popup")

		ui.el("pills", "pop", "div")
		ui.classes("pills", "hd-pills")
		for _, id in { "pill_working", "pill_blocked", "pill_error", "pill_idle" } do
			ui.el(id, "pills", "span")
			ui.classes(id, "hd-pill is-zero")
		end

		ui.el("tabs", "pop", "div")
		ui.classes("tabs", "hd-tabs")
		make_button(ui, "tab_all", "tabs", "All (0)", "hd-tab", "Show all terminals")
		make_button(ui, "tab_attention", "tabs", "Attention (0)", "hd-tab", "Show working, blocked, and errored terminals")
		make_button(ui, "tab_idle", "tabs", "Idle (0)", "hd-tab", "Show done, idle, and finished terminals")

		ui.el("banner", "pop", "div")
		ui.classes("banner", "hd-banner is-hidden")

		ui.el("list", "pop", "div")
		ui.classes("list", "hd-list")

		render(ui, if type(model) == "table" then model else {})
	end,

	update = function(ui: PopupUI, model: PopupModel)
		render(ui, if type(model) == "table" then model else {})
	end,

	event = function(ui: PopupUI, ev: PopupEvent)
		if ev.ev == "shortcut" and ev.value == "close" then
			ui.send("pop", "close", "")
			return
		end

		if ev.ev == "confirm" and ev.key == "pop" then
			local target = pending_stop
			pending_stop = nil
			if ev.value == "confirm" and target ~= nil then
				ui.send("pop", "interrupt", target.address)
			end
			return
		end

		if ev.ev ~= "click" then
			return
		end

		if ev.key == "btn_close" then
			ui.send(ev.key, "close", "")
		elseif ev.key == "btn_console" then
			ui.send(ev.key, "open-console", "")
		elseif ev.key == "btn_start" then
			ui.send(ev.key, "start-agent", "")
		elseif ev.key == "btn_refresh" then
			ui.send(ev.key, "refresh", "")
		elseif ev.key == "tab_all" or ev.key == "tab_attention" or ev.key == "tab_idle" then
			local next_filter: FilterId = if ev.key == "tab_attention" then "attention"
				elseif ev.key == "tab_idle" then "idle"
				else "all"
			if next_filter ~= current_filter then
				current_filter = next_filter
				last_list_fp = nil
				if last_model then
					render(ui, last_model)
				end
			end
		else
			local act = row_actions[ev.key]
			if act == nil then
				return
			end
			if act.act == "watch" then
				ui.send(ev.key, "watch", act.address)
			elseif act.act == "stop" then
				local display = if act.label ~= act.address
					then act.label .. " (" .. act.address .. ")"
					else act.address
				pending_stop = { address = act.address, label = act.label }
				ui.confirm("pop", {
					title = "Interrupt terminal?",
					message = "Send Ctrl+C to " .. display .. "? The current turn will stop.",
					confirm = "Stop",
					cancel = "Cancel",
					destructive = true,
					default = "cancel",
				})
			end
		end
	end,

	unmount = function(_ui: PopupUI)
		current_filter = "all"
		last_model = nil
		last_list_fp = nil
		has_list_inner = false
		row_actions = {}
		pending_stop = nil
	end,
}
