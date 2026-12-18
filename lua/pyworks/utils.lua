local M = {}

local DEFAULT_VENV_NAME = ".venv"

local config = {
	preferred_venv_name = DEFAULT_VENV_NAME,
}

-- Cache for project path lookups (simple internal cache)
local cache = {
	last_key = nil,
	project_dir = nil,
	venv_path = nil,
	last_cwd_check = nil,
}

-- Note: For general caching, use require("pyworks.core.cache") instead

local function is_valid_venv_name(name)
	return type(name) == "string"
		and name ~= ""
		and name ~= "."
		and name ~= ".."
		and name:match("^%s*$") == nil
		and not name:find("/", 1, true)
		and not name:find("\\", 1, true)
end

local function clear_path_cache()
	cache.last_key = nil
	cache.project_dir = nil
	cache.venv_path = nil
	cache.last_cwd_check = nil
end

local function venv_path_for(project_dir)
	return project_dir .. "/" .. config.preferred_venv_name
end

-- Configure path resolution. Invalid preferred_venv_name values are ignored
-- (keeping the current/default name); init.setup validates and normalizes the
-- user config before calling this.
function M.configure(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	if is_valid_venv_name(opts.preferred_venv_name) then
		config.preferred_venv_name = opts.preferred_venv_name
	end
	-- Cached paths embed the configured venv name: drop them on any
	-- configure call so the next lookup resolves in the current scope.
	clear_path_cache()
end

-- Local venv directory name from config (python.preferred_venv_name).
-- Kept for callers/tests that query the configured name; init.setup and
-- python.configure feed the selection through utils.configure().
function M.get_venv_name()
	return config.preferred_venv_name
end

-- Get cached project paths
-- Now accepts optional filepath to detect project from file location
function M.get_project_paths(filepath)
	local project_dir

	if filepath and filepath ~= "" then
		-- Ensure we have an absolute path
		local abs_filepath = filepath

		-- Check if it's already absolute
		if not filepath:match("^/") and not filepath:match("^~") then
			-- It's relative, make it absolute
			abs_filepath = vim.fn.fnamemodify(filepath, ":p")
		end

		-- Anchor the project-root walk at the GIVEN path, never at cwd: a
		-- bad filepath must not silently turn the current directory into
		-- the project (that bug once spawned a real .venv in the repo root
		-- during test runs).
		local anchor
		if vim.fn.isdirectory(abs_filepath) == 1 then
			-- A directory anchors at ITSELF: its own markers (pyproject.toml,
			-- .venv, ...) identify its project root.
			anchor = abs_filepath
		else
			-- A readable file anchors at its parent; a nonexistent path
			-- anchors at its would-be parent — find_project_root's walk-up
			-- and fallbacks resolve it without inventing a cwd project.
			anchor = vim.fn.fnamemodify(abs_filepath, ":h")
		end

		-- SMART LOGIC: Find the project root by walking up the directory tree
		project_dir = M.find_project_root(anchor)
	else
		-- When no file is specified, use current working directory
		project_dir = vim.fn.getcwd()
	end

	-- Use project_dir as cache key for consistent caching across files in same project
	local cache_key = project_dir

	-- Cache for 5 seconds to avoid repeated calls
	local now = vim.uv.hrtime()
	if cache.last_key == cache_key and cache.last_cwd_check and (now - cache.last_cwd_check) < 5e9 then
		return cache.project_dir, cache.venv_path
	end

	cache.last_key = cache_key
	cache.project_dir = project_dir
	local local_venv = venv_path_for(project_dir)
	if vim.fn.isdirectory(local_venv) ~= 1 then
		-- Legacy fallback: keep finding an existing .venv when a custom name is
		-- configured but the project still uses the default layout.
		local legacy_venv = project_dir .. "/" .. DEFAULT_VENV_NAME
		if config.preferred_venv_name ~= DEFAULT_VENV_NAME and vim.fn.isdirectory(legacy_venv) == 1 then
			local_venv = legacy_venv
		end
	end
	cache.venv_path = local_venv
	if vim.fn.isdirectory(local_venv) ~= 1 then
		if vim.env.VIRTUAL_ENV and vim.fn.isdirectory(vim.env.VIRTUAL_ENV) == 1 then
			cache.venv_path = vim.env.VIRTUAL_ENV
		elseif vim.env.CONDA_PREFIX and vim.fn.isdirectory(vim.env.CONDA_PREFIX) == 1 then
			cache.venv_path = vim.env.CONDA_PREFIX
		end
	end
	cache.last_cwd_check = now

	return project_dir, cache.venv_path
end

-- Detect project type based on files present
function M.detect_project_type(project_dir)
	if vim.fn.filereadable(project_dir .. "/manage.py") == 1 then
		return "Django"
	elseif vim.fn.filereadable(project_dir .. "/app.py") == 1 then
		-- Could be Flask or Streamlit
		local content = vim.fn.readfile(project_dir .. "/app.py", "", 100) -- Read first 100 lines
		local content_str = table.concat(content, "\n")
		if content_str:match("Flask") then
			return "Flask"
		elseif content_str:match("streamlit") or content_str:match("st%.") then
			return "Streamlit"
		else
			return "Python App"
		end
	elseif vim.fn.filereadable(project_dir .. "/main.py") == 1 then
		local content = vim.fn.readfile(project_dir .. "/main.py", "", 100)
		local content_str = table.concat(content, "\n")
		if content_str:match("FastAPI") or content_str:match("fastapi") then
			return "FastAPI"
		else
			return "Python"
		end
	elseif vim.fn.filereadable(project_dir .. "/dvc.yaml") == 1 then
		return "DVC/MLOps"
	elseif vim.fn.filereadable(project_dir .. "/mlflow.yaml") == 1 then
		return "MLflow"
	elseif vim.fn.filereadable(project_dir .. "/pyproject.toml") == 1 then
		return "Poetry/Modern Python"
	elseif vim.fn.filereadable(project_dir .. "/setup.py") == 1 then
		return "Python Package"
	elseif vim.fn.filereadable(project_dir .. "/requirements.txt") == 1 then
		return "Python Project"
	elseif
		vim.fn.filereadable(project_dir .. "/environment.yml") == 1
		or vim.fn.filereadable(project_dir .. "/conda.yaml") == 1
	then
		return "Conda Project"
	else
		return "Python"
	end
end

-- Find project root by looking for markers
function M.find_project_root(start_dir)
	-- Configured venv name first, legacy .venv as secondary marker when the
	-- configured name differs (existing projects keep being recognized).
	local markers = {
		config.preferred_venv_name, -- Virtual environment (highest priority)
	}
	if config.preferred_venv_name ~= DEFAULT_VENV_NAME then
		table.insert(markers, DEFAULT_VENV_NAME)
	end
	for _, marker in ipairs({
		"pyproject.toml", -- Modern Python project
		"setup.py", -- Python package
		"requirements.txt", -- Python requirements
		"manage.py", -- Django project
		"app.py", -- Flask/Streamlit app
		"main.py", -- FastAPI/general entry point
		"Pipfile", -- Pipenv project
		"poetry.lock", -- Poetry project
		"conda.yaml", -- Conda environment
		"environment.yml", -- Conda/Mamba env
		"dvc.yaml", -- DVC (ML pipelines)
		"mlflow.yaml", -- MLflow project
		"setup.cfg", -- Python package config
		"tox.ini", -- Testing config (often at root)
		".dvcignore", -- DVC project
		"uv.lock", -- UV lock file
		".git", -- Git repository (lower priority)
	}) do
		table.insert(markers, marker)
	end

	local current = start_dir
	local last = ""

	-- Walk up the directory tree
	while current ~= last do
		-- Check for markers
		for _, marker in ipairs(markers) do
			local marker_path = current .. "/" .. marker
			if vim.fn.isdirectory(marker_path) == 1 or vim.fn.filereadable(marker_path) == 1 then
				return current
			end
		end

		last = current
		current = vim.fn.fnamemodify(current, ":h")
	end

	-- If no project root found, check if file is under Neovim's working directory
	local cwd = vim.fn.getcwd()

	if cwd and cwd ~= "" then
		-- Check if the file is under the current working directory
		local relative_path = vim.fn.fnamemodify(start_dir, ":p")
		local cwd_absolute = vim.fn.fnamemodify(cwd, ":p")

		-- If the file is under cwd, use cwd as project root
		if relative_path:sub(1, #cwd_absolute) == cwd_absolute then
			return cwd_absolute
		end
	end

	-- Last resort: use the file's directory
	return start_dir
end

-- Default timeout for system commands (in milliseconds)
local DEFAULT_TIMEOUT_MS = 30000 -- 30 seconds

-- Async system call wrapper using vim.system() (Neovim 0.10+)
-- Returns: SystemObj that can be used to kill the process
function M.async_system_call(cmd, callback, options)
	vim.validate({
		cmd = { cmd, "table" },
		callback = { callback, "function" },
		options = { options, "table", true },
	})
	options = options or {}
	local timeout_ms = options.timeout or DEFAULT_TIMEOUT_MS

	local system_opts = {
		text = true,
		cwd = options.cwd,
		env = options.env,
		stdin = options.stdin,
		timeout = timeout_ms > 0 and timeout_ms or nil,
	}

	local ok, result = pcall(vim.system, cmd, system_opts, function(obj)
		vim.schedule(function()
			local success = obj.code == 0
			local stdout = obj.stdout or ""
			local stderr = obj.stderr or ""
			local exit_code = obj.code

			if obj.signal == 15 or obj.signal == 9 then
				callback(false, "", "Command timed out after " .. (timeout_ms / 1000) .. " seconds", -2)
			else
				callback(success, stdout, stderr, exit_code)
			end
		end)
	end)

	if not ok then
		vim.schedule(function()
			callback(false, "", "Failed to start job: " .. tostring(result), -1)
		end)
		return nil
	end

	return result
end

-- Synchronous system call with timeout using vim.system() (Neovim 0.10+)
-- options: optional { stdin = string, cwd = string, env = table }
-- Returns: success (boolean), output (string), exit_code (number)
function M.system_with_timeout(cmd, timeout_ms, options)
	vim.validate({
		cmd = { cmd, "table" },
		timeout_ms = { timeout_ms, "number", true },
		options = { options, "table", true },
	})
	timeout_ms = timeout_ms or DEFAULT_TIMEOUT_MS
	options = options or {}

	local ok, sys_obj = pcall(vim.system, cmd, {
		text = true,
		timeout = timeout_ms > 0 and timeout_ms or nil,
		stdin = options.stdin,
		cwd = options.cwd,
		env = options.env,
	})

	if not ok then
		return false, "Failed to start command: " .. tostring(sys_obj), -1
	end

	local result = sys_obj:wait()

	if result.signal == 15 or result.signal == 9 then
		return false, "Command timed out", -2
	end

	local success = result.code == 0
	local stdout = result.stdout or ""
	local stderr = result.stderr or ""

	-- Callers display `output`; on failure stdout is often empty while the
	-- actual diagnosis is on stderr — surface stderr instead of blank.
	local output = stdout ~= "" and stdout or stderr

	return success, output, result.code
end

-- Atomic file write (the pattern from jupytext's write_ipynb_content,
-- generalized v0.4.1): content goes to a temp file next to the target,
-- optionally validated, then renamed over the target. Any failure leaves
-- the original file untouched — a truncated write must never destroy an
-- existing file. opts.validate(content) -> ok, err (optional).
function M.atomic_file_write(filepath, content, opts)
	vim.validate({
		filepath = { filepath, "string" },
		content = { content, "string" },
		opts = { opts, "table", true },
	})
	opts = opts or {}

	if content == "" then
		return false, "refusing to write empty content"
	end

	local tmp_path = filepath .. ".tmp"
	local file, open_err = io.open(tmp_path, "w")
	if not file then
		return false, "cannot create temp file: " .. (open_err or "unknown error")
	end

	local write_ok, write_err = pcall(function()
		file:write(content)
	end)
	local close_ok, close_err = pcall(function()
		file:close()
	end)

	if not write_ok or not close_ok then
		pcall(os.remove, tmp_path)
		return false, "failed to write temp file: " .. (write_err or close_err or "unknown error")
	end

	if opts.validate then
		local valid, verr = opts.validate(content)
		if not valid then
			pcall(os.remove, tmp_path)
			return false, "content failed validation: " .. (verr or "unknown reason")
		end
	end

	local renamed, rename_err = os.rename(tmp_path, filepath)
	if not renamed then
		pcall(os.remove, tmp_path)
		return false, "failed to replace target file: " .. (rename_err or "unknown error")
	end

	return true, nil
end

-- Check if a Neovim plugin is installed (lazy.nvim compatible)
function M.is_plugin_installed(plugin_name)
	local lazy_ok, lazy = pcall(require, "lazy.core.config")
	if lazy_ok and lazy.plugins and lazy.plugins[plugin_name] then
		return true
	end
	return false
end

-- Check if a Python module can be imported (30s timeout)
function M.check_python_import(module_name)
	if not module_name or not module_name:match("^[%w_%.]+$") then
		return false
	end
	local python_cmd = vim.g.python3_host_prog or "python3"
	local ok, _, _ = M.system_with_timeout({ python_cmd, "-c", "import " .. module_name }, 30000)
	return ok
end

return M
