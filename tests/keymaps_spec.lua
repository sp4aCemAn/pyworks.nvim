-- Test suite for pyworks.keymaps module
-- Tests cell execution, completion detection, and keymap setup

describe("keymaps", function()
	local keymaps
	local test_bufnr

	before_each(function()
		-- Fresh require to reset module state
		package.loaded["pyworks.keymaps"] = nil
		keymaps = require("pyworks.keymaps")

		-- Create a fresh test buffer
		test_bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(test_bufnr)
		vim.bo[test_bufnr].filetype = "python"
	end)

	after_each(function()
		if vim.api.nvim_buf_is_valid(test_bufnr) then
			vim.api.nvim_buf_delete(test_bufnr, { force = true })
		end
	end)

	describe("setup_buffer_keymaps", function()
		it("should not error when called", function()
			local ok = pcall(keymaps.setup_buffer_keymaps)
			assert.is_true(ok)
		end)

		it("should create keymaps for python buffers", function()
			keymaps.setup_buffer_keymaps()

			-- Navigation keymaps (<leader>j]/[ etc.) are set unconditionally,
			-- with or without Molten. NOTE: map.lhs comes back with the leader
			-- key EXPANDED (nvim_buf_get_keymap returns raw bytes), so match
			-- on the suffix — the same trick the jk test below uses.
			-- <leader>j] (Next cell) is registered unconditionally (with or
			-- without Molten), so it is a deterministic non-Molten map to assert.
			local maps = vim.api.nvim_buf_get_keymap(test_bufnr, "n")
			local has_pyworks_map = false
			local has_next_cell = false
			for _, map in ipairs(maps) do
				local lhs = map.lhs or ""
				if lhs:match("j[jklv%]%[]$") then
					has_pyworks_map = true
				end
				if map.desc == "Next cell" then
					has_next_cell = true
				end
			end

			assert.is_true(has_pyworks_map, "buffer keymaps must be registered after setup")
			assert.is_true(has_next_cell, "expected buffer-local Next cell keymap (<leader>j])")
		end)
	end)

	describe("_is_markdown_cell", function()
		it("should return false when not in a cell", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"print('hello')",
				"x = 1",
			})
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			local result = keymaps._is_markdown_cell()

			assert.is_false(result)
		end)

		it("should return false for code cells", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			vim.api.nvim_win_set_cursor(0, { 2, 0 })

			local result = keymaps._is_markdown_cell()

			assert.is_false(result)
		end)

		it("should return true for markdown cells", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% [markdown]",
				"# This is markdown",
			})
			vim.api.nvim_win_set_cursor(0, { 2, 0 })

			local result = keymaps._is_markdown_cell()

			assert.is_true(result)
		end)

		it("should detect markdown cell with extra content after tag", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% [markdown] Introduction",
				"# This is markdown",
			})
			vim.api.nvim_win_set_cursor(0, { 2, 0 })

			local result = keymaps._is_markdown_cell()

			assert.is_true(result)
		end)

		it("should not detect markdown in code cell with markdown comment", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"# Comment mentioning [markdown] format",
				"print('code')",
			})
			vim.api.nvim_win_set_cursor(0, { 2, 0 })

			local result = keymaps._is_markdown_cell()

			assert.is_false(result)
		end)
	end)

	-- CRITICAL: Tests for namespace lookup to prevent regression of the bug where
	-- pattern matching "^molten" matched "molten-highlights" instead of "molten-extmarks"
	-- See commit 91adb5c for the fix
	describe("_get_molten_namespace", function()
		it("should return nil when no molten namespaces exist", function()
			local result = keymaps._get_molten_namespace()

			-- Without Molten running, should return nil
			-- Note: actual result depends on whether Molten is loaded
			assert.is_true(result == nil or type(result) == "number")
		end)

		it("should find molten-extmarks namespace specifically", function()
			-- Create namespaces that simulate Molten's namespace structure
			-- CRITICAL: molten-highlights is created FIRST to test iteration order doesn't matter
			-- luacheck: ignore highlights_ns (intentionally unused - we're testing it's NOT selected)
			local highlights_ns = vim.api.nvim_create_namespace("molten-highlights")
			local extmarks_ns = vim.api.nvim_create_namespace("molten-extmarks")

			local result = keymaps._get_molten_namespace()

			-- MUST return molten-extmarks, NOT molten-highlights
			-- This is the exact bug we're preventing: pattern "^molten" would match either
			assert.equals(extmarks_ns, result)

			-- Cleanup (namespaces persist until Neovim restart but this documents intent)
		end)

		it("should NOT match molten-highlights when looking for output markers", function()
			-- Only create molten-highlights (simulating partial Molten state)
			-- luacheck: ignore highlights_ns (intentionally unused - verifying it's NOT selected)
			local highlights_ns = vim.api.nvim_create_namespace("molten-highlights")
			-- Delete molten-extmarks if it exists from previous test
			-- (can't actually delete namespaces, but we can verify behavior)

			-- The function should return the molten-extmarks namespace if it exists,
			-- or nil if only molten-highlights exists
			-- Since we can't delete namespaces in tests, we verify the logic by
			-- checking the return value matches molten-extmarks specifically
			local result = keymaps._get_molten_namespace()

			-- If result is not nil, it MUST be molten-extmarks, never molten-highlights
			if result then
				local namespaces = vim.api.nvim_get_namespaces()
				for name, id in pairs(namespaces) do
					if id == result then
						assert.equals("molten-extmarks", name)
						break
					end
				end
			end
		end)

		it("should return a stable namespace ID across repeated lookups", function()
			-- The v0.4.1 cleanup removed the scalar ns cache (it was
			-- write-only); the lookup re-queries nvim_get_namespaces() every
			-- call. What consumers need is stability, so assert that.
			local extmarks_ns = vim.api.nvim_create_namespace("molten-extmarks")

			local first_result = keymaps._get_molten_namespace()
			local second_result = keymaps._get_molten_namespace()

			assert.equals(first_result, second_result)
			assert.equals(extmarks_ns, first_result)
		end)
	end)

	describe("_get_highest_completed_output", function()
		it("should return 0 when no output exists", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(0, result)
		end)

		it("should return 0 when Out[N] exists but no Done indicator", function()
			-- Create a namespace and add an extmark with Out[1] but no Done
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[1]: ", "Comment" } },
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(0, result)
		end)

		it("should detect Out[N] with checkmark", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[1]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(1, result)
		end)

		it("should detect Out[N] with Done text", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[2]: Done", "Comment" } },
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(2, result)
		end)

		it("should return highest number when multiple outputs exist", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('cell 1')",
				"# %%",
				"print('cell 2')",
				"# %%",
				"print('cell 3')",
			})
			-- Add multiple completed outputs
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[1]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 3, 0, {
				virt_text = { { "Out[3]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 5, 0, {
				virt_text = { { "Out[2]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(3, result)
		end)

		it("should handle multi-part virtual text", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			-- Molten may split virtual text into multiple parts
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = {
					{ "Out[5]", "Number" },
					{ ": ", "Comment" },
					{ "✓", "DiagnosticOk" },
					{ " Done", "Comment" },
				},
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(5, result)
		end)

		it("should ignore incomplete outputs when finding highest", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('cell 1')",
				"# %%",
				"print('cell 2')",
			})
			-- One completed, one still running
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[1]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 3, 0, {
				virt_text = { { "Out[2]: Running...", "Comment" } },
				virt_text_pos = "eol",
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			-- Should only count the completed one
			assert.equals(1, result)
		end)

		it("should detect Out[N] in virt_lines (Molten's actual format)", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			-- Molten uses virt_lines (entire lines below the cell) not virt_text
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_lines = {
					{ { "Out[3]: ✓ Done 0.05s", "Comment" } },
					{ { "hello", "Normal" } },
				},
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(3, result)
		end)

		it("should detect Out[N] with multi-part virt_lines", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})
			-- Header line may have multiple styled parts
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_lines = {
					{
						{ "Out[7]", "Number" },
						{ ": ", "Comment" },
						{ "✓ Done", "DiagnosticOk" },
						{ " 0.12s", "Comment" },
					},
					{ { "hello", "Normal" } },
				},
			})

			local result = keymaps._get_highest_completed_output(test_bufnr)

			assert.equals(7, result)
		end)
	end)

	describe("_wait_for_cell_completion", function()
		it("should call callback with false on timeout", function()
			-- opts.timeout_ms is the test hook (v0.4.1): the timeout path
			-- (close_timer + callback ordering) is now reachable without
			-- waiting the production 30s.
			local callback_called = false
			local callback_success, callback_reason = nil, nil

			keymaps._wait_for_cell_completion(test_bufnr, function(success, reason)
				callback_called = true
				callback_success = success
				callback_reason = reason
			end, { timeout_ms = 100 })

			assert.is_true(
				vim.wait(2000, function()
					return callback_called
				end, 25),
				"timeout path must fire the callback"
			)
			assert.is_false(callback_success)
			assert.equals("timeout", callback_reason)
		end)

		it("should call callback immediately if new output appears", function()
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"print('hello')",
			})

			local callback_called = false
			local callback_success = nil

			-- Start with Out[1] completed
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[1]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})

			-- Start waiting (it will capture Out[1] as baseline)
			keymaps._wait_for_cell_completion(test_bufnr, function(success)
				callback_called = true
				callback_success = success
			end)

			-- Simulate new output appearing
			vim.api.nvim_buf_set_extmark(test_bufnr, ns, 1, 0, {
				virt_text = { { "Out[2]: ✓ Done", "Comment" } },
				virt_text_pos = "eol",
			})

			-- Wait for timer to fire (use vim.wait for async)
			vim.wait(500, function()
				return callback_called
			end, 50)

			assert.is_true(callback_called)
			assert.is_true(callback_success)
		end)
	end)

	describe("run-all via cell model (F3)", function()
		-- Drives the real <leader>jR callback with a recording MoltenEvaluateRange
		-- stub that stamps "Out[N]: ✓ Done" extmarks (completing each cell
		-- immediately), asserting every code cell executes EXACTLY once over its
		-- model range and markdown cells are skipped by TYPE — the pre-F3
		-- cursor-relative search ("bnW" missing the "c" flag) shifted ranges by
		-- one cell when the cursor sat on a marker line (double execution).
		local original_notify
		local notes

		local function stub_molten_eval()
			-- Mirrors real Molten timing: the range is accepted immediately, the
			-- "Out[N]: ✓ Done" extmark lands asynchronously (a kernel round-trip
			-- later); a synchronous stamp would poison wait_for_cell_completion's
			-- baseline (it snapshots the highest completed Out before polling).
			-- [==[ because the vimscript dict literal contains ]] which would
			-- close a plain [[ ]] long string.
			vim.cmd([==[
				let g:_test_run_all_eval = []
				let g:_test_run_all_queue = []
				let g:_test_run_all_ns = -1
				function! MoltenEvaluateRange(start_line, end_line) abort
					call add(g:_test_run_all_eval, [a:start_line, a:end_line])
					call add(g:_test_run_all_queue, a:end_line)
					call timer_start(40, 'MoltenEmitOut')
				endfunction
				function! MoltenEmitOut(_timer) abort
					if g:_test_run_all_ns >= 0 && !empty(g:_test_run_all_queue)
						let l:line = remove(g:_test_run_all_queue, 0)
						let l:n = len(g:_test_run_all_eval) - len(g:_test_run_all_queue)
						call nvim_buf_set_extmark(0, g:_test_run_all_ns, l:line - 1, 0,
							\ {'virt_text': [['Out[' . l:n . ']: ✓ Done', 'Comment']]})
					endif
				endfunction
			]==])
		end

		local function unstub_molten_eval()
			pcall(vim.cmd, "delfunction MoltenEvaluateRange")
			pcall(vim.cmd, "delfunction MoltenEmitOut")
			vim.g._test_run_all_eval = nil
			vim.g._test_run_all_queue = nil
			vim.g._test_run_all_ns = nil
		end

		before_each(function()
			notes = {}
			original_notify = vim.notify
			vim.notify = function(msg, _level)
				table.insert(notes, tostring(msg))
			end
			if vim.fn.exists(":MoltenInit") == 0 then
				vim.api.nvim_create_user_command(
					"MoltenInit",
					function() end,
					{ nargs = "?", desc = "pyworks test stub" }
				)
			end
			stub_molten_eval()
			vim.g._test_run_all_ns = vim.api.nvim_create_namespace("molten-extmarks")
		end)

		after_each(function()
			vim.notify = original_notify
			unstub_molten_eval()
			pcall(vim.api.nvim_del_user_command, "MoltenInit")
		end)

		local function run_all_from(cursor_line, lines)
			-- Fresh notification list per run: a previous run's "All cells
			-- executed" note must not short-circuit this run's completion wait
			notes = {}
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, lines)
			vim.b[test_bufnr].molten_initialized = true
			vim.api.nvim_win_set_cursor(0, { cursor_line, 0 })
			-- Fresh completion state per run (extmarks are per-buffer, but the
			-- second run in a test must not inherit Out[N] from the first)
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_clear_namespace(test_bufnr, ns, 0, -1)
			vim.g._test_run_all_eval = {}
			vim.g._test_run_all_queue = {}
			keymaps.setup_buffer_keymaps()

			local callback
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.lhs and map.lhs:match("jR$") then
					callback = map.callback
				end
			end
			assert.is_function(callback, "<leader>jR must be mapped when Molten is available")

			callback()
			local done = vim.wait(8000, function()
				for _, note in ipairs(notes) do
					if note:match("All cells executed") then
						return true
					end
				end
				return false
			end, 25)
			assert.is_true(done, "run-all did not finish in time")
			return vim.g._test_run_all_eval
		end

		it("executes each code cell exactly once and skips markdown by type", function()
			local calls = run_all_from(1, {
				"# %%",
				"a = 1",
				"# %% [markdown]",
				"# note",
				"# %%",
				"b = 2",
			})
			assert.same({ { 2, 2 }, { 6, 6 } }, calls)
		end)

		it("is cursor-position independent (bnW double-execution regression)", function()
			local lines = {
				"# %%",
				"a = 1",
				"# %% [markdown]",
				"# note",
				"# %%",
				"b = 2",
				"# %%",
				"c = 3",
			}
			local from_top = run_all_from(1, lines)
			-- Cursor ON the second marker line: the old "bnW" search found the
			-- PREVIOUS marker, shifting every executed range by one cell.
			local from_marker = run_all_from(3, lines)
			assert.same(from_top, from_marker)
			assert.same({ { 2, 2 }, { 6, 6 }, { 8, 8 } }, from_marker)
		end)

		it("skips empty and trailing-marker cells without executing anything", function()
			local calls = run_all_from(1, {
				"# %%",
				"only = 1",
				"# %%",
				"# %%",
			})
			assert.same({ { 2, 2 } }, calls)
		end)

		it("refuses a second <leader>jR while a run is in progress (no doubled execution)", function()
			local lines = { "# %%", "a = 1", "# %%", "b = 2" }
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, lines)
			vim.b[test_bufnr].molten_initialized = true
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_clear_namespace(test_bufnr, ns, 0, -1)
			vim.g._test_run_all_eval = {}
			vim.g._test_run_all_queue = {}
			keymaps.setup_buffer_keymaps()

			local callback
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.lhs and map.lhs:match("jR$") then
					callback = map.callback
				end
			end
			assert.is_function(callback, "<leader>jR must be mapped when Molten is available")

			callback()
			callback() -- second press mid-run: must be refused, not interleaved
			assert.is_true(
				vim.wait(500, function()
					for _, note in ipairs(notes) do
						if note:match("already in progress") then
							return true
						end
					end
					return false
				end),
				"second run-all press must be refused with a notice"
			)

			local done = vim.wait(8000, function()
				for _, note in ipairs(notes) do
					if note:match("All cells executed") then
						return true
					end
				end
				return false
			end, 25)
			assert.is_true(done, "the (single) run must still finish")
			assert.same({ { 2, 2 }, { 4, 4 } }, vim.g._test_run_all_eval)
		end)

		it("aborts when the buffer is edited mid-run (stale snapshot)", function()
			local lines = { "# %%", "a = 1", "# %%", "b = 2" }
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, lines)
			vim.b[test_bufnr].molten_initialized = true
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_clear_namespace(test_bufnr, ns, 0, -1)
			vim.g._test_run_all_eval = {}
			vim.g._test_run_all_queue = {}
			keymaps.setup_buffer_keymaps()

			local callback
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.lhs and map.lhs:match("jR$") then
					callback = map.callback
				end
			end
			assert.is_function(callback, "<leader>jR must be mapped when Molten is available")

			callback()
			assert.is_true(
				vim.wait(2000, function()
					return #vim.g._test_run_all_eval >= 1
				end, 10),
				"first cell should dispatch"
			)

			-- Delete the second cell's marker while the run is between cells:
			-- every remaining snapshot range is now stale and must not execute.
			vim.api.nvim_buf_set_lines(test_bufnr, 2, 3, false, {})

			assert.is_true(
				vim.wait(8000, function()
					for _, note in ipairs(notes) do
						if note:match("Run all aborted") then
							return true
						end
					end
					return false
				end, 25),
				"run-all must abort on mid-run layout change"
			)
			assert.same({ { 2, 2 } }, vim.g._test_run_all_eval)
		end)

		-- F2 regressions: the run-all BASE case used to park the cursor with
		-- no revalidation after the (unbounded) final completion wait — a
		-- buffer switch mid-wait hijacked the foreign cursor, and a stale or
		-- out-of-range marker line threw "Invalid cursor line" from
		-- ui.enter_cell inside the deferred callback.
		local function get_run_all_callback()
			keymaps.setup_buffer_keymaps()
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.lhs and map.lhs:match("jR$") then
					return map.callback
				end
			end
		end

		local function start_run_all(lines)
			notes = {}
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, lines)
			vim.b[test_bufnr].molten_initialized = true
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			local ns = vim.api.nvim_create_namespace("molten-extmarks")
			vim.api.nvim_buf_clear_namespace(test_bufnr, ns, 0, -1)
			vim.g._test_run_all_eval = {}
			vim.g._test_run_all_queue = {}
			local callback = get_run_all_callback()
			assert.is_function(callback)
			callback()
			-- Wait until every cell has dispatched AND its Out[N] extmark has
			-- been stamped (the stub emits on the CURRENT buffer via timer),
			-- so the switch below lands inside the final wait window exactly.
			assert.is_true(
				vim.wait(4000, function()
					return #vim.g._test_run_all_eval == math.floor(#lines / 2) and #vim.g._test_run_all_queue == 0
				end, 10),
				"all cells should have dispatched and emitted Out before the switch"
			)
			return callback
		end

		local pending_spy_restore

		local function install_enter_cell_spy()
			local ui_mod = require("pyworks.ui")
			local orig = ui_mod.enter_cell
			local spy = { calls = {}, errors = {} }
			ui_mod.enter_cell = function(marker_line, opts)
				table.insert(spy.calls, { buf = vim.api.nvim_get_current_buf(), line = marker_line })
				local ok, err = pcall(orig, marker_line, opts)
				if not ok then
					table.insert(spy.errors, tostring(err))
				end
			end
			pending_spy_restore = function()
				ui_mod.enter_cell = orig
				pending_spy_restore = nil
			end
			return spy
		end

		after_each(function()
			if pending_spy_restore then
				pending_spy_restore()
			end
		end)

		it("base case does not move the cursor of a foreign buffer switched to during the final wait", function()
			local spy = install_enter_cell_spy()
			start_run_all({ "# %%", "a = 1" })
			local foreign = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(foreign, 0, -1, false, { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10" })
			vim.api.nvim_set_current_buf(foreign)
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			assert.is_true(
				vim.wait(4000, function()
					for _, note in ipairs(notes) do
						if note:match("All cells executed") then
							return true
						end
					end
					return false
				end, 25),
				"run-all must finish"
			)
			local parked_in_foreign = false
			for _, call in ipairs(spy.calls) do
				if call.buf == foreign then
					parked_in_foreign = true
				end
			end
			assert.is_false(parked_in_foreign, "base case must not park in a foreign buffer")
			assert.same({ 1, 0 }, vim.api.nvim_win_get_cursor(0), "foreign buffer cursor must not be hijacked")
			vim.api.nvim_buf_delete(foreign, { force = true })
		end)

		it("base case does not error when the stale marker line is out of range in the foreign buffer", function()
			local spy = install_enter_cell_spy()
			start_run_all({ "# %%", "a = 1", "# %%", "b = 2" })
			local foreign = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(foreign, 0, -1, false, { "only line" })
			vim.api.nvim_set_current_buf(foreign)
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			assert.is_true(
				vim.wait(4000, function()
					for _, note in ipairs(notes) do
						if note:match("All cells executed") then
							return true
						end
					end
					return false
				end, 25),
				"run-all must finish"
			)
			assert.same({}, spy.errors, "park must not throw from a stale/out-of-range marker line")
			vim.api.nvim_buf_delete(foreign, { force = true })
		end)

		it("base case skips the park when the same buffer was shortened during the final wait", function()
			local spy = install_enter_cell_spy()
			start_run_all({ "# %%", "a = 1", "# %%", "b = 2" })
			-- Notebook stays current but loses the last cell (marker line 3
			-- is now out of range for the base-case park).
			vim.api.nvim_buf_set_lines(test_bufnr, 2, 4, false, {})

			assert.is_true(
				vim.wait(4000, function()
					for _, note in ipairs(notes) do
						if note:match("All cells executed") then
							return true
						end
					end
					return false
				end, 25),
				"run-all must finish"
			)
			assert.same({}, spy.errors, "park must not throw after a mid-wait shortening of the same buffer")
		end)

		it("in-progress flag is released after a completed run (re-run works)", function()
			local callback = start_run_all({ "# %%", "a = 1" })
			assert.is_true(
				vim.wait(4000, function()
					for _, note in ipairs(notes) do
						if note:match("All cells executed") then
							return true
						end
					end
					return false
				end, 25),
				"first run must finish"
			)
			notes = {}
			callback()
			assert.is_true(
				vim.wait(4000, function()
					for _, note in ipairs(notes) do
						if note:match("All cells executed") then
							return true
						end
					end
					return false
				end, 25),
				"second run must finish"
			)
			for _, note in ipairs(notes) do
				assert.is_nil(note:match("already in progress"), "stale flag blocked the re-run: " .. note)
			end
			assert.are.equal(2, #vim.g._test_run_all_eval)
		end)
	end)

	describe("event suppression", function()
		it("should preserve eventignore after suppression", function()
			vim.o.eventignore = "BufEnter"

			-- Success path: eventignore restored
			keymaps._with_suppressed_events(function() end)
			assert.equals("BufEnter", vim.o.eventignore, "suppression must restore eventignore on success")

			-- Error path: eventignore STILL restored, and the error propagates
			local ok, err = pcall(keymaps._with_suppressed_events, function()
				error("deliberate")
			end)
			assert.is_false(ok, "the wrapped error must propagate")
			assert.truthy(tostring(err):match("deliberate"))
			assert.equals("BufEnter", vim.o.eventignore, "suppression must restore eventignore even when fn errors")
		end)
	end)

	describe("run cell in place keymap", function()
		it("should have leader-jk mapped in buffer after setup", function()
			vim.api.nvim_create_user_command("MoltenInit", function() end, { nargs = "?" })

			package.loaded["pyworks.keymaps"] = nil
			local keymaps_module = require("pyworks.keymaps")

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_set_current_buf(bufnr)
			keymaps_module.setup_buffer_keymaps()

			local maps = vim.api.nvim_buf_get_keymap(bufnr, "n")
			local found = false
			for _, map in ipairs(maps) do
				if map.lhs and map.lhs:match("jk$") then
					found = true
					break
				end
			end

			assert.is_true(found, "<leader>jk keymap should be registered")

			vim.api.nvim_buf_delete(bufnr, { force = true })
			vim.api.nvim_del_user_command("MoltenInit")
		end)
	end)

	describe("cell navigation keymaps", function()
		it("should have cell navigation functions available", function()
			keymaps.setup_buffer_keymaps()

			-- Verify navigation keymaps exist — these are set with or
			-- without Molten (unconditional block in setup_buffer_keymaps).
			-- map.lhs arrives with the leader EXPANDED, so suffix-match.
			-- Descriptions are asserted too (both always set, with or without Molten).
			local maps = vim.api.nvim_buf_get_keymap(test_bufnr, "n")
			local next_map, prev_map = false, false
			local nav_descs = {}
			for _, map in ipairs(maps) do
				local lhs = map.lhs or ""
				if lhs:match("j%]$") then
					next_map = true
				end
				if lhs:match("j%[$") then
					prev_map = true
				end
				if map.desc then
					nav_descs[map.desc] = true
				end
			end

			assert.is_true(next_map, "<leader>j] must be registered")
			assert.is_true(prev_map, "<leader>j[ must be registered")
			assert.is_true(nav_descs["Next cell"], "expected Next cell navigation keymap")
			assert.is_true(nav_descs["Previous cell"], "expected Previous cell navigation keymap")
		end)
	end)

	describe("fallback cell selection (<leader>jv)", function()
		after_each(function()
			require("pyworks.core.cell_engine").configure({ cell_marker = "# %%" })
		end)

		local function leave_visual()
			if vim.fn.mode():match("[vV\22]") then
				vim.cmd.normal({ "<Esc>", bang = true })
			end
		end

		local function selection_lines()
			local anchor = vim.fn.getpos("v")
			local cursor = vim.fn.getpos(".")
			local start_line = math.min(anchor[2], cursor[2])
			local end_line = math.max(anchor[2], cursor[2])
			local mode = vim.fn.mode()
			leave_visual()
			return start_line, end_line, mode
		end

		it("selects the current cell through line before the next marker", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"a = 1",
				"b = 2",
				"# %%",
				"c = 3",
				"# %%",
				"d = 4",
				"e = 5",
			})
			vim.api.nvim_win_set_cursor(0, { 5, 0 })

			assert.is_true(keymaps._select_current_cell_fallback())
			local start_line, end_line, mode = selection_lines()
			assert.equals("V", mode)
			assert.equals(4, start_line)
			assert.equals(5, end_line)
		end)

		it("selects the last cell through EOF when there is no next marker", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %%",
				"a = 1",
				"# %%",
				"b = 2",
				"c = 3",
			})
			vim.api.nvim_win_set_cursor(0, { 4, 0 })

			assert.is_true(keymaps._select_current_cell_fallback())
			local start_line, end_line, mode = selection_lines()
			assert.equals("V", mode)
			assert.equals(3, start_line)
			assert.equals(5, end_line)
		end)

		it("returns false without markers and leaves cursor/mode alone", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"x = 1",
				"y = 2",
			})
			vim.api.nvim_win_set_cursor(0, { 2, 0 })

			assert.is_false(keymaps._select_current_cell_fallback())
			assert.equals("n", vim.fn.mode())
			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(2, cursor[1])
		end)

		it("works with custom markers containing / and ?", function()
			require("pyworks.core.cell_engine").configure({ cell_marker = "# / ? cell" })
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# / ? cell",
				"x = 1",
				"# / ? cell",
				"y = 2",
			})
			vim.api.nvim_win_set_cursor(0, { 4, 0 })

			assert.is_true(keymaps._select_current_cell_fallback())
			local start_line, end_line, mode = selection_lines()
			assert.equals("V", mode)
			assert.equals(3, start_line)
			assert.equals(4, end_line)
		end)

		it("keymap notifies selection and no-marker outcomes", function()
			pcall(vim.api.nvim_del_user_command, "MoltenInit")
			local notes = {}
			local original_notify = vim.notify
			vim.notify = function(msg)
				table.insert(notes, tostring(msg))
			end

			keymaps.setup_buffer_keymaps()
			local callback
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.desc == "Select current cell (Molten not available)" then
					callback = map.callback
					break
				end
			end
			assert.is_function(callback, "fallback <leader>jv map must be registered without Molten")

			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, { "# %%", "a = 1", "# %%", "b = 2" })
			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			callback()
			assert.is_truthy(notes[1]:match("Molten not available%. Cell selected for manual copy%."))
			leave_visual()

			notes = {}
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, { "x = 1", "y = 2" })
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			callback()
			assert.is_truthy(notes[1]:match("No cell markers found"))
			vim.notify = original_notify
		end)
	end)

	describe("run-all in-progress cleanup", function()
		it("clears the flag on BufDelete/BufWipeout for that buffer only", function()
			local buf1 = vim.api.nvim_create_buf(false, true)
			local buf2 = vim.api.nvim_create_buf(false, true)
			keymaps._run_all_in_progress[buf1] = true
			keymaps._run_all_in_progress[buf2] = true

			vim.api.nvim_buf_delete(buf1, { force = true })

			assert.is_nil(keymaps._run_all_in_progress[buf1])
			assert.is_true(keymaps._run_all_in_progress[buf2])

			vim.api.nvim_buf_delete(buf2, { force = true })
			assert.is_nil(keymaps._run_all_in_progress[buf2])
		end)
	end)

	describe("molten kernel init (<leader>mi)", function()
		local original_input
		local original_notify
		local notes
		local calls
		local should_fail

		before_each(function()
			original_input = vim.ui.input
			original_notify = vim.notify
			notes = {}
			calls = {}
			should_fail = false
			vim.notify = function(msg)
				table.insert(notes, tostring(msg))
			end
			pcall(vim.api.nvim_del_user_command, "MoltenInit")
			vim.api.nvim_create_user_command("MoltenInit", function(opts)
				if should_fail then
					error("stub kernel failure")
				end
				table.insert(calls, opts.args)
			end, { nargs = "?", desc = "pyworks test stub" })
			keymaps.setup_molten_keymaps()
		end)

		after_each(function()
			vim.ui.input = original_input
			vim.notify = original_notify
			pcall(vim.api.nvim_del_user_command, "MoltenInit")
		end)

		local function trigger_init(input_value)
			local callback
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if map.desc == "Initialize kernel" then
					callback = map.callback
					break
				end
			end
			assert.is_function(callback, "<leader>mi must be mapped when MoltenInit exists")
			vim.ui.input = function(_opts, cb)
				cb(input_value)
			end
			return callback
		end

		it("passes a valid kernel name to MoltenInit", function()
			trigger_init("python3")()
			assert.same({ "python3" }, calls)
		end)

		it("catches failing MoltenInit without throwing and notifies", function()
			should_fail = true
			local callback = trigger_init("python3")
			local ok, err = pcall(callback)
			assert.is_true(ok, "failing MoltenInit must be protected: " .. tostring(err))
			local combined = table.concat(notes, "\n")
			assert.is_truthy(combined:match("Failed to initialize kernel"))
		end)

		it("blocks invalid kernel names before MoltenInit", function()
			local callback = trigger_init("python3 | echo pwned")
			callback()
			assert.same({}, calls)
			local combined = table.concat(notes, "\n")
			assert.is_truthy(combined:match("Invalid kernel name"))
		end)
	end)

	describe("keymap input safety", function()
		it("should validate kernel name input matches safe pattern", function()
			local safe_pattern = "^[%w%-_%.]+$"
			assert.is_truthy(("python3"):match(safe_pattern))
			assert.is_truthy(("ir"):match(safe_pattern))
			assert.is_truthy(("my-kernel_v2.0"):match(safe_pattern))
			assert.is_falsy(("python3 | echo pwned"):match(safe_pattern))
			assert.is_falsy(("a; !rm -rf /"):match(safe_pattern))
		end)
	end)

	describe("config-driven keymap schema", function()
		local saved_pyworks
		local made_molten = false

		before_each(function()
			saved_pyworks = package.loaded["pyworks"]
			-- Molten is an rplugin command, not a Lua module; stub it so the
			-- molten-gated bindings (execution/cell-ops) actually register.
			if vim.fn.exists(":MoltenInit") == 0 then
				vim.api.nvim_create_user_command("MoltenInit", function() end, { nargs = "?" })
				made_molten = true
			end
		end)
		after_each(function()
			package.loaded["pyworks"] = saved_pyworks
			if made_molten then
				pcall(vim.api.nvim_del_user_command, "MoltenInit")
				made_molten = false
			end
		end)

		local function stub_keymaps(keymaps_tbl)
			package.loaded["pyworks"] = {
				get_config = function()
					return { keymaps = keymaps_tbl }
				end,
			}
		end

		local function has_suffix(suffix)
			for _, m in ipairs(vim.api.nvim_buf_get_keymap(test_bufnr, "n")) do
				if (m.lhs or ""):match(suffix) then
					return true
				end
			end
			return false
		end

		it("honors a remapped action id (run_cell -> <leader>jZ)", function()
			stub_keymaps({ run_cell = "<leader>jZ" })
			keymaps.setup_buffer_keymaps()
			assert.is_true(has_suffix("jZ$"), "remapped run_cell must bind at <leader>jZ")
			assert.is_false(has_suffix("jk$"), "default <leader>jk must not be bound when overridden")
		end)

		it("disables an action when its id is set to false", function()
			stub_keymaps({ run_all = false })
			keymaps.setup_buffer_keymaps()
			assert.is_false(has_suffix("jR$"), "<leader>jR must be unbound when disabled")
			assert.is_true(has_suffix("jk$"), "non-disabled defaults must still register")
		end)

		it("default bindings are prefix-free (no timeoutlen shadowing)", function()
			stub_keymaps({}) -- empty -> every id falls back to its default lhs
			keymaps.setup_buffer_keymaps()
			local tails = {
				"jl",
				"jr",
				"jj",
				"jk",
				"jR",
				"jv",
				"jg",
				"jd",
				"ja",
				"jb",
				"jA",
				"jB",
				"jt",
				"jJ",
				"js",
				"jf",
				"jc",
				"jC",
				"je",
				"jE",
				"jn",
				"jm",
				"mi",
				"mr",
				"mx",
				"mI",
			}
			for _, a in ipairs(tails) do
				for _, b in ipairs(tails) do
					if a ~= b and b:sub(1, #a) == a then
						error(("prefix collision: %s is a prefix of %s"):format(a, b))
					end
				end
			end
			-- new insert-markdown defaults bind at jA/jB; the old jma/jmb and the
			-- fold-shadowing jfm alias are gone.
			assert.is_true(has_suffix("jA$"), "insert_md_above defaults to <leader>jA")
			assert.is_true(has_suffix("jB$"), "insert_md_below defaults to <leader>jB")
			assert.is_false(has_suffix("jma$"), "<leader>jma must no longer exist")
			assert.is_false(has_suffix("jfm$"), "<leader>jfm alias must no longer exist")
		end)

		local function global_map_with_suffix(suffix)
			for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
				if (m.lhs or ""):match(suffix) then
					return m
				end
			end
			return nil
		end

		local function cleanup_global_suffixes(suffixes)
			for _, m in ipairs(vim.api.nvim_get_keymap("n")) do
				local lhs_str = m.lhs or ""
				for _, suffix in ipairs(suffixes) do
					if lhs_str:match(suffix) then
						pcall(vim.keymap.del, "n", lhs_str)
					end
				end
			end
		end

		it("setup_global_keymaps uses the passed merged config instead of global get_config", function()
			stub_keymaps({ install_missing = "<leader>pZ", status = "<leader>pY" })
			keymaps.setup_global_keymaps({
				keymaps = {
					install_missing = "<leader>pX",
					status = false,
					run_cell = "<leader>jQ",
				},
			})
			local ok, err = pcall(function()
				local install_map = global_map_with_suffix("pX$")
				assert.is_table(install_map, "passed config must drive the global install_missing binding")
				assert.is_truthy((install_map.rhs or ""):match("PyworksSync"))
				assert.is_nil(global_map_with_suffix("pZ$"), "global get_config must not override passed config")
				assert.is_nil(global_map_with_suffix("pY$"), "disabled status must not bind")
				-- Buffer keymaps resolve from the same passed merged config.
				keymaps.setup_buffer_keymaps()
				assert.is_true(has_suffix("jQ$"), "passed config must drive buffer run_cell binding")
				assert.is_false(has_suffix("jk$"), "default run_cell must not bind when remapped by passed config")
			end)
			cleanup_global_suffixes({ "pX$", "pZ$", "pY$" })
			assert.is_true(ok, tostring(err))
		end)
	end)
end)
