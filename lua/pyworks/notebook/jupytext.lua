-- Jupytext integration for notebook viewing
-- Handles .ipynb files directly using jupytext CLI (no jupytext.nvim dependency)

local M = {}

local cache = require("pyworks.core.cache")
local notifications = require("pyworks.core.notifications")
local utils = require("pyworks.utils")

-- Bound on jupytext conversions (read/write). A wedged jupytext must not
-- hang the editor forever.
local JUPYTEXT_CONVERSION_TIMEOUT_MS = 30000

-- Augroup for notebook handling
local augroup = vim.api.nvim_create_augroup("PyworksNotebook", { clear = true })

-- Track buffers we're currently processing to prevent recursion
local processing_buffers = {}

-- Check if jupytext CLI is available
-- filepath: optional, used to check the file's project venv
function M.is_jupytext_installed(filepath)
	vim.validate({ filepath = { filepath, "string", true } })
	-- The venv/import probe below is PROJECT-specific, so the cache key must be
	-- too. A global key let project A's answer mask project B's for the whole
	-- 1h TTL (wrong "installed"/"not installed" on the other project).
	local project_root = utils.get_project_paths(filepath)
	local cache_key = "jupytext_installed_" .. (project_root or "global")
	local cached = cache.get(cache_key)
	if cached ~= nil then
		return cached
	end

	-- Check if jupytext CLI is in PATH
	if vim.fn.executable("jupytext") == 1 then
		cache.set(cache_key, true)
		return true
	end

	-- Check project venv for jupytext binary (using filepath if provided)
	local _, venv_path = utils.get_project_paths(filepath)
	if vim.fn.isdirectory(venv_path) == 1 then
		local venv_jupytext = venv_path .. "/bin/jupytext"
		if vim.fn.executable(venv_jupytext) == 1 then
			cache.set(cache_key, true)
			return true
		end
	end

	-- Fallback: check if Python can import jupytext.
	-- KNOWN SYNC SITE (the one remaining probe on the auto file-open path):
	-- this runs on the UI thread when neither PATH nor the project venv has
	-- a jupytext CLI. Bounded at 5s — long enough for a real import on a
	-- cold cache, short enough that a wedged interpreter cannot freeze the
	-- editor for 30s on first notebook open. The result is cached (1h TTL),
	-- so the cost is paid at most once per module reload.
	local python_path = M.get_python_for_jupytext(filepath)
	if python_path then
		local ok = utils.system_with_timeout({ python_path, "-c", "import jupytext" }, 5000)
		if ok then
			cache.set(cache_key, true)
			return true
		end
	end

	cache.set(cache_key, false)
	return false
end

-- Get Python interpreter for jupytext
function M.get_python_for_jupytext(filepath)
	vim.validate({ filepath = { filepath, "string", true } })
	-- Get project-specific paths
	local _, venv_path = utils.get_project_paths(filepath)

	-- First try project venv
	if vim.fn.isdirectory(venv_path) == 1 then
		local venv_python = venv_path .. "/bin/python"
		if vim.fn.executable(venv_python) == 1 then
			return venv_python
		end
	end

	-- Try system Python
	if vim.fn.executable("python3") == 1 then
		return "python3"
	end

	if vim.fn.executable("python") == 1 then
		return "python"
	end

	return nil
end

-- Build the jupytext install command for a python interpreter.
-- uv-created venvs have NO bin/pip (and no pip module), so those route
-- through `uv pip` against the interpreter; the bin/pip and -m pip
-- branches only run when pip is actually present.
local function build_install_command(python_path, venv_path)
	local in_venv = venv_path and python_path:match(vim.pesc(venv_path)) ~= nil
	if in_venv and vim.fn.executable(venv_path .. "/bin/pip") == 1 then
		return { venv_path .. "/bin/pip", "install", "jupytext" }
	end
	if in_venv and vim.fn.executable("uv") == 1 then
		return { "uv", "pip", "install", "--python", python_path, "jupytext" }
	end
	return { python_path, "-m", "pip", "install", "jupytext" }
end

M._build_install_command = build_install_command

-- Install jupytext (UNWIRED: production installs jupytext via the essentials chain
-- (init.lua python.essentials); this explicit installer is a fallback surface with
-- no caller, and uses raw vim.system without a timeout if wired — prefer async wrapper.)
function M.install_jupytext(filepath)
	vim.validate({ filepath = { filepath, "string", true } })
	local python_path = M.get_python_for_jupytext(filepath)
	if not python_path then
		notifications.notify_error("Python not found. Cannot install jupytext.")
		return false
	end

	notifications.progress_start("jupytext_install", "Installing Jupytext", "Installing notebook viewer...")

	local cmd = build_install_command(python_path, select(2, utils.get_project_paths(filepath)))

	-- Use vim.system for modern Neovim 0.10+
	local ok, _ = pcall(vim.system, cmd, { text = true }, function(obj)
		vim.schedule(function()
			if obj.code == 0 then
				cache.invalidate_pattern("^jupytext_installed_")
				notifications.progress_finish("jupytext_install", "Jupytext installed successfully")
			else
				notifications.progress_finish("jupytext_install")
				notifications.notify_error("Failed to install jupytext")
			end
		end)
	end)

	if not ok then
		notifications.progress_finish("jupytext_install")
		notifications.notify_error("Failed to start jupytext installation")
		return false
	end

	return true
end

-- Ensure jupytext is available
function M.ensure_jupytext(filepath)
	vim.validate({ filepath = { filepath, "string", true } })
	return M.is_jupytext_installed(filepath)
end

-- Find jupytext CLI in PATH or common venv locations
function M.find_jupytext_cli(filepath)
	vim.validate({ filepath = { filepath, "string", true } })
	-- Check if already in PATH
	if vim.fn.executable("jupytext") == 1 then
		return "jupytext"
	end

	-- Build list of paths to check
	local venv_paths = {}

	-- First priority: project venv based on the file being opened
	if filepath and filepath ~= "" then
		local _, venv_path = utils.get_project_paths(filepath)
		if venv_path then
			table.insert(venv_paths, venv_path .. "/bin/jupytext")
		end
	end

	-- Second: cwd-based venv
	table.insert(venv_paths, vim.fn.getcwd() .. "/.venv/bin/jupytext")
	-- Third: user local bin
	table.insert(venv_paths, vim.fn.expand("~") .. "/.local/bin/jupytext")
	-- Fourth: parent directory venv
	table.insert(venv_paths, vim.fn.fnamemodify(vim.fn.getcwd(), ":h") .. "/.venv/bin/jupytext")

	for _, path in ipairs(venv_paths) do
		if vim.fn.executable(path) == 1 then
			-- Add directory to PATH if not already present (prevents
			-- accumulation). Exact-entry match: a substring/prefix match
			-- would skip prepending when a DIFFERENT directory sharing the
			-- prefix (/a/b vs /a/b2) is already on PATH.
			local dir = vim.fn.fnamemodify(path, ":h")
			local already = false
			for entry in (vim.env.PATH or ""):gmatch("[^:\n]+") do
				if entry == dir then
					already = true
					break
				end
			end
			if not already then
				vim.env.PATH = dir .. ":" .. (vim.env.PATH or "")
			end
			return path
		end
	end

	return nil
end

-- Convert .ipynb to percent-format Python script using jupytext CLI
local function convert_ipynb_to_percent(filepath)
	local jupytext_cmd = M.find_jupytext_cli(filepath)
	if not jupytext_cmd then
		return nil, "jupytext CLI not found"
	end

	-- Bounded: a wedged jupytext must not hang the editor forever
	local success, output = utils.system_with_timeout({
		jupytext_cmd,
		"--to",
		"py:percent",
		"--output",
		"-",
		filepath,
	}, JUPYTEXT_CONVERSION_TIMEOUT_MS)

	if not success then
		return nil, output ~= "" and output or "jupytext conversion failed"
	end

	return output, nil
end

-- Convert percent-format Python script back to .ipynb using jupytext CLI
local function convert_percent_to_ipynb(content, filepath)
	local jupytext_cmd = M.find_jupytext_cli(filepath)
	if not jupytext_cmd then
		return nil, "jupytext CLI not found"
	end

	-- Bounded: a wedged jupytext must not hang the editor forever
	local success, output = utils.system_with_timeout({
		jupytext_cmd,
		"--to",
		"ipynb",
		"--output",
		"-",
		"-",
	}, JUPYTEXT_CONVERSION_TIMEOUT_MS, { stdin = content })

	if not success then
		return nil, output ~= "" and output or "jupytext conversion failed"
	end

	return output, nil
end

-- Read notebook and convert to percent format
local function read_notebook(bufnr, filepath)
	-- Mark as processing to prevent recursion
	processing_buffers[bufnr] = true

	-- Wrap the body in pcall so any unexpected error (failed buf_set_lines,
	-- jupytext crash, etc.) doesn't leave the buffer stuck in "processing"
	-- state and unable to reload. We always clear the flag in the finally
	-- branch and re-raise the error so callers/autocmds see it.
	local ok, err = pcall(function()
		-- Disable swap file for this buffer to prevent E325 errors
		vim.bo[bufnr].swapfile = false

		-- Unlock BEFORE any content write. A previous open's JSON fallback
		-- leaves the buffer modifiable=false; :edit wipes the buffer and
		-- re-fires BufReadCmd on the SAME buffer, and every set_lines below
		-- fails on that lock — leaving a BLANK buffer with ft=json (the
		-- "blank notebook" live bug, 2026-11-27). The fallback re-locks
		-- only after its content is in place.
		vim.bo[bufnr].modifiable = true

		-- Try to convert using jupytext
		local content, convert_err = convert_ipynb_to_percent(filepath)

		if content then
			-- Successfully converted - set buffer content
			local lines = vim.split(content, "\n", { plain = true })
			-- Remove trailing empty line if present
			if lines[#lines] == "" then
				table.remove(lines)
			end

			vim.bo[bufnr].modifiable = true
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
			vim.bo[bufnr].filetype = "python"
			vim.bo[bufnr].modified = false

			-- Store original filepath for saving
			vim.b[bufnr].pyworks_notebook_path = filepath
			vim.b[bufnr].pyworks_notebook_loaded = true
		else
			-- Conversion failed - show JSON fallback with helpful message.
			-- This buffer is NOT a loaded percent-format notebook: clear the
			-- flags so BufWriteCmd refuses to overwrite the file with a
			-- conversion of the raw JSON/fallback text.
			local read_ok, file_content = pcall(vim.fn.readfile, filepath)
			vim.bo[bufnr].modifiable = true
			if read_ok then
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, file_content)
				vim.bo[bufnr].filetype = "json"
			else
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
					"Error: Could not read notebook file",
					"",
					"File: " .. filepath,
					"",
					"Run :PyworksSetup to configure Python environment",
					"then :PyworksReloadNotebook to retry conversion",
				})
				vim.bo[bufnr].filetype = "text"
			end
			vim.bo[bufnr].modified = false
			vim.bo[bufnr].modifiable = false
			vim.b[bufnr].pyworks_notebook_loaded = nil
			vim.b[bufnr].pyworks_notebook_path = nil

			if read_ok then
				vim.schedule(function()
					notifications.notify("Notebook opened in JSON view (jupytext not available)", vim.log.levels.WARN)
					if convert_err then
						notifications.notify("Error: " .. convert_err, vim.log.levels.DEBUG)
					end
					notifications.notify(
						"Run :PyworksSetup to install jupytext, then :PyworksReloadNotebook to retry",
						vim.log.levels.INFO
					)
				end)
			end
		end
	end)

	-- Always clear the processing flag, even on error
	processing_buffers[bufnr] = nil

	if not ok then
		-- An unexpected error must never leave the buffer marked as a loaded
		-- percent-format notebook (that would let BufWriteCmd overwrite disk).
		if vim.api.nvim_buf_is_valid(bufnr) then
			pcall(function()
				vim.b[bufnr].pyworks_notebook_loaded = nil
				vim.b[bufnr].pyworks_notebook_path = nil
				vim.bo[bufnr].modified = false
				vim.bo[bufnr].modifiable = false
			end)
		end
		error(err)
	end
end

-- Atomically write converted ipynb content: validate it is real notebook
-- JSON BEFORE touching the target, write to a temp file in the same
-- directory, then rename over the target. Any failure leaves the
-- original file untouched (a truncated or failed conversion must never
-- destroy the on-disk notebook).
local function write_ipynb_content(filepath, ipynb_content)
	if type(ipynb_content) ~= "string" or ipynb_content == "" then
		return false, "conversion produced no output"
	end

	local ok_json, decoded = pcall(vim.fn.json_decode, ipynb_content)
	if not ok_json or type(decoded) ~= "table" or decoded.nbformat == nil then
		return false, "conversion output is not valid notebook JSON"
	end

	local tmp_path = filepath .. ".tmp"
	local file, open_err = io.open(tmp_path, "w")
	if not file then
		return false, "cannot create temp file: " .. (open_err or "unknown error")
	end

	local write_ok, write_err = pcall(function()
		file:write(ipynb_content)
	end)
	local close_ok, close_err = pcall(function()
		file:close()
	end)

	if not write_ok or not close_ok then
		os.remove(tmp_path)
		return false, "failed to write temp file: " .. (write_err or close_err or "unknown error")
	end

	local renamed, rename_err = os.rename(tmp_path, filepath)
	if not renamed then
		os.remove(tmp_path)
		return false, "failed to replace notebook file: " .. (rename_err or "unknown error")
	end

	return true, nil
end

-- Write notebook back to .ipynb format
local function write_notebook(bufnr, filepath)
	-- Get buffer content
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	local content = table.concat(lines, "\n")

	-- Convert back to ipynb
	local ipynb_content, err = convert_percent_to_ipynb(content, filepath)

	if not ipynb_content then
		notifications.notify_error("Failed to save notebook: " .. (err or "unknown error"))
		return false
	end

	local saved, save_err = write_ipynb_content(filepath, ipynb_content)
	if not saved then
		notifications.notify_error("Failed to save notebook: " .. (save_err or "unknown error"))
		return false
	end

	vim.bo[bufnr].modified = false
	notifications.notify("Notebook saved: " .. vim.fn.fnamemodify(filepath, ":t"), vim.log.levels.INFO)
	return true
end

-- Exposed for tests (private-function convention: M._name)
M._write_notebook = write_notebook
M._write_ipynb_content = write_ipynb_content
M._read_notebook = read_notebook

-- Setup notebook handling autocmds
function M.setup_notebook_handler()
	vim.validate({})
	-- Clear any existing autocmds in our group
	vim.api.nvim_clear_autocmds({ group = augroup })

	-- Clean up buffer-specific state on BufDelete to prevent memory leaks
	vim.api.nvim_create_autocmd("BufDelete", {
		group = augroup,
		callback = function(ev)
			processing_buffers[ev.buf] = nil
		end,
		desc = "Pyworks: Clean up notebook buffer state",
	})

	-- BufReadCmd: Intercept .ipynb file reads and convert to percent format
	vim.api.nvim_create_autocmd("BufReadCmd", {
		group = augroup,
		pattern = "*.ipynb",
		callback = function(ev)
			local bufnr = ev.buf
			local filepath = ev.match

			-- Skip if already processing this buffer
			if processing_buffers[bufnr] then
				return
			end

			-- Ensure absolute path
			if not filepath:match("^/") then
				filepath = vim.fn.fnamemodify(filepath, ":p")
			end

			-- Check if file exists
			if vim.fn.filereadable(filepath) ~= 1 then
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
					"Error: File not found",
					"",
					"File: " .. filepath,
				})
				vim.bo[bufnr].filetype = "text"
				vim.bo[bufnr].buftype = "nofile"
				return
			end

			read_notebook(bufnr, filepath)
		end,
		desc = "Pyworks: Read .ipynb files as percent-format Python",
	})

	-- BufWriteCmd: Intercept .ipynb file writes and convert back to JSON
	vim.api.nvim_create_autocmd("BufWriteCmd", {
		group = augroup,
		pattern = "*.ipynb",
		callback = function(ev)
			local bufnr = ev.buf

			-- Refuse to write unless this buffer actually holds the
			-- percent-format conversion. Writing raw JSON/fallback text back
			-- through jupytext would destroy the notebook on disk.
			if vim.b[bufnr].pyworks_notebook_loaded ~= true then
				notifications.notify_error(
					"Refusing to overwrite notebook: buffer was not loaded as percent-format Python"
				)
				return
			end

			local filepath = vim.b[bufnr].pyworks_notebook_path or ev.match

			-- Ensure absolute path
			if not filepath:match("^/") then
				filepath = vim.fn.fnamemodify(filepath, ":p")
			end

			write_notebook(bufnr, filepath)
		end,
		desc = "Pyworks: Write .ipynb files from percent-format Python",
	})
end

-- Configure notebook handling (called from init.lua)
-- Returns true if configured successfully
function M.configure_notebook_handler()
	vim.validate({})
	-- Check for jupytext.nvim plugin conflict
	local has_jupytext_nvim = pcall(require, "jupytext")
	if has_jupytext_nvim then
		notifications.notify(
			"jupytext.nvim detected! This may conflict with pyworks notebook handling.\n"
				.. "Either: (1) Remove jupytext.nvim from your config, OR\n"
				.. "(2) Set skip_jupytext = true in pyworks.setup()",
			vim.log.levels.WARN
		)
		-- Still set up our handler - user may want to migrate
	end

	-- Set up our notebook handler
	M.setup_notebook_handler()

	-- Check if jupytext CLI is available
	local jupytext_cmd = M.find_jupytext_cli()
	if jupytext_cmd then
		return true
	end

	-- jupytext not available, but handler is set up (will show fallback view)
	return false
end

-- Reload a notebook buffer (UNWIRED: :PyworksReloadNotebook uses the guarded
-- plugin/pyworks.lua reload_notebook_buffer; this variant lacks the Molten teardown
-- and recursion_guard, so do not wire it as-is.)
-- force: when true, unsaved buffer edits are discarded; otherwise a
-- modified buffer is refused so user edits are never silently destroyed.
function M.reload_notebook(bufnr, force)
	vim.validate({
		bufnr = { bufnr, "number", true },
		force = { force, "boolean", true },
	})
	bufnr = bufnr or vim.api.nvim_get_current_buf()
	local filepath = vim.b[bufnr].pyworks_notebook_path or vim.api.nvim_buf_get_name(bufnr)

	if not filepath:match("%.ipynb$") then
		notifications.notify("Not a notebook file", vim.log.levels.WARN)
		return false
	end

	if vim.bo[bufnr].modified and not force then
		notifications.notify(
			"Notebook buffer has unsaved edits; :w to keep them or :PyworksReloadNotebook! to discard",
			vim.log.levels.WARN
		)
		return false
	end

	-- Clear cache to force re-check of jupytext availability
	cache.invalidate_pattern("^jupytext_installed_")

	-- Re-read the notebook. Report actual success: conversion failure (JSON
	-- fallback) or an error both return false.
	vim.bo[bufnr].modifiable = true
	local ok, err = pcall(read_notebook, bufnr, filepath)
	if not ok then
		notifications.notify_error("Failed to reload notebook: " .. tostring(err))
		return false
	end
	return vim.b[bufnr].pyworks_notebook_loaded == true
end

return M
