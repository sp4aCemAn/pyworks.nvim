-- pyworks.nvim - Plugin loader
-- This file is automatically loaded by Neovim

if vim.g.loaded_pyworks then
	return
end
vim.g.loaded_pyworks = 1

-- Emergency Molten disable via environment variable
if vim.env.PYWORKS_NO_MOLTEN then
	vim.g.molten_error_detected = true
	vim.notify("Molten disabled via PYWORKS_NO_MOLTEN environment variable", vim.log.levels.WARN)
end

-- Create autocmd group for pyworks
local augroup = vim.api.nvim_create_augroup("Pyworks", { clear = true })

-- Bounded retry configuration for notebook handling when the recursion
-- guard reports a reload in progress (never abandon the notebook silently).
local NOTEBOOK_RETRY_INTERVAL_MS = 500
local NOTEBOOK_MAX_RETRY_ATTEMPTS = 5

-- Set up autocmds for file detection
vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
	group = augroup,
	pattern = { "*.py" }, -- Removed *.ipynb to let jupytext handle it first
	callback = function(ev)
		-- Get the actual buffer number and its full path
		local bufnr = ev.buf
		local full_path = vim.api.nvim_buf_get_name(bufnr)

		-- Use the full path for project detection
		local check_path = full_path ~= "" and full_path or ev.file

		-- Debug: Show that autocmd fired (unified switch + prefix via notifications)
		require("pyworks.core.notifications").debug("File opened: " .. check_path)

		-- Use defer_fn for non-blocking operation
		vim.defer_fn(function()
			local detector = require("pyworks.core.detector")
			-- Use the full path directly
			detector.on_file_open(full_path)
		end, 100) -- Small delay to let buffer settle
	end,
	desc = "Pyworks: Detect and handle file type",
})

-- Re-scan on save for new imports
vim.api.nvim_create_autocmd("BufWritePost", {
	group = augroup,
	pattern = { "*.py", "*.ipynb" },
	callback = function(ev)
		vim.defer_fn(function()
			local detector = require("pyworks.core.detector")
			detector.rescan_imports(ev.file)
		end, 100)
	end,
	desc = "Pyworks: Re-scan imports after save",
})

-- Set up keymaps for package installation and cell execution
vim.api.nvim_create_autocmd("FileType", {
	group = augroup,
	pattern = { "python" },
	callback = function(ev)
		if vim.b[ev.buf].pyworks_filetype_setup_done then
			return
		end
		vim.b[ev.buf].pyworks_filetype_setup_done = true

		local pyworks = require("pyworks")
		local config = pyworks.get_config()
		local skip_keymaps = config.skip_keymaps

		-- NOTE: there is no "project-only" gate here: find_project_root()
		-- always resolves (fallback = file dir / cwd), so the old gate was
		-- dead code. Zero-config doctrine: every Python file IS a project.

		local filepath = vim.api.nvim_buf_get_name(ev.buf)

		-- skip_keymaps must skip ONLY keymaps: UI setup and notebook
		-- handling/notices still need to run.
		if not skip_keymaps then
			-- Package installation is handled by the single global ft-gated
			-- <leader>pi -> :PyworksSync map (setup()); a buffer-local duplicate
			-- shadowed it with divergent behavior.

			-- Set up cell execution keymaps for Molten
			local keymaps = require("pyworks.keymaps")
			keymaps.setup_buffer_keymaps()
			keymaps.setup_molten_keymaps()
		end

		-- Set up UI enhancements (cell numbering and highlighting)
		local ui = require("pyworks.ui")
		ui.setup_buffer({ show_cell_numbers = true, enable_cell_folding = false })

		-- For notebooks (.ipynb files converted by jupytext), trigger auto-initialization
		-- This is needed because jupytext changes the filetype after conversion
		if filepath:match("%.ipynb$") then
			-- Check if jupytext successfully converted the file
			local first_line = vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)[1] or ""
			if first_line:match("^{") then
				-- It's still JSON, jupytext didn't work
				local utils = require("pyworks.utils")
				local project_dir, venv_path = utils.get_project_paths(filepath)
				local project_type = utils.detect_project_type(project_dir)
				local venv_rel = vim.fn.fnamemodify(venv_path, ":~:.")

				local notifications = require("pyworks.core.notifications")
				notifications.notify_error(string.format("%s notebook not converted: jupytext missing", project_type))
				notifications.notify(
					string.format("Run :PyworksSetup to create a venv at: %s", venv_rel),
					vim.log.levels.INFO,
					{ action_required = true }
				)
				return
			end

			-- Jupytext worked, handle the notebook
			vim.defer_fn(function()
				local detector = require("pyworks.core.detector")
				detector.handle_python_notebook(filepath)
			end, 200) -- Delay to ensure everything is ready
		end
	end,
	desc = "Pyworks: Set up language-specific keymaps and auto-init for notebooks",
})

-- Detach LSP clients from notebook buffers when notebooks.lsp = "detach".
-- Mode and notebook checks happen inside maybe_detach(), so this autocmd is
-- inert in silence/attach modes and for non-notebook buffers.
vim.api.nvim_create_autocmd("LspAttach", {
	group = augroup,
	callback = function(ev)
		local ok, notebook_lsp = pcall(require, "pyworks.notebook.lsp")
		if not ok then
			return
		end
		local client = vim.lsp.get_client_by_id(ev.data.client_id)
		if client then
			pcall(notebook_lsp.attach_client, client)
			pcall(notebook_lsp.maybe_detach, ev.buf, client)
		end
	end,
	desc = "Pyworks: Detach LSP clients from notebook buffers (notebooks.lsp = 'detach')",
})

-- Helper function to reload a notebook buffer properly
-- Follows the same pattern as open_and_verify_notebook in commands/create.lua
--
-- IMPORTANT: This function can trigger cascading autocmds (BufReadCmd, BufEnter, etc.)
-- which could cause infinite recursion with MoltenTick. The recursion_guard module
-- prevents this by:
--   1. Checking if a reload is already in progress (global and per-buffer locks)
--   2. Debouncing rapid successive reload attempts
--   3. Limiting maximum recursion depth
local function reload_notebook_buffer(filepath, opts)
	opts = opts or {}
	local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()

	-- Use recursion guard to prevent infinite loops
	local guard = require("pyworks.core.recursion_guard")
	local notifications = require("pyworks.core.notifications")

	-- Check if reload is safe (not already in progress, not debounced)
	if not guard.can_reload(bufnr) then
		notifications.debug("Reload blocked by recursion guard: " .. filepath)
		return false
	end

	-- Refuse to silently discard unsaved edits; :edit would fail with E37
	-- anyway — surface the actionable escape instead. force (command bang)
	-- opts in to discarding.
	if vim.bo[bufnr].modified and not opts.force then
		notifications.notify(
			"Notebook buffer has unsaved edits; save or use :PyworksReloadNotebook!",
			vim.log.levels.WARN,
			{ action_required = true }
		)
		return false
	end

	-- Begin protected reload operation
	local release = guard.begin_reload(bufnr)

	-- Wrap in pcall to ensure we always release the guard
	local success, reload_ok, err = pcall(function()
		-- Deinitialize Molten first to clean up stale extmarks
		-- This prevents IndexError when Molten tries to access invalid extmark positions
		if vim.fn.exists(":MoltenDeinit") == 2 then
			pcall(vim.cmd, "MoltenDeinit")
			-- The flag outlives :edit (same buffer object); stale "initialized"
			-- makes run-all/evaluate silently fail post-reload
			vim.b[bufnr].molten_initialized = nil
		end

		-- Ensure notebook handler is configured before reloading
		local jupytext = require("pyworks.notebook.jupytext")
		jupytext.configure_notebook_handler()

		-- Use :edit to open fresh from disk - this triggers BufReadCmd
		local edit_ok, edit_err = pcall(vim.cmd, (opts.force and "edit! " or "edit ") .. vim.fn.fnameescape(filepath))
		if not edit_ok then
			return false, "Failed to reload notebook: " .. tostring(edit_err)
		end

		-- Verify conversion worked (buffer should NOT start with '{')
		local first_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
		if first_line:match("^%s*{") then
			-- Still JSON, try configuring and reloading once more
			jupytext.configure_notebook_handler()
			local retry_ok, retry_err = pcall(vim.cmd, "edit!")
			if not retry_ok then
				return false, "Failed to reload notebook: " .. tostring(retry_err)
			end
			local retry_line = vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] or ""
			if retry_line:match("^%s*{") then
				return false, "Notebook still showing as JSON after reload (jupytext conversion failed)"
			end
		end

		return true, nil
	end)

	-- Always release the guard, even if reload failed
	release()

	if not success then
		notifications.notify_error("Reload error: " .. tostring(reload_ok))
		return false
	end
	if not reload_ok then
		notifications.notify_error(tostring(err or "Failed to reload notebook"))
		return false
	end

	return true
end

-- Manual command to reload current notebook (useful after session restore)
-- Bang (!) discards unsaved buffer edits; without it a modified buffer is refused.
vim.api.nvim_create_user_command("PyworksReloadNotebook", function(ev)
	local filepath = vim.api.nvim_buf_get_name(0)
	if not filepath:match("%.ipynb$") then
		vim.notify("Not a notebook file", vim.log.levels.WARN)
		return
	end
	-- Expand path to handle ~ and resolve symlinks
	filepath = vim.fn.expand(filepath)
	filepath = vim.fn.resolve(filepath)

	if vim.fn.filereadable(filepath) ~= 1 then
		vim.notify("File not found: " .. filepath, vim.log.levels.ERROR)
		vim.notify("Buffer name: " .. vim.api.nvim_buf_get_name(0), vim.log.levels.INFO)
		return
	end
	-- `ev.bang` is a boolean for Lua command callbacks (NOT the string "!"),
	-- so comparing to "!" made the bang a silent no-op.
	reload_notebook_buffer(filepath, { force = ev.bang == true })
end, { desc = "Reload current notebook with jupytext conversion", bang = true })

-- Handle session restore: re-trigger notebook conversion for .ipynb files
-- Session restore bypasses BufReadCmd, leaving notebooks blank or as raw JSON
--
-- IMPORTANT: Session restore can trigger multiple buffer loads simultaneously.
-- We collect all notebooks that need reloading and process them sequentially
-- to avoid overwhelming Molten and causing recursion issues.
vim.api.nvim_create_autocmd("SessionLoadPost", {
	group = augroup,
	callback = function()
		local guard = require("pyworks.core.recursion_guard")

		-- IMMEDIATELY deinit Molten for all .ipynb buffers to clean up stale extmarks
		-- This prevents IndexError when Molten tries to access invalid extmark positions
		-- Must run synchronously before any Molten operations
		if vim.fn.exists(":MoltenDeinit") == 2 then
			for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
				if vim.api.nvim_buf_is_loaded(bufnr) then
					local filepath = vim.api.nvim_buf_get_name(bufnr)
					if filepath:match("%.ipynb$") then
						vim.api.nvim_buf_call(bufnr, function()
							pcall(vim.cmd, "MoltenDeinit")
						end)
						-- Keep the buffer flag in sync with the deinit
						vim.b[bufnr].molten_initialized = nil
					end
				end
			end
		end

		-- Then defer the buffer reloading
		local function run_session_reload(attempt)
			-- Retry (bounded) when a reload is in progress instead of
			-- abandoning notebook conversion on session restore.
			if guard.is_reloading() then
				if attempt >= NOTEBOOK_MAX_RETRY_ATTEMPTS then
					local notifications = require("pyworks.core.notifications")
					notifications.debug("SessionLoadPost skipped: reload in progress")
					notifications.notify(
						"Notebook reload still busy after session restore; run :PyworksReloadNotebook to retry conversion",
						vim.log.levels.WARN,
						{ action_required = true }
					)
					return
				end
				vim.defer_fn(function()
					run_session_reload(attempt + 1)
				end, NOTEBOOK_RETRY_INTERVAL_MS)
				return
			end

			-- Collect all notebooks that need reloading
			local notebooks_to_reload = {}
			for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
				if vim.api.nvim_buf_is_loaded(bufnr) then
					local filepath = vim.api.nvim_buf_get_name(bufnr)
					if filepath:match("%.ipynb$") and filepath ~= "" and vim.fn.filereadable(filepath) == 1 then
						-- Check if buffer is empty or still raw JSON (not converted)
						local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)
						local first_line = lines[1] or ""
						local is_empty = #lines == 0 or (first_line == "" and #lines == 1)
						local is_json = first_line:match("^%s*{")

						if is_empty or is_json then
							table.insert(notebooks_to_reload, { bufnr = bufnr, filepath = filepath })
						end
					end
				end
			end

			if #notebooks_to_reload == 0 then
				return
			end

			-- Preserve the user's original buffer/window across reloads so
			-- the session doesn't end up focused on the last notebook.
			local origin_win = vim.api.nvim_get_current_win()
			local origin_buf = vim.api.nvim_get_current_buf()

			local function restore_origin()
				if vim.api.nvim_win_is_valid(origin_win) then
					if vim.api.nvim_buf_is_valid(origin_buf) and vim.api.nvim_win_get_buf(origin_win) ~= origin_buf then
						pcall(vim.api.nvim_win_set_buf, origin_win, origin_buf)
					end
					pcall(vim.api.nvim_set_current_win, origin_win)
				elseif vim.api.nvim_buf_is_valid(origin_buf) then
					local win = vim.api.nvim_get_current_win()
					if vim.api.nvim_win_is_valid(win) then
						pcall(vim.api.nvim_win_set_buf, win, origin_buf)
					end
				end
			end

			-- Process notebooks sequentially to avoid overwhelming Molten
			-- Each reload waits for the previous one to complete via debounce
			local function reload_next(index)
				if index > #notebooks_to_reload then
					restore_origin()
					return
				end

				local notebook = notebooks_to_reload[index]
				if vim.api.nvim_buf_is_valid(notebook.bufnr) then
					pcall(vim.api.nvim_set_current_buf, notebook.bufnr)
					pcall(reload_notebook_buffer, notebook.filepath, { bufnr = notebook.bufnr })
				end

				-- Schedule next reload after debounce period
				vim.defer_fn(function()
					reload_next(index + 1)
				end, 600) -- Slightly longer than debounce to ensure sequential processing
			end

			reload_next(1)
		end

		vim.defer_fn(function()
			run_session_reload(0)
		end, 500) -- Longer delay to ensure session is fully loaded
	end,
	desc = "Pyworks: Re-process notebooks after session restore",
})

-- Fallback: Handle BufWinEnter for notebooks that might have been missed
-- BufWinEnter fires when buffer is displayed in a window
--
-- IMPORTANT: This autocmd can cause infinite recursion if not properly guarded:
--   BufWinEnter -> reload_notebook_buffer -> :edit -> BufReadCmd -> BufEnter -> ...
-- The recursion_guard module prevents this, but we also check early here to avoid
-- unnecessary work when a reload is already in progress.
vim.api.nvim_create_autocmd("BufWinEnter", {
	group = augroup,
	pattern = "*.ipynb",
	callback = function(ev)
		-- CRITICAL: Check recursion guard FIRST before any other processing
		-- This prevents cascading reloads that cause E132 maxfuncdepth errors
		local guard = require("pyworks.core.recursion_guard")
		if guard.is_reloading() then
			require("pyworks.core.notifications").debug("BufWinEnter skipped: reload in progress")
			return
		end

		local filepath = vim.api.nvim_buf_get_name(ev.buf)

		-- Skip if no filepath or file doesn't exist
		if filepath == "" or vim.fn.filereadable(filepath) ~= 1 then
			return
		end

		-- Check if buffer needs conversion (empty or raw JSON)
		local lines = vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)
		local first_line = lines[1] or ""
		local is_empty = #lines == 0 or (first_line == "" and #lines == 1)
		local is_json = first_line:match("^%s*{")

		if is_empty or is_json then
			-- Skip if already being processed (buffer-local flag)
			local ok, processing = pcall(vim.api.nvim_buf_get_var, ev.buf, "pyworks_notebook_processing")
			if ok and processing then
				return
			end
			pcall(vim.api.nvim_buf_set_var, ev.buf, "pyworks_notebook_processing", true)

			-- Defer to let other handlers complete first
			vim.defer_fn(function()
				local attempts = 0

				local function clear_processing()
					if vim.api.nvim_buf_is_valid(ev.buf) then
						pcall(vim.api.nvim_buf_del_var, ev.buf, "pyworks_notebook_processing")
					end
				end

				local function attempt_reload()
					-- Buffer vanished while waiting: drop the work.
					if not vim.api.nvim_buf_is_valid(ev.buf) then
						return
					end

					-- Re-check recursion guard. A reload in progress elsewhere
					-- must not strand this notebook as raw JSON: re-queue
					-- (bounded) instead of clearing the processing flag early.
					if guard.is_reloading() then
						attempts = attempts + 1
						if attempts >= NOTEBOOK_MAX_RETRY_ATTEMPTS then
							clear_processing()
							require("pyworks.core.notifications").notify(
								"Notebook reload still busy; run :PyworksReloadNotebook to retry conversion",
								vim.log.levels.WARN,
								{ action_required = true }
							)
							return
						end
						vim.defer_fn(attempt_reload, NOTEBOOK_RETRY_INTERVAL_MS)
						return
					end

					-- Double-check the buffer still needs processing
					local check_lines = vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)
					local check_first = check_lines[1] or ""
					local still_empty = #check_lines == 0 or (check_first == "" and #check_lines == 1)
					local still_json = check_first:match("^%s*{")

					if still_empty or still_json then
						reload_notebook_buffer(filepath, { bufnr = ev.buf })
					end

					-- Clear processing flag only after final completion
					clear_processing()
				end

				attempt_reload()
			end, 500) -- Longer delay
		end
	end,
	desc = "Pyworks: Handle notebooks that bypass normal loading",
})
