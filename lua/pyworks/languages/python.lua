-- Python language support for pyworks.nvim
-- Handles Python files and notebooks with Python kernels

local M = {}

local cache = require("pyworks.core.cache")
local error_handler = require("pyworks.core.error_handler")
local notifications = require("pyworks.core.notifications")
local state = require("pyworks.core.state")
local utils = require("pyworks.utils")

-- Lazy-loaded to avoid circular dependency with packages.lua
local function get_packages()
	return require("pyworks.core.packages")
end

-- Timeout constants (in milliseconds)
local IMPORT_CHECK_TIMEOUT_MS = 5000 -- 5 seconds for import check
local PIP_LIST_TIMEOUT_MS = 15000 -- 15 seconds for pip list
local VENV_CREATE_TIMEOUT_MS = 60000 -- 60 seconds for venv creation

local function filter_pip_stderr(stderr)
	if not stderr or stderr == "" then
		return {}
	end
	local filtered = {}
	for line in stderr:gmatch("[^\r\n]+") do
		local is_noise = line:match("WARNING")
			or line:match("Resolved")
			or line:match("Installed")
			or line:match("Collecting")
			or line:match("Installing")
		if not is_noise then
			table.insert(filtered, line)
		end
	end
	return filtered
end

-- Helper to get current buffer's filepath
local function get_current_filepath()
	local path = vim.fn.expand("%:p")
	return path ~= "" and path or nil
end

-- Configuration
local config = {
	use_uv = true, -- Prefer uv if available (much faster!)
	preferred_venv_name = ".venv",
	auto_install_essentials = true,
	essentials = {
		"pynvim",
		"ipykernel",
		"jupyter_client",
		"jupytext",
	},
}

-- Configure Python module
function M.configure(opts)
	config = vim.tbl_deep_extend("force", config, opts or {})
end

-- Setup Python host for Neovim
-- Sets vim.g.python3_host_prog to the project's venv Python or system Python
function M.setup_python_host(filepath)
	local python_candidates = {}

	if filepath then
		local project_dir, venv_path = utils.get_project_paths(filepath)
		table.insert(python_candidates, venv_path .. "/bin/python3")
		table.insert(python_candidates, venv_path .. "/bin/python")
	else
		table.insert(python_candidates, vim.fn.getcwd() .. "/.venv/bin/python3")
		table.insert(python_candidates, vim.fn.getcwd() .. "/.venv/bin/python")
	end

	table.insert(python_candidates, vim.fn.exepath("python3"))
	table.insert(python_candidates, vim.fn.exepath("python"))

	for _, python_path in ipairs(python_candidates) do
		if vim.fn.executable(python_path) == 1 then
			-- Global only: Neovim's provider never reads b:python3_host_prog,
			-- so the old buffer-local assignment was a no-op.
			vim.g.python3_host_prog = python_path
			break
		end
	end
end

-- Check if virtual environment exists
-- Now accepts optional filepath to check venv for that file's project
function M.has_venv(filepath)
	local project_dir, venv_path = utils.get_project_paths(filepath)
	return vim.fn.isdirectory(venv_path) == 1
end

-- Get Python path
-- Now accepts optional filepath to get Python for that file's project
function M.get_python_path(filepath)
	if M.has_venv(filepath) then
		local _, venv_path = utils.get_project_paths(filepath)
		local python_path = venv_path .. "/bin/python"
		if vim.fn.executable(python_path) == 1 then
			return python_path
		end
	end
	return nil
end

-- Get pip path
-- Now accepts optional filepath to get pip for that file's project
function M.get_pip_path(filepath)
	if M.has_venv(filepath) then
		local _, venv_path = utils.get_project_paths(filepath)
		local pip_path = venv_path .. "/bin/pip"
		if vim.fn.executable(pip_path) == 1 then
			return pip_path
		end
	end
	return nil
end

-- Check if venv uses uv
function M.venv_uses_uv(filepath)
	if not M.has_venv(filepath) then
		return false
	end

	local project_dir, venv_path = utils.get_project_paths(filepath)

	-- Primary check: uv.lock file in project (most reliable)
	if vim.fn.filereadable(project_dir .. "/uv.lock") == 1 then
		return true
	end

	-- Secondary check: Look for UV-specific markers in pyvenv.cfg
	-- UV venvs have specific comments added by uv
	local pyvenv_cfg = venv_path .. "/pyvenv.cfg"
	if vim.fn.filereadable(pyvenv_cfg) == 1 then
		local content = vim.fn.readfile(pyvenv_cfg)
		for _, line in ipairs(content) do
			-- Look for UV-specific comments or markers
			-- UV adds "uv = " lines to pyvenv.cfg
			if line:match("^uv = ") or line:match("^uv%-version = ") then
				return true
			end
		end
	end

	-- Tertiary check: pip missing AND uv actually available. "pip missing"
	-- alone misclassifies a pip venv whose pip was removed/upgraded away —
	-- routing its installs through uv then fails confusingly.
	local pip_path = venv_path .. "/bin/pip"
	if vim.fn.executable(pip_path) == 0 and vim.fn.executable("uv") == 1 then
		-- No pip in venv is a strong indicator of UV
		return true
	end

	return false
end

-- Determine which package manager to use
function M.get_package_manager(filepath)
	if M.has_venv(filepath) then
		local project_dir, venv_path = utils.get_project_paths(filepath)
		-- If venv was created with uv, we need to use uv pip
		if M.venv_uses_uv(filepath) then
			-- uv pip needs to be called from outside venv
			if vim.fn.executable("uv") == 1 then
				return "uv pip"
			else
				-- Fallback to pip if uv not available
				return venv_path .. "/bin/pip"
			end
		else
			-- Regular pip venv - ALWAYS use the venv's pip
			-- Don't use UV for regular pip venvs even if UV is available
			return venv_path .. "/bin/pip"
		end
	else
		-- No venv yet, use configuration preference
		if config.use_uv and vim.fn.executable("uv") == 1 then
			return "uv" -- Will create venv with uv
		else
			return "pip"
		end
	end
end

-- Valid pip actions whitelist for security
local VALID_PIP_ACTIONS = {
	install = true,
	uninstall = true,
	list = true,
}

local function build_pip_command(action, packages_list, filepath, opts)
	if not VALID_PIP_ACTIONS[action] then
		error(string.format("Invalid pip action: %s. Must be one of: install, uninstall, list", action))
	end

	opts = opts or {}
	local _, venv_path = utils.get_project_paths(filepath)
	local python_path = venv_path .. "/bin/python"
	local is_uv = M.venv_uses_uv(filepath) and vim.fn.executable("uv") == 1

	local cmd = {}
	if is_uv then
		vim.list_extend(cmd, { "uv", "pip", action, "--python", python_path })
	else
		local pip_path = M.get_pip_path(filepath)
		if not pip_path then
			error("pip not found in virtual environment")
		end
		vim.list_extend(cmd, { pip_path, action })
	end

	if packages_list then
		for _, pkg in ipairs(packages_list) do
			table.insert(cmd, pkg)
		end
	end

	if opts.format then
		table.insert(cmd, "--format=" .. opts.format)
	end

	if opts.yes and not is_uv then
		table.insert(cmd, "-y")
	end

	return cmd, is_uv
end

-- Create virtual environment
function M.create_venv(filepath)
	filepath = filepath or get_current_filepath()
	if M.has_venv(filepath) then
		return true
	end

	local project_dir, venv_path = utils.get_project_paths(filepath)

	-- Honor config.use_uv (the option was previously ignored here, so a user
	-- setting use_uv=false still got uv venvs). Fall back to pip's venv module
	-- when uv is disabled or not installed.
	local use_uv = config.use_uv and vim.fn.executable("uv") == 1

	local cmd
	if use_uv then
		cmd = { "uv", "venv", venv_path }
	else
		local python = vim.fn.executable("python3") == 1 and "python3" or "python"
		cmd = { python, "-m", "venv", venv_path }
	end

	local success, result, _ = utils.system_with_timeout(cmd, VENV_CREATE_TIMEOUT_MS)

	if success then
		-- No venv_check cache exists (has_venv probes live); the old
		-- invalidate("venv_check") was a permanent no-op and was removed.
		state.set_env_status("python", "venv_created")
	else
		local error_msg =
			string.format("Failed to create venv. Command: %s, Error: %s", table.concat(cmd, " "), result or "unknown")
		notifications.notify_error(error_msg)
	end

	return success
end

-- Install essential packages (async: probes and installation never block
-- the UI thread)
function M.install_essentials(filepath)
	filepath = filepath or get_current_filepath()

	-- Guard against duplicate calls (installation is async)
	local project_dir, venv_path = utils.get_project_paths(filepath)
	local install_key = state.KEYS.INSTALLING_ESSENTIALS .. (project_dir or "global")
	if state.get(install_key) then
		return true -- Already installing
	end

	if not M.has_venv(filepath) then
		if not M.create_venv(filepath) then
			return false
		end
	end

	-- Mark as in-flight for the whole probe+install window so concurrent
	-- triggers don't duplicate work
	state.set(install_key, true)

	-- Probe essentials sequentially (async import checks); then install
	local function check_missing(i, missing, done)
		local pkgs = config.essentials
		if i > #pkgs then
			done(missing)
			return
		end
		M.is_package_installed_async(pkgs[i], filepath, function(installed)
			if not installed then
				table.insert(missing, pkgs[i])
			end
			check_missing(i + 1, missing, done)
		end)
	end

	check_missing(1, {}, function(missing_essentials)
		if #missing_essentials == 0 then
			state.set(install_key, nil)
			-- Nothing was missing: the environment genuinely is ready
			notifications.notify_environment_ready("python")
			return
		end

		-- Get the correct package manager command
		local package_manager = M.get_package_manager(filepath)

		-- Check if we're using uv or pip
		local is_uv = package_manager:match("^uv")

		if is_uv then
			-- For uv, check that uv is available
			if vim.fn.executable("uv") == 0 then
				state.set(install_key, nil)
				notifications.notify_error("uv not found but venv was created with uv")
				return
			end
		else
			-- For pip, check that pip exists in venv
			local pip_path = M.get_pip_path(filepath)
			if not pip_path or vim.fn.executable(pip_path) == 0 then
				state.set(install_key, nil)
				notifications.notify_error("pip not found in virtual environment")
				return
			end
		end

		-- Doctrine: every exec path sits behind the charset validator, even for
		-- config.essentials (a typo'd pip option like "index-url" must not reach
		-- pip as an argument). content-derived names are filtered upstream, but
		-- this closes the user-config surface too.
		local valid_essentials, invalid_essentials = get_packages().validate_package_names(missing_essentials)
		if #invalid_essentials > 0 then
			notifications.notify_error("Rejected invalid essential(s): " .. table.concat(invalid_essentials, ", "))
		end
		missing_essentials = valid_essentials
		if #missing_essentials == 0 then
			state.set(install_key, nil)
			return
		end

		local cmd = build_pip_command("install", missing_essentials, filepath)

		if notifications.get_config().debug_mode then
			notifications.notify("[Debug] Running: " .. table.concat(cmd, " "), vim.log.levels.DEBUG)
		end

		if not project_dir or vim.fn.isdirectory(project_dir) ~= 1 then
			state.set(install_key, nil)
			notifications.notify_error("Invalid project directory for essentials: " .. (project_dir or "nil"))
			return
		end

		local ok, sys_obj = pcall(vim.system, cmd, {
			text = true,
			cwd = project_dir,
		}, function(obj)
			vim.schedule(function()
				-- Clear the installing flag
				state.set(install_key, nil)

				if obj.code == 0 then
					for _, pkg in ipairs(missing_essentials) do
						state.mark_package_installed("python", pkg)
					end
					cache.invalidate_pattern("^installed_packages_")
				else
					local error_msg = "Failed to install essential packages."
					local filtered_errors = filter_pip_stderr(obj.stderr)
					if #filtered_errors > 0 then
						error_msg = error_msg .. "\nError: " .. table.concat(filtered_errors, "\n")
					end
					notifications.notify_error(error_msg)
				end
			end)
		end)

		if not ok then
			state.set(install_key, nil) -- Clear the installing flag
			notifications.notify_error("Failed to start essential packages installation: " .. tostring(sys_obj))
		end
	end)

	return true
end

-- Check if a package is installed (with timeout to prevent UI blocking)
-- SYNC: intended for explicit user-invoked contexts (:checkhealth). Library
-- code should use is_package_installed_async.
function M.is_package_installed(package_name, filepath)
	filepath = filepath or get_current_filepath()
	local python_path = M.get_python_path(filepath)
	if not python_path then
		return false
	end

	-- Use centralized reverse mapping to get import name from package name
	local import_name = get_packages().map_package_to_import(package_name, "python")

	if not import_name or not import_name:match("^[%w_%.]+$") then
		return false
	end

	local cmd = { python_path, "-c", "import " .. import_name }
	local success, _, _ = utils.system_with_timeout(cmd, IMPORT_CHECK_TIMEOUT_MS)
	return success
end

-- Async variant of is_package_installed; the callback receives true/false.
function M.is_package_installed_async(package_name, filepath, callback)
	filepath = filepath or get_current_filepath()

	-- Use centralized reverse mapping to get import name from package name
	local import_name = get_packages().map_package_to_import(package_name, "python")
	if not import_name or not import_name:match("^[%w_%.]+$") then
		callback(false)
		return
	end

	local python_path = M.get_python_path(filepath)
	if not python_path then
		callback(false)
		return
	end

	utils.async_system_call({ python_path, "-c", "import " .. import_name }, function(success)
		callback(success)
	end, { timeout = IMPORT_CHECK_TIMEOUT_MS })
end

-- Get list of installed packages (async; the callback receives a lowercase
-- name array). The UI thread never waits on pip/uv.
function M.get_installed_packages(filepath, callback)
	filepath = filepath or get_current_filepath()
	if not M.has_venv(filepath) then
		callback({})
		return
	end

	-- UV venv but no UV available - can't list packages
	if M.venv_uses_uv(filepath) and vim.fn.executable("uv") == 0 then
		callback({})
		return
	end

	-- Regular pip venv without pip - can't list packages
	if not M.venv_uses_uv(filepath) and not M.get_pip_path(filepath) then
		callback({})
		return
	end

	local cmd = build_pip_command("list", nil, filepath, { format = "freeze" })
	utils.async_system_call(cmd, function(success, output)
		if not success then
			callback({})
			return
		end

		local installed = {}
		for line in output:gmatch("[^\r\n]+") do
			local pkg = line:match("^([^=]+)")
			if pkg then
				table.insert(installed, pkg:lower())
			end
		end
		callback(installed)
	end, { timeout = PIP_LIST_TIMEOUT_MS })
end

-- Install packages
-- opts.user_intent: set by explicit user commands (:PyworksAdd). Typosquatted
-- near-miss names are then warned about but still installed (the user typed
-- them); auto-detected names are blocked outright — content-derived names are
-- not user intent and are the supply-chain vector.
function M.install_packages(package_list, filepath, opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	-- Charset validation FIRST (before any venv work): rejects pip option
	-- smuggling ("--index-url") and malformed names outright, on every path.
	local valid_list, invalid_list = get_packages().validate_package_names(package_list)
	if #invalid_list > 0 then
		notifications.notify_error("Rejected invalid package name(s): " .. table.concat(invalid_list, ", "))
	end
	package_list = valid_list
	if #package_list == 0 then
		return false
	end

	filepath = filepath or get_current_filepath()
	if not M.has_venv(filepath) then
		if not M.create_venv(filepath) then
			return false
		end
	end

	-- Typosquat guard (see packages.is_typosquat)
	local safe, blocked = get_packages().filter_typosquats(package_list)
	if next(blocked) ~= nil then
		local details = {}
		for name, closest in pairs(blocked) do
			table.insert(details, string.format("'%s' (near known package '%s')", name, closest))
		end
		local blocked_msg = table.concat(details, ", ")
		if opts.user_intent then
			notifications.notify(
				string.format("Warning: possible typosquat: %s. Installing as requested.", blocked_msg),
				vim.log.levels.WARN
			)
		else
			notifications.notify(
				string.format(
					"Skipped possible typosquatted package(s): %s. If intentional, install explicitly: :PyworksAdd <name>",
					blocked_msg
				),
				vim.log.levels.WARN,
				{ action_required = true }
			)
			package_list = safe
			if #package_list == 0 then
				return false
			end
		end
	end

	-- Get the correct package manager command
	local package_manager = M.get_package_manager(filepath)

	-- Verify the package manager is available
	local is_uv = package_manager:match("^uv")
	if is_uv then
		if vim.fn.executable("uv") == 0 then
			notifications.notify_error("uv not found but required for this venv")
			return false
		end
	else
		-- Check pip exists
		if vim.fn.executable(package_manager) == 0 then
			notifications.notify_error("Package manager not found: " .. package_manager)
			return false
		end
	end

	notifications.progress_start(
		"python_packages",
		"Installing Packages",
		string.format("Installing %d packages...", #package_list)
	)

	local project_dir = utils.get_project_paths(filepath)
	local cmd = build_pip_command("install", package_list, filepath)

	if not project_dir or project_dir == "" then
		notifications.notify_error("Project directory is nil or empty for file: " .. (filepath or "nil"))
		return false
	end

	if vim.fn.isdirectory(project_dir) ~= 1 then
		notifications.notify_error(
			string.format("Project directory does not exist: '%s' (from file: %s)", project_dir, filepath or "nil")
		)
		return false
	end

	local cmd_str = table.concat(cmd, " ")
	notifications.notify(string.format("Executing: %s", cmd_str), vim.log.levels.INFO)
	notifications.notify(string.format("In directory: %s", project_dir), vim.log.levels.INFO)

	local ok, sys_obj = pcall(vim.system, cmd, {
		text = true,
		cwd = project_dir,
	}, function(obj)
		vim.schedule(function()
			if obj.code == 0 then
				notifications.progress_finish("python_packages", "Packages installed successfully")
				for _, pkg in ipairs(package_list) do
					state.mark_package_installed("python", pkg)
				end
				cache.invalidate_pattern("^installed_packages_")
				cache.invalidate_pattern("imports_")
			else
				notifications.progress_finish("python_packages")

				-- Build output for error buffer
				local stdout = obj.stdout or ""
				local stderr = obj.stderr or ""
				local all_output = {}
				for line in stdout:gmatch("[^\r\n]+") do
					table.insert(all_output, "[STDOUT] " .. line)
				end
				for line in stderr:gmatch("[^\r\n]+") do
					table.insert(all_output, "[STDERR] " .. line)
				end

				-- Create a detailed error buffer (unique name: a second
				-- failure while one is open would raise E95)
				vim.cmd("new")
				vim.bo.buftype = "nofile"
				vim.bo.bufhidden = "wipe"
				vim.bo.swapfile = false
				vim.bo.filetype = "text"
				for i = 0, 99 do
					local name = "Package Installation Error" .. (i == 0 and "" or (" (" .. i .. ")"))
					if pcall(vim.api.nvim_buf_set_name, 0, name) then
						break
					end
				end

				local error_report = {
					"PACKAGE INSTALLATION FAILED",
					"=" .. string.rep("=", 60),
					"",
					"Command: " .. cmd_str,
					"Directory: " .. project_dir,
					"Exit code: " .. obj.code,
					"Packages attempted: " .. table.concat(package_list, " "),
					"",
					"=" .. string.rep("=", 60),
					"FULL OUTPUT:",
					"=" .. string.rep("=", 60),
					"",
				}

				vim.list_extend(error_report, all_output)

				error_report[#error_report + 1] = ""
				error_report[#error_report + 1] = "=" .. string.rep("=", 60)
				error_report[#error_report + 1] = "ERROR ANALYSIS:"
				error_report[#error_report + 1] = "=" .. string.rep("=", 60)

				for line in stderr:gmatch("[^\r\n]+") do
					if
						line:match("No solution found")
						or line:match("Because")
						or line:match("requires")
						or line:match("depends")
					then
						error_report[#error_report + 1] = "• " .. line
					end
				end

				error_report[#error_report + 1] = ""
				error_report[#error_report + 1] = "=" .. string.rep("=", 60)
				error_report[#error_report + 1] = "TROUBLESHOOTING:"
				error_report[#error_report + 1] = "=" .. string.rep("=", 60)
				error_report[#error_report + 1] = "1. Try installing packages one by one to identify conflicts"
				error_report[#error_report + 1] = "2. Check Python version compatibility"
				error_report[#error_report + 1] =
					"3. For UV: Consider using 'uv pip install --no-deps' for problematic packages"
				error_report[#error_report + 1] = "4. Use :PyworksList to see currently installed packages"
				error_report[#error_report + 1] = ""
				error_report[#error_report + 1] = "Press 'q' to close this buffer"

				vim.api.nvim_buf_set_lines(0, 0, -1, false, error_report)
				vim.bo.modifiable = false
				vim.bo.readonly = true
				vim.keymap.set("n", "q", ":close<CR>", { buffer = true, silent = true })

				notifications.notify_error("Package installation failed. See error buffer for details.")
			end
		end)
	end)

	if not ok then
		notifications.notify_error("Failed to start package installation: " .. tostring(sys_obj))
		return false
	end

	return true
end

-- Missing-packages state key honoring packages.sync_scope ("project":
-- per-project lists, the Colab-like default; "global": one shared list).
-- Defined BEFORE its callers (handle_file / install_missing_packages) —
-- a local defined below them resolves as a global nil at call sites.
local function missing_packages_key(filepath)
	local ok, pyworks = pcall(require, "pyworks")
	local cfg = ok and pyworks.get_config and pyworks.get_config() or nil
	local scope = (cfg and cfg.packages and cfg.packages.sync_scope) or "project"
	if scope == "project" then
		local project_dir = utils.get_project_paths(filepath)
		return state.KEYS.MISSING_PACKAGES .. "python_" .. (project_dir or "global")
	end
	return state.KEYS.MISSING_PACKAGES .. "python"
end

-- Ensure Python environment is ready
function M.ensure_environment(filepath)
	-- Use provided filepath or fall back to current buffer
	filepath = filepath or get_current_filepath()

	-- Check cache first
	if not state.should_check("python_env", "python", 30) then
		return true
	end

	state.set_last_check("python_env", "python")

	-- Step 1: Check/create venv
	if not M.has_venv(filepath) then
		if not M.create_venv(filepath) then
			return false
		end
	end

	-- Step 2: Install essentials (async). The "environment ready" notice
	-- comes from install_essentials once its probe confirms nothing is
	-- missing — notifying here would claim ready even when installation
	-- never started or failed.
	if config.auto_install_essentials then
		M.install_essentials(filepath)
	end

	return true
end

-- Handle Python file
-- opts.is_notebook: boolean, true if file is a Jupyter notebook
function M.handle_file(filepath, opts)
	opts = opts or {}

	-- Ensure filepath is absolute
	if filepath and filepath ~= "" and not filepath:match("^/") then
		filepath = vim.fn.fnamemodify(filepath, ":p")
	end

	-- Ensure environment for this specific file's project
	M.ensure_environment(filepath)

	-- Detect missing packages (async: pip/uv never runs on the UI thread)
	get_packages().detect_missing_packages(filepath, "python", function(missing)
		if #missing > 0 then
			notifications.notify_missing_packages(missing, "python")

			-- Store missing packages for leader-pi command
			state.set(missing_packages_key(filepath), missing)
		else
			-- Clear any previous missing packages
			state.remove(missing_packages_key(filepath))
		end
	end)

	-- If it's a notebook, ensure jupytext
	if opts.is_notebook then
		local jupytext = require("pyworks.notebook.jupytext")
		jupytext.ensure_jupytext(filepath)
	end
end

-- Install missing packages command
function M.install_missing_packages()
	local missing = state.get(missing_packages_key(get_current_filepath())) or {}

	if #missing == 0 then
		notifications.notify("No missing packages detected", vim.log.levels.INFO)
		return
	end

	-- Show which packages we're trying to install
	notifications.notify(
		string.format("Detected %d missing packages: %s", #missing, table.concat(missing, ", ")),
		vim.log.levels.INFO
	)

	-- Get current buffer's filepath
	local filepath = get_current_filepath()
	if not filepath then
		notifications.notify_error("Could not determine file path for package installation")
		return
	end

	-- Check if the file actually exists
	if vim.fn.filereadable(filepath) ~= 1 then
		notifications.notify_error(string.format("File not found: %s", filepath))
		return
	end

	M.install_packages(missing, filepath)
end

-- Install specific Python packages (user command)
function M.install_python_packages(packages_str)
	-- Get current file context (nil when no file buffer)
	local filepath = get_current_filepath()

	-- Parse packages string (space or comma separated)
	local pkg_list = {}
	for pkg in packages_str:gmatch("[^,%s]+") do
		table.insert(pkg_list, pkg)
	end

	-- Apply package name mappings (e.g., sklearn -> scikit-learn)
	local applied_mappings
	pkg_list, applied_mappings = get_packages().map_packages(pkg_list, "python")
	for original, mapped in pairs(applied_mappings) do
		notifications.notify(string.format("Mapping '%s' -> '%s'", original, mapped), vim.log.levels.INFO)
	end

	-- Validate packages
	pkg_list = error_handler.validate_packages(pkg_list, "Python")
	if not pkg_list then
		return
	end

	-- Ensure environment exists
	if not M.has_venv(filepath) then
		notifications.notify("Creating Python virtual environment first...", vim.log.levels.INFO)
		local ok = error_handler.protected_call(M.create_venv, "Failed to create virtual environment", filepath)
		if not ok then
			return
		end
	end

	notifications.notify(
		string.format("Installing Python packages: %s", table.concat(pkg_list, ", ")),
		vim.log.levels.INFO
	)
	M.install_packages(pkg_list, filepath, { user_intent = true })
end

-- Uninstall Python packages (user command)
function M.uninstall_python_packages(packages_str)
	-- Get current file context (nil when no file buffer)
	local filepath = get_current_filepath()

	-- Check venv exists
	if not M.has_venv(filepath) then
		notifications.notify_error("No Python virtual environment found")
		return
	end

	-- Parse packages string
	local pkg_list = {}
	for pkg in packages_str:gmatch("[^,%s]+") do
		table.insert(pkg_list, pkg)
	end

	-- Validate packages
	pkg_list = error_handler.validate_packages(pkg_list, "Python")
	if not pkg_list then
		return
	end

	-- Charset validation: rejects pip option smuggling and malformed names
	local valid_list, invalid_list = get_packages().validate_package_names(pkg_list)
	if #invalid_list > 0 then
		notifications.notify_error("Rejected invalid package name(s): " .. table.concat(invalid_list, ", "))
	end
	pkg_list = valid_list
	if #pkg_list == 0 then
		return
	end

	local project_dir = utils.get_project_paths(filepath)
	local cmd = build_pip_command("uninstall", pkg_list, filepath, { yes = true })

	notifications.notify(
		string.format("Uninstalling Python packages: %s", table.concat(pkg_list, ", ")),
		vim.log.levels.INFO
	)

	local ok, _ = pcall(vim.system, cmd, {
		text = true,
		cwd = project_dir,
	}, function(obj)
		vim.schedule(function()
			if obj.code == 0 then
				notifications.notify("Packages uninstalled successfully", vim.log.levels.INFO)
				cache.invalidate_pattern("^installed_packages_")
			else
				notifications.notify_error("Failed to uninstall some packages")
			end
		end)
	end)

	if not ok then
		notifications.notify_error("Failed to start uninstall command")
	end
end

-- List installed Python packages (with timeout to prevent UI blocking)
function M.list_python_packages()
	local filepath = get_current_filepath()

	if not M.has_venv(filepath) then
		notifications.notify_error("No Python virtual environment found")
		return
	end

	-- UV venv but no UV available
	if M.venv_uses_uv(filepath) and vim.fn.executable("uv") == 0 then
		notifications.notify_error("uv not found but required for this venv")
		return
	end

	-- Regular pip venv without pip
	if not M.venv_uses_uv(filepath) and not M.get_pip_path(filepath) then
		notifications.notify_error("pip not found in virtual environment")
		return
	end

	local cmd = build_pip_command("list", nil, filepath)
	local success, output, _ = utils.system_with_timeout(cmd, PIP_LIST_TIMEOUT_MS)

	if success then
		local ui = require("pyworks.ui")

		-- Parse output into lines
		local lines = vim.split(output, "\n")
		local content = { "" }

		for _, line in ipairs(lines) do
			if line ~= "" then
				table.insert(content, "  " .. line)
			end
		end
		table.insert(content, "")
		table.insert(content, "  Press q or <Esc> to close")
		table.insert(content, "")

		ui.create_floating_window(" Installed Packages ", content, { height = 30 })
	else
		notifications.notify_error("Failed to list packages")
	end
end

return M
