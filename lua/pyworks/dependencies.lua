-- Automatic dependency management for pyworks.nvim
-- Ensures all required plugins are installed and configured without user intervention

local M = {}

local utils = require("pyworks.utils")
local visibility = require("pyworks.image.visibility")

-- Detect terminal backend for image rendering
-- Returns: backend name (string), is_supported (boolean), detection_info (string)
local function detect_image_backend()
	local term_program = vim.env.TERM_PROGRAM or ""
	local kitty_window_id = vim.env.KITTY_WINDOW_ID
	local wezterm_pane = vim.env.WEZTERM_PANE
	local iterm_session = vim.env.ITERM_SESSION_ID
	local ghostty = vim.env.GHOSTTY_RESOURCES_DIR

	-- Check for kitty protocol support (highest priority)
	if kitty_window_id or term_program:lower():match("kitty") then
		return "kitty", true, "Detected Kitty terminal"
	end

	-- Check for Ghostty (uses kitty protocol)
	if ghostty or term_program:lower():match("ghostty") then
		return "kitty", true, "Detected Ghostty terminal (kitty protocol)"
	end

	-- Check for WezTerm (uses kitty protocol)
	if wezterm_pane or term_program:lower():match("wezterm") then
		return "kitty", true, "Detected WezTerm (kitty protocol)"
	end

	-- Check for iTerm2 — NOT kitty-protocol capable (it has its own inline
	-- image escape codes, which image.nvim's kitty backend does not speak).
	-- Claiming support here produced broken renders instead of an honest
	-- warning (v0.4.1).
	if iterm_session or term_program:lower():match("iterm") then
		return "kitty", false, "Detected iTerm2 - no kitty graphics protocol; images likely won't render"
	end

	-- Check for X11 environments (ueberzug)
	if vim.env.DISPLAY and vim.fn.executable("ueberzug") == 1 then
		return "ueberzug", true, "Detected X11 with ueberzug"
	end

	-- Check for tmux (may work with underlying terminal)
	if vim.env.TMUX then
		-- tmux passthrough may work if underlying terminal supports kitty
		return "kitty", false, "Running in tmux - image support may be limited"
	end

	-- Fallback: try kitty but warn it may not work
	return "kitty", false, "Unknown terminal - image rendering may not work"
end

local function get_configured_venv_name()
	local ok, pyworks = pcall(require, "pyworks")
	if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
		local cok, cfg = pcall(pyworks.get_config)
		if
			cok
			and type(cfg) == "table"
			and type(cfg.python) == "table"
			and type(cfg.python.preferred_venv_name) == "string"
			and cfg.python.preferred_venv_name ~= ""
		then
			return cfg.python.preferred_venv_name
		end
	end
	return ".venv"
end

-- Resolve the venv path used for probes/display. cwd-scoped (matching
-- :PyworksDiagnostics and the historical jupytext probe). get_project_paths
-- is guarded: newer utils wires preferred_venv_name through configure(), but
-- the fallback keeps ordering safe before that lands.
local function resolve_venv_path()
	local preferred = get_configured_venv_name()
	local project_dir, venv_path
	if type(utils.get_project_paths) == "function" then
		local ok, dir, path = pcall(utils.get_project_paths)
		if ok then
			project_dir, venv_path = dir, path
		end
	end
	project_dir = project_dir or vim.fn.getcwd()
	if preferred ~= ".venv" and (type(venv_path) ~= "string" or venv_path == project_dir .. "/.venv") then
		venv_path = project_dir .. "/" .. preferred
	end
	return venv_path or (project_dir .. "/" .. preferred)
end

local function jupytext_cli_available()
	if vim.fn.executable("jupytext") == 1 then
		return true
	end
	return vim.fn.executable(resolve_venv_path() .. "/bin/jupytext") == 1
end

-- Module-local idempotency flag: once image.nvim setup succeeds here (or was
-- already initialized elsewhere), never call image.setup a second time.
local configured = false

-- Configure image.nvim with the canonical pyworks settings.
--
-- Single owner for image.nvim setup (both init.configure_dependencies and
-- ensure_dependencies route here). Idempotent: once setup succeeds a module
-- flag prevents a second image.setup call (double setup errors in image.nvim).
-- Defers to a user-provided lazy.nvim spec with config/opts; respects
-- opts.skip_image.
--
-- @param opts table|nil { skip_image?: boolean, image_backend?: string }
-- @return boolean ok
-- @return string status human-readable message/reason
-- @return table meta { did_setup = boolean, backend?: string, is_supported?: boolean|nil }
function M.configure_image(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	if opts.skip_image then
		return false, "skipped (skip_image)", { did_setup = false }
	end
	if configured then
		return true, "already configured", { did_setup = false }
	end

	-- Toolbox repair (TERM=tmux* with a stripped TMUX) alongside the async
	-- TMUX_PANE resolution. If the pane lookup is still in flight, defer image
	-- setup until it lands so image.nvim's module-load pane-origin lookup sees
	-- TMUX_PANE (otherwise it targets the session's active pane).
	visibility.repair_tmux_env(opts)
	if visibility.needs_tmux_env_wait() then
		visibility.when_tmux_ready(function()
			M.configure_image(opts)
		end)
		return true, "waiting for tmux environment", { did_setup = false, pending = true }
	end

	-- Defer to a user-provided lazy config: if the user wired image.nvim
	-- through lazy.nvim with their own setup (`config` fn or `opts`), calling
	-- ours here would pre-empt theirs (and a later double-setup errors out).
	local lazy_ok, lazy = pcall(require, "lazy.core.config")
	if lazy_ok and type(lazy) == "table" and type(lazy.plugins) == "table" then
		for _, spec in pairs(lazy.plugins) do
			if type(spec) == "table" then
				local name = spec.name or (spec[1] ~= nil and tostring(spec[1]) or "")
				if name == "image.nvim" or name:match("image%.nvim$") then
					if spec.config ~= nil or spec.opts ~= nil then
						return true, "deferred to lazy config", { did_setup = false }
					end
				end
			end
		end
	end

	local load_ok, img = pcall(require, "image")
	if not load_ok or type(img) ~= "table" then
		local reason = load_ok and "image.nvim module unavailable" or tostring(img)
		return false, "image.nvim not loaded: " .. reason, { did_setup = false }
	end
	if img.state and img.state.backend then
		configured = true
		visibility.attach_image_module(img)
		return true, "already initialized", { did_setup = false, backend = img.state.backend }
	end
	if type(img.setup) ~= "function" then
		return false, "image.setup unavailable", { did_setup = false }
	end

	local backend, is_supported, detection_info
	if opts.image_backend then
		backend = opts.image_backend
		is_supported = true
		detection_info = "Configured backend"
	else
		backend, is_supported, detection_info = detect_image_backend()
	end

	local setup_ok, setup_err = pcall(img.setup, {
		backend = backend,
		integrations = {
			markdown = {
				enabled = true,
				clear_in_insert_mode = false,
				download_remote_images = true,
				only_render_image_at_cursor = false,
				filetypes = { "markdown", "vimwiki" },
			},
			html = { enabled = false },
			css = { enabled = false },
		},
		max_width = 150,
		max_height = 40,
		max_height_window_percentage = math.huge,
		max_width_window_percentage = math.huge,
		window_overlap_clear_enabled = true,
		window_overlap_clear_ft_ignore = { "cmp_menu", "cmp_docs", "" },
		editor_only_render_when_focused = false,
		tmux_show_only_in_active_window = true,
	})
	if not setup_ok then
		local err_msg = setup_err and tostring(setup_err) or "unknown error"
		return false, "setup failed: " .. err_msg, { did_setup = false, backend = backend }
	end

	configured = true
	visibility.attach_image_module(img)
	local status_msg
	if opts.image_backend then
		status_msg = string.format("Image.nvim: Configured (%s backend)", backend)
	else
		status_msg = string.format("Image.nvim: %s (%s backend)", detection_info, backend)
	end
	return true, status_msg, { did_setup = true, backend = backend, is_supported = is_supported }
end

-- Comprehensive dependency check and auto-fix
function M.ensure_dependencies(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	local issues = {}
	local actions_taken = {}
	local needs_restart = false
	-- True only when an actual lazy PLUGIN is missing — the only failure
	-- class ":Lazy sync" can fix (captured by the fix() closures below).
	local needs_lazy_sync = false

	-- Define all required dependencies and their checks (honoring skip_* flags)
	local dependencies = {}
	if not opts.skip_molten then
		table.insert(dependencies, {
			name = "molten-nvim",
			check = function()
				if not utils.is_plugin_installed("molten-nvim") then
					return false, "not installed"
				end
				if vim.fn.exists(":MoltenInit") ~= 2 then
					return false, "not registered"
				end
				return true
			end,
			fix = function()
				if not utils.is_plugin_installed("molten-nvim") then
					table.insert(issues, "Molten not installed")
					needs_lazy_sync = true
					return false
				end
				if vim.fn.exists(":MoltenInit") ~= 2 then
					if M.register_molten() then
						table.insert(actions_taken, "Molten: Registered (restart required)")
						needs_restart = true
						return true
					else
						-- register_molten already notified the SPECIFIC blocker
						-- (pynvim missing for the python host); the issue list
						-- must not blame Lazy for a pip-package problem.
						table.insert(issues, "Molten: pynvim missing for python host (see notice)")
						return false
					end
				end
				return true
			end,
		})
	end
	if not opts.skip_jupytext then
		table.insert(dependencies, {
			name = "jupytext CLI",
			check = function()
				if jupytext_cli_available() then
					return true
				end
				return false, "CLI not found"
			end,
			fix = function()
				-- Advisory fix: jupytext CLI is an essential Python package
				-- installed with the venv; nothing to do synchronously here.
				-- Returning true documents "no blocking failure" (handled).
				if not jupytext_cli_available() then
					table.insert(actions_taken, "Jupytext CLI: Will auto-install with Python packages")
				end
				return true
			end,
		})
	end
	if not opts.skip_image then
		table.insert(dependencies, {
			name = "image.nvim",
			check = function()
				if not utils.is_plugin_installed("image.nvim") then
					return false, "not installed"
				end
				local ok, img = pcall(require, "image")
				if not ok or type(img) ~= "table" then
					return false, "not configured"
				end
				-- Check if it's actually initialized
				if not img.state or not img.state.backend then
					return false, "not initialized"
				end
				return true
			end,
			fix = function()
				if not utils.is_plugin_installed("image.nvim") then
					table.insert(issues, "Image.nvim not installed")
					needs_lazy_sync = true
					return false
				end
				local ok, status, meta = M.configure_image(opts)
				if not ok then
					table.insert(issues, string.format("Image.nvim setup failed: %s", status))
					return false
				end
				if meta and meta.did_setup then
					table.insert(actions_taken, status)
					if meta.is_supported == false then
						table.insert(
							issues,
							"Image rendering may not work in this terminal. Try Kitty, Ghostty, WezTerm, or iTerm2."
						)
					end
				end
				return true
			end,
		})
	end

	-- Check all dependencies
	local all_ok = true
	for _, dep in ipairs(dependencies) do
		local ok, issue = dep.check()
		if not ok then
			-- Only a fix that truthfully reports failure keeps all_ok false
			-- (check-fail + fix-ok means the dependency is handled).
			local fixed = dep.fix()
			if not fixed then
				all_ok = false
			end
		end
	end

	-- Report status with separated notifications for clarity
	if #issues > 0 then
		-- Critical issues that need manual intervention. "Run :Lazy sync"
		-- only when an actual PLUGIN is missing — a pynvim/registration
		-- problem is a pip-package problem and Lazy cannot fix it
		-- (v0.4.1: the old message blamed Lazy for every failure mode).
		local msg = string.format("Pyworks: Missing dependencies - %s", table.concat(issues, ", "))
		if needs_lazy_sync then
			msg = msg .. "\nRun :Lazy sync to install"
		end
		vim.notify(msg, vim.log.levels.ERROR)
	elseif #actions_taken > 0 and needs_restart then
		-- Only show configuration message if restart is needed (first-time setup)
		local msg = "Pyworks: Configuring notebook environment\n- " .. table.concat(actions_taken, "\n- ")
		vim.notify(msg, vim.log.levels.INFO)

		-- Separate notification for restart
		vim.defer_fn(function()
			local restart_msg = "One-time setup: Please restart Neovim to activate Molten\n"
				.. "   This is only needed once after initial installation"
			vim.notify(restart_msg, vim.log.levels.WARN)
		end, 200)
	end
	-- Silent when everything is working (no notification)

	return all_ok
end

-- Register Molten remote plugin.
--
-- The registration chain (each step failed independently once):
--   1. pynvim importable by the python HOST interpreter (vim.g
--      .python3_host_prog; pyworks installs pynvim only into PROJECT
--      venvs, never into the host)
--   2. :UpdateRemotePlugins scans runtimepath and writes the manifest
--      (lazy.nvim keeps ft-gated plugins OFF rtp until loaded — a build
--      step run while pynvim was missing silently produced an EMPTY
--      manifest, and nothing re-runs it later)
--   3. RESTART so the manifest's commands exist.
--
-- v0.4.1 honesty fixes: the pynvim failure says WHAT is missing and HOW
-- to fix it (never "run :Lazy sync"), and the attempt flag is set only
-- on SUCCESS so a mid-session pynvim install is picked up on the next
-- check. Returns true when registration is done or already scheduled.
function M.register_molten()
	local python_cmd = vim.g.python3_host_prog or "python3"

	-- Check if pynvim is available (30s timeout: a hung python host must
	-- not freeze the editor indefinitely)
	local success = require("pyworks.utils").system_with_timeout({ python_cmd, "-c", "import pynvim" }, 30000)

	if not success then
		vim.notify(
			string.format(
				"[Pyworks] Molten registration blocked: pynvim is not importable by python host '%s'."
					.. " Install it there (e.g. %s -m pip install --user pynvim),"
					.. " then run :UpdateRemotePlugins and restart Neovim.",
				python_cmd,
				python_cmd
			),
			vim.log.levels.ERROR
		)
		return false
	end

	-- pynvim works - check if we've already scheduled registration this session
	if vim.g.pyworks_molten_registration_attempted then
		return true -- scheduled earlier; takes effect after restart
	end
	vim.g.pyworks_molten_registration_attempted = true

	vim.schedule(function()
		-- Run UpdateRemotePlugins
		local ok, err = pcall(vim.cmd, "UpdateRemotePlugins")

		if not ok then
			vim.notify("Failed to register Molten: " .. tostring(err), vim.log.levels.ERROR)
		end
	end)
	return true
end

-- Health check for dependencies
function M.check_health()
	local health = {}

	-- Check each plugin
	local plugins = {
		["molten-nvim"] = vim.fn.exists(":MoltenInit") == 2,
		["jupytext CLI"] = jupytext_cli_available(),
		["image.nvim"] = pcall(require, "image"),
	}

	for plugin, is_ok in pairs(plugins) do
		if is_ok then
			table.insert(health, string.format("OK: %s: Installed and loaded", plugin))
		else
			table.insert(health, string.format("ERROR: %s: Not available", plugin))
		end
	end

	-- Check Python dependencies
	local python_deps = { "pynvim", "jupyter_client", "ipykernel", "jupytext" }
	for _, dep in ipairs(python_deps) do
		if utils.check_python_import(dep) then
			table.insert(health, string.format("OK: Python %s: Installed", dep))
		else
			table.insert(health, string.format("ERROR: Python %s: Not installed", dep))
		end
	end

	return health
end

-- Setup function to be called from init.lua
function M.setup(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	-- Defer dependency check to ensure lazy.nvim is loaded
	vim.defer_fn(function()
		M.ensure_dependencies(opts)
	end, 100)
end

-- Manual entry point to check and fix dependencies (user-invoked, kept as a
-- Lua API; no Ex command is registered for it to preserve the command surface)
function M.install_dependencies(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local all_ok = M.ensure_dependencies(opts)
	if all_ok then
		vim.notify("Pyworks: All dependencies are properly configured!", vim.log.levels.INFO)
	end
	return all_ok
end

-- Test hooks (private-function convention: M._name)
M._detect_image_backend = detect_image_backend

return M
