--!strict
-- Shared block identity, the inert host/window action mailbox, and quoting.

local M = {}

M.KIND = "herd.herd"
M.OPEN_ACTION = "plugin.herd.open"

-- Agent CLIs the Herd console can start through hc, in menu order. `args`
-- follow the program (Codex needs --no-daemon to keep its commands in hc).
export type AgentOption = {
	id: string,
	label: string,
	command: string,
	args: { string }?,
	icon: string?,
	detail: string,
}

M.AGENTS = {
	{ id = "omp", label = "omp", command = "omp", icon = "app-omp", detail = "omp" },
	{ id = "claude", label = "Claude Code", command = "claude", icon = "app-claude", detail = "claude" },
	{ id = "codex", label = "Codex", command = "codex", args = { "--no-daemon" }, icon = "app-codex", detail = "codex --no-daemon" },
	{ id = "agy", label = "Antigravity", command = "agy", icon = "provider-google", detail = "agy" },
	{ id = "pi", label = "Pi", command = "pi", icon = "pi-mark", detail = "pi" },
	{ id = "gemini", label = "Gemini CLI", command = "gemini", icon = "sparkle", detail = "gemini" },
	{ id = "opencode", label = "opencode", command = "opencode", icon = "code", detail = "opencode" },
	{ id = "hermes", label = "Hermes", command = "hermes", icon = "app-hermes", detail = "hermes" },
} :: { AgentOption }

export type SortMode = "tree" | "urgency" | "turns" | "name"

M.SORT_LABELS = {
	tree = "Tree",
	urgency = "Urgency",
	turns = "Turns",
	name = "Name",
} :: { [string]: string }

export type TemplateOption = {
	name: string,
	command: string?,
	detail: string?,
}

M.AGENT_ICONS = {
	codex = "app-codex",
	hermes = "app-hermes",
	omp = "app-omp",
	claude = "app-claude",
	["claude-code"] = "app-claude",
	pi = "pi-mark",
	antigravity = "provider-google",
	agy = "provider-google",
	gemini = "sparkle",
	opencode = "code",
	python = "app-python",
	python3 = "app-python",
	node = "app-node",
	bun = "app-bun",
	deno = "app-deno",
	docker = "app-docker",
	vim = "app-vim",
	nvim = "app-vim",
	htop = "app-htop",
	btop = "app-btop",
	zsh = "terminal",
	bash = "terminal",
	sh = "terminal",
	fish = "terminal",
	powershell = "terminal",
	pwsh = "terminal",
	cmd = "terminal",
} :: { [string]: string }

M.AGENT_NAMES = {
	claude = true,
	codex = true,
	hermes = true,
	omp = true,
	pi = true,
	antigravity = true,
	agy = true,
	opencode = true,
	gemini = true,
	["claude-code"] = true,
} :: { [string]: boolean }

function M.agent_key(name: string): string
	local key = string.gsub(string.lower(name), "\\", "/")
	key = string.match(key, "([^/]+)$") or key
	key = string.gsub(key, "%.exe$", "")
	return key
end

-- Normalized hc list row, shared without per-observation projection copies.
export type Term = {
	address: string,
	name: string?,
	agent: string,
	cwd: string,
	-- Program's 7501 word, or running when no status is reported.
	status: string,
	state: string,
	turn: number?,
	where: string,
	parent: string?,
	exit_code: number?,
	reason: string?,
}

-- `hc` by name first, then common Windows and POSIX install locations.
local home = tern.getenv("HOME") or tern.getenv("USERPROFILE")
local local_appdata = tern.getenv("LOCALAPPDATA")
M.HOME = home
M.HC = { "hc" }
local paths: { string } = {}
if local_appdata and local_appdata ~= "" then
	table.insert(paths, local_appdata .. "\\Programs\\herdr-core\\hc.exe")
end
if home and home ~= "" then
	table.insert(paths, home .. "\\AppData\\Local\\Programs\\herdr-core\\hc.exe")
	table.insert(paths, home .. "/.local/bin/hc")
end
table.insert(paths, "/usr/local/bin/hc")
table.insert(paths, "/usr/bin/hc")
for _, path in paths do
	if not table.find(M.HC, path) then
		table.insert(M.HC, path)
	end
end

-- Shared kv keys for executable resolution and bounded run-scope preferences.
M.KV_HC = "hc_path"
M.KV_SCOPES = "recent_scopes"
M.KV_PANE_SCOPES = "pane_scopes"

-- The first PATH entry holding `name`, or nil. Windows tries PATHEXT
-- suffixes; a name with a separator is taken as a path.
function M.find_executable(name: string): string?
	if name == "" then return nil end
	if string.find(name, "[/\\]") then
		return if tern.fs.exists(name) then name else nil
	end
	local windows = tern.runtime.os == "windows"
	local sep = if windows then ";" else ":"
	local dirs: { string } = {}
	for dir in string.gmatch(tern.getenv("PATH") or "", "([^" .. sep .. "]+)") do
		local clean = string.gsub(dir, '^"', "")
		clean = string.gsub(clean, '"$', "")
		if clean ~= "" then table.insert(dirs, clean) end
	end
	local suffixes: { string } = { "" }
	if windows then
		for ext in string.gmatch(tern.getenv("PATHEXT") or ".COM;.EXE;.BAT;.CMD", "([^;]+)") do
			local lower = string.lower(ext)
			if not table.find(suffixes, lower) then table.insert(suffixes, lower) end
		end
	end
	for _, dir in dirs do
		local base = dir
		local last = string.sub(base, #base)
		if last ~= "/" and last ~= "\\" then
			base ..= if windows then "\\" else "/"
		end
		for _, suffix in suffixes do
			local candidate = base .. name .. suffix
			if tern.fs.exists(candidate) then return candidate end
		end
	end
	return nil
end

function M.scope(value: any): string?
	if type(value) ~= "string" then return nil end
	local clean = string.match(value, "^%s*(.-)%s*$") or ""
	return if #clean > 0 and #clean <= 128 and not string.find(clean, "%c") then clean else nil
end

-- Current native layout of the exact registered read-only Watch pane.
export type ViewerState = "none" | "tiled" | "floating" | "parked"

-- Carried as inert root-node metadata, never as a URL/open effect. The
-- serial host worker grants each request to one window before it acts.
export type WindowRequest = {
	id: string,
	verb: string,
	address: string,
	label: string,
	hc: string,
	mode: ("read" | "write")?,
	agent: boolean?,
	agents: { AgentOption }?,
	expires: number,
	owner: string?,
	viewer_owner: string?,
	generation: number?,
	scopes: { string }?,
	selection: number?,
	path: string?,
	config: string?,
	cwd: string?,
	templates: { TemplateOption }?,
	labels: { [string]: string }?,
	summary_text: string?,
	count: number?,
}

function M.is_windows_path(path: string): boolean
	return string.match(path, "^%a:[/\\]") ~= nil
end

function M.is_absolute(path: string): boolean
	return string.sub(path, 1, 1) == "/"
		or M.is_windows_path(path)
		or string.match(path, "^\\\\[^\\]+\\[^\\]+") ~= nil
end

function M.utf8_truncate_middle(s: string, max_chars: number): string
	if max_chars <= 0 then return "" end
	local n = utf8.len(s)
	if n == nil then
		if #s <= max_chars then return s end
		if max_chars == 1 then return "…" end
		local head = (max_chars - 1) // 2
		local tail = max_chars - 1 - head
		return string.sub(s, 1, head) .. "…" .. (if tail > 0 then string.sub(s, #s - tail + 1) else "")
	end
	if n <= max_chars then return s end
	if max_chars == 1 then return "…" end
	local head = (max_chars - 1) // 2
	local tail = max_chars - 1 - head
	local head_end = if head > 0 then utf8.offset(s, head + 1) else 1
	local tail_start = if tail > 0 then utf8.offset(s, n - tail + 1) else (#s + 1)
	if head_end == nil or tail_start == nil then return s end
	return string.sub(s, 1, head_end - 1) .. "…" .. string.sub(s, tail_start)
end

local function norm_slashes(path: string): string
	return (string.gsub(path, "\\", "/"))
end

function M.tilde(path: string): string
	if not home or home == "" then
		return path
	end
	local win = M.is_windows_path(home)
	local np = string.gsub(norm_slashes(path), "/+$", "")
	local nh = string.gsub(norm_slashes(home), "/+$", "")
	local cmp_p = if win then string.lower(np) else np
	local cmp_h = if win then string.lower(nh) else nh
	if cmp_p == cmp_h then
		return "~"
	end
	if string.sub(cmp_p, 1, #cmp_h + 1) == cmp_h .. "/" then
		local sep = if string.find(path, "\\", 1, true) and not string.find(path, "/", 1, true) then "\\" else "/"
		return "~" .. sep .. string.sub(path, #nh + 2)
	end
	return path
end

function M.leaf(cwd: string): string
	if cwd == "" then
		return ""
	end
	if home and home ~= "" and M.tilde(cwd) == "~" then
		return "~"
	end
	return string.match(cwd, "([^/\\]+)[/\\]*$") or cwd
end

function M.split_parent_leaf(path: string): (string?, string?)
	local clean = string.gsub(path, "[/\\]+$", "")
	local dir, leaf = string.match(clean, "^(.*[/\\])([^/\\]+)$")
	return dir, leaf
end

-- Quotes one command argument for POSIX shells or Windows PowerShell/cmd.
function M.quote(s: string, windows: boolean?): string
	if windows then
		if string.match(s, "^[%w%-%._/=:@\\]+$") then
			return s
		end
		return '"' .. (string.gsub(s, '"', '\\"')) .. '"'
	end
	if string.match(s, "^[%w%-%._/=:@]+$") then
		return s
	end
	return "'" .. (string.gsub(s, "'", "'\\''")) .. "'"
end

return M
