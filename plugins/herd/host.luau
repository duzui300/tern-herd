--!strict
-- The `herd` block: herdr-core's terminals and agents (`hc ls --json --all`) as
-- one page: a head row, run stats, filter tabs (All, Needs you, Working, Done),
-- the terminal tree, and the selected terminal's card beside it (or above it
-- in a narrow pane), refreshed every two seconds.

local common = require("./common")
local activity = require("./activity")
local artifacts = require("./artifacts")
local hc = require("./hc")
local tree = require("./tree")
local ui = tern.ui

local POLL_MS = 2000
local LS_TIMEOUT_MS = 10 * 1000
local GET_TIMEOUT_MS = 10 * 1000
local READ_TIMEOUT_MS = 30 * 1000
local ACT_TIMEOUT_MS = 60 * 1000
local START_TIMEOUT_MS = 30 * 1000
local TEMPLATES_TIMEOUT_MS = 3 * 1000
local READ_LINES = 40
local LOG_DEPTHS = { 40, 120, 300 }
local LOG_TAIL_MS = 1500
local SEARCH_MAX_CHARS = 64
local WIDGET_SERIES_MAX = 60
local WIDGET_CARD_MAX = 12
local NOTICE_S = 20
local DETAIL_DEBOUNCE_MS = 200
local DETAIL_MAX_AGE_MS = 10 * 1000
local ARTIFACT_MAX_AGE_MS = 30 * 1000

local CARD_CH = 48
local CARD_MIN_CH = 40
local PAGE_PAD = 6
local LEAF_MAX = 24
local NARROW_COLS = 72
local NAME_MAX = 36
local NAME_MIN = 12
local WHERE_MAX = 24

local CARD_INSET_CH = 6
local KV_KEY_CH = 9
local KV_GAP_CH = 2

local ROW_LINES = 4 / 3
local MIN_TABLE_ROWS = 4
local CARD_FIXED_H = 12
local MIN_LOG_LINES = 6

local FILTERS = { "all", "needs", "working", "done" }
local FILTER_LABEL: { [string]: string } = {
	all = "All",
	needs = "Needs you",
	working = "Working",
	done = "Done",
}

-- Inbox keys are deliberately limited to visible controls and needs navigation.
local INBOX_KEYS: { [string]: boolean } = {
	v = true, r = true, m = true, u = true, h = true, n = true,
	["]"] = true, ["["] = true, escape = true,
}

type Term = common.Term
type Row = tree.Row
type Counts = tree.Counts
type Layout = tree.Layout
type Machine = hc.Machine
type Problem = hc.Problem
type Info = hc.Info

type Seen = { status: string, since: number? }
type Detail = { info: Info?, error: string?, loading: boolean, at: number? }

type ArtifactState = {
	address: string?, cwd: string?, epoch: number,
	specs: { artifacts.Spec }, signature: string, matches: { artifacts.Match },
	loading: boolean, waiting: boolean, error: string?, at: number?,
}

type Logs = {
	address: string,
	label: string,
	text: string?,
	error: string?,
	loading: boolean,
	at: number?,
}

type Notice = { text: string, tone: string, at: number }

type State = {
	cx: BlockCx,
	run: string?,
	scopes: { string },
	terms: { Term }?,
	observed: { Term }?,
	by_addr: { [string]: Term },
	kids: { [string]: { string } },
	rows: { Row },
	cursor: string?,
	index: number,
	hidden: number,
	machines: { Machine },
	remotes: number,
	loading: boolean,
	manual: boolean?,
	pending_refresh: boolean,
	pending_manual: boolean,
	gen: number,
	scope_epoch: number,
	fetched: number?,
	last_stdout: string?,
	last_age_render: number,
	problem: Problem?,
	timer: TimerHandle?,
	filter: string,
	subtree: string?,
	sort: common.SortMode,
	search: string,
	searching: boolean,
	collapsed: { [string]: boolean },
	finished: boolean,
	muted: boolean,
	seen: { [string]: Seen },
	inbox: boolean,
	activity: { activity.Event },
	unread: number,
	clear_armed: boolean?,
	activity_problem: string?,
	details: { [string]: Detail },
	detail_timer: TimerHandle?,
	detail_busy: boolean,
	pending_detail: string?,
	pending_detail_force: boolean?,
	artifact_specs: { artifacts.Spec },
	artifact_config_sig: string,
	artifact: ArtifactState,
	viewer: { state: common.ViewerState, pane: number? },
	viewer_owner: string?,
	viewer_until: number,
	artifact_timer: TimerHandle?,
	artifact_busy: boolean,
	artifact_pending: boolean,
	read_busy: boolean,
	act_busy: boolean,
	start_busy: boolean,
	scope_busy: boolean,
	prune_busy: boolean,
	prune_serial: number,
	templates_busy: boolean,
	templates_cache: { common.TemplateOption }?,
	pending_read: string?,
	pending_next: number?,
	log_lines: number,
	log_tail: boolean,
	log_tail_timer: TimerHandle?,
	logs: Logs?,
	notice: Notice?,
	last_block_status: string?,
	requests: { common.WindowRequest },
	request_timers: { [string]: TimerHandle },
}

-- A pane id survives a block restart; the state object identifies this run.
local running: { [number]: State } = {}
local schedule_artifacts: (State, boolean?) -> ()
local sync_widget: () -> ()
local request_serial = 0
local widget_series: { number } = {}
local widget_series_seq = 0
local widget_row_map: { [string]: string } = {}
local last_widget_fp: string? = nil

local ACTION_COPY: { [string]: { pending: string, done: string } } = {
	send = { pending = "Sending to ", done = "Sent to " },
	keys = { pending = "Sending keys to ", done = "Sent keys to " },
	interrupt = { pending = "Interrupting ", done = "Interrupted " },
	kill = { pending = "Killing ", done = "Killed " },
	rm = { pending = "Removing ", done = "Removed " },
	label = { pending = "Updating labels on ", done = "Updated labels on " },
}

local ROW_MENU_ACTIONS: { [string]: string } = {
	["Watch"] = "watch",
	["Attach"] = "attach",
	["Logs"] = "logs",
	["Send…"] = "send",
	["Send keys…"] = "keys",
	["Label…"] = "label",
	["Copy address"] = "copy_address",
	["Copy worktree"] = "copy_cwd",
	["Worktree"] = "worktree",
	["Start agent here…"] = "start_agent_here",
	["Toggle collapse"] = "toggle_collapse",
	["Focus subtree"] = "focus",
	["Ask Carly"] = "ask_carly",
	["Interrupt…"] = "interrupt",
	["Kill…"] = "kill",
	["Remove"] = "rm",
}

local function valid_sort(v: any): common.SortMode
	if v == "tree" or v == "urgency" or v == "turns" or v == "name" then
		return v
	end
	return "tree"
end

local function valid_log_lines(v: any): number
	if v == 40 or v == 120 or v == 300 then
		return v
	end
	return READ_LINES
end

local function stop_log_tail(state: State)
	state.log_tail = false
	if state.log_tail_timer then
		state.log_tail_timer:cancel()
		state.log_tail_timer = nil
	end
	if state.notice and state.notice.text == "Live-tailing logs every 1.5s." then
		state.notice = nil
	end
end

local function str(v: any): string?
	return if type(v) == "string" and v ~= "" then v else nil
end

local function recent_scopes(): { string }
	local out: { string } = {}
	local ok, saved = pcall(tern.kv.get, common.KV_SCOPES)
	if ok and type(saved) == "table" then
		for _, value in saved do
			local run = common.scope(value)
			if run and not table.find(out, run) and #out < 12 then table.insert(out, run) end
		end
	end
	return out
end

local function remember_scope(run: string?)
	if not run then return end
	local scopes = recent_scopes()
	local index = table.find(scopes, run)
	if index then table.remove(scopes, index) end
	table.insert(scopes, 1, run)
	while #scopes > 12 do table.remove(scopes) end
	pcall(tern.kv.set, common.KV_SCOPES, scopes)
end

local function cancel_request_timer(state: State, id: string)
	local handle = state.request_timers[id]
	if handle then
		handle:cancel()
		state.request_timers[id] = nil
	end
end

local function cancel_all_request_timers(state: State)
	for id, handle in state.request_timers do
		handle:cancel()
		state.request_timers[id] = nil
	end
end

local function retire(state: State)
	if running[state.cx.pane] == state then
		running[state.cx.pane] = nil
	end
	if state.timer then
		state.timer:cancel()
		state.timer = nil
	end
	if state.detail_timer then
		state.detail_timer:cancel()
		state.detail_timer = nil
	end
	if state.artifact_timer then
		state.artifact_timer:cancel()
		state.artifact_timer = nil
	end
	stop_log_tail(state)
	cancel_all_request_timers(state)
	-- Pending processes may still call back; they check `alive` first.
	state.loading = false
	state.manual = nil
	state.pending_refresh = false
	state.pending_manual = false
	state.pending_detail = nil
	state.pending_detail_force = nil
	state.prune_busy = false
	state.prune_serial += 1
	state.templates_busy = false
	state.searching = false
	state.collapsed = {}
	state.terms = nil
	state.rows = {}
	state.details = {}
	state.logs = nil
	sync_widget()
end

-- This run, not just its pane: a restart reuses the pane id. Blocks have no
-- close hook, so callbacks retire a pane that disappeared.
local function alive(state: State): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	retire(state)
	return false
end

-- Replace the selected-only result so pending callbacks check an exact epoch.
local function invalidate_artifacts(state: State, configured: { artifacts.Spec }?, signature: string?)
	if state.artifact_timer then state.artifact_timer:cancel(); state.artifact_timer = nil end
	local previous = state.artifact
	local specs = configured or state.artifact_specs
	local sig = signature or (if configured then artifacts.signature(specs) else state.artifact_config_sig)
	state.artifact = {
		address = state.cursor, cwd = nil, epoch = previous.epoch + 1,
		specs = specs, signature = sig,
		matches = {}, loading = false, waiting = false,
	}
	state.viewer = { state = "none" }
	for i = #state.requests, 1, -1 do
		local req = state.requests[i]
		if req.verb == "artifact_check" or req.verb == "artifact_open" then
			cancel_request_timer(state, req.id)
			table.remove(state.requests, i)
		end
	end
end

local function first_lines(text: string, n: number): string
	local out = {}
	for line in string.gmatch(text, "[^\n]+") do
		table.insert(out, line)
		if #out == n then
			break
		end
	end
	return table.concat(out, "\n")
end

local function last_lines(text: string, n: number): string
	local lines = string.split(text, "\n")
	while #lines > 0 and string.match(lines[#lines], "^%s*$") do
		table.remove(lines)
	end
	local from = math.max(1, #lines - n + 1)
	while from < #lines and string.match(lines[from], "^%s*$") do
		from += 1
	end
	return table.concat(lines, "\n", from, #lines)
end

local tilde = common.tilde
local leaf = common.leaf
local status_of = tree.status_of

local function width(s: string): number
	return utf8.len(s) or #s
end

local function short_leaf(cwd: string): string
	return common.utf8_truncate_middle(leaf(cwd), LEAF_MAX)
end

local function dur(s: number): string
	local n = math.max(0, math.floor(s))
	if n < 60 then
		return n .. "s"
	elseif n < 3600 then
		return n // 60 .. "m"
	elseif n < 86400 then
		local m = (n % 3600) // 60
		return n // 3600 .. "h" .. (if m > 0 then " " .. m .. "m" else "")
	end
	return n // 86400 .. "d"
end

local function ago(t: number): string
	return dur(os.time() - t) .. " ago"
end

local function set_notice(state: State, text: string, tone: string)
	state.notice = { text = text, tone = tone, at = os.time() }
end

local function label_of(t: Term): string
	return if t.name then t.name .. " (" .. t.address .. ")" else t.address
end

local function short_of(t: Term): string
	return t.name or t.address
end

local function is_remote(address: string): boolean
	return string.find(address, "/", 1, true) ~= nil
end

local function interruptible(t: Term): boolean
	local s = status_of(t)
	return t.state == "live" and s ~= "done" and s ~= "idle"
end

-- Ledger reads/writes happen in callbacks, never in view/title formatters.
-- Every console caches its own scope's history; pass `skip` when the caller
-- will render that state once at the end of its own callback.
local function sync_activity(skip: State?)
	local scopes = recent_scopes()
	for _, state in running do
		if alive(state) then
			state.scopes = scopes
			state.activity = activity.list(state.run)
			state.unread = activity.unread(state.run)
			state.activity_problem = activity.status()
			if state ~= skip then
				state.cx:render()
			end
		end
	end
	sync_widget()
end

local function fetch_detail(state: State, address: string, force: boolean?)
	if state.detail_busy then
		state.pending_detail = address
		if force then
			state.pending_detail_force = true
		end
		return
	end
	local d = state.details[address]
	if d and (d.loading or (not force and d.at and tern.now() - (d.at :: number) < DETAIL_MAX_AGE_MS)) then
		return
	end
	local entry: Detail = d or { info = nil, error = nil, loading = false, at = nil }
	entry.loading = true
	state.detail_busy = true
	state.details[address] = entry
	local spawn_error = hc.run(hc.get_args(address), GET_TIMEOUT_MS, function(result)
		if not alive(state) then return end
		state.detail_busy = false
		local pending = state.pending_detail
		local pending_force = state.pending_detail_force
		state.pending_detail = nil
		state.pending_detail_force = nil
		if state.details[address] ~= entry then
			local next_addr = pending or state.cursor
			if next_addr and state.by_addr[next_addr] then
				fetch_detail(state, next_addr, pending_force)
			end
			return
		end
		entry.loading = false
		entry.at = tern.now()
		if result.status == 0 then
			local info, parse_err = hc.parse_info(result.stdout)
			if info then
				entry.info = info
				remember_scope(info.run)
				if info.run then
					activity.note_run(address, info.run)
					sync_activity(state)
				end
				entry.error = nil
			else
				entry.error = parse_err or "hc get printed something other than a terminal."
			end
		else
			entry.error = hc.failure(result, "hc get", GET_TIMEOUT_MS).text
		end
		state.last_age_render = os.time()
		state.cx:render()
		sync_widget()
		local next_addr: string? = if pending and (pending ~= address or pending_force) then pending
			elseif state.cursor and state.cursor ~= address then state.cursor
			else nil
		if next_addr and state.by_addr[next_addr] then
			fetch_detail(state, next_addr, pending_force)
		end
	end)
	if spawn_error then
		state.detail_busy = false
		state.pending_detail = nil
		state.pending_detail_force = nil
		entry.loading = false
		entry.at = tern.now()
		entry.error = "Tern could not start hc: " .. spawn_error
		state.cx:render()
	end
end

-- Fetches the selected terminal's card 200 ms after the selection last
-- moved, so holding ↓ starts no process per row.
local function schedule_detail(state: State)
	if state.detail_timer then
		state.detail_timer:cancel()
		state.detail_timer = nil
	end
	local address = state.cursor
	if address == nil then
		return
	end
	state.detail_timer = tern.timer(DETAIL_DEBOUNCE_MS, function()
		if not alive(state) then
			return
		end
		state.detail_timer = nil
		if state.cursor == address then
			fetch_detail(state, address)
			state.cx:render()
		end
	end)
end

local function set_cursor(state: State, address: string?, index: number)
	local before = state.cursor
	state.cursor = address
	state.index = index
	if address ~= before then
		schedule_detail(state)
		schedule_artifacts(state, true)
	end
end

local function expand_ancestors(state: State, address: string)
	local visited: { [string]: boolean } = {}
	local cur: string? = address
	while cur and not visited[cur] do
		visited[cur] = true
		local term = state.by_addr[cur]
		if not term then break end
		local parent = term.parent
		if parent and parent ~= cur then
			state.collapsed[parent] = nil
		end
		cur = parent
	end
end

local function rebuild(state: State)
	local terms: { Term } = state.terms or {}
	state.rows = tree.build_rows(terms, state.by_addr, state.kids, {
		filter = state.filter,
		subtree = state.subtree,
		search = if state.search ~= "" then state.search else nil,
		sort = state.sort,
		collapsed = if state.sort == "tree" then state.collapsed else nil,
	})
	for i, r in state.rows do
		if r.term.address == state.cursor then
			state.index = i
			return
		end
	end
	local n = #state.rows
	local i = math.clamp(state.index, 1, math.max(1, n))
	local row = state.rows[i]
	set_cursor(state, if row then row.term.address else nil, if row then i else 0)
end

-- Navigate the complete current-scope tree, not a filtered or focused view.
-- Opening a console queues only the latest direction for its normal first list.
local function next_needs(state: State, step: number): boolean
	local terms = state.terms
	if terms == nil then
		state.pending_next = step
		set_notice(state, if state.problem
			then "No current list is available; navigation will wait for the next successful refresh."
			else "Waiting for the first list; will select the " .. (if step == 1 then "next" else "previous") .. " terminal that needs you.", "muted")
		return false
	end
	local fetched = state.fetched
	local stale = state.problem ~= nil or (fetched ~= nil and os.time() - fetched > 2 * POLL_MS / 1000)
	local target = tree.next_needs(terms, state.by_addr, state.kids, state.cursor, step)
	if target then
		state.inbox = false
		state.subtree = nil
		state.search = ""
		state.searching = false
		state.filter = "needs"
		expand_ancestors(state, target.address)
		set_cursor(state, target.address, 1)
		rebuild(state)
		set_notice(state, "Selected " .. label_of(target) .. (if stale
			then " from the cached list; it may be out of date."
			else " — needs you."), if stale then "warning" else "info")
		return true
	end
	set_notice(state, "No blocked or errored terminals in this scope" .. (if stale
		then " in the cached list; it may be out of date." else "."), if stale then "warning" else "info")
	return false
end

-- Only newly added ledger events toast, once globally even when several
-- consoles observe the same transition.
local function announce(events: { activity.Event })
	for _, event in events do
		local recipient: State? = nil
		local terminal: Term? = nil
		for _, candidate in running do
			if not candidate.muted and alive(candidate) then
				local relevant = candidate.run == nil or table.find(event.runs, candidate.run :: string) ~= nil
				local observed: { Term } = candidate.observed or {}
				for _, t in observed do
					if t.address == event.address then
						terminal = t
						relevant = true
						break
					end
				end
				if relevant and (recipient == nil or candidate.cx.pane < recipient.cx.pane) then
					recipient = candidate
				end
			end
		end
		if recipient == nil then continue end
		local name = event.name or event.address
		local to = event.status
		local level: ToastLevel = "info"
		local text = name .. " is " .. to
		if to == "blocked" then
			text = name .. " is blocked"
		elseif to == "error" then
			level, text = "error", name .. " reported an error"
		elseif to == "finished" then
			local code = event.exit_code
			level = if code == nil or code == 0 then "success" else "error"
			text = name .. " finished" .. (if code then " (exit " .. code .. ")" else "")
		elseif to == "done" then
			level = "success"
		end
		recipient.cx:toast(level, text, if terminal and terminal.cwd ~= "" then tilde(terminal.cwd) else nil)
	end
end

local function sync_block_status(state: State)
	local c = tree.counts(state.terms)
	local block_state: BlockState
	local opts: BlockStatus? = nil
	local fp: string
	if c.errors > 0 then
		block_state = "error"
		opts = { msg = c.errors .. " error" }
		fp = "error:" .. c.errors
	elseif c.blocked > 0 then
		block_state = "blocked"
		opts = { msg = c.blocked .. " blocked", kind = "question" }
		fp = "blocked:" .. c.blocked
	elseif c.working > 0 then
		block_state = "working"
		opts = { msg = c.working .. " working" }
		fp = "working:" .. c.working
	elseif c.all > 0 then
		block_state = "done"
		opts = { msg = c.all .. " terminals" }
		fp = "done:" .. c.all
	else
		block_state = "idle"
		fp = "idle"
	end
	if fp ~= state.last_block_status then
		state.last_block_status = fp
		pcall(function()
			state.cx:status(block_state, opts)
		end)
	end
end

local function record_widget_sample(terms: { Term })
	local c = tree.counts(terms)
	local ratio = if c.all > 0 then math.clamp((c.working + c.blocked + c.errors) / c.all, 0, 1) else 0
	table.insert(widget_series, ratio)
	while #widget_series > WIDGET_SERIES_MAX do
		table.remove(widget_series, 1)
	end
	widget_series_seq += 1
end

-- Finished visibility is presentation only. The full snapshot drives status
-- ages and history, including non-selected finishes while h is off.
local function present(state: State)
	local terms: { Term } = {}
	local hidden = 0
	local observed: { Term } = state.observed or {}
	for _, t in observed do
		if t.state == "finished" and not state.finished then
			hidden += 1
		else
			table.insert(terms, t)
		end
	end
	local by, kids = tree.build_index(terms)
	state.terms, state.by_addr, state.kids = terms, by, kids
	state.hidden = hidden
	local root = state.subtree
	if root and not by[root] then
		state.subtree = nil
		set_notice(state, "Focus cleared: " .. root .. " left the list.", "muted")
	end
	local details: { [string]: Detail } = {}
	for address, detail in state.details do
		if by[address] then details[address] = detail end
	end
	state.details = details
	local collapsed: { [string]: boolean } = {}
	for address, is_col in state.collapsed do
		if is_col and by[address] then collapsed[address] = true end
	end
	state.collapsed = collapsed
	local pending = state.pending_next
	state.pending_next = nil
	if pending == nil or not next_needs(state, pending) then rebuild(state) end
	sync_block_status(state)
end

local function apply(state: State, terms: { Term }, machines: { Machine }, remotes: number, request_at: number)
	local now = os.time()
	local seen: { [string]: Seen } = {}
	for _, t in terms do
		local status = status_of(t)
		local previous = state.seen[t.address]
		seen[t.address] = if previous == nil then { status = status, since = nil }
			elseif previous.status ~= status then { status = status, since = now }
			else previous
	end
	local cursor = state.cursor
	local old = if cursor then state.by_addr[cursor] else nil
	state.seen, state.observed = seen, terms
	state.machines, state.remotes = machines, remotes
	record_widget_sample(terms)
	local events = activity.observe(terms, state.run, request_at)
	for _, t in terms do
		local detail = state.details[t.address]
		local info = if detail then detail.info else nil
		if info and info.run then activity.note_run(t.address, info.run) end
	end
	present(state)
	if old and not state.by_addr[old.address] then
		local finished: Term? = nil
		for _, t in terms do
			if t.address == old.address and t.state == "finished" then finished = t; break end
		end
		if finished then
			local code = finished.exit_code
			set_notice(state, label_of(old) .. " finished" .. (if code then " with exit " .. code else "")
				.. ".  h shows finished terminals.", if code == nil or code == 0 then "success" else "error")
		else
			set_notice(state, label_of(old) .. " left the list.", "muted")
		end
	end
	announce(events)
	sync_activity(state)
end

local function needs_age_tick(state: State, now: number): boolean
	local elapsed = now - state.last_age_render
	if elapsed < 2 then
		return false
	end
	local has_coarse_age = #state.machines > 0
	for _, r in state.rows do
		local s = state.seen[r.term.address]
		if s and s.since and s.status == status_of(r.term) then
			if now - (s.since :: number) < 60 then
				return true
			end
			has_coarse_age = true
		end
	end
	if state.cursor then
		local d = state.details[state.cursor :: string]
		local info = if d then d.info else nil
		if info then
			local t = info.status_since or info.created or info.finished
			if t then
				if now - t < 60 then
					return true
				end
				has_coarse_age = true
			end
		end
	end
	return has_coarse_age and elapsed >= 30
end

local function refresh(state: State, manual: boolean?)
	if not alive(state) then
		return
	end
	if state.loading then
		if manual then
			state.pending_refresh = true
			state.pending_manual = true
		end
		return
	end
	state.loading = true
	state.manual = manual
	state.pending_refresh = false
	state.pending_manual = false
	local gen = state.gen
	local request_at = tern.now()
	local spawn_error = hc.run(hc.ls_args(state.run), LS_TIMEOUT_MS, function(result)
		if not alive(state) then
			return
		end
		local was_manual = state.manual == true
		state.loading = false
		state.manual = nil
		if gen ~= state.gen then
			local pm = state.pending_manual
			state.pending_refresh = false
			state.pending_manual = false
			refresh(state, pm)
			return
		end
		local now = os.time()
		local should_render = false
		if result.status ~= 0 then
			state.problem = hc.failure(result, "hc ls", LS_TIMEOUT_MS)
			should_render = true
		elseif result.stdout == state.last_stdout then
			local had_problem = state.problem ~= nil
			state.problem = nil
			state.fetched = now
			local observed: { Term } = state.observed or {}
			local events = activity.observe(observed, state.run, request_at)
			if #events > 0 then
				announce(events)
				sync_activity(state)
				should_render = true
			elseif had_problem or was_manual or needs_age_tick(state, now) then
				should_render = true
			end
		else
			local payload, parse_err = hc.parse_list(result.stdout)
			if payload then
				state.last_stdout = result.stdout
				state.problem = nil
				state.fetched = now
				apply(state, payload.terms, payload.machines, payload.remotes, request_at)
				should_render = true
			else
				state.problem = {
					kind = "failed",
					text = parse_err or "hc ls printed something other than its JSON list.",
					detail = string.sub(result.stdout, 1, 200),
				}
				should_render = true
			end
		end
		if state.pending_refresh then
			local pm = state.pending_manual
			state.pending_refresh = false
			state.pending_manual = false
			if should_render then
				state.last_age_render = now
				state.cx:render()
			end
			refresh(state, pm)
			return
		end
		if state.cursor and (was_manual or not state.detail_timer) then
			local addr = state.cursor :: string
			local before_detail = state.details[addr]
			local was_loading = before_detail ~= nil and before_detail.loading
			fetch_detail(state, addr, was_manual)
			local after_detail = state.details[addr]
			if after_detail ~= nil and after_detail.info == nil and after_detail.loading ~= was_loading then
				should_render = true
			end
		end
		schedule_artifacts(state, was_manual)
		if should_render then
			state.last_age_render = now
			state.cx:render()
		end
	end)
	if spawn_error then
		state.loading = false
		state.manual = nil
		state.problem = { kind = "missing", text = "Tern could not start hc.", detail = spawn_error }
		state.last_age_render = os.time()
		state.cx:render()
	end
end

local function switch_scope(state: State, value: string)
	local run = common.scope(value)
	if value ~= "" and run == nil then
		set_notice(state, "Run labels must be 1–128 characters without control characters.", "warning")
		return
	end
	if run == state.run then return end
	state.run = run
	remember_scope(run)
	state.gen += 1
	state.scope_epoch += 1
	state.pending_read = nil
	state.pending_next = nil
	state.pending_detail = nil
	state.pending_detail_force = nil
	state.prune_busy = false
	state.prune_serial += 1
	state.templates_busy = false
	stop_log_tail(state)
	cancel_all_request_timers(state)
	state.requests = {}
	state.terms = nil
	state.observed = nil
	state.by_addr, state.kids, state.rows = {}, {}, {}
	state.cursor, state.subtree = nil, nil
	state.search, state.searching = "", false
	state.collapsed = {}
	state.index = 1
	state.details, state.seen = {}, {}
	state.logs, state.last_stdout, state.fetched, state.problem = nil, nil, nil, nil
	if state.detail_timer then state.detail_timer:cancel(); state.detail_timer = nil end
	invalidate_artifacts(state)
	sync_block_status(state)
	local ok, saved = pcall(tern.kv.get, common.KV_PANE_SCOPES)
	local entries: { any } = if ok and type(saved) == "table" then saved else {}
	local next_entries: { any } = { { pane = state.cx.pane, run = run or "" } }
	for _, entry in entries do
		if type(entry) == "table" and entry.pane ~= state.cx.pane and #next_entries < 32 then
			table.insert(next_entries, entry)
		end
	end
	pcall(tern.kv.set, common.KV_PANE_SCOPES, next_entries)
	set_notice(state, if run then "Run " .. run else "All terminals", "muted")
	if state.loading then
		state.pending_refresh = true
	end
	sync_activity(state)
	refresh(state)
end

-- Reuse the ordinary pane clock to expire a vanished/reloaded reporter VM.
local function expire_viewer(state: State): boolean
	if state.viewer_owner == nil or tern.now() < state.viewer_until then return false end
	state.viewer_owner, state.viewer_until = nil, 0
	state.viewer = { state = "none" }
	for _, request in state.requests do
		if request.mode == "read" and request.owner == nil then request.viewer_owner = nil end
	end
	return true
end

local function poll(state: State)
	if not alive(state) or state.timer then
		return
	end
	state.timer = tern.timer(POLL_MS, function()
		if not alive(state) then
			return
		end
		state.timer = nil
		local viewer_expired = expire_viewer(state)
		local notice_expired = false
		if state.notice and os.time() - state.notice.at >= NOTICE_S then
			state.notice = nil
			notice_expired = true
		end
		refresh(state)
		if viewer_expired or notice_expired then
			state.last_age_render = os.time()
			state.cx:render()
		end
		poll(state)
	end)
end

local read_logs: (State, string?, boolean?) -> boolean

local function schedule_log_tail(state: State)
	if state.log_tail_timer then
		state.log_tail_timer:cancel()
		state.log_tail_timer = nil
	end
	if not state.log_tail or state.logs == nil then
		return
	end
	local target_addr = (state.logs :: Logs).address
	state.log_tail_timer = tern.timer(LOG_TAIL_MS, function()
		state.log_tail_timer = nil
		if not alive(state) or not state.log_tail or state.logs == nil then
			return
		end
		if (state.logs :: Logs).address ~= target_addr then
			return
		end
		if state.read_busy then
			schedule_log_tail(state)
			return
		end
		read_logs(state, target_addr, true)
	end)
end

read_logs = function(state: State, address: string?, silent: boolean?): boolean
	local target = address or state.cursor
	local t = if target then state.by_addr[target :: string] else nil
	if not t then
		stop_log_tail(state)
		if silent then
			state.cx:render()
		else
			set_notice(state, "No terminal selected.", "muted")
		end
		return false
	end
	if state.read_busy then
		if not silent then
			state.pending_read = target
			set_notice(state, "Waiting for the current read; the latest logs request is queued.", "muted")
		end
		return true
	end
	local term: Term = t
	local lines = state.log_lines
	local previous = state.logs
	local logs: Logs
	if silent and previous and previous.address == term.address then
		logs = previous
	else
		if previous and previous.address ~= term.address then
			stop_log_tail(state)
		end
		logs = {
			address = term.address,
			label = label_of(term),
			text = if previous and previous.address == term.address then previous.text else nil,
			error = nil,
			loading = true,
			at = if previous and previous.address == term.address then previous.at else nil,
		}
		state.logs = logs
	end
	state.read_busy = true
	local spawn_error = hc.run(hc.read_args(term.address, lines), READ_TIMEOUT_MS, function(result)
		if not alive(state) then return end
		state.read_busy = false
		local pending = state.pending_read
		state.pending_read = nil
		if state.logs ~= logs then
			if pending then read_logs(state, pending) end
			return
		end
		logs.loading = false
		logs.at = os.time()
		if result.status == 0 then
			logs.text = last_lines(result.stdout, lines)
			logs.error = nil
		else
			logs.error = hc.failure(result, "hc read", READ_TIMEOUT_MS).text
		end
		state.cx:render()
		if pending then
			read_logs(state, pending)
		elseif state.log_tail and state.logs == logs then
			schedule_log_tail(state)
		end
	end)
	if spawn_error then
		state.read_busy = false
		logs.loading = false
		logs.error = "Tern could not start hc: " .. spawn_error
		stop_log_tail(state)
		state.cx:render()
		return false
	end
	return true
end

local function act(state: State, verb: string, args: { string }, label: string, invalidate_addr: string?)
	if state.act_busy or state.prune_busy then
		set_notice(state, "An action is still running; wait for its result.", "warning")
		return
	end
	state.act_busy = true
	local copy = ACTION_COPY[verb] or { pending = "Running " .. verb .. " on ", done = "Completed " .. verb .. " on " }
	set_notice(state, copy.pending .. label .. "…", "muted")
	local spawn_error = hc.run(args, ACT_TIMEOUT_MS, function(result)
		if not alive(state) then
			return
		end
		state.act_busy = false
		if result.status == 0 then
			local said = first_lines(result.stdout, 1)
			local ok, data = pcall(tern.json.decode, result.stdout)
			if ok and type(data) == "table" then
				said = str(data.what) or str(data.result) or str(data.status) or ""
			end
			if invalidate_addr then
				state.details[invalidate_addr] = nil
			end
			set_notice(state, copy.done .. label .. (if said ~= "" then ": " .. string.sub(said, 1, 120) else "."), "success")
		else
			set_notice(state, hc.failure(result, "hc " .. verb, ACT_TIMEOUT_MS).text, "error")
		end
		state.cx:render()
		if state.loading then
			state.pending_refresh = true
		end
		refresh(state, invalidate_addr ~= nil)
	end)
	if spawn_error then
		state.act_busy = false
		set_notice(state, "Tern could not start hc: " .. spawn_error, "error")
		state.cx:render()
	end
end

local function finished_terms(state: State): { Term }
	local out: { Term } = {}
	local observed: { Term } = state.observed or {}
	for _, t in observed do
		if t.state == "finished" then
			table.insert(out, t)
		end
	end
	return out
end

local function prune_finished(state: State)
	if state.prune_busy or state.act_busy then
		set_notice(state, "Wait for the current action to finish.", "warning")
		return
	end
	local targets = finished_terms(state)
	if #targets == 0 then
		set_notice(state, "No finished terminals left to prune.", "muted")
		return
	end
	state.prune_busy = true
	state.prune_serial += 1
	local token = state.prune_serial
	local generation = state.scope_epoch
	local total = #targets
	local removed = 0
	local failed = 0
	set_notice(state, "Pruning " .. total .. " finished terminal" .. (if total == 1 then "" else "s") .. "…", "muted")
	state.cx:render()

	local function step(idx: number)
		if not alive(state) or state.scope_epoch ~= generation or state.prune_serial ~= token then
			return
		end
		if idx > total then
			state.prune_busy = false
			if failed == 0 then
				set_notice(state, "Pruned " .. removed .. " finished terminal" .. (if removed == 1 then "" else "s") .. ".", "success")
			else
				set_notice(state, "Pruned " .. removed .. " of " .. total .. " finished terminals (" .. failed .. " failed).", "warning")
			end
			state.cx:render()
			if state.loading then
				state.pending_refresh = true
			end
			refresh(state, true)
			return
		end
		local addr = targets[idx].address
		local spawn_error = hc.run(hc.rm_args(addr), ACT_TIMEOUT_MS, function(result)
			if not alive(state) or state.scope_epoch ~= generation or state.prune_serial ~= token then
				return
			end
			if result.status == 0 then
				removed += 1
			else
				failed += 1
			end
			step(idx + 1)
		end)
		if spawn_error then
			if state.prune_serial == token then
				state.prune_busy = false
			end
			if removed > 0 then
				set_notice(state, "Removed " .. removed .. " finished; stopped on error: " .. spawn_error, "warning")
				state.cx:render()
				if state.loading then
					state.pending_refresh = true
				end
				refresh(state, true)
			else
				set_notice(state, "Tern could not start hc: " .. spawn_error, "error")
				state.cx:render()
			end
		end
	end

	step(1)
end

-- Views.

local TONES: { [string]: string } = {
	working = "accent",
	blocked = "warning",
	error = "error",
	done = "success",
	idle = "muted",
	finished = "muted",
}

local WORDS: { [string]: string } = {
	working = "accent",
	blocked = "warning strong",
	error = "error strong",
	done = "success",
	idle = "muted",
	finished = "muted",
}

local function agent_icon(agent: string): string?
	return common.AGENT_ICONS[common.agent_key(agent)]
end

local function agent_like(t: Term): boolean
	if (t.turn or 0) > 0 then return true end
	local name = common.agent_key(t.agent)
	if common.AGENT_NAMES[name] then return true end
	for _, prefix in { "claude-", "codex-", "hermes-", "antigravity-", "opencode-", "gemini-" } do
		if string.sub(name, 1, #prefix) == prefix then return true end
	end
	return false
end

local function button(label: string, action: string, props: { [string]: any }?): Node
	local p: { [string]: any } = props or {}
	p.key = p.key or action
	p.actions = { click = action }
	return ui.button(label, p)
end

local function since_of(state: State, t: Term): number?
	local s = state.seen[t.address]
	return if s and s.status == status_of(t) then s.since else nil
end

local function status_cell(state: State, t: Term): Cell
	local s = status_of(t)
	if s == "running" then
		local plain: TextCell = { text = ui.span("–", "dim"), title = "A plain program: it reports no status" }
		return plain
	end
	local spans: { Span | string } = { ui.span(s, WORDS[s] or "muted") }
	if s == "finished" then
		local code = t.exit_code
		if code then
			table.insert(spans, ui.span("  exit " .. code, if code == 0 then "muted" else "error"))
		end
	else
		local since = since_of(state, t)
		if since then
			table.insert(spans, ui.span("  " .. dur(os.time() - since), "muted"))
		end
	end
	local cell: TextCell = { text = spans, dot = TONES[s] or "muted" }
	return cell
end

local function agent_cell(t: Term): Cell
	local icon = agent_icon(t.agent)
	if icon then
		local cell: TextCell = { text = t.agent, icon = icon }
		return cell
	end
	return t.agent
end

local function clip(s: string, n: number): string
	if width(s) <= n then
		return s
	end
	local cut = utf8.offset(s, n)
	return if cut then string.sub(s, 1, cut - 1) .. "…" else s
end

local function machine_of(address: string): string?
	return string.match(address, "^(.+)/[^/]+$")
end

local function machine_tag(t: Term): string
	local m = if t.name then machine_of(t.address) else nil
	return if m then m .. "/" else ""
end

local function shown_name(r: Row): string
	local lead = width(r.prefix) + width(machine_tag(r.term))
	return clip(r.term.name or r.term.address, math.max(NAME_MIN, NAME_MAX - lead))
end

local function shown_address(t: Term): string
	return if machine_tag(t) ~= "" then string.match(t.address, "[^/]+$") or t.address else t.address
end

local function name_cell(r: Row, address: boolean): Cell
	local t = r.term
	local spans: { Span | string } = {}
	if r.prefix ~= "" then
		table.insert(spans, ui.span(r.prefix, "dim mono"))
	end
	local tag = machine_tag(t)
	if tag ~= "" then
		table.insert(spans, ui.span(tag, "muted mono"))
	end
	local name = shown_name(r)
	table.insert(spans, ui.span(name, if r.depth == 0 then "strong" else nil))
	if r.collapsed and r.hidden_descendants > 0 then
		table.insert(spans, ui.span(" +" .. r.hidden_descendants, "muted mono"))
	end
	if t.name and address then
		table.insert(spans, ui.span("  " .. shown_address(t), "muted mono"))
	end
	if name ~= (t.name or t.address) then
		local cell: TextCell = { text = spans, title = label_of(t) }
		return cell
	end
	return spans
end

local function where_cell(t: Term): Cell
	local text = clip(t.where, WHERE_MAX)
	local cell: TextCell = { text = { ui.span(text, "muted") }, title = if text ~= t.where then t.where else nil }
	return cell
end

local function worktree_cell(t: Term): Cell
	local cell: TextCell = { text = short_leaf(t.cwd), title = if t.cwd ~= "" then t.cwd else nil }
	return cell
end

local function layout(state: State, cols: number): Layout
	return tree.layout(state.rows, cols, {
		width = width,
		name_base = function(r: Row): number
			local extra = if r.collapsed and r.hidden_descendants > 0 then 2 + #tostring(r.hidden_descendants) else 0
			return width(r.prefix) + width(machine_tag(r.term)) + width(shown_name(r)) + extra
		end,
		name_addr_extra = function(t: Term): number
			return if t.name then 2 + width(shown_address(t)) else 0
		end,
		agent = function(t: Term): number
			return width(t.agent) + (if agent_icon(t.agent) then 2 else 0)
		end,
		status = function(t: Term): number
			local s = status_of(t)
			return 2 + width(s) + (if since_of(state, t) or t.exit_code then 10 else 0)
		end,
		turn = function(t: Term): number
			return #(if t.turn then tostring(t.turn) else "")
		end,
		worktree = function(t: Term): number
			return width(short_leaf(t.cwd))
		end,
		where = function(t: Term): number
			return width(clip(t.where, WHERE_MAX))
		end,
	})
end

local function head_view(state: State): Node
	local spans: { Span | string } = { ui.span("Herd", "title") }
	local meta = "   herdr-core"
	if state.run then
		meta ..= " · run " .. (state.run :: string)
	end
	if state.loading and not state.fetched then
		meta ..= " · loading"
	end
	table.insert(spans, ui.span(meta, "muted"))
	if state.subtree then
		local root = state.by_addr[state.subtree :: string]
		table.insert(spans, ui.span(" · focus " .. (if root then short_of(root) else state.subtree :: string), "accent"))
	end
	if state.problem and state.terms and state.fetched then
		table.insert(spans, ui.span(" · stale, " .. dur(os.time() - (state.fetched :: number)) .. " old", "warning"))
	end
	local function toggle(label: string, icon: string, action: string, on: boolean, key: string, title: string): Node
		return button(label, action, {
			icon = icon,
			variant = "quiet",
			on = on,
			keys = { key },
			title = title,
		})
	end
	local controls: { Node } = {
		button("Start agent…", "start_agent", { icon = "plus", keys = { "n" }, busy = state.start_busy, title = "Start an agent with hc and attach to it (N)" }),
		button("Scope…", "scope", { icon = "funnel", keys = { "u" }, title = "Switch run scope (U)" }),
		ui.node("row", { key = "activity_control", gap = "xs", align = "center" }, {
			toggle("Activity", "history", "activity", state.inbox, "v", "Observed activity inbox (V); opening does not mark read"),
			ui.badge(tostring(state.unread), if state.unread > 0 then "accent" else "muted"),
		}),
		toggle("Show finished", "eye", "finished", state.finished, "h", "Show or hide finished terminal rows (H)"),
		toggle("Mute toasts", "bell", "mute", state.muted, "m", "Mute status toasts (M)"),
		button("Refresh", "refresh", {
			icon = "repeat",
			keys = { "r" },
			busy = state.loading and state.manual == true,
			title = "Refresh now (R)",
		}),
	}
	return ui.node("row", { key = "head", role = "herd.head", justify = "between", align = "center", gap = "md", wrap = true }, {
		ui.node("text", { key = "title", spans = spans, basis = "content", max = { w = 1 } }),
		ui.node("row", { key = "end", gap = "sm", align = "center", wrap = true,
			basis = "content", max = { w = 1 } }, controls),
	})
end

local function stats_view(state: State, c: Counts): Node
	local terms: { Term } = state.terms or {}
	local per_cwd: { [string]: number } = {}
	local worktrees, turns, counted = 0, 0, 0
	local busiest: Term? = nil
	for _, t in terms do
		if t.cwd ~= "" then
			local n = (per_cwd[t.cwd] or 0) + 1
			per_cwd[t.cwd] = n
			if n == 1 then
				worktrees += 1
			end
		end
		local turn = t.turn
		if turn then
			counted += 1
			turns += turn
			if busiest == nil or turn > ((busiest :: Term).turn :: number) then
				busiest = t
			end
		end
	end
	local unreachable = #state.machines
	local busy = busiest
	local finished = if state.finished then c.finished else state.hidden

	local items: { StatItem } = {}
	if state.remotes > 0 or unreachable > 0 then
		table.insert(items, {
			label = "Machines",
			value = tostring(1 + state.remotes),
			tone = if unreachable > 0 then "warning" else nil,
			sub = if unreachable > 0 then unreachable .. " unreachable" else "all connected",
			title = "This machine plus the remote machines hc lists",
		})
	end
	if worktrees > 0 then
		table.insert(items, {
			label = "Worktrees",
			value = tostring(worktrees),
			title = "Distinct working directories of the listed terminals",
		})
	end
	table.insert(items, {
		label = "Turns",
		value = if counted > 0 then tostring(turns) else "–",
		sub = if busy then "most " .. (busy.turn :: number) .. " (" .. short_of(busy) .. ")" else nil,
		title = "hc's turn counters, summed over the listed terminals",
	})
	if finished > 0 then
		table.insert(items, {
			label = "Finished",
			value = tostring(finished),
			sub = if state.finished then "listed" else "hidden",
			title = "Finished terminals in the full observation; h only controls row visibility",
		})
	end
	local node = ui.stats(items)
	local p: { [string]: any } = node.p or {}
	p.key = "stats"
	p.role = if state.cx.cols < 48 then "herd.stats-compact" else "herd.stats"
	node.p = p
	return node
end

local function tabs_view(state: State, c: Counts): Node
	local items = {}
	local tab_counts: { [string]: number } = {
		all = c.all,
		needs = c.needs,
		working = c.working,
		done = c.done,
	}
	for _, id in FILTERS do
		local label: { Span | string } = { ui.span(FILTER_LABEL[id]) }
		local n = tab_counts[id] or 0
		if n > 0 and (id ~= "all" or c.all > 0) then
			table.insert(label, ui.span(" " .. n, if id == "needs" then "warning" else "muted"))
		end
		table.insert(items, { id = id, label = label })
	end
	return ui.node("tabs", { key = "filter", role = "herd.tabs", active = state.filter, items = items })
end

local function machines_view(state: State): Node?
	if #state.machines == 0 then
		return nil
	end
	local cards: { Node } = {}
	for i, m in state.machines do
		local meta = if m.since then "since " .. ago(m.since :: number) else nil
		local card = ui.card({ ui.span(m.name, "strong"), ui.span("  " .. string.gsub(m.state, "_", " "), "warning") }, {
			ui.text(ui.span(m.why, "muted")),
		}, { key = "m" .. i, icon = "warn", tone = "warning", meta = meta })
		table.insert(cards, card)
	end
	return ui.node("col", { key = "machines", gap = "sm" }, cards)
end

local function empty_text(state: State): string
	if state.search ~= "" then
		return "No terminals match \"" .. state.search .. "\"."
	end
	local f = state.filter
	local under = if state.subtree then " under " .. (state.subtree :: string) else ""
	if f == "needs" then
		return "Nothing" .. under .. " needs you right now."
	elseif f == "working" then
		return "No terminal" .. under .. " is working."
	elseif f == "done" then
		return "Nothing" .. under .. " is done yet." .. (if state.finished then "" else "  h shows finished terminals.")
	end
	return "No terminals" .. under .. "."
end

local function row_menu(state: State, r: Row): { string }
	local t = r.term
	local s = status_of(t)
	local items: { string } = { "Watch", "Attach", "Logs" }
	if t.state == "live" then
		table.insert(items, "Send…")
		table.insert(items, "Send keys…")
		table.insert(items, "Label…")
	end
	table.insert(items, "Copy address")
	if t.cwd ~= "" then
		table.insert(items, "Copy worktree")
	end
	if not is_remote(t.address) and t.cwd ~= "" then
		table.insert(items, "Worktree")
		table.insert(items, "Start agent here…")
	end
	if r.has_children and state.sort == "tree" then
		table.insert(items, "Toggle collapse")
	end
	if #(state.kids[t.address] or {}) > 0 or state.subtree == t.address then
		table.insert(items, "Focus subtree")
	end
	if s == "blocked" or s == "error" then
		table.insert(items, "Ask Carly")
	end
	if interruptible(t) then
		table.insert(items, "Interrupt…")
	end
	if t.state == "live" then
		table.insert(items, "Kill…")
	else
		table.insert(items, "Remove")
	end
	return items
end

local function table_view(state: State, lay: Layout): Node
	local terms: { Term } = state.terms or {}
	if #terms == 0 and state.filter == "all" and not state.subtree and state.search == "" then
		local hidden = state.hidden
		local text = if state.finished then "hc has no terminals here."
			elseif hidden > 0 then hidden .. " finished terminals are hidden."
			else "Start one with hc run --bg -- <command>."
		local action = if not state.finished and hidden > 0
			then button("Show finished", "finished", { keys = { "h" } })
			else button("Refresh", "refresh", { icon = "repeat", keys = { "r" } })
		return ui.node("empty", {
			key = "table",
			variant = "inline",
			frame = true,
			icon = "terminal",
			title = if state.finished then "No hc terminals" else "No live hc terminals",
			text = text,
		}, { action })
	end
	local cols: { Col } = {
		{ id = "name", head = "Terminal", grow = 1, truncate = "end", priority = 9 },
	}
	if lay.agent then
		table.insert(cols, { id = "agent", head = "Agent", priority = 3 })
	end
	table.insert(cols, { id = "status", head = "Status", priority = 8 })
	if lay.turn then
		table.insert(cols, { id = "turn", head = "Turn", align = "end", mono = true, priority = 4 })
	end
	table.insert(cols, { id = "tree", head = "Worktree", truncate = "middle", mono = true, priority = 7 })
	if lay.where then
		table.insert(cols, { id = "where", head = "Where", priority = 1 })
	end
	local rows: { TableRow } = {}
	for _, r in state.rows do
		local t = r.term
		local cells: { Cell } = { name_cell(r, lay.address) }
		if lay.agent then
			table.insert(cells, agent_cell(t))
		end
		table.insert(cells, status_cell(state, t))
		if lay.turn then
			table.insert(cells, if t.turn then tostring(t.turn) else "")
		end
		table.insert(cells, worktree_cell(t))
		if lay.where then
			table.insert(cells, where_cell(t))
		end
		table.insert(rows, {
			id = t.address,
			cells = cells,
			menu = row_menu(state, r),
			title = if t.cwd ~= "" then t.cwd else nil,
		})
	end
	local node = ui.table(cols, rows, { selectable = true, selected = state.cursor, empty = empty_text(state) })
	local p: { [string]: any } = node.p or {}
	p.key = "table"
	node.p = p
	return node
end

local function table_h(n: number): number
	return math.ceil((n + 1) * ROW_LINES)
end

local function list_floor(state: State): number?
	if #state.rows <= MIN_TABLE_ROWS then
		return nil
	end
	return table_h(MIN_TABLE_ROWS + 1)
end

local function table_box(state: State, lay: Layout, fill: boolean): Node
	local n = #state.rows
	return ui.node("scroll", {
		key = "rows",
		variant = "bar",
		bar = "always",
		grow = if fill then 1 else nil,
		basis = if fill then 0 else nil,
		max = if n > 0 then { h = table_h(n) .. "lines" } else nil,
	}, {
		table_view(state, lay),
	})
end

local function fixed(node: Node): Node
	local p: { [string]: any } = node.p or {}
	p.basis = "content"
	node.p = p
	return node
end

local function search_view(state: State): Node?
	if not state.searching and state.search == "" then
		return nil
	end
	local terms: { Term } = state.terms or {}
	local spans: { Span | string } = {}
	if state.searching then
		table.insert(spans, ui.span("/ ", "accent strong"))
		if state.search ~= "" then
			table.insert(spans, ui.span(state.search, "mono"))
		end
		table.insert(spans, ui.span("▎", "accent"))
	else
		table.insert(spans, ui.span("Filter: ", "muted"))
		table.insert(spans, ui.span(state.search, "mono strong"))
	end
	table.insert(spans, ui.span("  " .. #state.rows .. " of " .. #terms, "muted"))
	return ui.node("row", {
		key = "search",
		role = "herd.search",
		tone = if state.searching then "accent" else nil,
		justify = "between",
		align = "center",
		gap = "sm",
	}, {
		ui.node("text", { key = "query", spans = spans }),
		button("Clear", "clear_search", { variant = "quiet", size = "sm", keys = { "esc" } }),
	})
end

local function toolbar_view(state: State): Node?
	local terms: { Term } = state.terms or {}
	local shown = #state.rows
	local text: string? = nil
	if state.subtree then
		local root = state.by_addr[state.subtree :: string]
		text = "Under " .. (if root then short_of(root) else state.subtree :: string) .. " · " .. shown .. " of " .. #terms
	elseif state.filter ~= "all" then
		text = shown .. " of " .. #terms .. " shown"
	end
	local finished = #finished_terms(state)
	local is_sorted = state.sort ~= "tree"
	if #terms == 0 and finished == 0 and not state.subtree and state.filter == "all" and state.search == "" and not is_sorted then
		return nil
	end
	local controls: { Node } = {
		button("Sort: " .. common.SORT_LABELS[state.sort], "sort", {
			variant = "quiet",
			size = "sm",
			on = is_sorted,
			keys = { "S" },
			title = "Cycle sort order: Tree / Urgency / Turns / Name (Shift+S)",
		}),
	}
	if finished > 0 then
		table.insert(controls, button("Prune finished…", "prune_finished", {
			variant = "quiet",
			size = "sm",
			busy = state.prune_busy,
			keys = { "R" },
			title = "Remove " .. finished .. " finished terminal record(s) with hc rm",
		}))
	end
	if state.subtree then
		table.insert(controls, button("Clear focus", "clear_focus", { variant = "quiet", size = "sm", keys = { "esc" } }))
	end
	local children: { Node } = {}
	if text then
		table.insert(children, ui.node("text", { key = "about", spans = { ui.span(text :: string, "muted") } }))
	else
		table.insert(children, ui.node("text", { key = "about", spans = { ui.span(shown .. " shown", "muted") } }))
	end
	table.insert(children, ui.node("row", { key = "controls", gap = "sm", align = "center", wrap = true }, controls))
	return ui.node("row", { key = "bar", role = "herd.toolbar", justify = "between", align = "center", gap = "md", wrap = true }, children)
end

local function selected(state: State): Term?
	return if state.cursor then state.by_addr[state.cursor :: string] else nil
end

local function detail_view(state: State, wide: boolean, cols: number): (Node, number)
	local size: { [string]: any } = { key = "detail", role = "herd.detail" }
	if wide then
		size.min = { w = CARD_MIN_CH .. "ch" }
		size.max = { w = CARD_CH .. "ch" }
	end
	local t = selected(state)
	if not t then
		return ui.card("No terminal selected", {
			ui.text(ui.span("Select a terminal to see its model, parent and worktree.", "muted")),
		}, size), 3
	end
	local term: Term = t
	local d = state.details[term.address]
	local info = if d then d.info else nil
	local waiting = if d then d.loading and info == nil else true
	local s = status_of(term)

	local status: { Span | string } = {}
	if s == "running" then
		table.insert(status, ui.span("plain program", "muted"))
	else
		table.insert(status, ui.span(s, WORDS[s] or "muted"))
		if s ~= "finished" then
			local since = if info and info.status == s and info.status_since then info.status_since else since_of(state, term)
			if since then
				table.insert(status, ui.span(" · for " .. dur(os.time() - (since :: number)), "muted"))
			end
		end
		if info and info.status_kind and s == "blocked" then
			table.insert(status, ui.span(" · " .. (info.status_kind :: string), "warning"))
		end
	end

	local function later(v: string?, missing: string): Spans
		if v then
			return ui.span(v :: string, "mono")
		end
		return ui.span(if waiting then "fetching…" else missing, "muted")
	end

	local parent: Spans = ui.span("none", "muted")
	if term.parent then
		local p = state.by_addr[term.parent :: string]
		parent = if p then label_of(p) else ui.span(term.parent :: string, "mono")
	end
	local children = #(state.kids[term.address] or {})

	local function fact(label: string, value: Spans): { Spans }
		local row: { Spans } = { label, value }
		return row
	end

	local items: { { Spans } } = {
		fact("Status", status),
	}
	if info and info.status_msg then
		table.insert(items, fact("Says", info.status_msg :: string))
	end
	local agent: Spans = term.agent
	if info and info.foreground and info.foreground ~= term.agent then
		local spans: { Span | string } = { ui.span(term.agent), ui.span(" · running " .. (info.foreground :: string), "muted") }
		agent = spans
	end
	table.insert(items, fact("Agent", agent))
	if info and info.model then
		table.insert(items, fact("Model", ui.span(info.model :: string, "mono")))
	end
	table.insert(items, fact("Turn", ui.span(if term.turn then tostring(term.turn) else "–", "mono")))
	table.insert(items, fact("Started", later(if info and info.created then ago(info.created :: number) else nil, "unknown")))
	if term.state ~= "live" or (info and info.state ~= "live") then
		local code = if info and info.exit_code ~= nil then info.exit_code else term.exit_code
		local spans: { Span | string } = {}
		if code ~= nil then
			table.insert(spans, ui.span("exit " .. code, if code == 0 then "mono" else "mono error"))
		elseif info and info.signal then
			table.insert(spans, ui.span("signal " .. (info.signal :: number), "mono error"))
		else
			table.insert(spans, ui.span("finished", "muted"))
		end
		local reason = if info and info.reason then info.reason else term.reason
		if reason then
			table.insert(spans, ui.span(" · " .. string.gsub(reason :: string, "_", " "), "muted"))
		end
		if info and info.finished then
			table.insert(spans, ui.span(" · " .. ago(info.finished :: number), "muted"))
		end
		table.insert(items, fact("Exit", spans))
	end
	table.insert(items, fact("Parent", parent))
	if children > 0 then
		table.insert(items, fact("Children", ui.span(tostring(children), "mono")))
	end
	local cwd = tilde(term.cwd)
	local value_ch = math.max(1, (if wide then CARD_CH else cols - PAGE_PAD) - CARD_INSET_CH - KV_KEY_CH - KV_GAP_CH)
	local directory, leaf_name = common.split_parent_leaf(cwd)
	local cwd_lines = if directory and leaf_name and width(cwd) > value_ch then directory .. "\n" .. leaf_name else cwd
	table.insert(items, fact("Worktree", if cwd_lines ~= "" then ui.span(cwd_lines, "mono") else ui.span("unknown", "muted")))
	if term.where ~= "" then
		table.insert(items, fact("Where", term.where))
	end
	if info and info.run then
		table.insert(items, fact("Run", ui.span(info.run :: string, "mono")))
	end
	if info and info.labels then
		local label_keys: { string } = {}
		for k in info.labels do
			if k ~= "run" and k ~= "where" then
				table.insert(label_keys, k)
			end
		end
		if #label_keys > 0 then
			table.sort(label_keys)
			local pairs_text: { string } = {}
			for _, k in label_keys do
				table.insert(pairs_text, k .. "=" .. info.labels[k])
			end
			table.insert(items, fact("Labels", ui.span(table.concat(pairs_text, "  "), "mono")))
		end
	end

	local body: { Node } = {}
	table.insert(body, ui.node("row", { key = "end", gap = "sm" }, {
		button("Watch", "watch", { variant = "primary", size = "sm", icon = "eye", keys = { "enter" }, title = "Open a read-only viewer (Enter)" }),
	}))
	local facts = #items + (if string.find(cwd_lines, "\n", 1, true) then 1 else 0)
	if info and info.status_msg then
		facts += math.max(0, math.ceil(width(info.status_msg :: string) / value_ch) - 1)
	end
	if waiting then
		local m = machine_of(term.address)
		table.insert(body, ui.node("shimmer", {
			key = "fetching",
			text = "Fetching details" .. (if m then " from " .. m else "") .. "…",
		}))
		facts += 1
	end
	table.insert(body, ui.kv(items))
	if d and d.error then
		table.insert(body, ui.text(ui.span(d.error :: string, "error")))
		facts += math.ceil(width(d.error :: string) / (value_ch + KV_KEY_CH + KV_GAP_CH))
	end
	local why_not_interrupt: string? = if interruptible(term)
		then nil
		else short_of(term) .. " is " .. s .. "; there is nothing to interrupt"
	local why_not_tree: string? = if is_remote(term.address)
		then "Worktrees open on this machine only"
		elseif term.cwd == "" then "hc reports no working directory"
		else nil
	local artifact_buttons: { Node } = {}
	local artifact_entry = state.artifact
	for index, spec in artifact_entry.specs do
		local match = artifact_entry.matches[index]
		local path = if match then match.path else nil
		if path and not artifact_entry.loading and not artifact_entry.error then
			table.insert(artifact_buttons, button(spec.label, "artifact=" .. index, {
				size = "sm", icon = "file-text", title = path,
			}))
		end
	end
	local viewer_buttons: { Node } = {}
	if state.viewer.state == "tiled" then
		table.insert(viewer_buttons, button("Float Watch", "float", { size = "sm", keys = { "p" }, title = "Float the read-only viewer" }))
	elseif state.viewer.state == "floating" then
		table.insert(viewer_buttons, button("Dock Watch", "dock", { size = "sm", keys = { "d" }, title = "Dock the read-only viewer" }))
	end
	if state.viewer.state == "tiled" or state.viewer.state == "floating" then
		table.insert(viewer_buttons, button("Park Watch", "park", { size = "sm", keys = { "z" }, title = "Hide the read-only viewer without stopping its terminal" }))
	end
	local safe_rows: { Node } = {
		ui.node("row", { key = "use", gap = "sm", wrap = true }, {
			button("Attach", "attach", { size = "sm", keys = { "a" }, title = "Open an interactive attach pane" }),
			button("Logs", "logs", { size = "sm", keys = { "l" }, title = "Read the last " .. state.log_lines .. " lines" }),
			button("Send…", "send", { size = "sm", keys = { "s" }, title = "Send a prompt with hc send", disabled = if term.state == "live" then nil else "It has finished" }),
			button("Keys…", "keys", { size = "sm", keys = { "e" }, title = "Send raw keys with hc keys", disabled = if term.state == "live" then nil else "It has finished" }),
		}),
		ui.node("row", { key = "go", gap = "sm", wrap = true }, {
			button("Worktree", "worktree", { size = "sm", keys = { "w" }, title = "Open this worktree in a Git block", disabled = why_not_tree }),
			button("Focus subtree", "focus", { size = "sm", keys = { "f" }, title = "Show only this terminal and its children", on = state.subtree == term.address, disabled = if children == 0 and state.subtree ~= term.address then "No child terminals" else nil }),
			button("Label…", "label", { size = "sm", keys = { "L" }, title = "Set or remove hc labels (Shift+L)", disabled = if term.state == "live" then nil else "It has finished" }),
		}),
	}
	if #viewer_buttons > 0 then
		table.insert(safe_rows, ui.node("row", { key = "viewer", gap = "sm", wrap = true }, viewer_buttons))
		facts += 2
	end
	if #artifact_buttons > 0 then
		table.insert(safe_rows, ui.node("row", { key = "artifacts", gap = "sm", wrap = true }, artifact_buttons))
		facts += 2
	end
	if s == "blocked" or s == "error" then
		table.insert(safe_rows, ui.node("row", { key = "carly", gap = "sm", wrap = true }, {
			button("Ask Carly", "ask_carly", { size = "sm", icon = "sparkle", title = "Ask Carly about this " .. s .. " terminal" }),
		}))
		facts += 2
	end
	local danger_buttons: { Node } = {}
	if term.state == "live" then
		table.insert(danger_buttons, button("Interrupt…", "interrupt", {
			size = "sm",
			variant = "danger",
			keys = { "x" },
			disabled = why_not_interrupt,
		}))
		table.insert(danger_buttons, button("Kill…", "kill", {
			size = "sm",
			variant = "danger",
			keys = { "K" },
			title = "Terminate this terminal with hc kill (Shift+K)",
		}))
	else
		table.insert(danger_buttons, button("Remove", "rm", {
			size = "sm",
			variant = "danger",
			keys = { "R" },
			title = "Remove this finished terminal record with hc rm (Shift+R)",
		}))
	end
	table.insert(body, ui.node("col", { key = "actions", role = "herd.actions", gap = "md" }, {
		ui.node("col", { key = "safe", gap = "sm" }, safe_rows),
		ui.node("row", { key = "danger", gap = "sm", justify = "end", wrap = true }, danger_buttons),
	}))
	if state.artifact.error then
		table.insert(body, ui.text(ui.span(state.artifact.error :: string, "muted")))
		facts += 1
	end

	local meta = if term.name then term.address else nil
	size.icon = agent_icon(term.agent) or "terminal"
	size.meta = meta
	size["end"] = if wide then "main.page.view.detail.end" else "main.page.detail.end"
	return ui.card({ ui.span(term.name or term.address, "strong") }, body, size), CARD_FIXED_H + facts
end

local function logs_view(state: State, logs: Logs): Node
	local narrow_logs = state.cx.cols < NARROW_COLS
	local lines = state.log_lines
	local meta: { Span | string } = { ui.span(if narrow_logs then lines .. " lines" else "last " .. lines .. " lines", "muted") }
	if state.log_tail then
		table.insert(meta, ui.span(" · live", "accent"))
	end
	if logs.loading then
		table.insert(meta, ui.span(if narrow_logs then " · …" else " · reading…", "muted"))
	elseif logs.at then
		table.insert(meta, ui.span((if narrow_logs then " · " else " · read ") .. os.date("%H:%M:%S", logs.at), "muted"))
	end
	if not state.by_addr[logs.address] then
		table.insert(meta, ui.span(" · gone from hc ls", "warning"))
	end
	local body: { Node } = {
		ui.node("row", { key = "end", gap = "sm", wrap = true }, {
			button(if state.log_tail then "Pause live" else "Live", "logs_tail", {
				variant = "quiet",
				size = "sm",
				on = state.log_tail,
				keys = { "t" },
				title = "Toggle live-tailing logs every 1.5s (T)",
			}),
			button(lines .. " lines", "logs_depth", {
				variant = "quiet",
				size = "sm",
				title = "Cycle log line depth (40 / 120 / 300)",
			}),
			button("Copy", "logs_copy", {
				variant = "quiet",
				size = "sm",
				disabled = logs.text == nil or logs.text == "",
				title = "Copy log output to clipboard",
			}),
			button("Read again", "logs_again", { variant = "quiet", size = "sm", keys = { "l" } }),
			button("Close", "close_logs", { variant = "quiet", size = "sm", keys = { "esc" } }),
		}),
	}
	if logs.error then
		table.insert(body, ui.text(ui.span(logs.error :: string, "error")))
	end
	if logs.text then
		local fit = math.clamp(math.floor(state.cx.rows / 2), MIN_LOG_LINES, math.min(lines, 40))
		table.insert(body, ui.node("scroll", { key = "out", role = "herd.logbox", stick = "end", noun = "line", max = { h = fit .. "lines" } }, {
			ui.ansi(logs.text :: string),
		}))
	elseif logs.loading then
		table.insert(body, ui.node("shimmer", { text = "hc read " .. logs.address .. " --lines " .. lines }))
	end
	return ui.card({ ui.span(logs.label, "strong") }, body, {
		key = "logs",
		role = "herd.logs",
		tone = if state.log_tail then "accent" else nil,
		icon = "terminal",
		meta = meta,
		["end"] = "main.page.logs.end",
	})
end

local function activity_view(state: State): Node
	local scope = if state.run then "run " .. (state.run :: string) else "All terminals"
	local actions: Node
	if state.clear_armed then
		actions = ui.node("row", { key = "actions", gap = "sm", wrap = true }, {
			ui.text(ui.span("Clear this scope's activity?", "warning")),
			button("Cancel", "activity_clear_cancel", { variant = "quiet", keys = { "esc" } }),
			button("Clear activity", "activity_clear", { variant = "danger", keys = { "enter" } }),
		})
	else
		actions = ui.node("row", { key = "actions", gap = "sm", wrap = true }, {
			button("Mark read", "activity_read", { variant = "quiet", disabled = state.unread == 0,
				title = "Mark this scope's retained activity read in every console" }),
			button("Clear…", "activity_clear", { variant = "danger", disabled = #state.activity == 0,
				title = "Remove this scope's retained events from shared history; keep transition baselines" }),
			button("Back", "activity_back", { variant = "quiet", keys = { "esc" } }),
		})
	end
	local children: { Node } = {
		ui.node("row", { key = "toolbar", justify = "between", align = "center", gap = "sm", wrap = true }, {
			ui.text({ ui.span("Activity", "strong"), ui.span(" · " .. scope .. " · " .. state.unread .. " unread", "muted") }),
			actions,
		}),
		ui.text(ui.span("Newest first. Opening does not mark read.", "muted")),
	}
	if state.activity_problem then
		table.insert(children, ui.text(ui.span(state.activity_problem :: string, "warning")))
	end
	local rows: { Node } = {}
	for _, event in state.activity do
		local status = event.status .. (if event.exit_code ~= nil then " · exit " .. event.exit_code else "")
		local name = if event.name then event.name .. " (" .. event.address .. ")" else event.address
		local meta: { Node } = {
			ui.text(ui.span(os.date("%Y-%m-%d %H:%M:%S", event.at), "muted mono")),
			ui.text(ui.span(status, WORDS[event.status] or "muted")),
		}
		if not event.read then
			table.insert(meta, ui.badge("unread", "accent"))
		end
		table.insert(rows, ui.node("col", { key = "event_" .. event.id, role = "herd.activity.event", gap = "xs" }, {
			ui.node("row", { key = "meta", gap = "sm", align = "center", wrap = true }, meta),
			ui.text(ui.span(name, if event.read then "muted" else "strong")),
		}))
	end
	if #rows == 0 then
		table.insert(children, ui.node("empty", { key = "empty", variant = "inline", frame = true,
			icon = "history", title = if state.activity_problem then "Activity unavailable" else "No observed activity",
			text = if state.activity_problem then "Refresh to retry reading history."
				else "Transitions appear while a console is open." }))
	else
		table.insert(children, ui.node("scroll", { key = "entries", grow = 1, basis = 0,
			min = { h = "6lines" }, noun = "event" }, {
			ui.node("col", { key = "events", gap = "md" }, rows),
		}))
	end
	return ui.node("col", { key = "activity", role = "herd.activity", gap = "md", grow = 1,
		basis = 0, min = { h = "12lines" } }, children)
end

local function problem_view(problem: Problem): Node
	local help = if problem.kind == "missing"
		then "The Herd block runs `hc ls --json --all` on the machine that runs your panes. Install herdr-core there "
			.. "(`hc` on `PATH`, `%LOCALAPPDATA%\\Programs\\herdr-core\\hc.exe`, `~/.local/bin`, `/usr/local/bin` or `/usr/bin`), then press **r**."
		elseif string.find(problem.text, "server status", 1, true) then "Press **r** to try again."
		else "`hc server status` says whether herdr-core is running. Press **r** to try again."
	local children: { Node } = {
		ui.node("row", { key = "end", gap = "sm" }, {
			button("Retry", "retry", { icon = "repeat", keys = { "r" } }),
		}),
		ui.md(problem.text .. " " .. help),
	}
	if problem.detail and problem.detail ~= "" then
		table.insert(children, ui.code(problem.detail :: string))
	end
	return ui.card(
		{ ui.span(if problem.kind == "missing" then "hc not found" else "Could not list hc terminals", "strong") },
		children,
		{ key = "view", icon = "warn", tone = "error", ["end"] = "main.view.end" }
	)
end

local LEGEND: { { string } } = {
	{ "↑↓", "select" },
	{ "/", "search" },
	{ "S", "sort" },
	{ "space", "fold" },
	{ "1–4 tab", "filter" },
	{ "[/]", "needs you" },
}
local LEGEND_SHORT: { { string } } = {
	{ "↑↓", "select" },
	{ "/", "search" },
	{ "tab", "filter" },
	{ "[/]", "needs" },
}

local function legend(compact: boolean): Node
	local spans: { Span | string } = {}
	local entries: { { string } } = if compact then LEGEND_SHORT else LEGEND
	for _, entry in entries do
		table.insert(spans, ui.span(entry[1], "key"))
		table.insert(spans, ui.span(" " .. entry[2] .. "  ", "muted"))
	end
	return ui.node("text", { key = "keys", spans = spans })
end

local function dock_view(state: State, compact: boolean): Node
	local lines: { Node } = {}
	local n = state.notice
	if n and os.time() - n.at < NOTICE_S then
		table.insert(lines, ui.node("text", { key = "notice", spans = { ui.span(n.text, n.tone) } }))
	end
	local problem = state.problem
	if problem and state.terms then
		table.insert(lines, ui.node("text", {
			key = "problem",
			spans = { ui.span(problem.text, "warning"), ui.span("  showing the last list", "muted") },
		}))
	end
	if not state.inbox then table.insert(lines, legend(compact)) end
	return ui.node("col", { role = "herd.dock" }, { ui.lines(lines) })
end

local function move(state: State, to: number)
	local n = #state.rows
	local i = math.clamp(to, 1, math.max(1, n))
	local r = state.rows[i]
	if r then
		set_cursor(state, r.term.address, i)
	end
end

local function set_filter(state: State, filter: string)
	if FILTER_LABEL[filter] == nil or filter == state.filter then
		return
	end
	state.filter = filter
	rebuild(state)
end

local function cycle_filter(state: State, step: number)
	local at = table.find(FILTERS, state.filter) or 1
	set_filter(state, FILTERS[(at - 1 + step) % #FILTERS + 1])
end

local function toggle_subtree(state: State)
	if state.subtree then
		state.subtree = nil
	else
		local t = selected(state)
		if not t then
			set_notice(state, "No terminal selected.", "muted")
			return
		end
		state.subtree = t.address
	end
	rebuild(state)
end

local function selected_row(state: State): Row?
	local r = state.rows[state.index]
	if r and r.term.address == state.cursor then
		return r
	end
	if state.cursor then
		for i, row in state.rows do
			if row.term.address == state.cursor then
				state.index = i
				return row
			end
		end
	end
	return nil
end

local function select_address(state: State, address: string): boolean
	for i, r in state.rows do
		if r.term.address == address then
			move(state, i)
			return true
		end
	end
	return false
end

local function cycle_sort(state: State)
	local cur = state.sort
	local next_mode: common.SortMode = if cur == "tree" then "urgency"
		elseif cur == "urgency" then "turns"
		elseif cur == "turns" then "name"
		else "tree"
	state.sort = next_mode
	rebuild(state)
	pcall(function() state.cx:save() end)
	set_notice(state, "Sorted by " .. common.SORT_LABELS[next_mode] .. ".", "muted")
end

local function toggle_collapse(state: State)
	if state.sort ~= "tree" then return end
	local row = selected_row(state)
	if not row or not row.has_children then return end
	local addr = row.term.address
	if state.collapsed[addr] then
		state.collapsed[addr] = nil
	else
		state.collapsed[addr] = true
	end
	rebuild(state)
end

local function jump_to_parent(state: State)
	local t = selected(state)
	if not t or not t.parent then
		set_notice(state, "No parent terminal in view", "muted")
		return
	end
	local parent_addr = t.parent :: string
	if select_address(state, parent_addr) then
		return
	end
	local parent = state.by_addr[parent_addr]
	if parent then
		if state.subtree and state.subtree ~= parent_addr then
			state.subtree = nil
		end
		if not tree.matches(state.filter, parent) then
			state.filter = "all"
		end
		state.search = ""
		state.searching = false
		expand_ancestors(state, parent_addr)
		state.collapsed[parent_addr] = nil
		set_cursor(state, parent_addr, 1)
		rebuild(state)
		if state.cursor == parent_addr then
			return
		end
	end
	set_notice(state, "No parent terminal in view", "muted")
end

local function clip_utf8_plain(s: string, max_chars: number): string
	local len = utf8.len(s)
	if len == nil then
		return string.sub(s, 1, max_chars)
	end
	if len <= max_chars then
		return s
	end
	local cut = utf8.offset(s, max_chars + 1)
	return if cut then string.sub(s, 1, cut - 1) else s
end

local function toggle_log_tail(state: State)
	if state.logs == nil then
		local t = selected(state)
		if not t then
			set_notice(state, "No terminal selected.", "muted")
			return
		end
		state.log_tail = true
		if read_logs(state, t.address) then
			set_notice(state, "Live-tailing logs every 1.5s.", "muted")
		else
			stop_log_tail(state)
		end
		return
	end
	if state.log_tail then
		stop_log_tail(state)
		set_notice(state, "Paused live logs.", "muted")
	else
		local addr = (state.logs :: Logs).address
		state.log_tail = true
		if read_logs(state, addr, true) then
			schedule_log_tail(state)
			set_notice(state, "Live-tailing logs every 1.5s.", "muted")
		else
			stop_log_tail(state)
			if not state.by_addr[addr] then
				set_notice(state, "Cannot tail logs: terminal left hc ls.", "muted")
			end
		end
	end
end

local function cycle_log_depth(state: State)
	local at = table.find(LOG_DEPTHS, state.log_lines) or 1
	state.log_lines = LOG_DEPTHS[(at % #LOG_DEPTHS) + 1]
	pcall(function() state.cx:save() end)
	if state.logs then
		read_logs(state, (state.logs :: Logs).address)
	end
end

local function toggle_finished(state: State)
	state.finished = not state.finished
	if state.observed then present(state) end
	sync_widget()
	set_notice(state, if state.finished then "Showing finished terminals." else "Hiding finished terminals.", "muted")
end

local function toggle_mute(state: State)
	state.muted = not state.muted
	set_notice(state, if state.muted then "Toasts muted." else "Toasts on.", "muted")
end

local function enqueue_window(state: State, verb: string, address: string, label: string): common.WindowRequest?
	if #state.requests >= 16 then
		set_notice(state, "Too many pending Herd actions; wait for a window to respond.", "warning")
		return nil
	end
	request_serial += 1
	local term = state.by_addr[address]
	local read = verb == "watch" or verb == "float" or verb == "dock" or verb == "park"
	local request: common.WindowRequest = {
		id = tostring(tern.now()) .. ":" .. request_serial,
		verb = verb, address = address, label = label,
		hc = hc.resolved_path(), expires = tern.now() + 5000,
		mode = if verb == "attach" or verb == "attach_new" then "write"
			elseif read then "read" else nil,
		agent = if read and term and agent_like(term) then true else nil,
		generation = state.scope_epoch,
		selection = state.artifact.epoch,
		viewer_owner = if read then state.viewer_owner else nil,
		scopes = if verb == "scope" then recent_scopes() else nil,
	}
	table.insert(state.requests, request)
	state.request_timers[request.id] = tern.timer(5000, function()
		state.request_timers[request.id] = nil
		if not alive(state) then return end
		for i, pending in state.requests do
			if pending.id == request.id then
				table.remove(state.requests, i)
				if verb == "artifact_check" then
					local entry = state.artifact
					if entry.epoch == request.selection then
						entry.waiting, entry.loading = false, false
						entry.error = "Local artifacts unavailable: no window confirmed a local Tern host."
					end
				elseif verb == "start_agent" then
					set_notice(state, "No Herd window opened the agent menu; try again.", "warning")
				elseif verb == "attach_new" then
					set_notice(state, "No Herd window attached " .. label .. "; try again.", "warning")
				else
					set_notice(state, "No Herd window completed " .. verb .. " for " .. label .. "; try again.", "warning")
				end
				state.cx:render()
				break
			end
		end
	end)
	return request
end

local function agent_options(): { common.AgentOption }
	local found: { common.AgentOption } = {}
	for _, option in common.AGENTS do
		if common.find_executable(option.command) then
			table.insert(found, option)
		end
	end
	return if #found > 0 then found else common.AGENTS
end

-- hc keeps names unique among live terminals; finished ones free theirs.
local function fresh_name(state: State, base: string): string
	local used: { [string]: boolean } = {}
	local terms: { Term } = state.terms or {}
	for _, term in terms do
		if term.state == "live" and term.name then used[term.name] = true end
	end
	if not used[base] then return base end
	for i = 2, 99 do
		local name = base .. "-" .. i
		if not used[name] then return name end
	end
	return base .. "-" .. tostring(os.time())
end

local function clean_name_base(raw: string): string
	local base = common.leaf(raw)
	base = string.gsub(string.lower(base), "%.exe$", "")
	base = string.gsub(base, "[^%w_%-]", "-")
	base = string.gsub(base, "%-+", "-")
	base = string.match(base, "^%-*(.-)%-*$") or ""
	if base == "" then
		return "term"
	end
	return string.sub(base, 1, 24)
end

local function ask_start_agent(state: State, cwd: string?)
	if state.templates_busy then return end
	for _, pending in state.requests do
		if pending.verb == "start_agent" then return end
	end
	local target_cwd = if cwd and cwd ~= "" and common.is_absolute(cwd) then cwd else nil
	local generation = state.scope_epoch
	local function open_picker(templates: { common.TemplateOption })
		if not alive(state) or state.scope_epoch ~= generation then return end
		for _, pending in state.requests do
			if pending.verb == "start_agent" then return end
		end
		local request = enqueue_window(state, "start_agent", "", "an agent")
		if request then
			request.agents = agent_options()
			request.templates = templates
			request.cwd = target_cwd
		end
		state.cx:render()
	end
	state.templates_busy = true
	local spawn_error = hc.run(hc.templates_args(), TEMPLATES_TIMEOUT_MS, function(result)
		if not alive(state) or state.scope_epoch ~= generation then return end
		state.templates_busy = false
		local templates: { common.TemplateOption }
		if result.status == 0 then
			templates = hc.parse_templates(result.stdout)
			state.templates_cache = templates
		else
			templates = state.templates_cache or {}
		end
		open_picker(templates)
	end)
	if spawn_error then
		state.templates_busy = false
		open_picker(state.templates_cache or {})
	end
end

local function start_agent(state: State, data: { [string]: any })
	if state.start_busy then
		set_notice(state, "An agent is still starting; wait for its result.", "warning")
		return
	end
	local target_cwd = if str(data.cwd) and common.is_absolute(data.cwd) then data.cwd :: string else state.cx.cwd
	local name: string
	local display_label: string
	local command: { string }
	if str(data.id) then
		local id = data.id :: string
		local chosen: common.AgentOption? = nil
		for _, option in common.AGENTS do
			if option.id == id then chosen = option; break end
		end
		if chosen == nil then
			set_notice(state, "Unknown agent: " .. id, "error")
			return
		end
		local option = chosen :: common.AgentOption
		name = fresh_name(state, option.id)
		display_label = option.label
		command = { option.command }
		local extra_args: { string } = option.args or {}
		for _, extra in extra_args do
			table.insert(command, extra)
		end
	elseif str(data.template) then
		local tpl = data.template :: string
		if #tpl > 128 or string.sub(tpl, 1, 1) == "-" or string.find(tpl, "%c") then
			set_notice(state, "Invalid template name.", "error")
			return
		end
		name = fresh_name(state, clean_name_base(tpl))
		display_label = tpl
		command = { tpl }
	elseif data.shell == true then
		name = fresh_name(state, "shell")
		display_label = "shell"
		command = {}
	elseif type(data.command) == "table" then
		local raw_cmd = data.command
		local n = #raw_cmd
		if n == 0 then
			set_notice(state, "Custom command cannot be empty.", "warning")
			return
		end
		if n > 32 then
			set_notice(state, "Invalid custom command arguments.", "error")
			return
		end
		local key_count = 0
		for k in raw_cmd do
			key_count += 1
			if type(k) ~= "number" or k % 1 ~= 0 or k < 1 or k > n then
				set_notice(state, "Invalid custom command arguments.", "error")
				return
			end
		end
		if key_count ~= n then
			set_notice(state, "Invalid custom command arguments.", "error")
			return
		end
		local argv: { string } = {}
		for i = 1, n do
			local part = raw_cmd[i]
			if type(part) ~= "string" or part == "" or string.find(part, "[%z\r\n]") then
				set_notice(state, "Invalid custom command arguments.", "error")
				return
			end
			table.insert(argv, part)
		end
		local base = if str(data.name) then clean_name_base(data.name :: string) else clean_name_base(argv[1])
		name = fresh_name(state, base)
		display_label = argv[1]
		command = argv
	else
		set_notice(state, "Unsupported start request.", "error")
		return
	end
	local args = hc.run_agent_args({
		name = name,
		cwd = target_cwd,
		run = state.run,
		command = command,
	})
	local generation = state.scope_epoch
	state.start_busy = true
	set_notice(state, "Starting " .. display_label .. "…", "muted")
	state.cx:render()
	local spawn_error = hc.run(args, START_TIMEOUT_MS, function(result)
		if not alive(state) then return end
		state.start_busy = false
		if result.status ~= 0 then
			set_notice(state, hc.failure(result, "hc run", START_TIMEOUT_MS).text, "error")
			state.cx:render()
			return
		end
		local address: string? = nil
		local said_name: string? = nil
		local ok, decoded = pcall(tern.json.decode, result.stdout)
		if ok and type(decoded) == "table" then
			address = str(decoded.address)
			said_name = str(decoded.name)
		end
		if address == nil then
			set_notice(state, "hc started " .. display_label .. " but printed no address; check hc ls.", "warning")
			state.cx:render()
			refresh(state, true)
			return
		end
		local started = address :: string
		local label = (said_name or name) .. " (" .. started .. ")"
		set_notice(state, "Started " .. display_label .. " as " .. label .. ".", "success")
		if state.scope_epoch == generation then
			state.inbox = false
			set_cursor(state, started, 1)
		end
		enqueue_window(state, "attach_new", started, label)
		refresh(state, true)
		state.cx:render()
	end)
	if spawn_error then
		state.start_busy = false
		set_notice(state, "Tern could not start hc: " .. spawn_error, "error")
		state.cx:render()
	end
end

-- Discovery waits for one window to confirm that this Herd source belongs
-- to its local Tern host. In particular, never stat a remote-looking cwd.
schedule_artifacts = function(state: State, force: boolean?)
	local term = if state.cursor then state.by_addr[state.cursor :: string] else nil
	local entry = state.artifact
	local specs = state.artifact_specs
	local signature = state.artifact_config_sig
	if entry.signature ~= signature or entry.address ~= state.cursor
		or entry.cwd ~= (if term then term.cwd else nil) then
		invalidate_artifacts(state, specs, signature)
		entry = state.artifact
		entry.cwd = if term then term.cwd else nil
	end
	if not term then return end
	local terminal: Term = term
	if state.artifact_timer or entry.waiting then return end
	if state.artifact_busy then
		if not entry.loading then state.artifact_pending = true; entry.loading = true end
		return
	end
	if not force and entry.at and tern.now() - (entry.at :: number) < ARTIFACT_MAX_AGE_MS then return end
	local latest_specs = artifacts.config()
	local latest_sig = artifacts.signature(latest_specs)
	if latest_sig ~= state.artifact_config_sig then
		state.artifact_specs = latest_specs
		state.artifact_config_sig = latest_sig
		invalidate_artifacts(state, latest_specs, latest_sig)
		entry = state.artifact
		entry.cwd = terminal.cwd
	end
	entry.loading = true
	state.artifact_timer = tern.timer(DETAIL_DEBOUNCE_MS, function()
		if not alive(state) then return end
		state.artifact_timer = nil
		if state.artifact ~= entry then return end
		entry.at = tern.now()
		if #entry.specs == 0 then
			entry.loading = false
		elseif is_remote(terminal.address) then
			entry.loading = false
			entry.error = "Artifacts open for local hc terminals only."
		elseif not common.is_absolute(terminal.cwd) then
			entry.loading = false
			entry.error = "hc reports no absolute working directory for local artifacts."
		else
			local request = enqueue_window(state, "artifact_check", terminal.address, short_of(terminal))
			if request then
				request.selection = entry.epoch
				request.config = entry.signature
				entry.waiting = true
			else
				entry.loading = false
				entry.error = "Local artifact check could not be queued."
			end
		end
		state.cx:render()
	end)
end

local function artifact_context(state: State, value: string)
	local ok, context = pcall(tern.json.decode, value)
	local entry = state.artifact
	if not ok or type(context) ~= "table" or not entry.waiting
		or context.generation ~= state.scope_epoch or context.selection ~= entry.epoch
		or context.config ~= entry.signature or context.address ~= entry.address
		or state.cursor ~= entry.address then return end
	local latest_specs = artifacts.config()
	local latest_sig = artifacts.signature(latest_specs)
	if entry.signature ~= latest_sig then
		state.artifact_specs = latest_specs
		state.artifact_config_sig = latest_sig
		schedule_artifacts(state, true)
		return
	end
	entry.waiting = false
	if context["local"] ~= true then
		entry.loading = false
		entry.error = "Local artifacts unavailable for a remote or unknown Tern host."
		return
	end
	local term = if entry.address then state.by_addr[entry.address :: string] else nil
	if not term or term.cwd ~= entry.cwd or is_remote(term.address) then return end
	if state.artifact_busy then state.artifact_pending = true; return end
	state.artifact_busy = true
	local generation = state.scope_epoch
	artifacts.scan(term.cwd, entry.specs, function(matches, err)
		if not alive(state) then return end
		state.artifact_busy = false
		if state.artifact == entry and state.scope_epoch == generation and state.cursor == entry.address then
			entry.matches, entry.error, entry.loading = matches, err, false
		end
		local pending = state.artifact_pending
		state.artifact_pending = false
		schedule_artifacts(state, pending)
		state.cx:render()
	end)
end

local function open_artifact(state: State, index: number?)
	schedule_artifacts(state)
	local entry = state.artifact
	local match = if index then entry.matches[index :: number] else nil
	local term = if state.cursor then state.by_addr[state.cursor :: string] else nil
	if not term or is_remote(term.address) or term.address ~= entry.address or term.cwd ~= entry.cwd
		or entry.loading or entry.error or not match or not match.path then
		set_notice(state, "No current local artifact is available for this selection.", "muted")
		return
	end
	local request = enqueue_window(state, "artifact_open", term.address, match.label)
	if request then request.path, request.selection, request.config = match.path, entry.epoch, entry.signature end
end

-- Bare `hc --json` retains Terminal.labels, unlike the reduced `hc ls` projection.
local function choose_scope(state: State)
	if state.scope_busy then return end
	state.scope_busy = true
	local generation = state.scope_epoch
	local spawn_error = hc.run({ "--json" }, LS_TIMEOUT_MS, function(result)
		if not alive(state) then return end
		state.scope_busy = false
		if state.scope_epoch ~= generation then return end
		local found_scopes, parsed = hc.parse_full_scopes(result.stdout)
		if result.status == 0 and parsed then
			for _, run in found_scopes do
				remember_scope(run)
			end
		else
			set_notice(state, "Run discovery unavailable; choose a remembered label or type one.", "warning")
		end
		enqueue_window(state, "scope", state.run or "", "Run scope")
		sync_activity(state)
		state.cx:render()
	end)
	if spawn_error then
		state.scope_busy = false
		enqueue_window(state, "scope", state.run or "", "Run scope")
		state.cx:render()
	end
end

local function clean_inline(text: string, max_len: number): string
	local one = string.gsub(text, "[%c]+", " ")
	one = string.gsub(one, "%s+", " ")
	one = string.match(one, "^%s*(.-)%s*$") or ""
	return clip_utf8_plain(one, max_len)
end

-- Ask one window to do `verb` for the selected terminal. Never broadcast an
-- open effect: replicas without window.luau would launch a system browser.
local function ask_window(state: State, verb: string)
	if verb == "scope" then
		choose_scope(state)
		return
	end
	if verb == "prune_finished" then
		local finished = finished_terms(state)
		if #finished == 0 then
			set_notice(state, "No finished terminals to prune.", "muted")
			return
		end
		if state.prune_busy then
			set_notice(state, "Prune is already running.", "warning")
			return
		end
		local req = enqueue_window(state, "prune_finished", "", #finished .. " finished terminals")
		if req then req.count = #finished end
		return
	end
	local t = selected(state)
	if not t then
		set_notice(state, "No terminal selected.", "muted")
		return
	end
	local term: Term = t
	if verb == "interrupt" and not interruptible(term) then
		set_notice(state, label_of(term) .. " is " .. status_of(term) .. "; nothing to interrupt.", "muted")
		return
	end
	if (verb == "send" or verb == "keys" or verb == "kill" or verb == "label") and term.state ~= "live" then
		set_notice(state, label_of(term) .. " has finished.", "muted")
		return
	end
	if verb == "worktree" then
		if is_remote(term.address) then
			set_notice(state, label_of(term) .. " runs on another machine; worktrees open on this one only.", "muted")
			return
		end
		if term.cwd == "" then
			set_notice(state, "hc reports no working directory for " .. label_of(term) .. ".", "muted")
			return
		end
		enqueue_window(state, verb, term.cwd, short_of(term))
		return
	end
	if verb == "label" then
		local req = enqueue_window(state, "label", term.address, label_of(term))
		if req then
			local detail = state.details[term.address]
			local info = if detail then detail.info else nil
			if info and info.labels then
				req.labels = table.clone(info.labels)
			elseif state.run then
				req.labels = { run = state.run :: string }
			end
		end
		return
	end
	if verb == "ask_carly" then
		local detail = state.details[term.address]
		local info = if detail then detail.info else nil
		local msg = if info and info.status_msg then clean_inline(info.status_msg, 180) else nil
		local summary_text = "Herd terminal " .. clean_inline(label_of(term), 80)
			.. " (" .. clean_inline(term.agent, 40) .. ") is " .. status_of(term)
			.. (if msg and msg ~= "" then ": " .. msg else "")
			.. (if term.cwd ~= "" then " in " .. clean_inline(tilde(term.cwd), 100) else "")
			.. ". Please inspect what it needs."
		local req = enqueue_window(state, "ask_carly", term.address, label_of(term))
		if req then req.summary_text = summary_text end
		return
	end
	enqueue_window(state, verb, term.address, label_of(term))
end

local function on_action(state: State, _cx: BlockCx, act_name: string, value: string?)
	expire_viewer(state)
	if (act_name == "herd_claim" or act_name == "herd_ack") and value then
		local ok, claim = pcall(tern.json.decode, value)
		if ok and type(claim) == "table" and type(claim.owner) == "string" then
			for i, request in state.requests do
				if request.id == claim.id and tern.now() < request.expires then
					if act_name == "herd_claim" and request.owner == nil then
						if request.mode == "read" then
							if state.viewer_owner ~= nil and state.viewer_owner ~= claim.owner then return end
							state.viewer_owner, state.viewer_until = claim.owner, tern.now() + 3000
							request.viewer_owner = claim.owner
						end
						request.owner = claim.owner
					elseif act_name == "herd_ack" and request.owner == claim.owner then
						cancel_request_timer(state, request.id)
						table.remove(state.requests, i)
					end
					break
				end
			end
		end
		return
	end
	if (act_name == "herd_viewer_claim" or act_name == "herd_viewer_state" or act_name == "herd_viewer_notice") and value then
		local ok, snapshot = pcall(tern.json.decode, value)
		if not ok or type(snapshot) ~= "table"
			or snapshot.generation ~= state.scope_epoch or snapshot.selection ~= state.artifact.epoch
			or snapshot.address ~= state.cursor or snapshot.hc ~= hc.resolved_path()
			or type(snapshot.owner) ~= "string" or #snapshot.owner == 0 or #snapshot.owner > 4096 then return end
		if act_name == "herd_viewer_claim" then
			if state.viewer_owner == nil then
				state.viewer_owner, state.viewer_until = snapshot.owner, tern.now() + 3000
			end
			return
		end
		if state.viewer_owner ~= snapshot.owner then return end
		if act_name == "herd_viewer_notice" then
			if type(snapshot.text) == "string" and #snapshot.text <= 4096 then
				set_notice(state, snapshot.text, "muted")
			end
		elseif snapshot.state == "none" or snapshot.state == "tiled"
			or snapshot.state == "floating" or snapshot.state == "parked" then
			local pane = snapshot.pane
			if snapshot.state ~= "none" and (type(pane) ~= "number" or pane < 0 or pane % 1 ~= 0) then return end
			state.viewer_until = tern.now() + 3000
			state.viewer = { state = snapshot.state, pane = if snapshot.state == "none" then nil else pane }
		end
		return
	end
	if act_name == "herd_artifact_context" and value then
		artifact_context(state, value)
		return
	elseif act_name == "herd_artifact_specs_changed" then
		local specs = artifacts.config()
		local sig = artifacts.signature(specs)
		for _, recipient in running do
			if alive(recipient) then
				recipient.artifact_specs = specs
				recipient.artifact_config_sig = sig
				invalidate_artifacts(recipient, specs, sig)
				schedule_artifacts(recipient, true)
				recipient.cx:render()
			end
		end
		return
	elseif act_name == "artifact" then
		open_artifact(state, if value then tonumber(value) else nil)
		return
	end
	if act_name == "retry" or act_name == "refresh" then
		refresh(state, true)
		sync_activity(state)
	elseif act_name == "activity" then
		state.inbox = not state.inbox
		if state.inbox then
			state.searching = false
		end
		state.clear_armed = nil
		sync_activity(state)
	elseif act_name == "activity_back" then
		state.inbox = false
		state.clear_armed = nil
	elseif act_name == "activity_read" then
		activity.mark_read(state.run)
		sync_activity(state)
	elseif act_name == "activity_clear" then
		if state.clear_armed then
			state.clear_armed = nil
			activity.clear(state.run)
			sync_activity(state)
		else
			state.clear_armed = true
		end
	elseif act_name == "activity_clear_cancel" then
		state.clear_armed = nil
	elseif act_name == "start_agent" then
		ask_start_agent(state)
	elseif act_name == "start_agent_here" then
		local t = selected(state)
		if t and is_remote(t.address) then
			set_notice(state, label_of(t) .. " runs on another machine; local agents start here only.", "muted")
		elseif t and t.cwd ~= "" and common.is_absolute(t.cwd) then
			ask_start_agent(state, t.cwd)
		else
			ask_start_agent(state)
		end
	elseif act_name == "herd_start_in_dir" and value then
		local ok, data = pcall(tern.json.decode, value)
		if ok and type(data) == "table" and str(data.cwd) and common.is_absolute(data.cwd) then
			ask_start_agent(state, data.cwd :: string)
		end
	elseif act_name == "herd_start" and value then
		local ok, data = pcall(tern.json.decode, value)
		if ok and type(data) == "table" then start_agent(state, data) end
	elseif act_name == "scope" then
		ask_window(state, "scope")
	elseif act_name == "herd_scope" and value then
		local ok, run = pcall(tern.json.decode, value)
		if ok and type(run) == "string" then switch_scope(state, run) end
	elseif act_name == "herd_next" and (value == "1" or value == "-1") then
		next_needs(state, if value == "1" then 1 else -1)
	elseif act_name == "finished" then
		toggle_finished(state)
	elseif act_name == "mute" then
		toggle_mute(state)
	elseif act_name == "sort" then
		cycle_sort(state)
	elseif act_name == "clear_search" then
		state.search = ""
		state.searching = false
		rebuild(state)
	elseif act_name == "toggle_collapse" then
		toggle_collapse(state)
	elseif act_name == "copy_address" then
		local t = selected(state)
		if t then
			state.cx:copy(t.address)
			set_notice(state, "Copied address " .. t.address, "muted")
		else
			set_notice(state, "No terminal selected.", "muted")
		end
	elseif act_name == "copy_cwd" then
		local t = selected(state)
		if t and t.cwd ~= "" then
			state.cx:copy(t.cwd)
			set_notice(state, "Copied worktree path", "muted")
		elseif t then
			set_notice(state, "hc reports no working directory for " .. label_of(t) .. ".", "muted")
		else
			set_notice(state, "No terminal selected.", "muted")
		end
	elseif act_name == "jump_parent" then
		jump_to_parent(state)
	elseif act_name == "rm" then
		local t = selected(state)
		if not t then
			set_notice(state, "No terminal selected.", "muted")
		elseif t.state == "live" then
			set_notice(state, label_of(t) .. " is still live; kill it first.", "warning")
		else
			act(state, "rm", hc.rm_args(t.address), label_of(t))
		end
	elseif act_name == "watch" or act_name == "attach" or act_name == "float" or act_name == "dock" or act_name == "park"
		or act_name == "send" or act_name == "keys" or act_name == "interrupt" or act_name == "kill"
		or act_name == "label" or act_name == "ask_carly" or act_name == "prune_finished" or act_name == "worktree" then
		ask_window(state, act_name)
	elseif act_name == "logs" then
		read_logs(state)
	elseif act_name == "logs_again" and state.logs then
		read_logs(state, (state.logs :: Logs).address)
	elseif act_name == "logs_tail" then
		toggle_log_tail(state)
	elseif act_name == "logs_depth" then
		cycle_log_depth(state)
	elseif act_name == "logs_copy" then
		if state.logs and state.logs.text and state.logs.text ~= "" then
			state.cx:copy(state.logs.text :: string)
			set_notice(state, "Copied logs", "muted")
		end
	elseif act_name == "close_logs" then
		stop_log_tail(state)
		state.pending_read = nil
		state.logs = nil
	elseif act_name == "focus" then
		toggle_subtree(state)
	elseif act_name == "clear_focus" then
		state.subtree = nil
		rebuild(state)
	elseif act_name == "herd_send" and value then
		local ok, data = pcall(tern.json.decode, value)
		if ok and type(data) == "table" and str(data.address) and type(data.text) == "string" and data.generation == state.scope_epoch then
			local t = state.by_addr[data.address]
			if not t or t.state ~= "live" then
				set_notice(state, "Not sent: " .. data.address .. " is no longer live.", "warning")
			else
				act(state, "send", hc.send_args(data.address, data.text), label_of(t))
			end
		end
	elseif act_name == "herd_keys" and value then
		local ok, data = pcall(tern.json.decode, value)
		if not ok or type(data) ~= "table" or data.generation ~= state.scope_epoch or not str(data.address) or type(data.keys) ~= "table" then return end
		local t = state.by_addr[data.address]
		if not t or t.state ~= "live" then
			set_notice(state, "Not sent: " .. data.address .. " is no longer live.", "warning")
			return
		end
		local clean_keys: { string } = {}
		for _, k in data.keys do
			if type(k) ~= "string" or k == "" or #k > 64 or string.find(k, "%c") or #clean_keys >= 16 then
				set_notice(state, "Invalid key sequence.", "warning")
				return
			end
			table.insert(clean_keys, k)
		end
		if #clean_keys == 0 then return end
		act(state, "keys", hc.keys_args(data.address, clean_keys), label_of(t))
	elseif act_name == "herd_interrupt" and value and value ~= "" then
		local ok, data = pcall(tern.json.decode, value)
		if not ok or type(data) ~= "table" or data.generation ~= state.scope_epoch or type(data.address) ~= "string" then return end
		local t = state.by_addr[data.address]
		if not t then
			set_notice(state, "Not interrupted: " .. data.address .. " left the list.", "warning")
		elseif not interruptible(t) then
			set_notice(state, "Not interrupted: " .. label_of(t) .. " is " .. status_of(t) .. " now.", "warning")
		else
			act(state, "interrupt", hc.interrupt_args(data.address), label_of(t))
		end
	elseif act_name == "herd_kill" and value and value ~= "" then
		local ok, data = pcall(tern.json.decode, value)
		if not ok or type(data) ~= "table" or data.generation ~= state.scope_epoch or type(data.address) ~= "string" then return end
		local t = state.by_addr[data.address]
		if not t or t.state ~= "live" then
			set_notice(state, "Not killed: " .. data.address .. " is no longer live.", "warning")
		else
			act(state, "kill", hc.kill_args(data.address), label_of(t))
		end
	elseif act_name == "herd_prune_finished" and value and value ~= "" then
		local ok, data = pcall(tern.json.decode, value)
		if not ok or type(data) ~= "table" or data.generation ~= state.scope_epoch then return end
		prune_finished(state)
	elseif act_name == "herd_label" and value and value ~= "" then
		local ok, data = pcall(tern.json.decode, value)
		if not ok or type(data) ~= "table" or data.generation ~= state.scope_epoch or not str(data.address) or type(data.pairs) ~= "table" then return end
		local t = state.by_addr[data.address]
		if not t or t.state ~= "live" then
			set_notice(state, "Labels not updated: " .. data.address .. " is no longer live.", "warning")
			return
		end
		local clean_pairs: { string } = {}
		for _, pair in data.pairs do
			if type(pair) ~= "string" or #pair > 128
				or not string.match(pair, "^[%w_][%w_%-%.]*=[^%c]*$") or #clean_pairs >= 8 then
				set_notice(state, "Invalid label pair; use up to 8 k=v entries (k= removes).", "warning")
				return
			end
			table.insert(clean_pairs, pair)
		end
		if #clean_pairs == 0 then return end
		act(state, "label", hc.label_args(data.address, clean_pairs), label_of(t), data.address)
	end
end

tern.block.define("herd", {
	font = "sans",

	init = function(cx: BlockCx, args: { string }, saved: any): State
		local previous = running[cx.pane]
		if previous then
			retire(previous)
		end
		local s: any = if type(saved) == "table" then saved else {}
		local run: string? = nil
		local initial_action: string? = nil
		for _, a in args do
			local v = string.match(a, "^run=(.+)$")
			if v then
				run = v
			end
			local action = string.match(a, "^initial_action=(.+)$")
			if action == "scope" or action == "start_agent" or action == "herd_next=1" or action == "herd_next=-1"
				or (action ~= nil and string.sub(action, 1, 18) == "herd_start_in_dir=") then
				initial_action = action
			end
		end
		if s.run ~= nil then
			run = common.scope(s.run)
		else
			local ok, entries = pcall(tern.kv.get, common.KV_PANE_SCOPES)
			if ok and type(entries) == "table" then
				for _, entry in entries do
					if type(entry) == "table" and entry.pane == cx.pane then run = common.scope(entry.run); break end
				end
			end
		end
		local artifact_specs = artifacts.config()
		local artifact_sig = artifacts.signature(artifact_specs)
		remember_scope(run)
		local filter = str(s.filter)
		local state: State = {
			cx = cx,
			run = run,
			scopes = recent_scopes(),
			terms = nil,
			observed = nil,
			by_addr = {},
			kids = {},
			rows = {},
			cursor = str(s.cursor),
			index = 1,
			hidden = 0,
			machines = {},
			remotes = 0,
			loading = false,
			pending_refresh = false,
			pending_manual = false,
			gen = 0,
			scope_epoch = tern.now(),
			fetched = nil,
			last_stdout = nil,
			last_age_render = os.time(),
			problem = nil,
			timer = nil,
			filter = if filter and FILTER_LABEL[filter] then filter else "all",
			subtree = str(s.subtree),
			sort = valid_sort(s.sort),
			search = "",
			searching = false,
			collapsed = {},
			finished = s.finished == true,
			muted = s.muted == true,
			seen = {},
			inbox = false,
			activity = activity.list(run),
			unread = activity.unread(run),
			activity_problem = activity.status(),
			details = {},
			detail_timer = nil,
			detail_busy = false,
			pending_detail = nil,
			pending_detail_force = nil,
			artifact_specs = artifact_specs,
			artifact_config_sig = artifact_sig,
			artifact = {
				epoch = 0, specs = artifact_specs, signature = artifact_sig,
				matches = {}, loading = false, waiting = false,
			},
			viewer = { state = "none" },
			viewer_owner = nil,
			viewer_until = 0,
			artifact_timer = nil,
			artifact_busy = false,
			artifact_pending = false,
			read_busy = false,
			act_busy = false,
			start_busy = false,
			scope_busy = false,
			prune_busy = false,
			prune_serial = 0,
			templates_busy = false,
			templates_cache = nil,
			pending_read = nil,
			pending_next = nil,
			log_lines = valid_log_lines(s.log_lines),
			log_tail = false,
			log_tail_timer = nil,
			logs = nil,
			notice = nil,
			last_block_status = nil,
			requests = {},
			request_timers = {},
		}
		running[cx.pane] = state
		sync_widget()
		refresh(state)
		poll(state)
		-- Launch actions are for the first init only, never replayed on restore.
		if saved == nil and initial_action then
			local name, value = string.match(initial_action, "^([%w_]+)=(.*)$")
			on_action(state, cx, name or initial_action, value)
		end
		return state
	end,

	title = function(_state: State): string?
		return "Herd"
	end,

	view = function(state: State, cx: BlockCx): BlockView
		local lay = layout(state, cx.cols)
		local wide = lay.beside
		local compact = lay.narrow
		local c = tree.counts(state.terms)
		local main: { Node } = { fixed(head_view(state)) }
		if state.inbox then
			table.insert(main, activity_view(state))
		elseif state.terms then
			table.insert(main, fixed(stats_view(state, c)))
			local m = machines_view(state)
			if m then
				table.insert(main, fixed(m))
			end
			table.insert(main, fixed(tabs_view(state, c)))
			local floor = list_floor(state)
			local n = #state.rows
			local natural = table_h(n + 1)
			local list_children: { Node } = {}
			local search_bar = search_view(state)
			if search_bar then table.insert(list_children, fixed(search_bar)) end
			local toolbar = toolbar_view(state)
			if toolbar then table.insert(list_children, fixed(toolbar)) end
			table.insert(list_children, table_box(state, lay, floor ~= nil))
			local list = ui.node("col", {
				key = "list",
				gap = "sm",
				grow = if wide or floor then 1 else nil,
				basis = if wide or floor then 0 else "content",
				min = if floor and not wide then { h = floor .. "lines" } else nil,
				max = if floor and not wide then { h = natural .. "lines" } else nil,
			}, list_children)
			local card, card_lines = detail_view(state, wide, cx.cols)
			if wide then
				local card_h = card_lines + 2
				table.insert(main, ui.node("row", {
					key = "view",
					gap = "lg",
					align = "stretch",
					grow = if floor then 1 else nil,
					basis = if floor then 0 else "content",
					min = if floor then { h = math.max(floor, card_h) .. "lines" } else nil,
				}, { list, card }))
			else
				table.insert(main, fixed(card))
				table.insert(main, list)
			end
			if state.logs then
				table.insert(main, fixed(logs_view(state, state.logs :: Logs)))
			end
		elseif state.problem then
			local m = machines_view(state)
			if m then
				table.insert(main, m)
			end
			table.insert(main, problem_view(state.problem :: Problem))
		else
			table.insert(main, ui.node("skeleton", { key = "stats", shape = "card", tiles = 4 }))
			table.insert(main, ui.node("skeleton", { key = "view", shape = "rows", rows = 6 }))
		end
		local attention: { { addr: string, name: string?, status: string } } = {}
		local terms_for_summary: { Term } = state.terms or {}
		for _, want in { "error", "blocked" } do
			for _, t in terms_for_summary do
				if status_of(t) == want then
					table.insert(attention, { addr = t.address, name = t.name, status = want })
					if #attention == 5 then break end
				end
			end
			if #attention == 5 then break end
		end
		return {
			main = ui.node("col", { role = "herd.console", herd_requests = state.requests,
				herd_scope = state.run or "", herd_scopes = state.scopes, herd_generation = state.scope_epoch,
				herd_cursor = state.cursor or "", herd_inbox = state.inbox,
				herd_selection = state.artifact.epoch, herd_artifacts = state.artifact,
				herd_hc = hc.resolved_path(), herd_viewer = state.viewer,
				herd_viewer_owner = state.viewer_owner or "",
				herd_activity = state.activity, herd_unread = state.unread,
				herd_summary = { working = c.working, blocked = c.blocked,
					errors = c.errors, unread = state.unread, run = state.run or "",
					attention = if #attention > 0 then attention else nil } }, {
				ui.node("col", { key = "page", role = "herd.page", gap = "lg" }, main),
			}),
			dock = if state.terms or state.notice or state.inbox then dock_view(state, compact) else nil,
		}
	end,

	key = function(state: State, key: Key, cx: BlockCx): boolean?
		if state.searching then
			if key.name == "escape" then
				state.search = ""
				state.searching = false
				rebuild(state)
				return true
			elseif key.name == "enter" then
				state.searching = false
				return true
			elseif key.name == "backspace" then
				if #state.search > 0 then
					local last_start = utf8.offset(state.search, -1)
					state.search = if last_start then string.sub(state.search, 1, last_start - 1) else ""
					rebuild(state)
				end
				return true
			elseif key.ctrl and (key.name == "u" or key.text == "u") then
				state.search = ""
				rebuild(state)
				return true
			elseif key.ctrl or key.alt or key.meta then
				return false
			elseif key.name == "paste" and type(key.text) == "string" then
				local cleaned = string.gsub(key.text, "%c", "")
				if cleaned ~= "" then
					state.search = clip_utf8_plain(state.search .. cleaned, SEARCH_MAX_CHARS)
					rebuild(state)
				end
				return true
			elseif type(key.text) == "string" and #key.text > 0 and not string.find(key.text, "%c") then
				state.search = clip_utf8_plain(state.search .. key.text, SEARCH_MAX_CHARS)
				rebuild(state)
				return true
			end
			return false
		end
		if key.ctrl or key.alt or key.meta then
			return false
		end
		local k = key.text or key.name
		if state.inbox and not (INBOX_KEYS[k] or INBOX_KEYS[key.name]) then
			-- Do not steer an invisible selected terminal from the inbox.
			return false
		end
		local i = state.index
		if k == "v" then
			on_action(state, cx, "activity")
		elseif k == "/" then
			state.searching = true
		elseif k == "S" then
			cycle_sort(state)
		elseif key.name == "space" or key.name == "left" or key.name == "right" then
			if state.sort ~= "tree" then
				return false
			end
			if key.name == "space" then
				toggle_collapse(state)
			elseif key.name == "left" then
				local row = selected_row(state)
				if row and row.has_children and not row.collapsed then
					state.collapsed[row.term.address] = true
					rebuild(state)
				else
					jump_to_parent(state)
				end
			else
				local row = selected_row(state)
				if row and row.has_children and row.collapsed then
					state.collapsed[row.term.address] = nil
					rebuild(state)
				elseif row and row.has_children then
					local next_row = state.rows[state.index + 1]
					if next_row and next_row.term.parent == row.term.address then
						move(state, state.index + 1)
					end
				end
			end
		elseif key.name == "tab" then
			cycle_filter(state, if key.shift then -1 else 1)
		elseif k == "1" or k == "2" or k == "3" or k == "4" then
			set_filter(state, FILTERS[tonumber(k) :: number])
		elseif k == "]" or k == "[" then
			next_needs(state, if k == "]" then 1 else -1)
		elseif key.name == "up" or k == "k" then
			move(state, i - 1)
		elseif key.name == "down" or k == "j" then
			move(state, i + 1)
		elseif key.name == "page_up" then
			move(state, i - 10)
		elseif key.name == "page_down" then
			move(state, i + 10)
		elseif key.name == "home" or k == "g" then
			move(state, 1)
		elseif key.name == "end" or k == "G" then
			move(state, #state.rows)
		elseif key.name == "enter" or k == "o" then
			ask_window(state, "watch")
		elseif k == "a" then
			ask_window(state, "attach")
		elseif k == "p" then
			ask_window(state, "float")
		elseif k == "d" then
			ask_window(state, "dock")
		elseif k == "z" then
			ask_window(state, "park")
		elseif k == "l" then
			read_logs(state)
		elseif k == "t" then
			toggle_log_tail(state)
		elseif k == "s" then
			ask_window(state, "send")
		elseif k == "e" then
			ask_window(state, "keys")
		elseif k == "x" then
			ask_window(state, "interrupt")
		elseif k == "K" then
			ask_window(state, "kill")
		elseif k == "R" then
			local t = selected(state)
			if t and t.state ~= "live" then
				on_action(state, cx, "rm")
			elseif #finished_terms(state) > 0 then
				ask_window(state, "prune_finished")
			else
				set_notice(state, "No finished terminals to remove.", "muted")
			end
		elseif k == "L" then
			ask_window(state, "label")
		elseif k == "c" then
			on_action(state, cx, "copy_address")
		elseif k == "C" then
			on_action(state, cx, "copy_cwd")
		elseif k == "P" then
			jump_to_parent(state)
		elseif k == "w" then
			ask_window(state, "worktree")
		elseif k == "f" then
			toggle_subtree(state)
		elseif k == "h" then
			toggle_finished(state)
		elseif k == "m" then
			toggle_mute(state)
		elseif k == "n" then
			on_action(state, cx, "start_agent")
		elseif k == "N" then
			on_action(state, cx, "start_agent_here")
		elseif k == "u" then
			ask_window(state, "scope")
		elseif k == "r" then
			refresh(state, true)
			sync_activity(state)
		elseif key.name == "escape" then
			if state.inbox then
				if state.clear_armed then
					state.clear_armed = nil
				else
					state.inbox = false
				end
			elseif state.logs then
				stop_log_tail(state)
				state.pending_read = nil
				state.logs = nil
			elseif state.search ~= "" then
				state.search = ""
				rebuild(state)
			elseif state.subtree then
				state.subtree = nil
				rebuild(state)
			else
				return false
			end
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.ev == "action" and type(ev.act) == "string" then
			if type(ev.item) == "string" and ev.item ~= "" then
				local mapped = ROW_MENU_ACTIONS[ev.act]
				if mapped then
					if select_address(state, ev.item) then
						on_action(state, cx, mapped, nil)
					end
					cx:render()
					return
				end
			end
			local name, value = string.match(ev.act, "^([%w_]+)=(.*)$")
			if name then
				on_action(state, cx, name, value)
			else
				on_action(state, cx, ev.act, if type(ev.value) == "string" then ev.value else nil)
			end
		elseif ev.ev == "select" and type(ev.id) == "string" and string.match(ev.id, "%.filter$") then
			if type(ev.item) == "string" then
				set_filter(state, ev.item)
			end
		elseif (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			if select_address(state, ev.item) and ev.ev == "activate" then
				ask_window(state, "watch")
			end
		end
		cx:render()
	end,

	save = function(state: State): any
		return {
			run = state.run or "",
			cursor = state.cursor,
			filter = state.filter,
			subtree = state.subtree,
			sort = state.sort,
			log_lines = state.log_lines,
			finished = state.finished,
			muted = state.muted,
		}
	end,
})

local WIDGET_URGENCY: { [string]: number } = {
	error = 1,
	blocked = 2,
	working = 3,
	running = 4,
	idle = 5,
	done = 6,
	finished = 7,
}

local function pick_widget_console(): State?
	local states: { State } = {}
	for _, st in running do
		table.insert(states, st)
	end
	local best: State? = nil
	local best_score = -1
	for _, st in states do
		if not alive(st) then
			continue
		end
		local c = tree.counts(st.terms)
		local score = if c.errors > 0 then 4
			elseif c.blocked > 0 then 3
			elseif c.working > 0 then 2
			elseif st.unread > 0 then 1
			else 0
		if best == nil or score > best_score or (score == best_score and st.cx.pane < (best :: State).cx.pane) then
			best = st
			best_score = score
		end
	end
	return best
end

local function widget_rows_for(console: State): ({ WidgetCardRow }, { [string]: string })
	local terms: { Term } = table.clone(console.terms or {})
	table.sort(terms, function(a: Term, b: Term): boolean
		local ra = WIDGET_URGENCY[status_of(a)] or 8
		local rb = WIDGET_URGENCY[status_of(b)] or 8
		if ra ~= rb then return ra < rb end
		return a.address < b.address
	end)
	local rows: { WidgetCardRow } = {}
	local row_map: { [string]: string } = {}
	for index, t in terms do
		local s = status_of(t)
		local detail = console.details[t.address]
		local info = if detail then detail.info else nil
		local msg = if info and info.status_msg then clean_inline(info.status_msg, 120) else nil
		local desc = s
		if msg and msg ~= "" then
			desc ..= " · " .. msg
		elseif t.cwd ~= "" then
			desc ..= " · " .. short_leaf(t.cwd)
		end
		local tone = if s == "error" then "error"
			elseif s == "blocked" then "warn"
			elseif s == "working" then "accent"
			elseif s == "done" then "ok"
			else "muted"
		local actions: { WidgetCardButton } = { { id = "watch", label = "Watch" } }
		if s == "blocked" or s == "error" or s == "working" then
			table.insert(actions, { id = "interrupt", label = "Stop" })
		end
		local row_id: string
		if #t.address > 0 and #t.address <= 64 and row_map[t.address] == nil then
			row_id = t.address
		else
			row_id = "r" .. tostring(index)
			local suffix = 1
			while row_map[row_id] ~= nil do
				suffix += 1
				row_id = "r" .. tostring(index) .. "_" .. tostring(suffix)
			end
		end
		row_map[row_id] = t.address
		table.insert(rows, {
			id = row_id,
			label = clip_utf8_plain(short_of(t), 64),
			text = clip_utf8_plain(desc, 180),
			tone = tone,
			actions = actions,
		})
		if #rows == WIDGET_CARD_MAX then break end
	end
	return rows, row_map
end

local function build_widget_view(): (WidgetView?, string)
	local console = pick_widget_console()
	if console == nil then
		widget_row_map = {}
		return nil, "none"
	end
	local c = tree.counts(console.terms)
	local parts: { string } = {}
	if c.working > 0 then table.insert(parts, c.working .. " working") end
	if c.blocked > 0 then table.insert(parts, c.blocked .. " blocked") end
	if c.errors > 0 then table.insert(parts, c.errors .. " error") end
	if console.unread > 0 then table.insert(parts, console.unread .. " unread") end
	local body = if #parts > 0 then table.concat(parts, " · ")
		elseif c.all > 0 then c.all .. " idle"
		else "0 terminals"
	local text = (if console.run then "[" .. console.run .. "] " else "") .. body
	local tone = if c.errors > 0 then "error"
		elseif c.blocked > 0 then "warn"
		elseif c.working > 0 then "accent"
		else "muted"
	local value = if c.all > 0 then math.clamp((c.working + c.blocked + c.errors) / c.all, 0, 1) else 0
	local card, row_map = widget_rows_for(console)
	widget_row_map = row_map
	local fp_parts: { string } = { text, tone, tostring(math.floor(value * 100)), tostring(widget_series_seq) }
	for _, row in card do
		local act_count = if row.actions then #row.actions else 0
		table.insert(fp_parts, (row.id or "") .. ":" .. (row.label or "") .. ":" .. (row.text or "") .. ":" .. (row.tone or "") .. ":" .. tostring(act_count))
	end
	local view: WidgetView = {
		text = text,
		tone = tone,
		command = common.POPUP_ACTION,
		value = value,
		series = if #widget_series > 0 then table.clone(widget_series) else nil,
		card = if #card > 0 then card else nil,
	}
	return view, table.concat(fp_parts, "|")
end

sync_widget = function()
	local _, fp = build_widget_view()
	if fp ~= last_widget_fp then
		last_widget_fp = fp
		if tern.chrome and tern.chrome.refresh then
			pcall(tern.chrome.refresh)
		end
	end
end

if tern.chrome and tern.chrome.widget then
	tern.chrome.widget("herd", {
		name = "Herd",
		description = "Live herdr-core agent status, attention queue, and quick actions.",
		icon = "users",
		styles = { "text", "ring", "bar", "graph" } :: { WidgetStyle },
		render = function(_pane: StatusPaneInfo?): WidgetView?
			local view = build_widget_view()
			return view
		end,
	})
end

local function find_console_with_address(addr: string): State?
	local picked = pick_widget_console()
	if picked and picked.by_addr[addr] then
		return picked
	end
	local states: { State } = {}
	for _, st in running do
		table.insert(states, st)
	end
	table.sort(states, function(a: State, b: State): boolean
		return a.cx.pane < b.cx.pane
	end)
	for _, st in states do
		if alive(st) and st.by_addr[addr] then
			return st
		end
	end
	return nil
end

local function reveal_and_select(st: State, addr: string): boolean
	local visible = not st.inbox and select_address(st, addr)
	if not visible then
		st.inbox = false
		st.searching = false
		st.search = ""
		st.subtree = nil
		expand_ancestors(st, addr)
		local term = st.by_addr[addr]
		if term and not tree.matches(st.filter, term) then
			st.filter = "all"
		end
		rebuild(st)
		visible = select_address(st, addr)
	end
	return visible
end

tern.on("widget_action", function(ev: WidgetActionEvent)
	if ev.widget ~= "herd" or (ev.act ~= "watch" and ev.act ~= "interrupt") then
		return
	end
	local addr = widget_row_map[ev.row] or ev.row
	if addr == "" then
		return
	end
	local target_console = find_console_with_address(addr)
	if target_console == nil then
		return
	end
	local st = target_console :: State
	if reveal_and_select(st, addr) then
		ask_window(st, ev.act)
	end
	st.cx:render()
end)

type PopupCounts = {
	all: number,
	working: number,
	blocked: number,
	errors: number,
	idle: number,
}

type PopupTerm = {
	address: string,
	label: string,
	agent: string,
	status: string,
	tone: string,
	desc: string,
	cwd: string,
	turn: number?,
	canStop: boolean,
}

type PopupSnapshot = {
	ok: boolean,
	loading: boolean?,
	error: string?,
	run: string,
	unread: number,
	counts: PopupCounts,
	terms: { PopupTerm },
}

local function popup_interruptible(t: Term): boolean
	local s = status_of(t)
	return t.state == "live" and (s == "working" or s == "blocked")
end

local function popup_tone_for(s: string): string
	if s == "error" then
		return "error"
	elseif s == "blocked" then
		return "warn"
	elseif s == "working" then
		return "accent"
	elseif s == "done" then
		return "ok"
	end
	return "muted"
end

local function build_popup_terms(raw_terms: { Term }, details: { [string]: Detail }?): ({ PopupTerm }, PopupCounts)
	local c = tree.counts(raw_terms)
	local counts: PopupCounts = {
		all = c.all,
		working = c.working,
		blocked = c.blocked,
		errors = c.errors,
		idle = math.max(0, c.all - c.working - c.blocked - c.errors),
	}
	local sorted = table.clone(raw_terms)
	table.sort(sorted, function(a: Term, b: Term): boolean
		local ra = WIDGET_URGENCY[status_of(a)] or 8
		local rb = WIDGET_URGENCY[status_of(b)] or 8
		if ra ~= rb then
			return ra < rb
		end
		return a.address < b.address
	end)
	local out: { PopupTerm } = {}
	for _, t in sorted do
		local s = status_of(t)
		local detail = if details then details[t.address] else nil
		local info = if detail then detail.info else nil
		local msg = if info and info.status_msg then clean_inline(info.status_msg, 120) else nil
		local desc = if msg and msg ~= "" then msg
			elseif t.cwd ~= "" then short_leaf(t.cwd)
			else ""
		table.insert(out, {
			address = t.address,
			label = clip_utf8_plain(short_of(t), 64),
			agent = t.agent,
			status = s,
			tone = popup_tone_for(s),
			desc = clip_utf8_plain(desc, 160),
			cwd = if t.cwd ~= "" then tilde(t.cwd) else "",
			turn = t.turn,
			canStop = popup_interruptible(t),
		})
	end
	return out, counts
end

local function build_popup_snapshot_from_console(console: State): PopupSnapshot
	local empty_counts: PopupCounts = { all = 0, working = 0, blocked = 0, errors = 0, idle = 0 }
	if console.terms == nil then
		if console.problem ~= nil then
			return {
				ok = false,
				error = console.problem.text,
				run = console.run or "",
				unread = console.unread or 0,
				counts = empty_counts,
				terms = {},
			}
		end
		return {
			ok = true,
			loading = true,
			run = console.run or "",
			unread = console.unread or 0,
			counts = empty_counts,
			terms = {},
		}
	end
	local popup_terms, counts = build_popup_terms(console.terms, console.details)
	return {
		ok = true,
		error = if console.problem then console.problem.text else nil,
		run = console.run or "",
		unread = console.unread or 0,
		counts = counts,
		terms = popup_terms,
	}
end

local function reply_message(ev: any, payload: any)
	if type(ev) == "table" or type(ev) == "userdata" then
		pcall(function()
			ev:reply(payload)
		end)
	end
end

local function fetch_popup_snapshot_oneshot(ev: any)
	local spawn_error = hc.run({ "ls", "--json" }, LS_TIMEOUT_MS, function(result: ProcessResult)
		if result.status ~= 0 then
			reply_message(ev, { ok = false, error = hc.failure(result, "hc ls", LS_TIMEOUT_MS).text })
			return
		end
		local payload, parse_err = hc.parse_list(result.stdout)
		if payload == nil then
			reply_message(ev, { ok = false, error = parse_err or "hc ls printed something other than its JSON list." })
			return
		end
		local popup_terms, counts = build_popup_terms(payload.terms, nil)
		reply_message(ev, {
			ok = true,
			run = "",
			unread = activity.unread(nil),
			counts = counts,
			terms = popup_terms,
		})
	end)
	if spawn_error then
		reply_message(ev, { ok = false, error = "Tern could not start hc: " .. spawn_error })
	end
end

local function execute_popup_interrupt(addr: string, label: string, console: State?, ev: any)
	local spawn_error = hc.run(hc.interrupt_args(addr), ACT_TIMEOUT_MS, function(result: ProcessResult)
		if result.status == 0 then
			if console and alive(console) then
				set_notice(console, "Interrupted " .. label .. ".", "success")
				console.cx:render()
				if console.loading then
					console.pending_refresh = true
				end
				refresh(console, true)
			end
			reply_message(ev, { ok = true })
		else
			local err = hc.failure(result, "hc interrupt", ACT_TIMEOUT_MS).text
			if console and alive(console) then
				set_notice(console, err, "error")
				console.cx:render()
			end
			reply_message(ev, { ok = false, error = err })
		end
	end)
	if spawn_error then
		local err = "Tern could not start hc: " .. spawn_error
		if console and alive(console) then
			set_notice(console, err, "error")
			console.cx:render()
		end
		reply_message(ev, { ok = false, error = err })
	end
end

(tern.on :: any)("message", function(ev: any): any
	if (type(ev) ~= "table" and type(ev) ~= "userdata") or type(ev.data) ~= "table" then
		return nil
	end
	local data = ev.data
	local op = data.op
	if op == "popup_snapshot" then
		local console = pick_widget_console()
		if console ~= nil then
			return build_popup_snapshot_from_console(console)
		end
		fetch_popup_snapshot_oneshot(ev)
		return nil
	elseif op == "popup_refresh" then
		local console = pick_widget_console()
		if console ~= nil then
			refresh(console, true)
			sync_activity(console)
			return build_popup_snapshot_from_console(console)
		end
		fetch_popup_snapshot_oneshot(ev)
		return nil
	elseif op == "popup_watch" then
		local addr = data.address
		if type(addr) ~= "string" or addr == "" then
			return { ok = false, error = "Missing terminal address." }
		end
		local target_console = find_console_with_address(addr)
		if target_console ~= nil then
			local st = target_console :: State
			if reveal_and_select(st, addr) then
				ask_window(st, "watch")
				st.cx:render()
				return { ok = true, delegated = true }
			end
		end
		return { ok = true, delegated = false, address = addr, hc = hc.resolved_path() }
	elseif op == "popup_interrupt" then
		local addr = data.address
		if type(addr) ~= "string" or addr == "" then
			return { ok = false, error = "Missing terminal address." }
		end
		local target_console = find_console_with_address(addr)
		if target_console ~= nil then
			local st = target_console :: State
			local t = st.by_addr[addr]
			if t == nil then
				return { ok = false, error = addr .. " left the list." }
			end
			if not popup_interruptible(t) then
				return { ok = false, error = label_of(t) .. " is " .. status_of(t) .. "; only working or blocked terminals can be interrupted." }
			end
			execute_popup_interrupt(addr, label_of(t), st, ev)
			return nil
		end
		local spawn_error = hc.run({ "ls", "--json" }, LS_TIMEOUT_MS, function(result: ProcessResult)
			if result.status ~= 0 then
				reply_message(ev, { ok = false, error = hc.failure(result, "hc ls", LS_TIMEOUT_MS).text })
				return
			end
			local payload, parse_err = hc.parse_list(result.stdout)
			if payload == nil then
				reply_message(ev, { ok = false, error = parse_err or "Could not verify terminal status." })
				return
			end
			local found: Term? = nil
			for _, t in payload.terms do
				if t.address == addr then
					found = t
					break
				end
			end
			if found == nil then
				reply_message(ev, { ok = false, error = addr .. " is no longer in hc ls." })
				return
			end
			local term = found :: Term
			if not popup_interruptible(term) then
				reply_message(ev, {
					ok = false,
					error = label_of(term) .. " is " .. status_of(term) .. "; only working or blocked terminals can be interrupted.",
				})
				return
			end
			execute_popup_interrupt(addr, label_of(term), nil, ev)
		end)
		if spawn_error then
			reply_message(ev, { ok = false, error = "Tern could not start hc: " .. spawn_error })
		end
		return nil
	end
	return nil
end)
