--!strict
-- Pure domain model for terminal tree, filtering, search, sorting, counts, and layout.

local common = require("./common")

local M = {}

export type Row = {
	term: common.Term,
	depth: number,
	prefix: string,
	has_children: boolean,
	collapsed: boolean,
	hidden_descendants: number,
}

export type Counts = {
	all: number,
	needs: number,
	working: number,
	done: number,
	blocked: number,
	errors: number,
	finished: number,
}

export type FilterOpts = {
	filter: string,
	subtree: string?,
	search: string?,
	sort: common.SortMode?,
	collapsed: { [string]: boolean }?,
}

export type Layout = {
	beside: boolean,
	narrow: boolean,
	address: boolean,
	agent: boolean,
	turn: boolean,
	where: boolean,
}

export type LayoutMeasure = {
	name_base: (row: Row) -> number,
	name_addr_extra: (term: common.Term) -> number,
	agent: (term: common.Term) -> number,
	status: (term: common.Term) -> number,
	turn: (term: common.Term) -> number,
	worktree: (term: common.Term) -> number,
	where: (term: common.Term) -> number,
	width: ((s: string) -> number)?,
}

local CARD_CH = 48
local VIEW_GAP = 2
local PAGE_PAD = 6
local COL_PAD = 2
local NARROW_COLS = 72

local URGENCY_RANK: { [string]: number } = {
	error = 1,
	blocked = 2,
	working = 3,
	running = 4,
	idle = 5,
	done = 6,
	finished = 7,
}

local function default_width(s: string): number
	return utf8.len(s) or #s
end

function M.status_of(t: common.Term): string
	return if t.state ~= "live" then t.state else t.status
end

function M.matches(filter: string, t: common.Term): boolean
	local s = M.status_of(t)
	if filter == "needs" then
		return s == "blocked" or s == "error"
	elseif filter == "working" then
		return s == "working"
	elseif filter == "done" then
		return s == "done" or s == "idle" or s == "finished"
	end
	return true
end

function M.counts(terms: { common.Term }?): Counts
	local all = 0
	local blocked = 0
	local errors = 0
	local working = 0
	local done = 0
	local finished = 0
	if terms then
		for _, t in terms do
			all += 1
			local s = M.status_of(t)
			if s == "blocked" then
				blocked += 1
			elseif s == "error" then
				errors += 1
			elseif s == "working" then
				working += 1
			elseif s == "done" or s == "idle" then
				done += 1
			elseif s == "finished" then
				finished += 1
				done += 1
			end
		end
	end
	return {
		all = all,
		needs = blocked + errors,
		working = working,
		done = done,
		blocked = blocked,
		errors = errors,
		finished = finished,
	}
end

function M.build_index(terms: { common.Term }): ({ [string]: common.Term }, { [string]: { string } })
	local by_addr: { [string]: common.Term } = {}
	for _, t in terms do
		by_addr[t.address] = t
	end
	local kids: { [string]: { string } } = {}
	for _, t in terms do
		local parent = t.parent
		if parent and parent ~= t.address and by_addr[parent] then
			local children = kids[parent]
			if children == nil then
				children = {}
				kids[parent] = children
			end
			table.insert(children, t.address)
		end
	end
	return by_addr, kids
end

local function matches_search(t: common.Term, query: string): boolean
	if t.name and string.find(string.lower(t.name), query, 1, true) then
		return true
	end
	if string.find(string.lower(t.address), query, 1, true) then
		return true
	end
	if string.find(string.lower(t.agent), query, 1, true) then
		return true
	end
	if string.find(string.lower(M.status_of(t)), query, 1, true) then
		return true
	end
	if t.cwd ~= "" and string.find(string.lower(t.cwd), query, 1, true) then
		return true
	end
	if t.where ~= "" and string.find(string.lower(t.where), query, 1, true) then
		return true
	end
	if t.parent and string.find(string.lower(t.parent), query, 1, true) then
		return true
	end
	return false
end

function M.build_rows(
	terms: { common.Term },
	by_addr: { [string]: common.Term },
	kids: { [string]: { string } },
	opts: FilterOpts
): { Row }
	local scope: { [string]: boolean }? = nil
	local root = opts.subtree
	if root and by_addr[root] then
		local inside: { [string]: boolean } = {}
		local stack: { string } = { root }
		while #stack > 0 do
			local a = table.remove(stack) :: string
			if not inside[a] then
				inside[a] = true
				local children = kids[a]
				if children then
					for _, c in children do
						table.insert(stack, c)
					end
				end
			end
		end
		scope = inside
	end

	local pool: { common.Term } = {}
	local pool_by_addr: { [string]: common.Term } = {}
	for _, t in terms do
		if (scope == nil or scope[t.address]) and M.matches(opts.filter, t) then
			table.insert(pool, t)
			pool_by_addr[t.address] = t
		end
	end

	local sort_mode: common.SortMode = opts.sort or "tree"
	local query = if opts.search then string.lower(string.match(opts.search, "^%s*(.-)%s*$") or "") else ""
	if query ~= "" then
		local keep: { [string]: boolean } = {}
		for _, t in pool do
			if matches_search(t, query) then
				if sort_mode == "tree" then
					local cur: string? = t.address
					while cur and not keep[cur] and pool_by_addr[cur] do
						keep[cur] = true
						local parent = pool_by_addr[cur].parent
						if parent == cur then
							break
						end
						cur = parent
					end
				else
					keep[t.address] = true
				end
			end
		end
		local searched: { common.Term } = {}
		for _, t in pool do
			if keep[t.address] then
				table.insert(searched, t)
			end
		end
		pool = searched
	end

	if sort_mode ~= "tree" then
		local sorted = table.clone(pool)
		if sort_mode == "urgency" then
			table.sort(sorted, function(a: common.Term, b: common.Term): boolean
				local ra = URGENCY_RANK[M.status_of(a)] or 8
				local rb = URGENCY_RANK[M.status_of(b)] or 8
				if ra ~= rb then
					return ra < rb
				end
				local ta = a.turn or -1
				local tb = b.turn or -1
				if ta ~= tb then
					return ta > tb
				end
				return a.address < b.address
			end)
		elseif sort_mode == "turns" then
			table.sort(sorted, function(a: common.Term, b: common.Term): boolean
				local ta = a.turn or -1
				local tb = b.turn or -1
				if ta ~= tb then
					return ta > tb
				end
				return a.address < b.address
			end)
		elseif sort_mode == "name" then
			table.sort(sorted, function(a: common.Term, b: common.Term): boolean
				local na = string.lower(a.name or a.address)
				local nb = string.lower(b.name or b.address)
				if na ~= nb then
					return na < nb
				end
				return a.address < b.address
			end)
		end
		local rows: { Row } = {}
		for _, t in sorted do
			table.insert(rows, {
				term = t,
				depth = 0,
				prefix = "",
				has_children = false,
				collapsed = false,
				hidden_descendants = 0,
			})
		end
		return rows
	end

	local present: { [string]: boolean } = {}
	for _, t in pool do
		present[t.address] = true
	end
	local local_kids: { [string]: { common.Term } } = {}
	local roots: { common.Term } = {}
	for _, t in pool do
		local p = t.parent
		if p and p ~= t.address and present[p] then
			local k = local_kids[p]
			if k == nil then
				k = {}
				local_kids[p] = k
			end
			table.insert(k, t)
		else
			table.insert(roots, t)
		end
	end

	local collapsed_map = opts.collapsed
	local out: { Row } = {}
	local seen: { [string]: boolean } = {}

	local function mark_hidden(children: { common.Term }): number
		local hidden = 0
		for _, child in children do
			if not seen[child.address] then
				seen[child.address] = true
				hidden += 1
				local grand = local_kids[child.address]
				if grand then
					hidden += mark_hidden(grand)
				end
			end
		end
		return hidden
	end

	local function walk(t: common.Term, depth: number, guide: string, last: boolean)
		if seen[t.address] then
			return
		end
		seen[t.address] = true
		local children = local_kids[t.address]
		local has_children = children ~= nil and #children > 0
		local is_collapsed = has_children and collapsed_map ~= nil and collapsed_map[t.address] == true
		local hidden_descendants = 0
		if is_collapsed and children then
			hidden_descendants = mark_hidden(children)
		end
		local prefix = if depth == 0 then "" else guide .. (if last then "└─ " else "├─ ")
		table.insert(out, {
			term = t,
			depth = depth,
			prefix = prefix,
			has_children = has_children,
			collapsed = is_collapsed,
			hidden_descendants = hidden_descendants,
		})
		if children and not is_collapsed then
			local inner = if depth == 0 then "" else guide .. (if last then "   " else "│  ")
			for i, c in children do
				walk(c, depth + 1, inner, i == #children)
			end
		end
	end

	for _, r in roots do
		walk(r, 0, "", true)
	end
	for _, t in pool do
		walk(t, 0, "", true)
	end
	return out
end

local function walk_tree_order(
	terms: { common.Term },
	by_addr: { [string]: common.Term },
	kids: { [string]: { string } }
): { common.Term }
	local out: { common.Term } = {}
	local seen: { [string]: boolean } = {}
	local function walk(t: common.Term)
		if seen[t.address] then
			return
		end
		seen[t.address] = true
		table.insert(out, t)
		local children = kids[t.address]
		if children then
			for _, addr in children do
				local child = by_addr[addr]
				if child then
					walk(child)
				end
			end
		end
	end
	for _, t in terms do
		local p = t.parent
		if not p or p == t.address or by_addr[p] == nil then
			walk(t)
		end
	end
	for _, t in terms do
		walk(t)
	end
	return out
end

function M.needs_targets(
	terms: { common.Term },
	by_addr: { [string]: common.Term },
	kids: { [string]: { string } }
): { common.Term }
	local ordered = walk_tree_order(terms, by_addr, kids)
	local out: { common.Term } = {}
	for _, t in ordered do
		if M.matches("needs", t) then
			table.insert(out, t)
		end
	end
	return out
end

function M.next_needs(
	terms: { common.Term },
	by_addr: { [string]: common.Term },
	kids: { [string]: { string } },
	cursor: string?,
	step: number
): common.Term?
	local ordered = walk_tree_order(terms, by_addr, kids)
	if #ordered == 0 then
		return nil
	end
	local at = if step == 1 then 0 else #ordered + 1
	if cursor then
		for i, t in ordered do
			if t.address == cursor then
				at = i
				break
			end
		end
	end
	for offset = 1, #ordered do
		local t = ordered[(at - 1 + step * offset) % #ordered + 1]
		if M.matches("needs", t) then
			return t
		end
	end
	return nil
end

function M.layout(rows: { Row }, cols: number, measure_fns: LayoutMeasure): Layout
	local w = measure_fns.width or default_width
	local name_w, name_addr_w = w("Terminal"), w("Terminal")
	local agent_w, status_w, turn_w = w("Agent"), w("Status"), w("Turn")
	local tree_w, where_w = w("Worktree"), w("Where")
	local where_first: string? = nil
	local where_mixed = false
	for _, r in rows do
		local t = r.term
		local base = measure_fns.name_base(r)
		name_w = math.max(name_w, base)
		name_addr_w = math.max(name_addr_w, base + measure_fns.name_addr_extra(t))
		agent_w = math.max(agent_w, measure_fns.agent(t))
		status_w = math.max(status_w, measure_fns.status(t))
		turn_w = math.max(turn_w, measure_fns.turn(t))
		tree_w = math.max(tree_w, measure_fns.worktree(t))
		where_w = math.max(where_w, measure_fns.where(t))
		if where_first == nil then
			where_first = t.where
		elseif t.where ~= where_first then
			where_mixed = true
		end
	end
	local core = name_w + status_w + tree_w + 3 * COL_PAD
	local turn = turn_w + COL_PAD
	local agent = agent_w + COL_PAD
	local beside_room = cols - PAGE_PAD - CARD_CH - VIEW_GAP
	local beside = beside_room >= core + turn + agent
	local room = if beside then beside_room else cols - PAGE_PAD
	local used = core
	local function fits(extra: number): boolean
		if used + extra <= room then
			used += extra
			return true
		end
		return false
	end
	local has_turn = fits(turn)
	local has_agent = fits(agent)
	local has_where = where_mixed and fits(where_w + COL_PAD)
	local has_address = fits(name_addr_w - name_w)
	return {
		beside = beside,
		narrow = cols < NARROW_COLS,
		address = has_address,
		agent = has_agent,
		turn = has_turn,
		where = has_where,
	}
end

return M
