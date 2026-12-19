-- Diagnostic module for pyworks.nvim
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

-- Resolve the venv path to report/check. cwd-scoped (get_project_paths with
-- no filepath uses getcwd()), preferring the configured preferred_venv_name
-- while staying safe if utils.configure/get_project_paths has not wired it yet.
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
	return venv_path or (project_dir .. "/" .. preferred), project_dir
end

-- Check plugin dependencies
local function check_plugin_dependencies()
	local results = {}

	-- molten-nvim
	if utils.is_plugin_installed("molten-nvim") then
		if vim.fn.exists(":MoltenInit") == 2 then
			table.insert(results, "  molten-nvim: OK (command available)")
		else
			table.insert(results, "  molten-nvim: INSTALLED but not registered (restart may be needed)")
		end
	else
		table.insert(results, "  molten-nvim: NOT INSTALLED")
	end

	-- jupytext CLI (pyworks handles notebooks directly)
	if vim.fn.executable("jupytext") == 1 then
		table.insert(results, "  jupytext CLI: OK (in PATH)")
	else
		local venv_path = resolve_venv_path()
		local venv_jupytext = venv_path .. "/bin/jupytext"
		if vim.fn.executable(venv_jupytext) == 1 then
			table.insert(results, "  jupytext CLI: OK (in " .. venv_path .. ")")
		else
			table.insert(results, "  jupytext CLI: NOT FOUND (run :PyworksSetup)")
		end
	end

	-- image.nvim (internal state is not exported, use is_enabled() API)
	if utils.is_plugin_installed("image.nvim") then
		local ok, img = pcall(require, "image")
		if ok and type(img.is_enabled) == "function" then
			if img.is_enabled() then
				table.insert(results, "  image.nvim: OK (enabled)")
			else
				table.insert(results, "  image.nvim: INSTALLED but not enabled (setup may not have run yet)")
			end
		elseif ok then
			table.insert(results, "  image.nvim: INSTALLED (API version mismatch)")
		else
			table.insert(results, "  image.nvim: INSTALLED but failed to load")
		end
	else
		table.insert(results, "  image.nvim: NOT INSTALLED")
	end

	return results
end

-- Guarded capability helpers: a stubbed/partial capability module must never
-- crash the diagnostics buffer. The real module owns the headline/format
-- strings; these fallbacks only apply when a hook is missing or raises.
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

-- Check Python dependencies
local function check_python_dependencies()
	local results = {}
	local python_deps = { "pynvim", "jupyter_client", "ipykernel", "jupytext" }

	for _, dep in ipairs(python_deps) do
		if utils.check_python_import(dep) then
			table.insert(results, string.format("  %s: OK", dep))
		else
			table.insert(results, string.format("  %s: NOT INSTALLED", dep))
		end
	end

	return results
end

function M.run_diagnostics()
	local report = {}

	-- Header
	table.insert(report, "=== Pyworks Diagnostics ===")
	table.insert(report, "")

	-- Working directory
	table.insert(report, "Working Directory: " .. vim.fn.getcwd())
	table.insert(report, "")

	-- Virtual Environment — resolved through the SAME path logic the
	-- plugin uses everywhere else (project-aware anchoring + configured
	-- python.preferred_venv_name), not a cwd-relative ".venv" guess.
	table.insert(report, "Virtual Environment:")
	local venv_path, project_dir = resolve_venv_path()
	local has_venv = vim.fn.isdirectory(venv_path) == 1
	local venv_rel = vim.fn.fnamemodify(venv_path, ":~:.")
	table.insert(report, "  Project root: " .. vim.fn.fnamemodify(project_dir, ":~:."))
	table.insert(report, "  " .. venv_rel .. ": " .. (has_venv and "EXISTS" or "NOT FOUND"))

	if has_venv then
		local python_paths = { venv_path .. "/bin/python", venv_path .. "/bin/python3" }
		for _, path in ipairs(python_paths) do
			if vim.fn.executable(path) == 1 then
				table.insert(report, "  " .. vim.fn.fnamemodify(path, ":~:.") .. ": FOUND")
				break
			end
		end
		table.insert(
			report,
			"  "
				.. venv_rel
				.. "/bin/pip: "
				.. (vim.fn.executable(venv_path .. "/bin/pip") == 1 and "FOUND" or "NOT FOUND")
		)
	end

	-- System Python
	table.insert(report, "")
	table.insert(report, "System Python:")
	local python_path = vim.fn.exepath("python3")
	if python_path ~= "" then
		table.insert(report, "  python3: " .. python_path)
		local py_ok, py_output = utils.system_with_timeout({ "python3", "--version" }, 10000)
		local version = (py_ok and py_output) and py_output:gsub("\n", "") or "unknown"
		table.insert(report, "  Version: " .. version)
	else
		table.insert(report, "  python3: NOT FOUND")
	end

	-- UV Package Manager
	table.insert(report, "")
	table.insert(report, "UV Package Manager:")
	if vim.fn.executable("uv") == 1 then
		table.insert(report, "  uv: " .. vim.fn.exepath("uv"))
		local uv_ok, uv_output = utils.system_with_timeout({ "uv", "--version" }, 10000)
		local version = (uv_ok and uv_output) and uv_output:gsub("\n", "") or "unknown"
		table.insert(report, "  Version: " .. version)
	else
		table.insert(report, "  uv: NOT FOUND")
	end

	-- Plugin Dependencies
	table.insert(report, "")
	table.insert(report, "Plugin Dependencies:")
	local plugin_results = check_plugin_dependencies()
	for _, line in ipairs(plugin_results) do
		table.insert(report, line)
	end

	-- Python Dependencies
	table.insert(report, "")
	table.insert(report, "Python Dependencies:")
	local python_results = check_python_dependencies()
	for _, line in ipairs(python_results) do
		table.insert(report, line)
	end

	-- Configuration
	table.insert(report, "")
	table.insert(report, "Configuration:")
	local config_ok, pyworks = pcall(require, "pyworks")
	local loaded_config = nil
	if config_ok then
		local cok, config = pcall(pyworks.get_config)
		if cok and type(config) == "table" then
			loaded_config = config
			if config.python then
				table.insert(report, "  use_uv: " .. tostring(config.python.use_uv))
				table.insert(report, "  preferred_venv_name: " .. (config.python.preferred_venv_name or ".venv"))
			end
		end
	end

	-- Surface configuration + single capability verdict (same module/verdict
	-- as :checkhealth "Graph & image output" and :PyworksCapabilities).
	local ok_cap, capability = pcall(require, "pyworks.image.capability")
	if ok_cap and type(capability) == "table" then
		safe_capability_call(capability, "ensure_matplotlib_probe")
		local rok, cap_report = safe_capability_call(capability, "get", { config = loaded_config })
		if rok and type(cap_report) == "table" then
			local surfaces = type(cap_report.surfaces) == "table" and cap_report.surfaces or {}
			for _, kind in ipairs({ "text", "error", "image" }) do
				local entry = surfaces[kind]
				if type(entry) == "table" then
					table.insert(
						report,
						string.format(
							"  output.surfaces.%s: configured=%s resolved=%s (%s)",
							kind,
							tostring(entry.configured),
							tostring(entry.resolved),
							tostring(entry.reason)
						)
					)
				end
			end
			if type(loaded_config) == "table" then
				local image_cfg = type(loaded_config.image) == "table" and loaded_config.image or {}
				local execution = type(loaded_config.execution) == "table" and loaded_config.execution or {}
				local output = type(loaded_config.output) == "table" and loaded_config.output or {}
				local panel = type(output.panel) == "table" and output.panel or {}
				local float = type(output.float) == "table" and output.float or {}
				table.insert(
					report,
					string.format(
						"  image.enabled=%s image.backend=%s execution.transport=%s panel.enabled=%s float.enabled=%s",
						tostring(image_cfg.enabled),
						tostring(image_cfg.backend),
						tostring(execution.transport),
						tostring(panel.enabled),
						tostring(float.enabled)
					)
				)
			end
			table.insert(report, "  " .. capability_headline(capability, cap_report))
			if cap_report.reason then
				table.insert(report, "  Capability reason: " .. tostring(cap_report.reason))
			end
			if type(cap_report.fixes) == "table" then
				for _, fix in ipairs(cap_report.fixes) do
					table.insert(report, "  Capability fix: " .. tostring(fix))
				end
			end
			table.insert(report, "  " .. capability_format_matplotlib(capability, cap_report.matplotlib))
		else
			table.insert(report, "  Capability report unavailable")
		end
	end

	-- Cache Stats
	table.insert(report, "")
	table.insert(report, "Cache:")
	local cache_ok, cache = pcall(require, "pyworks.core.cache")
	if cache_ok then
		local stats = cache.stats()
		table.insert(
			report,
			string.format("  Entries: %d total | %d active | %d expired", stats.total, stats.active, stats.expired)
		)
	end

	-- Display in new buffer (guarded: window limits can make :new fail). Name is
	-- cwd-scoped (matching historical behavior); each run gets a unique suffix
	-- so a second :PyworksDiagnostics while the first report buffer is still
	-- open does not trigger E95.
	local function next_diagnostics_name()
		local base = "Pyworks Diagnostics"
		local name = base
		local n = 2
		while vim.fn.bufexists(name) == 1 do
			name = base .. " " .. n
			n = n + 1
		end
		return name
	end

	local buf
	local ok, err = pcall(function()
		vim.cmd("new")
		buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, report)
		vim.bo[buf].buftype = "nofile"
		vim.bo[buf].bufhidden = "wipe"
		vim.api.nvim_buf_set_name(buf, next_diagnostics_name())
		vim.bo[buf].modifiable = false
	end)
	if not ok then
		if buf and vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end
		vim.notify("Failed to open diagnostics buffer: " .. tostring(err), vim.log.levels.ERROR)
		return false
	end

	vim.notify("Diagnostics complete - see buffer for details", vim.log.levels.INFO)
	return true
end

return M
