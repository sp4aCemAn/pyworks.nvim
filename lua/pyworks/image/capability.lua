-- Graph & image output capability detection (Slice 2).
--
-- One module owns the terminal/multiplexer/backend decision and produces the
-- single verdict (`full` / `degraded` / `none`) with exact fixes shown by
-- `:checkhealth pyworks`, `:PyworksDiagnostics`, `:PyworksCapabilities [json]`
-- and `:PyworksOutputDebug` consumers.
--
-- Pure/testable core: `M.evaluate(input)` and `M.detect_backend(env, opts)`
-- consult only their arguments (env tables, injected probes), no vim.* global
-- state. `M.get(opts)` gathers live environment/visibility/config snapshots
-- and delegates to `evaluate`. The matplotlib-in-project-venv probe is async
-- (`utils.async_system_call`) and cached; reports show its status without
-- blocking the UI thread.

local M = {}

local SCHEMA = "pyworks.capabilities/1"

M.SCHEMA = SCHEMA

M.FIXES = {
	allow_passthrough = "set -g allow-passthrough on",
	focus_events = "set -g focus-events on",
	magick = "install ImageMagick (`magick`)",
	kitty_terminal = "use a kitty-graphics terminal (Kitty, Ghostty, or WezTerm)",
	sixel = "set image.backend = 'sixel' in pyworks.setup() if your terminal supports sixel",
}

local function as_table(value)
	if type(value) == "table" then
		return value
	end
	return {}
end

local function nonempty(value)
	return type(value) == "string" and value ~= ""
end

local function lower(value)
	if type(value) ~= "string" then
		return ""
	end
	return value:lower()
end

local function default_executable(name)
	if type(vim.fn.executable) ~= "function" then
		return 0
	end
	local ok, code = pcall(vim.fn.executable, name)
	if ok then
		return code
	end
	return 0
end

local function add_fix(fixes, fix)
	if not fix then
		return
	end
	for _, existing in ipairs(fixes) do
		if existing == fix then
			return
		end
	end
	fixes[#fixes + 1] = fix
end

local KITTY_TERMINALS = {
	kitty = true,
	ghostty = true,
	wezterm = true,
}

-- Pure terminal identification from env hints.
function M.detect_terminal(env)
	vim.validate({ env = { env, "table", true } })
	env = as_table(env)
	local term_program = lower(env.TERM_PROGRAM)
	local term = lower(env.TERM)
	if nonempty(env.KITTY_WINDOW_ID) or term_program:match("kitty") or term:match("kitty") then
		return "kitty"
	end
	if nonempty(env.GHOSTTY_RESOURCES_DIR) or term_program:match("ghostty") or term:match("ghostty") then
		return "ghostty"
	end
	if nonempty(env.WEZTERM_PANE) or term_program:match("wezterm") or term:match("wezterm") then
		return "wezterm"
	end
	if nonempty(env.ITERM_SESSION_ID) or term_program:match("iterm") then
		return "iterm2"
	end
	return "unknown"
end

-- Pure multiplexer identification from env hints (and an optional visibility
-- snapshot). `TERM=tmux*` with stripped TMUX is still tmux (toolbox repair
-- derives the socket-shaped marker).
function M.detect_multiplexer(env, tmux_snapshot)
	vim.validate({
		env = { env, "table", true },
		tmux_snapshot = { tmux_snapshot, "table", true },
	})
	env = as_table(env)
	local term = lower(env.TERM)
	if nonempty(env.ZELLIJ) or nonempty(env.ZELLIJ_SESSION_NAME) or term:match("^zellij") then
		return "zellij"
	end
	if nonempty(env.TMUX) or term:match("^tmux") then
		return "tmux"
	end
	if type(tmux_snapshot) == "table" and tmux_snapshot.is_tmux == true then
		return "tmux"
	end
	return "none"
end

local function ueberzug_available(env, input, opts)
	local display = nonempty(env.DISPLAY) or nonempty(env.WAYLAND_DISPLAY)
	if not display then
		return false
	end
	local executable = (input and input.executable) or (opts and opts.executable)
	if type(executable) == "function" then
		local ok1, has1 = pcall(executable, "ueberzugpp")
		if ok1 and (has1 == true or has1 == 1) then
			return true
		end
		local ok2, has2 = pcall(executable, "ueberzug")
		return ok2 and (has2 == true or has2 == 2 or has2 == 1)
	end
	-- Pure callers can force availability explicitly.
	return input ~= nil and input.ueberzug_available == true
end

local function terminal_info(terminal, multiplexer)
	if terminal == "kitty" then
		return "Detected Kitty terminal"
	elseif terminal == "ghostty" then
		return "Detected Ghostty terminal (kitty protocol)"
	elseif terminal == "wezterm" then
		return "Detected WezTerm (kitty protocol)"
	elseif terminal == "iterm2" then
		return "Detected iTerm2 - no kitty graphics protocol; images likely won't render"
	end
	if multiplexer == "tmux" then
		return "Running in tmux - image support may be limited"
	end
	return "Unknown terminal - image rendering may not work"
end

--- Pure backend detection (legacy-compatible shape).
--- Returns `{ backend, supported, info, terminal, multiplexer }`.
function M.detect_backend(env, opts)
	vim.validate({
		env = { env, "table", true },
		opts = { opts, "table", true },
	})
	local live = env == nil
	if live then
		env = M.env_snapshot()
	end
	opts = opts or {}
	if live and opts.executable == nil then
		-- Live callers (backend.configure / dependencies) get the real PATH
		-- probe so ueberzug on X11/Wayland is discoverable. Pure callers pass
		-- an env table and stay free of vim.fn.executable side effects unless
		-- they inject opts.executable/ueberzug_available explicitly.
		opts = vim.tbl_extend("force", opts, { executable = default_executable })
	end
	local terminal = M.detect_terminal(env)
	local multiplexer = M.detect_multiplexer(env, opts.tmux)
	local backend = "kitty"
	local supported = KITTY_TERMINALS[terminal] == true
	if terminal == "unknown" and ueberzug_available(env, opts, opts) then
		backend = "ueberzug"
		supported = true
	end
	return {
		backend = backend,
		supported = supported,
		info = terminal_info(terminal, multiplexer),
		terminal = terminal,
		multiplexer = multiplexer,
	}
end

local function config_image_config(config, input)
	local input_image = input.image
	if type(input_image) == "table" then
		return input_image
	end
	local cfg = as_table(config)
	return as_table(cfg.image)
end

--- Pure capability verdict from env/probe inputs.
---
--- input: { env?, config? | image?, tmux?, headless?, image_available?,
---   image_enabled?, backend?, magick_available?, allow_passthrough?,
---   focus_events?, executable? }
function M.evaluate(input)
	vim.validate({ input = { input, "table", true } })
	input = input or {}
	local env = as_table(input.env)
	local image_cfg = config_image_config(input.config, input)
	local headless = input.headless == true
	local tmux = input.tmux
	local terminal = M.detect_terminal(env)
	local multiplexer = M.detect_multiplexer(env, tmux)

	local allow_passthrough = input.allow_passthrough
	if allow_passthrough == nil and type(tmux) == "table" then
		allow_passthrough = tmux.allow_passthrough
	end
	local focus_events = input.focus_events
	if focus_events == nil and type(tmux) == "table" then
		focus_events = tmux.focus_events
	end

	local image_enabled = input.image_enabled
	if image_enabled == nil then
		image_enabled = image_cfg.enabled ~= false
	end
	local configured_backend = input.backend or image_cfg.backend or "auto"
	local image_available = input.image_available ~= false
	-- Pure callers default to ImageMagick present unless they explicitly say
	-- otherwise; the live get() supplies the real executable probe.
	local magick_available = input.magick_available ~= false

	local report = {
		schema = SCHEMA,
		level = "full",
		backend = "none",
		terminal = terminal,
		multiplexer = multiplexer,
		configured_backend = configured_backend,
		image_enabled = image_enabled,
		image_available = image_available,
		magick_available = magick_available,
		headless = headless,
		supported = false,
		info = terminal_info(terminal, multiplexer),
		reason = nil,
		fixes = {},
		tmux_details = {
			is_tmux = multiplexer == "tmux",
			allow_passthrough = allow_passthrough,
			focus_events = focus_events,
		},
	}

	local function set_reason(level, reason)
		report.level = level
		report.reason = reason
	end

	if headless then
		set_reason("none", "headless (no UI)")
		report.backend = "none"
		return report
	end
	if not image_enabled then
		set_reason("none", "image.enabled = false")
		report.backend = "none"
		return report
	end
	if configured_backend == "none" then
		set_reason("none", "image.backend = none")
		report.backend = "none"
		return report
	end
	if not image_available then
		set_reason("none", "image.nvim unavailable")
		report.backend = "none"
		return report
	end

	local backend
	local supported
	local backend_reason
	if configured_backend ~= "auto" then
		backend = configured_backend
		supported = true
		if backend == "kitty" and terminal == "iterm2" and multiplexer ~= "zellij" then
			supported = false
			backend_reason = "Detected iTerm2 - no kitty graphics protocol"
		end
	elseif KITTY_TERMINALS[terminal] then
		backend = "kitty"
		supported = true
	elseif terminal == "iterm2" then
		backend = "kitty"
		supported = false
		backend_reason = "Detected iTerm2 - no kitty graphics protocol"
	elseif ueberzug_available(env, input, input) then
		backend = "ueberzug"
		supported = true
	else
		backend = "kitty"
		supported = false
		backend_reason = terminal == "unknown" and "unknown terminal: no kitty graphics protocol detected"
			or terminal_info(terminal, multiplexer)
	end
	report.backend = backend
	report.supported = supported

	local degraded_reason = nil

	if multiplexer == "zellij" then
		degraded_reason = "zellij multiplexer: graphics passthrough is unverified"
		add_fix(report.fixes, M.FIXES.kitty_terminal)
	elseif multiplexer == "tmux" then
		if focus_events ~= "on" then
			add_fix(report.fixes, M.FIXES.focus_events)
		end
		if allow_passthrough ~= "on" and allow_passthrough ~= "all" then
			if allow_passthrough == "off" then
				degraded_reason = "tmux: allow-passthrough off"
			else
				degraded_reason = "tmux: allow-passthrough unknown"
			end
			add_fix(report.fixes, M.FIXES.allow_passthrough)
		elseif not supported then
			degraded_reason = backend_reason or "tmux: underlying terminal is not kitty-graphics capable"
			add_fix(report.fixes, M.FIXES.kitty_terminal)
			add_fix(report.fixes, M.FIXES.sixel)
		end
	elseif not supported then
		if backend_reason and backend_reason:match("iTerm2") then
			degraded_reason = backend_reason
		elseif terminal == "unknown" then
			degraded_reason = "unknown terminal: no kitty graphics protocol detected"
		else
			degraded_reason = backend_reason or "terminal does not speak the kitty graphics protocol"
		end
		add_fix(report.fixes, M.FIXES.kitty_terminal)
		add_fix(report.fixes, M.FIXES.sixel)
	end

	if not magick_available then
		add_fix(report.fixes, M.FIXES.magick)
		if degraded_reason == nil then
			degraded_reason = "ImageMagick (`magick`) not found"
		end
	end

	if degraded_reason ~= nil then
		set_reason("degraded", degraded_reason)
	else
		set_reason("full", nil)
	end
	return report
end

-- Live environment snapshot (only the vars capability consults).
function M.env_snapshot()
	vim.validate({})
	return {
		TERM = vim.env.TERM,
		TERM_PROGRAM = vim.env.TERM_PROGRAM,
		KITTY_WINDOW_ID = vim.env.KITTY_WINDOW_ID,
		GHOSTTY_RESOURCES_DIR = vim.env.GHOSTTY_RESOURCES_DIR,
		WEZTERM_PANE = vim.env.WEZTERM_PANE,
		ITERM_SESSION_ID = vim.env.ITERM_SESSION_ID,
		TMUX = vim.env.TMUX,
		TMUX_PANE = vim.env.TMUX_PANE,
		ZELLIJ = vim.env.ZELLIJ,
		ZELLIJ_SESSION_NAME = vim.env.ZELLIJ_SESSION_NAME,
		DISPLAY = vim.env.DISPLAY,
		WAYLAND_DISPLAY = vim.env.WAYLAND_DISPLAY,
	}
end

local function is_headless()
	local ok, uis = pcall(vim.api.nvim_list_uis)
	if ok and type(uis) == "table" then
		return #uis == 0
	end
	return false
end

local function configured_table()
	local ok, pyworks = pcall(require, "pyworks")
	if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
		local cok, cfg = pcall(pyworks.get_config)
		if cok and type(cfg) == "table" then
			return cfg
		end
	end
	return {}
end

local function tmux_snapshot()
	local ok, visibility = pcall(require, "pyworks.image.visibility")
	if ok and type(visibility) == "table" and type(visibility.get_tmux_info) == "function" then
		local iok, info = pcall(visibility.get_tmux_info)
		if iok and type(info) == "table" then
			return info
		end
	end
	return nil
end

local function image_module_available()
	local loaded = package.loaded["image"]
	if type(loaded) == "table" then
		return true
	end
	local ok, mod = pcall(require, "image")
	return ok and type(mod) == "table"
end

-- Pure-ish live report for health/diagnostics/capabilities command.
--- opts: { config?, env?, tmux?, headless?, image_available?, magick_available?,
---   backend?, panel_available?, executable?, matplotlib? }
function M.get(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local config = opts.config or configured_table()
	local env = opts.env or M.env_snapshot()
	local tmux = opts.tmux
	if tmux == nil then
		tmux = tmux_snapshot()
	end
	local executable = opts.executable or default_executable
	local headless = opts.headless
	if headless == nil then
		headless = is_headless()
	end
	local image_available = opts.image_available
	if image_available == nil then
		image_available = image_module_available()
	end
	local magick_available = opts.magick_available
	if magick_available == nil then
		local code = executable("magick")
		magick_available = code == 1 or code == true
	end
	local report = M.evaluate({
		env = env,
		config = config,
		tmux = tmux,
		headless = headless,
		image_available = image_available,
		image_enabled = opts.image_enabled,
		backend = opts.backend,
		magick_available = magick_available,
		allow_passthrough = opts.allow_passthrough,
		focus_events = opts.focus_events,
		executable = executable,
	})
	report.env = {
		TERM = env.TERM,
		TERM_PROGRAM = env.TERM_PROGRAM,
		TMUX = env.TMUX,
		TMUX_PANE = env.TMUX_PANE,
	}
	if type(tmux) == "table" then
		report.tmux = {
			is_tmux = tmux.is_tmux,
			allow_passthrough = tmux.allow_passthrough,
			focus_events = tmux.focus_events,
			pane_id = tmux.pane_id,
			window_id = tmux.window_id,
			window_name = tmux.window_name,
			session_name = tmux.session_name,
			repaired_tmux_marker = tmux.repaired_tmux_marker,
			repaired_tmux_pane = tmux.repaired_tmux_pane,
			poll_interval_ms = tmux.poll_interval_ms,
			fallback_timer_running = tmux.fallback_timer_running,
		}
	end

	-- Resolved surfaces (same resolver the renderers consume).
	local ok_surface, output_surface = pcall(require, "pyworks.core.output_surface")
	if ok_surface and type(output_surface) == "table" then
		local execution = as_table(config.execution)
		report.surfaces = output_surface.resolve_all(config, {
			transport = execution.transport or "auto",
			capabilities = { level = report.level, reason = report.reason },
			headless = headless,
			panel_available = opts.panel_available == true,
		})
	end
	report.matplotlib = opts.matplotlib or M.get_matplotlib_status()
	return report
end

-- Async matplotlib-in-project-venv probe ------------------------------------

local matplotlib_state = { status = "pending", detail = "not probed yet" }
local matplotlib_cache_key = nil
local matplotlib_in_flight = false
local matplotlib_inflight_key = nil
local matplotlib_waiters = {}
local matplotlib_pending = {}

local function copy_matplotlib_state()
	local copy = {}
	for key, value in pairs(matplotlib_state) do
		copy[key] = value
	end
	return copy
end

local finish_matplotlib
local start_matplotlib_probe

finish_matplotlib = function(result, key)
	matplotlib_state = result
	matplotlib_cache_key = key
	matplotlib_in_flight = false
	matplotlib_inflight_key = nil
	local waiters = matplotlib_waiters
	matplotlib_waiters = {}
	for _, cb in ipairs(waiters) do
		pcall(cb, copy_matplotlib_state())
	end
	if #matplotlib_pending > 0 and not matplotlib_in_flight then
		local next_probe = table.remove(matplotlib_pending, 1)
		if next_probe.key ~= key then
			matplotlib_state = { status = "pending", detail = "not probed yet" }
			matplotlib_cache_key = next_probe.key
		end
		matplotlib_waiters = next_probe.waiters
		start_matplotlib_probe(next_probe.opts, next_probe.key, next_probe.python)
	end
end

local function resolve_venv_python(opts)
	opts = opts or {}
	if type(opts.python) == "string" and opts.python ~= "" then
		return opts.python, opts.venv_path
	end
	local venv_path = opts.venv_path
	local candidates = {}
	do
		if type(venv_path) ~= "string" or venv_path == "" then
			local preferred = ".venv"
			local ok, pyworks = pcall(require, "pyworks")
			if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
				local cok, cfg = pcall(pyworks.get_config)
				if cok and type(cfg) == "table" and type(cfg.python) == "table" then
					if type(cfg.python.preferred_venv_name) == "string" and cfg.python.preferred_venv_name ~= "" then
						preferred = cfg.python.preferred_venv_name
					end
				end
			end
			local ok_utils, utils = pcall(require, "pyworks.utils")
			if ok_utils and type(utils) == "table" and type(utils.get_project_paths) == "function" then
				local gok, _dir, path = pcall(utils.get_project_paths)
				if gok and type(path) == "string" and path ~= "" then
					venv_path = path
				end
			end
			local cwd = vim.fn.getcwd()
			if
				type(venv_path) ~= "string"
				or venv_path == ""
				or (preferred ~= ".venv" and venv_path == cwd .. "/.venv")
			then
				venv_path = cwd .. "/" .. preferred
			end
		end
		candidates[1] = venv_path .. "/bin/python3"
		candidates[2] = venv_path .. "/bin/python"
	end
	local executable = opts.executable or default_executable
	for _, path in ipairs(candidates) do
		local code = executable(path)
		if code == 1 or code == true then
			return path, venv_path
		end
	end
	return nil, venv_path
end

-- Cache identity is the selected python (or the venv path when none exists),
-- so switching project/venv invalidates a cached probe result.
local function resolve_probe_target(opts)
	local python, venv_path = resolve_venv_python(opts)
	if python then
		return python, python
	end
	return "no_venv:" .. tostring(venv_path or ""), nil
end

start_matplotlib_probe = function(opts, key, python)
	matplotlib_in_flight = true
	matplotlib_inflight_key = key
	if not python then
		vim.schedule(function()
			if matplotlib_inflight_key == key then
				finish_matplotlib({
					status = "no_venv",
					detail = "project virtual environment python not found",
				}, key)
			end
		end)
		return
	end
	local ok_utils, utils = pcall(require, "pyworks.utils")
	if not ok_utils or type(utils) ~= "table" or type(utils.async_system_call) ~= "function" then
		vim.schedule(function()
			if matplotlib_inflight_key == key then
				finish_matplotlib({
					status = "error",
					python = python,
					detail = "async system probe unavailable",
				}, key)
			end
		end)
		return
	end
	local ok_call, err = pcall(utils.async_system_call, {
		python,
		"-c",
		"import matplotlib, matplotlib_inline",
	}, function(success, stdout, stderr)
		if matplotlib_inflight_key ~= key then
			return
		end
		local result
		if success == true then
			result = {
				status = "installed",
				python = python,
				detail = "matplotlib and matplotlib_inline importable",
			}
		else
			local text = (stderr ~= "" and stderr) or (stdout ~= "" and stdout) or "import failed"
			text = vim.trim(tostring(text):gsub("%s+", " "))
			result = {
				status = "missing",
				python = python,
				detail = text,
			}
		end
		finish_matplotlib(result, key)
	end, { timeout = 10000 })
	if not ok_call then
		vim.schedule(function()
			if matplotlib_inflight_key == key then
				finish_matplotlib({
					status = "error",
					python = python,
					detail = tostring(err),
				}, key)
			end
		end)
	end
end

--- Probe whether the project venv can import matplotlib/matplotlib_inline.
--- Purely asynchronous (utils.async_system_call); callback fires with the
--- result table { status = "installed"|"missing"|"no_venv"|"error", python?,
--- detail? }.
function M.probe_matplotlib(opts, callback)
	vim.validate({
		opts = { opts, "table", true },
		callback = { callback, "function", true },
	})
	opts = opts or {}
	local key, python = resolve_probe_target(opts)
	if matplotlib_in_flight then
		if key == matplotlib_inflight_key then
			if type(callback) == "function" then
				matplotlib_waiters[#matplotlib_waiters + 1] = callback
			end
			return true
		end
		local queued
		for _, entry in ipairs(matplotlib_pending) do
			if entry.key == key then
				queued = entry
				break
			end
		end
		if not queued then
			queued = { opts = opts, key = key, python = python, waiters = {} }
			matplotlib_pending[#matplotlib_pending + 1] = queued
		end
		if type(callback) == "function" then
			queued.waiters[#queued.waiters + 1] = callback
		end
		return true
	end
	if type(callback) == "function" then
		matplotlib_waiters[#matplotlib_waiters + 1] = callback
	end
	start_matplotlib_probe(opts, key, python)
	return true
end

--- Start the probe once (no-op while in flight / once resolved for the same
--- python/venv target) and return the current cached status snapshot.
function M.ensure_matplotlib_probe(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local key, python = resolve_probe_target(opts)
	if matplotlib_in_flight then
		if key ~= matplotlib_inflight_key then
			if matplotlib_cache_key ~= key then
				matplotlib_state = { status = "pending", detail = "not probed yet" }
			end
			M.probe_matplotlib(opts)
		end
		return M.get_matplotlib_status()
	end
	if matplotlib_cache_key ~= nil and matplotlib_cache_key ~= key then
		matplotlib_state = { status = "pending", detail = "not probed yet" }
		matplotlib_cache_key = key
	end
	if matplotlib_state.status == "pending" then
		matplotlib_cache_key = key
		start_matplotlib_probe(opts, key, python)
	end
	return M.get_matplotlib_status()
end

function M.get_matplotlib_status()
	vim.validate({})
	return copy_matplotlib_state()
end

function M.format_matplotlib(status)
	vim.validate({ status = { status, "table", true } })
	if type(status) ~= "table" then
		return "Matplotlib in project venv: not probed"
	end
	local state = status.status or "pending"
	if state == "installed" then
		return string.format("Matplotlib in project venv: installed (%s)", tostring(status.python or "project venv"))
	elseif state == "missing" then
		return string.format(
			"Matplotlib in project venv: MISSING (%s) — install with `pip install matplotlib`",
			tostring(status.python or "project venv")
		)
	elseif state == "no_venv" then
		return "Matplotlib in project venv: no project venv found (will be created on setup)"
	elseif state == "error" then
		return string.format("Matplotlib in project venv: probe error (%s)", tostring(status.detail or "unknown"))
	end
	return "Matplotlib in project venv: pending (async probe running; re-run to see result)"
end

-- Human/JSON reporting ------------------------------------------------------

function M.headline(report)
	vim.validate({ report = { report, "table" } })
	report = as_table(report)
	return string.format(
		"Image capability: %s (backend=%s, terminal=%s, multiplexer=%s)",
		tostring(report.level or "none"),
		tostring(report.backend or "none"),
		tostring(report.terminal or "unknown"),
		tostring(report.multiplexer or "none")
	)
end

function M.format(report)
	vim.validate({ report = { report, "table" } })
	report = as_table(report)
	local lines = {}
	local function add(line)
		lines[#lines + 1] = line
	end
	add(string.format("Pyworks capabilities (%s)", tostring(report.schema or SCHEMA)))
	add(M.headline(report))
	if report.reason then
		add("  Reason: " .. tostring(report.reason))
	end
	add(
		string.format(
			"  Configured: image.enabled=%s image.backend=%s headless=%s image.nvim=%s ImageMagick=%s",
			tostring(report.image_enabled),
			tostring(report.configured_backend or "auto"),
			tostring(report.headless),
			tostring(report.image_available),
			tostring(report.magick_available)
		)
	)
	local fixes = as_table(report.fixes)
	if #fixes > 0 then
		add("  Fixes:")
		for _, fix in ipairs(fixes) do
			add("    - " .. tostring(fix))
		end
	else
		add("  Fixes: none")
	end
	local tmux = report.tmux
	if type(tmux) == "table" and (tmux.is_tmux == true or tmux.allow_passthrough ~= nil) then
		add(
			string.format(
				"  tmux: allow-passthrough=%s focus-events=%s",
				tostring(tmux.allow_passthrough or "unknown"),
				tostring(tmux.focus_events or "unknown")
			)
		)
	elseif type(report.tmux_details) == "table" and report.tmux_details.is_tmux then
		add(
			string.format(
				"  tmux: allow-passthrough=%s focus-events=%s",
				tostring(report.tmux_details.allow_passthrough or "unknown"),
				tostring(report.tmux_details.focus_events or "unknown")
			)
		)
	end
	add("  " .. M.format_matplotlib(report.matplotlib))
	local surfaces = as_table(report.surfaces)
	if next(surfaces) ~= nil then
		add("  Surfaces:")
		for _, kind in ipairs({ "text", "error", "image" }) do
			local entry = surfaces[kind]
			if type(entry) == "table" then
				add(
					string.format(
						"    %s: configured=%s resolved=%s (%s)",
						kind,
						tostring(entry.configured),
						tostring(entry.resolved),
						tostring(entry.reason)
					)
				)
			end
		end
	end
	return lines
end

function M.to_json(report)
	vim.validate({ report = { report, "table" } })
	local ok, encoded = pcall(vim.json.encode, report)
	if ok and type(encoded) == "string" then
		return encoded
	end
	local fallback_ok, fallback = pcall(vim.json.encode, { schema = SCHEMA, error = tostring(encoded) })
	if fallback_ok and type(fallback) == "string" then
		return fallback
	end
	return '{"schema":"' .. SCHEMA .. '","error":"encode failed"}'
end

--- Collect + render. `opts = { json?: boolean }`.
function M.run(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	M.ensure_matplotlib_probe()
	local report = M.get(opts)
	if opts.json then
		return M.to_json(report), report
	end
	return table.concat(M.format(report), "\n"), report
end

-- Test hooks
M._reset_matplotlib_probe = function()
	matplotlib_state = { status = "pending", detail = "not probed yet" }
	matplotlib_cache_key = nil
	matplotlib_in_flight = false
	matplotlib_inflight_key = nil
	matplotlib_waiters = {}
	matplotlib_pending = {}
end
M._set_matplotlib_state = function(state)
	matplotlib_state = state or { status = "pending", detail = "not probed yet" }
	matplotlib_cache_key = nil
end

return M
