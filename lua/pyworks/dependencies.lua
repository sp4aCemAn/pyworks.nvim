-- Automatic dependency management for pyworks.nvim
-- Ensures all required plugins are installed and configured without user intervention

local M = {}

local utils = require("pyworks.utils")

-- Image backend detection moved to image/capability.lua (Slice 2). This
-- thin wrapper preserves the historical three-value test hook shape.
local function detect_image_backend()
	local capability = require("pyworks.image.capability")
	local verdict = capability.detect_backend(nil)
	return verdict.backend, verdict.supported, verdict.info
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

-- Module-local idempotency token: once image.nvim setup succeeds here (or was
-- already initialized elsewhere), never call image.setup a second time. The
-- actual setup implementation lives in image/backend.lua (Slice 2); the token
-- stays here so a dependencies module reload also resets single-owner state.
local image_setup_state = { configured = false }

-- Configure image.nvim with the canonical pyworks settings (delegates to
-- pyworks.image.backend; single owner, idempotent, respects merged
-- image.enabled/image.backend + legacy skip_image/image_backend aliases).
--
-- @param opts table|nil merged config
-- @return boolean ok
-- @return string status human-readable message/reason
-- @return table meta { did_setup = boolean, backend?: string, is_supported?: boolean|nil }
function M.configure_image(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local ok_mod, backend = pcall(require, "pyworks.image.backend")
	if not ok_mod or type(backend) ~= "table" then
		return false, "image backend module unavailable: " .. tostring(backend), { did_setup = false }
	end
	return backend.configure(opts, image_setup_state)
end

local function image_enabled(opts)
	local image = type(opts.image) == "table" and opts.image or {}
	if image.enabled ~= nil then
		return image.enabled ~= false
	end
	return not (opts.skip_image == true)
end

local function configured_image_backend(opts)
	local image = type(opts.image) == "table" and opts.image or {}
	if image.backend ~= nil then
		return image.backend
	end
	return opts.image_backend
end

local function image_active(opts)
	return image_enabled(opts) and configured_image_backend(opts) ~= "none"
end

local function probe_executable(name)
	if type(vim.fn.executable) ~= "function" then
		return 0
	end
	local ok, code = pcall(vim.fn.executable, name)
	return ok and code or 0
end

local function live_tmux_snapshot()
	local ok, visibility = pcall(require, "pyworks.image.visibility")
	if ok and type(visibility) == "table" and type(visibility.get_tmux_info) == "function" then
		local iok, info = pcall(visibility.get_tmux_info)
		if iok and type(info) == "table" then
			return info
		end
	end
	return nil
end

-- Build the same verdict :PyworksCapabilities/:checkhealth report, with live
-- probes (ImageMagick executable, ueberzug via executable, tmux snapshot)
-- instead of a meta.is_supported boolean or hardcoded magick=true.
local function live_capability_report(opts, capability)
	local magick_code = probe_executable("magick")
	return capability.evaluate({
		env = capability.env_snapshot(),
		config = opts,
		backend = configured_image_backend(opts),
		tmux = live_tmux_snapshot(),
		headless = false,
		image_available = true,
		image_enabled = true,
		magick_available = magick_code == 1 or magick_code == true,
		executable = probe_executable,
	})
end

local function transport_enabled(opts)
	local execution = type(opts.execution) == "table" and opts.execution or {}
	if execution.transport ~= nil then
		return execution.transport ~= "none"
	end
	return not (opts.skip_molten == true)
end

-- Comprehensive dependency check and auto-fix
function M.ensure_dependencies(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	local issues = {}
	local actions_taken = {}
	local capability_warnings = {}
	local needs_restart = false
	-- True only when an actual lazy PLUGIN is missing — the only failure
	-- class ":Lazy sync" can fix (captured by the fix() closures below).
	local needs_lazy_sync = false

	-- Define all required dependencies and their checks (honoring skip_* flags)
	local dependencies = {}
	if transport_enabled(opts) then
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
	if opts.skip_jupytext ~= true then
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
	if image_active(opts) then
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
					-- Terminal/multiplexer/ImageMagick capability is NOT a
					-- missing dependency: report the live degraded verdict +
					-- exact fixes instead of blaming :Lazy sync or recommending
					-- iTerm2 (v0.4.1 bug).
					local ok_cap, capability = pcall(require, "pyworks.image.capability")
					if ok_cap and type(capability) == "table" and type(capability.evaluate) == "function" then
						local ok_verdict, verdict = pcall(live_capability_report, opts, capability)
						if ok_verdict and type(verdict) == "table" and verdict.level == "degraded" then
							local msg = "Pyworks: " .. capability.headline(verdict)
							if verdict.reason then
								msg = msg .. "\n- " .. tostring(verdict.reason)
							end
							for _, fix in ipairs(verdict.fixes or {}) do
								msg = msg .. "\n- Fix: " .. tostring(fix)
							end
							capability_warnings[#capability_warnings + 1] = msg
						end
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
	for _, warning in ipairs(capability_warnings) do
		vim.notify(warning, vim.log.levels.WARN)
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
