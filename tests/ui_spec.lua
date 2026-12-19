-- Test suite for pyworks.ui module
-- Tests cell highlighting, numbering, and execution tracking

local ui = require("pyworks.ui")

describe("ui", function()
	local test_bufnr
	local saved_background
	local saved_highlights

	local RESTORE_GROUPS = {
		"Comment",
		"DiagnosticError",
		"DiagnosticInfo",
		"DiagnosticOk",
		"DiagnosticWarn",
		"PyworksCellNumberExecuted",
		"PyworksCellNumberUnrun",
		"PyworksCellHeaderOk",
	}
	for _, state in ipairs({
		"idle",
		"queued",
		"running",
		"success",
		"error",
		"timeout",
		"interrupted",
		"stale",
		"partial",
	}) do
		RESTORE_GROUPS[#RESTORE_GROUPS + 1] = ui.STATE_HIGHLIGHTS[state]
	end

	before_each(function()
		-- Create a fresh test buffer before each test
		test_bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(test_bufnr)
		-- Reset executed cells tracking
		ui.executed_cells = {}
		saved_background = vim.o.background
		saved_highlights = {}
		for _, name in ipairs(RESTORE_GROUPS) do
			saved_highlights[name] = vim.deepcopy(vim.api.nvim_get_hl(0, { name = name, link = true }))
		end
	end)

	after_each(function()
		-- Clean up test buffer
		if vim.api.nvim_buf_is_valid(test_bufnr) then
			vim.api.nvim_buf_delete(test_bufnr, { force = true })
		end
		-- Restore background (F34: light-mode tests used to pollute later tests)
		-- then restore every highlight group these tests may have mutated.
		vim.o.background = saved_background
		for _, name in ipairs(RESTORE_GROUPS) do
			vim.api.nvim_set_hl(0, name, saved_highlights[name] or {})
		end
		ui.executed_cells = {}
	end)

	local function with_pyworks_config(cfg, fn)
		local saved = package.loaded["pyworks"]
		package.loaded["pyworks"] = {
			get_config = function()
				return cfg
			end,
		}
		local ok, err = pcall(fn)
		package.loaded["pyworks"] = saved
		assert.is_true(ok, tostring(err))
	end

	describe("setup_cell_highlights", function()
		it("should create highlight groups for dark mode", function()
			vim.o.background = "dark"
			ui.setup_cell_highlights()

			local unrun_hl = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun" })
			local executed_hl = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted" })
			local idle_canonical = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
			local success_canonical = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })

			assert.is_not_nil(unrun_hl.fg)
			assert.is_not_nil(executed_hl.fg)
			assert.is_true(unrun_hl.bold)
			assert.is_true(executed_hl.bold)
			assert.is_true(idle_canonical.bold)
			assert.is_true(success_canonical.bold)
		end)

		it("should create highlight groups for light mode", function()
			vim.o.background = "light"
			ui.setup_cell_highlights()

			local unrun_hl = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun" })
			local executed_hl = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted" })
			local idle_canonical = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
			local success_canonical = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })

			assert.is_not_nil(unrun_hl.fg)
			assert.is_not_nil(executed_hl.fg)
			assert.is_true(unrun_hl.bold)
			assert.is_true(executed_hl.bold)
			assert.is_true(idle_canonical.bold)
			assert.is_true(success_canonical.bold)
		end)

		it("defines every canonical PyworksCellHeader<State> group and legacy aliases", function()
			with_pyworks_config({ ui = { cell_header = { bold = true, colors = {} } } }, function()
				vim.o.background = "dark"
				ui.setup_cell_highlights()
				for _, state in ipairs({
					"idle",
					"queued",
					"running",
					"success",
					"error",
					"timeout",
					"interrupted",
					"stale",
					"partial",
				}) do
					local group = ui.STATE_HIGHLIGHTS[state]
					assert.equals("PyworksCellHeader" .. state:sub(1, 1):upper() .. state:sub(2), group)
					local attrs = vim.api.nvim_get_hl(0, { name = group, link = false })
					assert.is_true(next(attrs) ~= nil, group .. " must be defined")
					assert.is_true(attrs.bold == true, group .. " should be bold by default")
				end
				-- Legacy aliases are attribute copies of Idle/Success.
				local idle = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				local unrun = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun", link = false })
				local executed = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted", link = false })
				assert.equals(idle.fg, unrun.fg)
				assert.equals(success.fg, executed.fg)
				assert.is_true(unrun.bold)
				assert.is_true(executed.bold)
			end)
		end)

		it("resolves default colors from colorscheme Diagnostic*/Comment groups", function()
			local target_fg = 0x00aaff
			vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = target_fg })
			with_pyworks_config({ ui = { cell_header = { bold = true, colors = {} } } }, function()
				ui.setup_cell_highlights()
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				assert.equals(target_fg, success.fg)
				assert.is_true(success.bold)
			end)
		end)

		it("allows hex, attribute-table and link overrides from merged config", function()
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = false,
						colors = {
							idle = "#112233",
							error = { fg = "#ff0000", italic = true },
							success = { link = "DiagnosticInfo" },
						},
					},
				},
			}, function()
				ui.setup_cell_highlights()
				local idle = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
				assert.equals(0x112233, idle.fg)
				assert.is_falsy(idle.bold)
				local err = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderError", link = false })
				assert.equals(0xff0000, err.fg)
				assert.is_true(err.italic)
				assert.is_falsy(err.bold)
				local success_raw = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = true })
				assert.equals("DiagnosticInfo", success_raw.link)
				-- Legacy alias copies the configured idle attrs.
				local unrun = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun", link = false })
				assert.equals(0x112233, unrun.fg)
			end)
		end)

		it("falls back to legacy background-dependent hex when default target groups are undefined", function()
			local targets = { "Comment", "DiagnosticOk", "DiagnosticError", "DiagnosticInfo", "DiagnosticWarn" }
			local saved = {}
			for _, name in ipairs(targets) do
				saved[name] = vim.api.nvim_get_hl(0, { name = name, link = true })
			end
			local function empty_targets()
				for _, name in ipairs(targets) do
					vim.api.nvim_set_hl(0, name, {})
				end
			end
			local ok, err = pcall(function()
				with_pyworks_config({ ui = { cell_header = { bold = true, colors = {} } } }, function()
					-- Changing 'background' reloads default highlight groups, so
					-- clear the targets after each background switch.
					vim.o.background = "dark"
					empty_targets()
					ui.setup_cell_highlights()
					local idle_dark = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
					local success_dark = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
					local error_dark = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderError", link = false })
					assert.equals(0xff0000, idle_dark.fg)
					assert.equals(0x00aa00, success_dark.fg)
					assert.equals(0xff0000, error_dark.fg, "error shares the legacy unrun fallback per proposal §4.1")
					vim.o.background = "light"
					empty_targets()
					ui.setup_cell_highlights()
					local idle_light = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
					local success_light = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
					local error_light = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderError", link = false })
					assert.equals(0x2222dd, idle_light.fg)
					assert.equals(0x121704, success_light.fg)
					assert.equals(0x2222dd, error_light.fg)
				end)
			end)
			for name, def in pairs(saved) do
				vim.api.nvim_set_hl(0, name, def)
			end
			assert.is_true(ok, tostring(err))
		end)

		it("re-applies configured highlights on ColorScheme and owns OptionSet background", function()
			local cfg = { ui = { cell_header = { bold = true, colors = { success = "#010203" } } } }
			with_pyworks_config(cfg, function()
				ui.setup_cell_highlights()
				assert.equals(0x010203, vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess" }).fg)
				cfg.ui.cell_header.colors.success = "#040506"
				vim.cmd("doautocmd ColorScheme")
				assert.equals(0x040506, vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess" }).fg)
			end)
			local has_color, has_option, desc_ok = false, false, true
			for _, au in ipairs(vim.api.nvim_get_autocmds({ group = "PyworksCellHighlights" })) do
				if au.event == "ColorScheme" then
					has_color = true
				elseif au.event == "OptionSet" then
					has_option = true
				end
				if type(au.desc) ~= "string" or au.desc == "" then
					desc_ok = false
				end
			end
			assert.is_true(has_color)
			assert.is_true(has_option)
			assert.is_true(desc_ok)
		end)

		it("merges attribute-table overrides onto defaults so boolean-only overrides keep fg", function()
			local ok_fg, err_fg = 0x00aaff, 0xff8800
			vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = ok_fg })
			vim.api.nvim_set_hl(0, "DiagnosticError", { fg = err_fg })
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = true,
						colors = {
							success = { bold = false },
							error = { italic = true },
						},
					},
				},
			}, function()
				ui.setup_cell_highlights()
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				assert.equals(ok_fg, success.fg, "boolean-only override must preserve default fg")
				assert.is_falsy(success.bold)
				local err = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderError", link = false })
				assert.equals(err_fg, err.fg, "attr-table override must preserve default fg")
				assert.is_true(err.italic)
				assert.is_true(err.bold)
			end)
		end)

		it("ignores invalid live config values so public reapply cannot produce bogus colors", function()
			local ok_fg = 0x00aaff
			vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = ok_fg })
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = true,
						colors = {
							idle = "not-a-color",
							queued = "#12345",
							running = { fg = "bogus", bg = "#abcdef", bold = "yes" },
							success = { fg = "#zzzzzz" },
							error = 12345,
							timeout = { fg = 0x00ff00, bg = "not-a-color" },
							stale = { link = 123 },
						},
					},
				},
			}, function()
				local ok_call, err = pcall(ui.setup_cell_highlights)
				assert.is_true(ok_call, tostring(err))
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				assert.equals(ok_fg, success.fg, "invalid hex falls back to default target instead of numeric garbage")
				local running = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderRunning", link = false })
				assert.equals(0xabcdef, running.bg)
				assert.is_true(running.bold, "invalid boolean ignored; global bold applies")
				local timeout = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderTimeout", link = false })
				assert.equals(0x00ff00, timeout.fg)
				assert.is_nil(timeout.bg, "invalid bg override ignored")
			end)
		end)

		it(
			"legacy aliases resolve missing link targets to attribute fallbacks and switch on OptionSet background",
			function()
				local missing_idle = "PyworksMissingIdleTarget"
				local missing_success = "PyworksMissingSuccessTarget"
				vim.api.nvim_set_hl(0, missing_idle, {})
				vim.api.nvim_set_hl(0, missing_success, {})
				with_pyworks_config({
					ui = {
						cell_header = {
							bold = true,
							colors = {
								idle = { link = missing_idle },
								success = { link = missing_success },
							},
						},
					},
				}, function()
					vim.o.background = "dark"
					ui.setup_cell_highlights()
					local unrun_raw = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun", link = true })
					local executed_raw = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted", link = true })
					assert.is_nil(unrun_raw.link, "legacy alias must not remain an unresolved link")
					assert.is_nil(executed_raw.link, "legacy alias must not remain an unresolved link")
					local unrun = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun", link = false })
					local executed = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted", link = false })
					assert.equals(0xff0000, unrun.fg)
					assert.equals(0x00aa00, executed.fg)
					assert.is_true(unrun.bold)
					assert.is_true(executed.bold)

					vim.o.background = "light"
					vim.api.nvim_exec_autocmds("OptionSet", { pattern = "background" })
					local unrun_light = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberUnrun", link = false })
					local executed_light = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted", link = false })
					assert.equals(0x2222dd, unrun_light.fg)
					assert.equals(0x121704, executed_light.fg)
				end)
			end
		)

		it("legacy aliases and PyworksCellHeaderOk are concrete attribute copies even for link overrides", function()
			local info_fg = 0x445566
			vim.api.nvim_set_hl(0, "DiagnosticInfo", { fg = info_fg })
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = true,
						colors = {
							idle = { link = "Comment" },
							success = { link = "DiagnosticInfo" },
						},
					},
				},
			}, function()
				ui.setup_cell_highlights()
				local success_raw = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = true })
				assert.equals("DiagnosticInfo", success_raw.link)
				for _, name in ipairs({
					"PyworksCellNumberUnrun",
					"PyworksCellNumberExecuted",
					"PyworksCellHeaderOk",
				}) do
					local raw = vim.api.nvim_get_hl(0, { name = name, link = true })
					assert.is_nil(raw.link, name .. " must be an attribute copy, not a link")
				end
				local ok_attrs = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderOk", link = false })
				assert.equals(info_fg, ok_attrs.fg)
				local executed = vim.api.nvim_get_hl(0, { name = "PyworksCellNumberExecuted", link = false })
				assert.equals(info_fg, executed.fg)
			end)
		end)

		it("honors per-state bold overrides with both global bold modes", function()
			local ok_fg = 0x00aaff
			vim.api.nvim_set_hl(0, "DiagnosticOk", { fg = ok_fg })
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = false,
						colors = {
							idle = { bold = true },
							success = { fg = "#010203" },
						},
					},
				},
			}, function()
				ui.setup_cell_highlights()
				local idle = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderIdle", link = false })
				assert.is_true(idle.bold)
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				assert.equals(0x010203, success.fg)
				assert.is_falsy(success.bold)
			end)
			with_pyworks_config({
				ui = {
					cell_header = {
						bold = true,
						colors = {
							success = { bold = false },
							error = { bold = true },
						},
					},
				},
			}, function()
				ui.setup_cell_highlights()
				local success = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess", link = false })
				assert.equals(ok_fg, success.fg)
				assert.is_falsy(success.bold)
				local err = vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderError", link = false })
				assert.is_true(err.bold)
			end)
		end)

		it("setup_buffer preserves already-configured highlights", function()
			with_pyworks_config({
				ui = { cell_header = { bold = true, colors = { success = "#0a0b0c" } } },
			}, function()
				ui.setup_cell_highlights()
			end)
			assert.equals(0x0a0b0c, vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess" }).fg)
			ui.setup_buffer({ show_cell_numbers = false })
			assert.equals(0x0a0b0c, vim.api.nvim_get_hl(0, { name = "PyworksCellHeaderSuccess" }).fg)
		end)

		it("cell_header_group maps known states and falls back to idle for unknown", function()
			assert.equals(ui.STATE_HIGHLIGHTS.success, ui.cell_header_group("success"))
			assert.equals(ui.STATE_HIGHLIGHTS.idle, ui.cell_header_group("bogus"))
			assert.has_error(function()
				ui.cell_header_group(123)
			end)
		end)
	end)

	describe("mark_cell_executed", function()
		it("should track executed cells for buffer", function()
			ui.mark_cell_executed(1)
			ui.mark_cell_executed(3)

			assert.is_true(ui.executed_cells[test_bufnr][1])
			assert.is_nil(ui.executed_cells[test_bufnr][2])
			assert.is_true(ui.executed_cells[test_bufnr][3])
		end)

		it("should initialize buffer tracking if not exists", function()
			assert.is_nil(ui.executed_cells[test_bufnr])

			ui.mark_cell_executed(1)

			assert.is_not_nil(ui.executed_cells[test_bufnr])
			assert.is_true(ui.executed_cells[test_bufnr][1])
		end)
	end)

	describe("get_current_cell_number", function()
		it("should return 0 when no cells in buffer", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"print('hello')",
				"x = 1",
			})
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			local cell_num = ui.get_current_cell_number()

			assert.equals(0, cell_num)
		end)

		it("should return correct cell number at cursor position", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('cell 1')",
				"# %% Cell 2",
				"print('cell 2')",
				"# %% Cell 3",
				"print('cell 3')",
			})

			-- Position cursor in cell 1
			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			assert.equals(1, ui.get_current_cell_number())

			-- Position cursor in cell 2
			vim.api.nvim_win_set_cursor(0, { 4, 0 })
			assert.equals(2, ui.get_current_cell_number())

			-- Position cursor in cell 3
			vim.api.nvim_win_set_cursor(0, { 6, 0 })
			assert.equals(3, ui.get_current_cell_number())
		end)

		it("should count cell at cursor line", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"# %% Cell 2",
			})

			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			assert.equals(2, ui.get_current_cell_number())
		end)
	end)

	describe("number_cells", function()
		it("should add virtual text to cell markers", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('hello')",
				"# %% Cell 2",
			})

			ui.number_cells()

			-- Check that extmarks were created in pyworks namespace
			local ns = vim.api.nvim_create_namespace("pyworks_cell_numbers")
			local marks = vim.api.nvim_buf_get_extmarks(test_bufnr, ns, 0, -1, {})

			assert.equals(2, #marks)
		end)

		it("should identify markdown cells", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% [markdown]",
				"# This is markdown",
				"# %% code cell",
			})

			ui.number_cells()

			local ns = vim.api.nvim_create_namespace("pyworks_cell_numbers")
			local marks = vim.api.nvim_buf_get_extmarks(test_bufnr, ns, 0, -1, { details = true })

			assert.equals(2, #marks)
		end)

		it("should not add marks to non-cell lines", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# regular comment",
				"print('hello')",
				"# another comment",
			})

			ui.number_cells()

			local ns = vim.api.nvim_create_namespace("pyworks_cell_numbers")
			local marks = vim.api.nvim_buf_get_extmarks(test_bufnr, ns, 0, -1, {})

			assert.equals(0, #marks)
		end)

		it("labels raw cells and uses O(1) configured header groups without per-cell hl calls", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% [raw]",
				"raw payload",
				"# %%",
				"x = 1",
			})
			ui.mark_cell_executed(2)
			local ns = vim.api.nvim_create_namespace("pyworks_cell_numbers")
			local orig_set = vim.api.nvim_set_hl
			local orig_get = vim.api.nvim_get_hl
			local hl_calls = 0
			vim.api.nvim_set_hl = function(...)
				hl_calls = hl_calls + 1
				return orig_set(...)
			end
			vim.api.nvim_get_hl = function(...)
				hl_calls = hl_calls + 1
				return orig_get(...)
			end
			local ok, err = pcall(ui.number_cells)
			vim.api.nvim_set_hl = orig_set
			vim.api.nvim_get_hl = orig_get
			assert.is_true(ok, tostring(err))
			assert.equals(0, hl_calls, "number_cells must not call nvim_set_hl/nvim_get_hl per cell")
			local marks = vim.api.nvim_buf_get_extmarks(test_bufnr, ns, 0, -1, { details = true })
			local by_row = {}
			for _, mark in ipairs(marks) do
				by_row[mark[2] + 1] = mark
			end
			local raw_chunks = by_row[1][4].virt_text
			assert.equals(" [Cell 1: raw]", raw_chunks[1][1])
			assert.equals("PyworksCellHeaderIdle", raw_chunks[1][2])
			local executed_chunks = by_row[3][4].virt_text
			assert.equals(" [Cell 2: code]", executed_chunks[1][1])
			assert.equals("PyworksCellHeaderSuccess", executed_chunks[1][2])
		end)
	end)

	describe("cell_fold_expr", function()
		it("should return fold level for cell markers", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('hello')",
				"# %% Cell 2",
			})

			-- Cell marker should start a new fold (vim.v.lnum is set by fold system)
			vim.v.lnum = 1
			local fold_level = ui.cell_fold_expr()
			assert.equals(">1", fold_level)

			-- Non-cell line should continue fold
			vim.v.lnum = 2
			fold_level = ui.cell_fold_expr()
			assert.equals("=", fold_level)

			-- Another cell marker
			vim.v.lnum = 3
			fold_level = ui.cell_fold_expr()
			assert.equals(">1", fold_level)
		end)
	end)

	describe("find_first_cell", function()
		it("should return line number of first cell marker", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('hello')",
				"# %% Cell 2",
			})

			local line = ui.find_first_cell()

			assert.equals(1, line)
		end)

		it("should return nil when no cell markers exist", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"print('hello')",
				"x = 1",
			})

			local line = ui.find_first_cell()

			assert.is_nil(line)
		end)

		it("should not move cursor", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"print('hello')",
				"# %% Cell 1",
				"x = 1",
			})
			vim.api.nvim_win_set_cursor(0, { 3, 0 })

			ui.find_first_cell()

			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(3, cursor[1])
		end)

		it("should find cell even if not on first line", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# Header comment",
				"import os",
				"# %% Cell 1",
				"print('hello')",
			})

			local line = ui.find_first_cell()

			assert.equals(3, line)
		end)
	end)

	describe("enter_cell", function()
		it("should position cursor below marker line", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('hello')",
				"# %% Cell 2",
			})

			ui.enter_cell(1)

			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(2, cursor[1])
		end)

		it("should add empty line if marker is at end of file", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
			})

			ui.enter_cell(1)

			local lines = vim.api.nvim_buf_get_lines(test_bufnr, 0, -1, false)
			assert.equals(2, #lines)
			assert.equals("", lines[2])
		end)

		it("append=false parks on the marker instead of editing the buffer", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
			})

			ui.enter_cell(1, { insert_mode = false, append = false })

			local lines = vim.api.nvim_buf_get_lines(test_bufnr, 0, -1, false)
			assert.equals(1, #lines, "buffer must not gain a line")
			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(1, cursor[1])
		end)

		it("append=false clamps a stale out-of-range marker to the last line without editing", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"one",
				"two",
			})
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			local ok = pcall(ui.enter_cell, 99, { insert_mode = false, append = false })
			assert.is_true(ok)

			local lines = vim.api.nvim_buf_get_lines(test_bufnr, 0, -1, false)
			assert.equals(2, #lines, "pure navigation must not mutate the buffer")
			assert.equals(2, vim.api.nvim_win_get_cursor(0)[1], "cursor must land on the last line")
		end)

		it("append=true drops a stale marker's blank line at the end, not at the cursor", function()
			-- gN semantics: vim.fn.append(lnum) with lnum > line_count appends
			-- after the CURRENT line, so an unclamped stale marker would insert
			-- the blank line at the cursor (line 1) instead of the buffer end.
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"one",
				"two",
			})
			vim.api.nvim_win_set_cursor(0, { 1, 0 })

			local ok = pcall(ui.enter_cell, 99, { insert_mode = false, append = true })
			assert.is_true(ok)

			local lines = vim.api.nvim_buf_get_lines(test_bufnr, 0, -1, false)
			assert.equals(3, #lines, "append must add exactly one line")
			assert.equals("one", lines[1], "blank line must not be inserted at the cursor")
			assert.equals("two", lines[2])
			assert.equals("", lines[3], "blank line must land at the end")
			assert.equals(3, vim.api.nvim_win_get_cursor(0)[1], "cursor parks below the appended line")
		end)
	end)

	describe("enter_first_cell", function()
		it("should position cursor below first cell marker", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"# %% Cell 1",
				"print('hello')",
			})

			ui.enter_first_cell()

			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(2, cursor[1])
		end)

		it("should go to line 1 when no cell markers exist", function()
			vim.api.nvim_buf_set_lines(test_bufnr, 0, -1, false, {
				"print('hello')",
				"x = 1",
			})

			ui.enter_first_cell()

			local cursor = vim.api.nvim_win_get_cursor(0)
			assert.equals(1, cursor[1])
		end)
	end)
end)
