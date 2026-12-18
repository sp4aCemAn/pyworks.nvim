-- Commands for creating new notebook files
local M = {}

math.randomseed(vim.uv.hrtime())

local cache = require("pyworks.core.cache")
local cell_engine = require("pyworks.core.cell_engine")
local error_handler = require("pyworks.core.error_handler")
local jupytext = require("pyworks.notebook.jupytext")
local notifications = require("pyworks.core.notifications")
local python = require("pyworks.languages.python")
local recursion_guard = require("pyworks.core.recursion_guard")
local ui = require("pyworks.ui")
local utils = require("pyworks.utils")

local VENV_CHECK_MAX_ATTEMPTS = 30
local VENV_CHECK_INTERVAL_MS = 1000

-- Helper function to ensure parent directories exist
local function ensure_parent_dirs(filepath)
	local parent = vim.fn.fnamemodify(filepath, ":h")
	if parent ~= "." and parent ~= "" and vim.fn.isdirectory(parent) == 0 then
		local ok = vim.fn.mkdir(parent, "p")
		if ok == 0 then
			notifications.notify_error("Failed to create directory: " .. parent)
			return false
		end
	end
	return true
end

-- Helper function to validate filename
local function validate_filename(filename, extension)
	-- Check for invalid characters (cross-platform: Windows reserves \ too)
	if filename:match("[<>:|?*\\]") then
		notifications.notify_error("Invalid filename: " .. filename)
		return nil
	end

	-- Reject directory traversal
	if filename:match("%.%.") then
		notifications.notify_error("Invalid filename: directory traversal not allowed")
		return nil
	end

	-- Ensure correct extension
	if not filename:match("%." .. extension .. "$") then
		filename = filename .. "." .. extension
	end

	-- Convert to absolute path to ensure session restore works correctly
	filename = vim.fn.fnamemodify(filename, ":p")

	-- Ensure parent directories exist
	if not ensure_parent_dirs(filename) then
		return nil
	end

	-- Check if file already exists
	if vim.fn.filereadable(filename) == 1 then
		local choice = vim.fn.confirm("File '" .. filename .. "' already exists. Overwrite?", "&Yes\n&No", 2)
		if choice ~= 1 then
			return nil
		end
	end

	return filename
end

-- Helper function to create file with template
local function create_file_with_template(filename, template_lines, filetype)
	local ok, err

	-- Create or open file
	if filename then
		ok, err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(filename))
		if not ok then
			notifications.notify_error("Failed to create file: " .. (err or "unknown error"))
			return false
		end
	else
		ok, err = pcall(vim.cmd, "enew")
		if not ok then
			notifications.notify_error("Failed to create new buffer: " .. (err or "unknown error"))
			return false
		end
	end

	-- Add template content
	ok, err = pcall(vim.api.nvim_buf_set_lines, 0, 0, -1, false, template_lines)
	if not ok then
		notifications.notify_error("Failed to set template content: " .. (err or "unknown error"))
		return false
	end

	-- Set filetype for syntax highlighting
	vim.bo.filetype = filetype

	-- Auto-save if filename was provided
	if filename then
		ok, err = pcall(vim.cmd, "write")
		if not ok then
			vim.notify("File created but could not save: " .. (err or "unknown error"), vim.log.levels.WARN)
		end
	end

	return true
end

-- Create a new Python file with cell markers
vim.api.nvim_create_user_command("PyworksNewPython", function(opts)
	local filename = opts.args ~= "" and opts.args or nil

	-- Validate filename if provided
	if filename then
		filename = validate_filename(filename, "py")
		if not filename then
			return
		end
	end

	-- Use the configured cell marker (default "# %%", or user-configured
	-- e.g. "# COMMAND ----------" for Databricks workflows).
	local marker = cell_engine.get_marker()
	local template = {
		marker,
		"import numpy as np",
		"import pandas as pd",
		"import matplotlib.pyplot as plt",
		"",
		marker,
		"",
	}

	-- Create file with template
	if create_file_with_template(filename, template, "python") then
		if filename then
			vim.notify("Created Python notebook: " .. filename, vim.log.levels.INFO)
		else
			vim.notify("Created new Python notebook (use :w to save)", vim.log.levels.INFO)
		end
		ui.enter_first_cell({ insert_mode = false })
	end
end, { nargs = "?", desc = "Create new Python file with cells" })

-- Generate unique cell ID (required in nbformat 4.5+)
local function generate_cell_id()
	local chars = "abcdefghijklmnopqrstuvwxyz0123456789"
	local id = ""
	for _ = 1, 8 do
		local idx = math.random(1, #chars)
		id = id .. chars:sub(idx, idx)
	end
	return id
end

M.generate_cell_id = generate_cell_id
local function get_python_version()
	local success, output, _ = utils.system_with_timeout({ "python3", "--version" }, 5000)
	if success then
		local version = output:match("Python (%d+%.%d+%.%d+)")
		if version then
			return version
		end
	end
	return "3.12.0"
end

M.get_python_version = get_python_version

-- Create notebook JSON structure
local function generate_notebook_json(kernel_info, imports)
	local notebook = {
		cells = {
			{
				cell_type = "code",
				execution_count = vim.NIL,
				id = generate_cell_id(),
				metadata = vim.empty_dict(),
				outputs = {},
				source = imports,
			},
			{
				cell_type = "code",
				execution_count = vim.NIL,
				id = generate_cell_id(),
				metadata = vim.empty_dict(),
				outputs = {},
				source = {},
			},
		},
		metadata = kernel_info,
		nbformat = 4,
		nbformat_minor = 5,
	}

	local ok, json_str = pcall(vim.json.encode, notebook)
	if not ok then
		return nil, "Failed to create notebook structure: " .. (json_str or "unknown error")
	end
	return json_str, nil
end

-- Write notebook JSON to file — ATOMIC (v0.4.1): validated as notebook
-- JSON, written to a temp file, renamed over the target. Previously a
-- plain io.write: a mid-write failure could truncate a freshly created
-- notebook (harmless for brand-new files, destructive on overwrite).
local function write_notebook_file(filename, json_str)
	return utils.atomic_file_write(filename, json_str, {
		validate = function(content)
			local ok_json, decoded = pcall(vim.fn.json_decode, content)
			if not ok_json or type(decoded) ~= "table" or decoded.nbformat == nil then
				return false, "not valid notebook JSON"
			end
			return true
		end,
	})
end

-- Open notebook and verify jupytext conversion
local function open_and_verify_notebook(filename, language)
	if not jupytext.is_jupytext_installed(filename) then
		vim.notify("Created " .. language .. " notebook: " .. filename, vim.log.levels.INFO)
		vim.notify(" jupytext not installed - cannot open .ipynb files in editor", vim.log.levels.WARN)
		vim.notify("Run :PyworksSetup to create a venv and install jupytext", vim.log.levels.INFO)
		return true
	end

	-- Any :edit of a notebook buffer MUST run under the recursion guard: the
	-- BufReadCmd -> jupytext conversion -> MoltenTick chain deadlocks with E132
	-- otherwise (AGENTS gotcha). Hold one guard across both edits and release
	-- it always, even on the error path.
	local target = vim.fn.bufnr(vim.fn.fnamemodify(filename, ":p"))
	if not recursion_guard.can_reload(target >= 0 and target or nil) then
		vim.notify("Notebook reload in progress; open it manually: " .. filename, vim.log.levels.WARN)
		return true
	end

	local release = recursion_guard.begin_reload(target >= 0 and target or nil)
	local ok, err = pcall(function()
		local open_ok, open_err = pcall(vim.cmd, "edit " .. vim.fn.fnameescape(filename))
		if not open_ok then
			vim.notify("Notebook created but failed to open: " .. (open_err or "unknown error"), vim.log.levels.WARN)
			vim.notify("You can open it manually: " .. filename, vim.log.levels.INFO)
			return
		end

		-- Check if jupytext conversion worked (buffer should NOT start with '{')
		local first_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
		if first_line:match("^%s*{") then
			jupytext.configure_notebook_handler()
			local retry_ok, retry_err = pcall(vim.cmd, "edit!")
			if not retry_ok then
				vim.notify(
					"Notebook created but failed to reload: " .. (retry_err or "unknown error"),
					vim.log.levels.WARN
				)
				vim.notify("You can open it manually: " .. filename, vim.log.levels.INFO)
				return
			end
			local check_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
			if check_line:match("^%s*{") then
				vim.notify("Notebook showing as JSON. Try :edit! to reload.", vim.log.levels.WARN)
			else
				ui.enter_first_cell({ insert_mode = false })
			end
		else
			ui.enter_first_cell({ insert_mode = false })
		end
		vim.notify("Created " .. language .. " notebook: " .. filename, vim.log.levels.INFO)
	end)

	-- Always release the guard, even on error
	release()

	if not ok then
		vim.notify("Notebook created but failed to open: " .. tostring(err), vim.log.levels.WARN)
		vim.notify("You can open it manually: " .. filename, vim.log.levels.INFO)
	end
	return true
end

-- Create .ipynb notebook file
local function create_ipynb_file(filename, language, kernel_info, imports)
	if not filename:match("%.ipynb$") then
		filename = filename .. ".ipynb"
	end

	-- Convert to absolute path to ensure session restore works correctly
	filename = vim.fn.fnamemodify(filename, ":p")

	-- Ensure parent directories exist
	if not ensure_parent_dirs(filename) then
		return false
	end

	if vim.fn.filereadable(filename) == 1 then
		local choice = vim.fn.confirm("File '" .. filename .. "' already exists. Overwrite?", "&Yes\n&No", 2)
		if choice ~= 1 then
			return false
		end
	end

	local json_str, json_err = generate_notebook_json(kernel_info, imports)
	if not json_str then
		notifications.notify_error(json_err)
		return false
	end

	local write_ok, write_err = write_notebook_file(filename, json_str)
	if not write_ok then
		notifications.notify_error(write_err)
		return false
	end

	return open_and_verify_notebook(filename, language)
end

-- Helper to create notebook after environment is ready
local function do_create_notebook(filename)
	local kernel_info = {
		kernelspec = {
			display_name = "Python 3",
			language = "python",
			name = "python3",
		},
		language_info = {
			name = "python",
			version = get_python_version(),
		},
	}

	local imports = {
		"import numpy as np\n",
		"import pandas as pd\n",
		"import matplotlib.pyplot as plt",
	}

	-- Invalidate jupytext cache before creating (in case we just installed it)
	cache.invalidate_pattern("^jupytext_installed_")

	create_ipynb_file(filename, "Python", kernel_info, imports)
end

-- Create a new Python .ipynb notebook
vim.api.nvim_create_user_command("PyworksNewPythonNotebook", function(opts)
	local filename = opts.args ~= "" and opts.args or "notebook"

	filename = validate_filename(filename, "ipynb")
	if not filename then
		return
	end

	-- Check if jupytext is available
	if not jupytext.is_jupytext_installed(filename) then
		-- Offer to set up environment first using vim.ui.select for nice UI
		vim.ui.select({
			"Yes - Set up environment first (recommended)",
			"No - Create file only (can't open yet)",
			"Cancel",
		}, {
			prompt = "jupytext not found. Set up Python environment?",
		}, function(choice)
			if choice == "Yes - Set up environment first (recommended)" then
				-- Set up environment, then create notebook
				local cwd = vim.fn.getcwd()
				vim.notify("Setting up Python environment in: " .. cwd, vim.log.levels.INFO)

				local dummy_filepath = cwd .. "/setup.py"

				local ok = error_handler.protected_call(python.ensure_environment, "Setup failed", dummy_filepath)
				if ok then
					-- Poll for jupytext availability (installed as part of essentials), then create notebook
					local attempts = 0
					local timer = vim.uv.new_timer()

					timer:start(
						VENV_CHECK_INTERVAL_MS,
						VENV_CHECK_INTERVAL_MS,
						vim.schedule_wrap(function()
							attempts = attempts + 1

							-- Cheap, cache-free readiness recheck: executable
							-- probes only. The old per-tick
							-- cache.invalidate_pattern("^jupytext_installed_") +
							-- is_jupytext_installed() re-ran the SYNCHRONOUS
							-- `import jupytext` module probe every second —
							-- a UI stutter per tick for the whole poll window.
							-- The fresh full probe runs once, after readiness.
							local cli_ready = vim.fn.executable("jupytext") == 1
								or vim.fn.executable(vim.fn.getcwd() .. "/.venv/bin/jupytext") == 1

							if cli_ready then
								timer:stop()
								timer:close()
								cache.invalidate_pattern("^jupytext_installed_")
								vim.notify("jupytext installed!", vim.log.levels.INFO)
								-- Re-configure notebook handler to update PATH with venv's bin directory
								jupytext.configure_notebook_handler()
								do_create_notebook(filename)
							elseif attempts >= VENV_CHECK_MAX_ATTEMPTS then
								timer:stop()
								timer:close()
								vim.notify("jupytext installation taking too long", vim.log.levels.WARN)
								vim.notify(
									"Creating notebook file anyway (open it once jupytext is ready)",
									vim.log.levels.INFO
								)
								do_create_notebook(filename)
							end
						end)
					)
				end
			elseif choice == "No - Create file only (can't open yet)" then
				-- Create file only (can't open it)
				vim.notify(
					"Creating notebook file (won't be able to open until jupytext is installed)...",
					vim.log.levels.INFO
				)
				do_create_notebook(filename)
			end
			-- Cancel or nil choice: do nothing
		end)
		return
	end

	do_create_notebook(filename)
end, { nargs = "?", desc = "Create new Python .ipynb notebook" })

-- Test hook: the notebook :edit paths must be wrapped in the recursion guard.
M._open_and_verify_notebook = open_and_verify_notebook
M._validate_filename = validate_filename

return M
