--!strict

local common = require("./common")

local M = {}

export type Machine = {
	name: string,
	state: string,
	why: string,
	since: number?,
}

export type Info = {
	state: string,
	model: string?,
	created: number?,
	finished: number?,
	exit_code: number?,
	signal: number?,
	reason: string?,
	status: string?,
	status_kind: string?,
	status_msg: string?,
	status_since: number?,
	foreground: string?,
	run: string?,
	labels: { [string]: string }?,
}

export type Problem = {
	kind: string,
	text: string,
	detail: string?,
}

export type ListPayload = {
	terms: { common.Term },
	hidden: number,
	machines: { Machine },
	remotes: number,
}

export type RunDone = (result: ProcessResult) -> ()

local hc_path: string? = nil
local kv_loaded = false
local kv_hc_path: string? = nil

local function str(v: any): string?
	return if type(v) == "string" and v ~= "" then v else nil
end

local function num(v: any): number?
	return if type(v) == "number" then v else nil
end

local function secs(v: any): number?
	return if type(v) == "number" then v / 1000 else nil
end

local function first_lines(text: string, n: number): string
	local out: { string } = {}
	for line in string.gmatch(text, "[^\n]+") do
		table.insert(out, line)
		if #out == n then
			break
		end
	end
	return table.concat(out, "\n")
end

local function is_hc_json_error(stderr: string): boolean
	if stderr == "" then
		return false
	end
	local ok, data = pcall(tern.json.decode, stderr)
	return ok and type(data) == "table" and type(data.error) == "table"
end

local function load_kv_hc(): string?
	if not kv_loaded then
		kv_loaded = true
		local ok, saved = pcall(tern.kv.get, common.KV_HC)
		if ok then
			kv_hc_path = str(saved)
		end
	end
	return kv_hc_path
end

local function build_candidates(): { string }
	if common.HC[1] and common.HC[1] ~= "" and common.HC[1] ~= "hc" then
		return { common.HC[1] }
	end
	local out: { string } = {}
	local function add(candidate: string?)
		if candidate and candidate ~= "" and not table.find(out, candidate) then
			table.insert(out, candidate)
		end
	end
	add(hc_path)
	add(load_kv_hc())
	for _, candidate in common.HC do
		add(candidate)
	end
	return out
end

function M.resolved_path(): string
	return hc_path or common.HC[1] or "hc"
end

function M.run(args: { string }, timeout_ms: number, done: RunDone): string?
	local candidates = build_candidates()
	local last_err = "hc is not on this machine's PATH (tried " .. table.concat(candidates, ", ") .. ")"

	local function try_from(start_index: number): string?
		for i = start_index, #candidates do
			local candidate = candidates[i]
			local usable = if candidate == "hc"
				then hc_path == nil or hc_path == "hc" or common.find_executable("hc") ~= nil
				else tern.fs.exists(candidate)
			if usable then
				local argv: { string } = { candidate }
				for _, a in args do
					table.insert(argv, a)
				end
				local ok, err = pcall(function()
					tern.process.run(
						argv,
						{ timeout_ms = timeout_ms, env = { NO_COLOR = "1" } },
						function(result: ProcessResult, _)
							local valid = result.status == 0 or is_hc_json_error(result.stderr)
							if valid then
								if hc_path ~= candidate then
									hc_path = candidate
									kv_hc_path = candidate
									pcall(tern.kv.set, common.KV_HC, candidate)
								end
								done(result)
								return
							end
							if not result.timed_out and (hc_path == nil or candidate ~= hc_path) then
								local next_err = try_from(i + 1)
								if next_err == nil then
									return
								end
							end
							done(result)
						end
					)
				end)
				if ok then
					return nil
				end
				if candidate == hc_path then
					hc_path = nil
				end
				last_err = tostring(err)
			end
		end
		return last_err
	end

	local spawn_err = try_from(1)
	if spawn_err ~= nil then
		hc_path = nil
		return spawn_err
	end
	return nil
end

function M.failure(result: ProcessResult, what: string, timeout_ms: number): Problem
	if result.timed_out then
		return {
			kind = "failed",
			text = what .. " timed out after " .. math.floor(timeout_ms / 1000) .. " s.",
		}
	end
	local ok, data = pcall(tern.json.decode, result.stderr)
	if ok and type(data) == "table" and type(data.error) == "table" then
		local e = data.error
		local message = str(e.message) or "failed"
		local kind = str(e.kind)
		local text = what .. (if kind then " (" .. kind .. ")" else "") .. ": " .. message
		local hint = str(e.hint)
		return {
			kind = "failed",
			text = if hint then text .. " " .. hint else text,
		}
	end
	local err = first_lines(result.stderr, 3)
	if err == "" then
		err = first_lines(result.stdout, 3)
	end
	return {
		kind = "failed",
		text = what .. " exited with status " .. result.status .. (if err ~= "" then ": " .. err else "."),
	}
end

function M.parse_list(stdout: string): (ListPayload?, string?)
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or type(data.terminals) ~= "table" then
		return nil, "hc ls printed something other than its JSON list."
	end
	local list: { common.Term } = {}
	for _, item in data.terminals do
		local address = if type(item) == "table" then str(item.address) else nil
		if address then
			local s = item.status
			local word = if type(s) == "table" then str(s.state) else str(s)
			local agent = str(item.agent) or (if type(s) == "table" then str(s.app) else nil) or "program"
			table.insert(list, {
				address = address,
				name = str(item.name),
				agent = agent,
				cwd = str(item.cwd) or "",
				status = word or "running",
				state = str(item.state) or "live",
				turn = num(item.turn),
				where = str(item.where) or "",
				parent = str(item.parent),
				exit_code = num(item.exit_code),
				reason = str(item.reason),
			})
		end
	end
	local machines: { Machine } = {}
	local remotes = 0
	if type(data.machines) == "table" then
		for _, m in data.machines do
			if type(m) == "table" then
				remotes += 1
				local why = str(m.why)
				if why then
					table.insert(machines, {
						name = str(m.name) or "?",
						state = str(m.state) or "?",
						why = why,
						since = secs(m.since_ms),
					})
				end
			end
		end
	end
	return {
		terms = list,
		hidden = num(data.hidden_finished) or 0,
		machines = machines,
		remotes = remotes,
	}, nil
end

local function model_from_argv(argv: any): string?
	if type(argv) ~= "table" then
		return nil
	end
	for i, a in argv do
		if type(a) == "string" then
			if (a == "-m" or a == "--model") and str(argv[i + 1]) then
				return argv[i + 1]
			end
			local v = string.match(a, "^%-%-model=(.+)$")
			if v then
				return v
			end
		end
	end
	return nil
end

function M.model_of(data: any): string?
	if type(data) ~= "table" then
		return nil
	end
	if data.argv ~= nil or data.foreground ~= nil then
		local fg = if type(data.foreground) == "table" then data.foreground else nil
		return model_from_argv(data.argv) or (if fg then model_from_argv(fg.argv) else nil)
	end
	return model_from_argv(data)
end

function M.parse_info(stdout: string): (Info?, string?)
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or not str(data.address) then
		return nil, "hc get printed something other than a terminal."
	end
	local s = data.status
	local fg = if type(data.foreground) == "table" then data.foreground else nil
	local raw_labels = if type(data.labels) == "table" then data.labels else nil
	local labels: { [string]: string }? = nil
	if raw_labels then
		local parsed: { [string]: string } = {}
		local any_label = false
		for k, v in raw_labels do
			if type(k) == "string" and type(v) == "string" then
				parsed[k] = v
				any_label = true
			end
		end
		if any_label then
			labels = parsed
		end
	end
	return {
		state = str(data.state) or "live",
		model = M.model_of(data),
		created = secs(data.created_ms),
		finished = secs(data.finished_ms),
		exit_code = num(data.exit_code),
		signal = num(data.signal),
		reason = str(data.reason),
		status = if type(s) == "table" then str(s.state) else str(s),
		status_kind = if type(s) == "table" then str(s.kind) else nil,
		status_msg = if type(s) == "table" then str(s.msg) else nil,
		status_since = secs(data.status_ms),
		foreground = if fg then str(fg.name) else nil,
		run = if labels then str(labels.run) else nil,
		labels = labels,
	}, nil
end

function M.parse_templates(stdout: string): { common.TemplateOption }
	local out: { common.TemplateOption } = {}
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" then
		return out
	end
	local items = if type(data.templates) == "table" then data.templates else data
	if type(items) ~= "table" then
		return out
	end
	for _, item in items do
		if type(item) == "table" then
			local name = str(item.name)
			if name then
				local cmd: string? = str(item.command)
				if cmd == nil and type(item.command) == "table" then
					local parts: { string } = {}
					for _, part in item.command do
						if type(part) == "string" then
							table.insert(parts, part)
						end
					end
					if #parts > 0 then
						cmd = table.concat(parts, " ")
					end
				end
				local detail = str(item.description) or str(item.detail) or cmd
				table.insert(out, {
					name = name,
					command = cmd,
					detail = detail,
				})
			end
		end
	end
	return out
end

function M.parse_full_scopes(stdout: string): ({ string }, boolean)
	local out: { string } = {}
	local ok, data = pcall(tern.json.decode, stdout)
	if not ok or type(data) ~= "table" or type(data.terminals) ~= "table" then
		return out, false
	end
	local seen: { [string]: boolean } = {}
	for _, terminal in data.terminals do
		local run = if type(terminal) == "table" and type(terminal.labels) == "table"
			then common.scope(terminal.labels.run)
			else nil
		if run and not seen[run] then
			seen[run] = true
			table.insert(out, run)
			if #out == 12 then
				break
			end
		end
	end
	return out, true
end

function M.ls_args(run: string?): { string }
	local args: { string } = { "ls", "--json", "--all" }
	if run and run ~= "" then
		table.insert(args, "--label")
		table.insert(args, "run=" .. run)
	end
	return args
end

function M.get_args(addr: string): { string }
	return { "get", addr, "--json" }
end

function M.read_args(addr: string, lines: number): { string }
	return { "read", addr, "--lines", tostring(lines) }
end

function M.send_args(addr: string, text: string): { string }
	if string.sub(text, 1, 1) == "-" then
		return { "send", addr, "--", text }
	end
	return { "send", addr, text }
end

function M.keys_args(addr: string, keys: { string }): { string }
	local args: { string } = { "keys", addr, "--" }
	for _, k in keys do
		table.insert(args, k)
	end
	return args
end

function M.interrupt_args(addr: string): { string }
	return { "interrupt", addr }
end

function M.kill_args(addr: string): { string }
	return { "kill", addr }
end

function M.rm_args(addr: string): { string }
	return { "rm", addr }
end

function M.label_args(addr: string, pairs: { string }): { string }
	local args: { string } = { "label", addr, "--" }
	for _, pair in pairs do
		table.insert(args, pair)
	end
	return args
end

function M.templates_args(): { string }
	return { "templates", "--json" }
end

function M.run_agent_args(opts: { name: string, cwd: string?, run: string?, command: { string } }): { string }
	local args: { string } = { "run", "--bg", "--json", "--name", opts.name }
	if opts.cwd and opts.cwd ~= "" and common.is_absolute(opts.cwd) then
		table.insert(args, "--cwd")
		table.insert(args, opts.cwd)
	end
	if opts.run and opts.run ~= "" then
		table.insert(args, "--label")
		table.insert(args, "run=" .. opts.run)
	end
	if #opts.command > 0 then
		table.insert(args, "--")
		for _, part in opts.command do
			table.insert(args, part)
		end
	end
	return args
end

return M
