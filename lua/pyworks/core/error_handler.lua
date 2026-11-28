-- Error handling utilities for pyworks
local M = {}

-- Consistent error message prefix (no emoji for terminal compatibility)
local ERROR_PREFIX = "[Pyworks]"

-- Format error message consistently
local function format_error(message)
	return string.format("%s %s", ERROR_PREFIX, message)
end

-- Protected function execution with user-friendly error messages
function M.protected_call(func, error_prefix, ...)
	vim.validate({ func = { func, "function" }, error_prefix = { error_prefix, "string" } })
	local ok, result = pcall(func, ...)
	if not ok then
		local error_msg = tostring(result)
		-- Clean up error message
		error_msg = error_msg:gsub("^[^:]+:%d+:%s*", "") -- Remove file:line: prefix
		error_msg = error_msg:gsub("^attempt to ", "") -- Remove "attempt to" prefix

		vim.notify(format_error(string.format("%s: %s", error_prefix or "Error", error_msg)), vim.log.levels.ERROR)
		return false, nil
	end
	return true, result
end

-- Validate file path. NOTE: deliberately NOT using vim.validate — these are the
-- validators themselves; they must detect bad/nil input and return nil after
-- notifying (callers branch on that), not throw. vim.validate would defeat that.
function M.validate_filepath(filepath, operation)
	operation = operation or "operation"

	if not filepath or filepath == "" then
		vim.notify(format_error(string.format("Cannot %s: No file path provided", operation)), vim.log.levels.ERROR)
		return nil
	end

	-- Make absolute if relative
	if not filepath:match("^/") then
		filepath = vim.fn.fnamemodify(filepath, ":p")
	end

	-- Check if file or directory exists (filereadable() rejects directories)
	if vim.fn.filereadable(filepath) ~= 1 and vim.fn.isdirectory(filepath) ~= 1 then
		vim.notify(
			format_error(string.format("Cannot %s: File not found: %s", operation, filepath)),
			vim.log.levels.ERROR
		)
		return nil
	end

	return filepath
end

-- Validate directory path (validator, not vim.validate — see validate_filepath).
function M.validate_directory(dirpath, operation)
	operation = operation or "operation"

	if not dirpath or dirpath == "" then
		vim.notify(
			format_error(string.format("Cannot %s: No directory path provided", operation)),
			vim.log.levels.ERROR
		)
		return nil
	end

	-- Make absolute if relative
	if not dirpath:match("^/") then
		dirpath = vim.fn.fnamemodify(dirpath, ":p")
	end

	-- Check if directory exists
	if vim.fn.isdirectory(dirpath) ~= 1 then
		vim.notify(
			format_error(string.format("Cannot %s: Directory not found: %s", operation, dirpath)),
			vim.log.levels.ERROR
		)
		return nil
	end

	return dirpath
end

-- Validate executable (UNWIRED: kept as a reusable validator; no current caller.
-- NOTE: routes through vim.notify, not core/notifications, per the legacy shape.)
function M.validate_executable(exe_name, friendly_name)
	friendly_name = friendly_name or exe_name

	if vim.fn.executable(exe_name) ~= 1 then
		vim.notify(
			format_error(string.format("%s not found. Please install %s first.", friendly_name, friendly_name)),
			vim.log.levels.ERROR
		)
		return false
	end
	return true
end

-- Validate package list (validator, not vim.validate — see validate_filepath).
function M.validate_packages(packages, language)
	language = language or "package"

	if not packages or type(packages) ~= "table" or #packages == 0 then
		vim.notify(format_error(string.format("No %s packages specified", language)), vim.log.levels.ERROR)
		return nil
	end

	-- Filter out empty strings
	local valid_packages = {}
	for _, pkg in ipairs(packages) do
		if pkg and pkg ~= "" then
			table.insert(valid_packages, pkg)
		end
	end

	if #valid_packages == 0 then
		vim.notify(format_error(string.format("No valid %s packages specified", language)), vim.log.levels.ERROR)
		return nil
	end

	return valid_packages
end

-- Handle async job errors (UNWIRED: no caller since the exec paths moved to
-- vim.system callbacks that format their own errors. Beware: string.format("%d",
-- exit_code) throws on a nil/signal-killed exit_code if ever wired.)
function M.handle_job_error(job_id, exit_code, cmd_description)
	if exit_code ~= 0 then
		vim.notify(
			format_error(string.format("%s failed with exit code %d", cmd_description or "Command", exit_code)),
			vim.log.levels.ERROR
		)
		return false
	end
	return true
end

-- Create error buffer with detailed information (UNWIRED: python.lua builds its
-- own unique-named error buffer inline; this helper has no caller.)
function M.show_error_details(title, lines)
	-- Create a new buffer
	local buf = vim.api.nvim_create_buf(false, true)

	-- Set buffer options
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "markdown"

	-- Add title and content
	local content = { "# " .. title, "", "```" }
	vim.list_extend(content, lines)
	table.insert(content, "```")
	table.insert(content, "")
	table.insert(content, "Press 'q' to close this window")

	-- Set lines
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, content)
	vim.bo[buf].modifiable = false

	-- Open in a split (guarded: window limits can make :split fail)
	local ok = pcall(vim.cmd, "split")
	if not ok then
		vim.notify("Cannot open error details window: no free window space", vim.log.levels.WARN)
		return
	end
	vim.api.nvim_win_set_buf(0, buf)

	-- Set up keybinding to close
	vim.api.nvim_buf_set_keymap(buf, "n", "q", ":close<CR>", { noremap = true, silent = true })
end

return M
