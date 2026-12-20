-- Health check for pyworks.nvim
-- Run with :checkhealth pyworks

local M = {}

local utils = require("pyworks.utils")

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

-- Mirrors the cwd-scoped resolution used by diagnostics/dependencies; guarded
-- against utils.configure/get_project_paths ordering changes in other modules.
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

-- Guarded capability helpers: a stubbed/partial capability module must never
-- crash the health report. The real module owns the headline/format strings;
-- these fallbacks only apply when a hook is missing or raises.
local function safe_capability_call(capability, name, ...)
	if type(capability) ~= "table" or type(capability[name]) ~= "function" then
		return false, nil
	end
	return pcall(capability[name], ...)
end

local function capability_headline(capability, report)
	local ok, headline = safe_capability_call(capability, "headline", report)
	if ok and type(headline) == "string" and headline ~= "" then
		return headline
	end
	return string.format(
		"Image capability: %s (backend=%s, terminal=%s, multiplexer=%s)",
		tostring(report.level or "none"),
		tostring(report.backend or "none"),
		tostring(report.terminal or "unknown"),
		tostring(report.multiplexer or "none")
	)
end

local function capability_format_matplotlib(capability, status)
	local ok, text = safe_capability_call(capability, "format_matplotlib", status)
	if ok and type(text) == "string" and text ~= "" then
		return text
	end
	local state = type(status) == "table" and status.status or "pending"
	if state == "installed" then
		return "Matplotlib in project venv: installed"
	elseif state == "missing" then
		return "Matplotlib in project venv: MISSING — install with `pip install matplotlib`"
	elseif state == "no_venv" then
		return "Matplotlib in project venv: no project venv found (will be created on setup)"
	elseif state == "error" then
		return "Matplotlib in project venv: probe error"
	end
	return "Matplotlib in project venv: pending (async probe running; re-run to see result)"
end

function M.check()
	local health = vim.health or require("health")

	health.start("Pyworks Core")

	-- Check if plugin is loaded
	if vim.g.loaded_pyworks then
		health.ok("Plugin loaded")
	else
		health.error("Plugin not loaded", {
			"Ensure pyworks is in your runtimepath",
			"Try running :lua require('pyworks').setup()",
		})
		return
	end

	-- Check core modules
	local core_modules = {
		"pyworks.core.detector",
		"pyworks.core.cache",
		"pyworks.core.notifications",
		"pyworks.core.state",
		"pyworks.core.packages",
	}

	for _, module in ipairs(core_modules) do
		local ok, _ = pcall(require, module)
		if ok then
			health.ok(string.format("Module %s loaded", module))
		else
			health.error(string.format("Failed to load %s", module))
		end
	end

	-- Check plugin dependencies
	health.start("Plugin Dependencies")

	local dependencies = require("pyworks.dependencies")
	local dep_health = dependencies.check_health()
	for _, status in ipairs(dep_health) do
		if status:match("^OK:") then
			health.ok(status:gsub("^OK: ", ""))
		else
			health.error(status:gsub("^ERROR: ", ""), {
				"Run :PyworksDiagnostics for detailed status",
				"Or manually install the missing dependency",
			})
		end
	end

	health.start("Graph & image output")

	-- Single capability verdict (same module/verdict as :PyworksCapabilities
	-- and :PyworksDiagnostics): terminal/multiplexer/backend + exact fixes,
	-- plus the async project-venv matplotlib probe status.
	local ok_cap, capability = pcall(require, "pyworks.image.capability")
	if ok_cap and type(capability) == "table" then
		safe_capability_call(capability, "ensure_matplotlib_probe")
		local rok, report = safe_capability_call(capability, "get")
		if rok and type(report) == "table" then
			local headline = capability_headline(capability, report)
			local msg = headline
			if report.reason then
				msg = msg .. " — " .. tostring(report.reason)
			end
			local fixes = {}
			if type(report.fixes) == "table" then
				for _, fix in ipairs(report.fixes) do
					fixes[#fixes + 1] = tostring(fix)
				end
			end
			if report.level == "full" then
				health.ok(headline)
			elseif report.level == "degraded" then
				if #fixes > 0 then
					health.warn(msg, fixes)
				else
					health.warn(msg)
				end
			else
				-- health.info takes a single message (no advice table); inline
				-- any fixes so the verdict fields stay complete.
				if #fixes > 0 then
					msg = msg .. " — fix: " .. table.concat(fixes, "; ")
				end
				health.info(msg)
			end
			local surfaces = type(report.surfaces) == "table" and report.surfaces or {}
			for _, kind in ipairs({ "text", "error", "image" }) do
				local entry = surfaces[kind]
				if type(entry) == "table" then
					health.info(
						string.format(
							"output.surfaces.%s: configured=%s resolved=%s (%s)",
							kind,
							tostring(entry.configured),
							tostring(entry.resolved),
							tostring(entry.reason)
						)
					)
				end
			end
			local mathtext = capability_format_matplotlib(capability, report.matplotlib)
			local matstate = type(report.matplotlib) == "table" and report.matplotlib.status or "pending"
			if matstate == "installed" then
				health.ok(mathtext)
			elseif matstate == "missing" then
				health.warn(mathtext, { "pip install matplotlib in the project virtual environment" })
			else
				health.info(mathtext)
			end
		else
			health.info("Capability probe unavailable")
		end
	else
		health.info("Capability probe unavailable")
	end

	-- Honest tmux / toolbox / visibility state (kept alongside the capability
	-- verdict so health and :PyworksOutputDebug agree on the exact tmux facts).
	local ok_vis, visibility = pcall(require, "pyworks.image.visibility")
	if ok_vis and type(visibility) == "table" and type(visibility.get_tmux_info) == "function" then
		local ok_info, info = pcall(visibility.get_tmux_info)
		if ok_info and type(info) == "table" then
			if info.is_tmux then
				health.info(
					string.format(
						"tmux: session=%s window=%s pane=%s (captured window=%s)",
						tostring(info.session_name or "unknown"),
						tostring(info.window_name or "unknown"),
						tostring(info.pane_id or "unknown"),
						tostring(info.window_id or "unknown")
					)
				)
				if info.capture_pending then
					health.info("tmux probe still pending (async startup capture)")
				end
				if info.repaired_tmux_marker then
					health.info(
						"Toolbox repair: derived socket-shaped TMUX marker "
							.. tostring(info.repaired_marker or "(set)")
					)
				end
				if info.repaired_tmux_pane then
					local tmux_env = type(info.env) == "table" and info.env or {}
					health.info("Toolbox repair: resolved TMUX_PANE=" .. tostring(tmux_env.TMUX_PANE or "unknown"))
				end
				local effective_poll = info.effective_poll_interval_ms or info.poll_interval_ms or 500
				if info.focus_events == "on" then
					health.ok(
						string.format(
							"tmux focus-events: on (event-driven hide/show; %s ms safety poll while figures exist)",
							tostring(effective_poll)
						)
					)
				elseif info.focus_events == "off" or info.focus_events == "unknown" then
					health.warn(
						string.format(
							"tmux focus-events: %s — using the %s ms active window/pane fallback while figures exist",
							tostring(info.focus_events),
							tostring(effective_poll)
						),
						{ "Add 'set -g focus-events on' to ~/.tmux.conf for event-driven hiding" }
					)
				end
				if info.allow_passthrough == "on" or info.allow_passthrough == "all" then
					health.ok("tmux allow-passthrough: on")
				elseif info.allow_passthrough == "off" or info.allow_passthrough == "unknown" then
					health.warn(
						"tmux allow-passthrough: " .. tostring(info.allow_passthrough),
						{ "Add 'set -g allow-passthrough on' to ~/.tmux.conf so inline images can render" }
					)
				end
				if info.fallback_timer_running then
					health.info("Visibility poll timer active (figures or pending renders under tmux)")
				end
			else
				health.info("Multiplexer: none (not running under tmux)")
			end
		end
	else
		health.info("Image visibility probe unavailable")
	end

	local ok_img, image = pcall(require, "image")
	if ok_img and type(image) == "table" and type(image.state) == "table" and type(image.state.options) == "table" then
		local options = image.state.options
		health.info(
			string.format(
				"image.nvim options: window_overlap_clear_enabled=%s tmux_show_only_in_active_window=%s",
				tostring(options.window_overlap_clear_enabled),
				tostring(options.tmux_show_only_in_active_window)
			)
		)
	end

	health.start("Language Support")

	-- Check Python
	local python = require("pyworks.languages.python")
	if vim.fn.executable("python3") == 1 or vim.fn.executable("python") == 1 then
		health.ok("Python executable found")

		if python.has_venv() then
			health.ok(string.format("Python virtual environment found at %s", resolve_venv_path()))

			-- Check essential packages
			local essentials = { "pynvim", "ipykernel", "jupyter_client" }
			for _, pkg in ipairs(essentials) do
				if python.is_package_installed(pkg) then
					health.ok(string.format("Essential package '%s' installed", pkg))
				else
					health.warn(string.format("Essential package '%s' not installed", pkg), {
						"Will be installed automatically when needed",
					})
				end
			end
		else
			health.info(
				"No Python virtual environment found: Will be created automatically when you open a Python file"
			)
		end
	else
		health.warn("Python not found", {
			"Install Python 3.8 or later",
			"Visit https://www.python.org/downloads/",
		})
	end

	health.start("Notebook Support")

	-- Check jupytext
	local jupytext = require("pyworks.notebook.jupytext")
	if jupytext.is_jupytext_installed() then
		health.ok("Jupytext installed (notebook viewer)")
	else
		health.info(
			"Jupytext not installed: Will prompt to install when you open a .ipynb file; Or install manually with: pip install jupytext"
		)
	end

	health.start("Configuration")

	-- Check if setup was called
	if vim.g.pyworks_setup_complete then
		health.ok("Setup completed")
	else
		health.warn("Setup not called", {
			"Add to your config: require('pyworks').setup()",
		})
	end

	-- Check Python host
	if vim.g.python3_host_prog then
		health.ok(string.format("Python host set to: %s", vim.g.python3_host_prog))

		-- Verify it works (30s timeout: a hung host must not hang :checkhealth)
		local ok, version_output = utils.system_with_timeout({ vim.g.python3_host_prog, "--version" }, 30000)
		if ok then
			local version = version_output:match("Python (%d+%.%d+%.%d+)")
			if version then
				health.ok(string.format("Python host version: %s", version))
			end
		else
			health.error("Python host not working", {
				"Check that the path is correct",
				"Try unsetting vim.g.python3_host_prog",
			})
		end
	else
		health.info("Python host not explicitly set: Neovim will search for Python automatically")
	end

	health.start("Performance")

	-- Check cache
	local cache = require("pyworks.core.cache")
	local stats = cache.stats()
	health.info(
		string.format("Cache stats: %d entries (%d active, %d expired)", stats.total, stats.active, stats.expired)
	)

	-- Check state
	local state = require("pyworks.core.state")
	local session_duration = state.get_session_duration()
	if session_duration > 0 then
		health.info(string.format("Session duration: %d seconds", session_duration))
	end

	health.start("File Type Detection")

	-- Check if autocmds are set up
	local autocmds = vim.api.nvim_get_autocmds({
		group = "Pyworks",
	})

	if #autocmds > 0 then
		health.ok(string.format("Found %d Pyworks autocmds", #autocmds))
	else
		health.warn("No Pyworks autocmds found", {
			"File detection may not work automatically",
			"Check that plugin/pyworks.lua is loaded",
		})
	end

	health.start("Keymaps")

	-- Check for leader key
	local leader = vim.g.mapleader or "\\"
	health.info(string.format("Leader key is: %s", leader))
	health.info(string.format("Package install keymap: %spi", leader))
end

return M
