-- UI enhancements for pyworks.nvim
-- Cell highlighting, numbering, and folding

local M = {}

local DEBOUNCE_MS = 150
local debounce_timers = {}

local function get_cell_pattern()
	return require("pyworks.core.cell_engine").get_cell_pattern()
end

-- Setup cell highlighting with custom highlights
-- Auto-detects light/dark mode and uses appropriate Kanagawa colors
function M.setup_cell_highlights()
	-- Detect if background is light or dark
	local is_light = vim.o.background == "light"

	if is_light then
		-- Kanagawa light mode colors: darker colors for visibility on light background
		vim.api.nvim_set_hl(0, "PyworksCellNumberUnrun", { fg = "#2222DD", bold = true })
		vim.api.nvim_set_hl(0, "PyworksCellNumberExecuted", { fg = "#121704", bold = true })
	else
		-- Kanagawa dark mode colors: lighter colors for visibility on dark background
		vim.api.nvim_set_hl(0, "PyworksCellNumberUnrun", { fg = "#FF0000", bold = true })
		vim.api.nvim_set_hl(0, "PyworksCellNumberExecuted", { fg = "#00AA00", bold = true })
	end
end

-- Track executed cells per buffer
M.executed_cells = {}

-- Namespace for cell numbering (cached)
local cell_numbers_ns = nil

-- Clean up buffer-specific state when buffer is deleted
-- Use augroup to prevent duplicate autocmds on module reload
local cleanup_augroup = vim.api.nvim_create_augroup("PyworksExecutedCellsCleanup", { clear = true })
vim.api.nvim_create_autocmd("BufDelete", {
	group = cleanup_augroup,
	desc = "Pyworks: clean executed-cell state and numbering augroup on buffer delete",
	callback = function(ev)
		M.executed_cells[ev.buf] = nil
		-- Clean up buffer-specific augroup to prevent orphaned augroups
		local augroup_name = "PyworksCellNumbering_" .. ev.buf
		pcall(vim.api.nvim_del_augroup_by_name, augroup_name)
	end,
})

-- Mark a cell as executed (green)
function M.mark_cell_executed(cell_num)
	vim.validate({ cell_num = { cell_num, "number" } })
	local bufnr = vim.api.nvim_get_current_buf()
	if not M.executed_cells[bufnr] then
		M.executed_cells[bufnr] = {}
	end
	M.executed_cells[bufnr][cell_num] = true
	-- Refresh cell numbers to update colors
	M.number_cells()
end

-- Mark a cell as cleared/unexecuted (red)
function M.mark_cell_cleared(cell_num)
	vim.validate({ cell_num = { cell_num, "number" } })
	local bufnr = vim.api.nvim_get_current_buf()
	if M.executed_cells[bufnr] then
		M.executed_cells[bufnr][cell_num] = nil
	end
	-- Refresh cell numbers to update colors
	M.number_cells()
end

-- Get current cell number (for marking as executed); 0 in the preamble or
-- a markerless buffer. Call-through to the canonical cell model (F3).
function M.get_current_cell_number()
	local cell = require("pyworks.core.cell_model").cell_at(0)
	return cell and cell.index or 0
end

-- Add virtual text numbering to cells with execution status. Positions and
-- types come from the canonical cell model (F3).
function M.number_cells()
	local bufnr = vim.api.nvim_get_current_buf()

	-- Get or create namespace (cached for performance)
	if not cell_numbers_ns then
		cell_numbers_ns = vim.api.nvim_create_namespace("pyworks_cell_numbers")
	end

	-- Clear existing virtual text from pyworks
	vim.api.nvim_buf_clear_namespace(bufnr, cell_numbers_ns, 0, -1)

	-- Get executed cells for this buffer
	local executed = M.executed_cells[bufnr] or {}

	for _, cell in ipairs(require("pyworks.core.cell_model").markers(bufnr)) do
		local cell_type = cell.type == "markdown" and "markdown" or "code"

		-- Use green if executed, red if not
		local hl_group = executed[cell.index] and "PyworksCellNumberExecuted" or "PyworksCellNumberUnrun"
		local virt_text = { { string.format(" [Cell %d: %s]", cell.index, cell_type), hl_group } }

		vim.api.nvim_buf_set_extmark(bufnr, cell_numbers_ns, cell.marker_line - 1, 0, {
			virt_text = virt_text,
			virt_text_pos = "eol",
		})
	end
end

-- Setup cell folding based on # %% markers
function M.setup_cell_folding()
	-- Only set up folding if it's not already configured
	local foldexpr = vim.wo.foldexpr or ""
	if vim.wo.foldmethod == "expr" and foldexpr:match("pyworks") then
		return
	end

	-- Set fold method to expr
	vim.wo.foldmethod = "expr"
	vim.wo.foldexpr = "v:lua.require('pyworks.ui').cell_fold_expr()"

	-- Optional: set fold level (0 = all closed, 99 = all open)
	vim.wo.foldlevel = 99 -- Start with all cells expanded

	-- Configure fold text to show cell info
	vim.wo.foldtext = "v:lua.require('pyworks.ui').cell_fold_text()"
end

-- Fold expression for cells (marker lines open a fold; content continues
-- it). Marker check call-throughs the cell model (F3). When
-- notebooks.md_fold_default is on, markdown markers get fold level 2 while
-- code markers stay at 1, so foldlevel=1 collapses only markdown cells
-- (Model A F6). Default off -> unchanged ">1" at every marker.
function M.cell_fold_expr()
	local cell_model = require("pyworks.core.cell_model")
	if cell_model.is_marker_line(0, vim.v.lnum) then
		-- Lazy require (same cycle-break as get_cell_pattern above)
		local ok, pyworks = pcall(require, "pyworks")
		local cfg = ok and pyworks.get_config and pyworks.get_config() or nil
		if cfg and cfg.notebooks and cfg.notebooks.md_fold_default then
			local cell = cell_model.cell_at(0, vim.v.lnum)
			if cell and cell.type == "markdown" then
				return ">2"
			end
		end
		return ">1"
	end

	-- Continue the fold
	return "="
end

-- Custom fold text showing cell info
function M.cell_fold_text()
	local foldstart = vim.v.foldstart
	local foldend = vim.v.foldend

	-- Determine cell type via the cell model (F3)
	local cell = require("pyworks.core.cell_model").cell_at(0, foldstart)
	local cell_type = (cell and cell.type == "markdown") and "Markdown" or "Code"

	-- Count lines in fold
	local line_count = foldend - foldstart + 1

	-- Get first non-marker line for preview
	local preview = ""
	for i = foldstart + 1, math.min(foldstart + 3, foldend) do
		local preview_line = vim.fn.getline(i):gsub("^%s*", ""):gsub("^# ", "")
		if preview_line ~= "" then
			preview = preview_line
			break
		end
	end

	if preview == "" then
		preview = "Empty cell"
	end

	-- Truncate preview if too long
	if #preview > 60 then
		preview = preview:sub(1, 57) .. "..."
	end

	return string.format("  %s Cell (%d lines): %s", cell_type, line_count, preview)
end

-- Toggle cell folding on/off
function M.toggle_cell_folding()
	local foldexpr = vim.wo.foldexpr or ""
	if vim.wo.foldmethod == "expr" and foldexpr:match("pyworks") then
		vim.wo.foldmethod = "manual"
		pcall(vim.cmd, "normal! zE") -- Eliminate all folds (pcall in case no folds exist)
		vim.notify("Cell folding disabled", vim.log.levels.INFO)
	else
		M.setup_cell_folding()
		vim.notify("Cell folding enabled", vim.log.levels.INFO)
	end
end

-- Collapse current cell
function M.collapse_cell()
	M.setup_cell_folding()
	local ok = pcall(vim.cmd, "normal! zc")
	if not ok then
		vim.notify("No cell fold found at cursor position", vim.log.levels.INFO)
	end
end

-- Collapse all cells
function M.collapse_all_cells()
	M.setup_cell_folding()
	local ok = pcall(vim.cmd, "normal! zM")
	if ok then
		vim.notify("All cells collapsed", vim.log.levels.INFO)
	else
		vim.notify("No cells to collapse", vim.log.levels.INFO)
	end
end

-- Expand current cell
function M.expand_cell()
	M.setup_cell_folding()
	local ok = pcall(vim.cmd, "normal! zo")
	if not ok then
		vim.notify("No cell fold found at cursor position", vim.log.levels.INFO)
	end
end

-- Expand all cells
function M.expand_all_cells()
	M.setup_cell_folding()
	local ok = pcall(vim.cmd, "normal! zR")
	if ok then
		vim.notify("All cells expanded", vim.log.levels.INFO)
	else
		vim.notify("No cells to expand", vim.log.levels.INFO)
	end
end

-- Setup UI enhancements for a buffer
function M.setup_buffer(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	-- Setup highlights
	M.setup_cell_highlights()

	-- Setup cell numbering if enabled
	if opts.show_cell_numbers ~= false then
		M.number_cells()

		-- Re-number cells on buffer changes (buffer-specific augroup)
		-- Debounced to avoid flickering image.nvim renders on every keystroke
		local bufnr = vim.api.nvim_get_current_buf()
		local augroup_name = "PyworksCellNumbering_" .. bufnr
		local augroup = vim.api.nvim_create_augroup(augroup_name, { clear = true })
		vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
			group = augroup,
			buffer = bufnr,
			desc = "Pyworks: debounce cell-number refresh after edits",
			callback = function()
				if debounce_timers[bufnr] then
					debounce_timers[bufnr]:stop()
					debounce_timers[bufnr]:close()
				end
				debounce_timers[bufnr] = vim.uv.new_timer()
				debounce_timers[bufnr]:start(
					DEBOUNCE_MS,
					0,
					vim.schedule_wrap(function()
						if debounce_timers[bufnr] then
							debounce_timers[bufnr]:stop()
							debounce_timers[bufnr]:close()
							debounce_timers[bufnr] = nil
						end
						if vim.api.nvim_buf_is_valid(bufnr) then
							M.number_cells()
							pcall(function()
								require("pyworks.notebook.presentation").render(bufnr)
							end)
						end
					end)
				)
			end,
		})
		vim.api.nvim_create_autocmd("BufEnter", {
			group = augroup,
			buffer = bufnr,
			desc = "Pyworks: refresh cell numbers on buffer enter",
			callback = M.number_cells,
		})
		vim.api.nvim_create_autocmd("BufDelete", {
			group = augroup,
			buffer = bufnr,
			desc = "Pyworks: stop cell-number debounce timer on buffer delete",
			callback = function()
				if debounce_timers[bufnr] then
					debounce_timers[bufnr]:stop()
					debounce_timers[bufnr]:close()
					debounce_timers[bufnr] = nil
				end
			end,
		})
	end

	-- Setup cell folding if enabled
	if opts.enable_cell_folding then
		M.setup_cell_folding()
	end

	-- Inline figure presentation triggers (VimResized/WinScrolled/cleanup).
	-- The existing TextChanged debounce above calls presentation.render too.
	pcall(function()
		require("pyworks.notebook.presentation").setup_buffer(vim.api.nvim_get_current_buf())
	end)

	-- Note: We don't override syntax highlighting for # %% markers
	-- since # is a comment character and will use the colorscheme's comment color
end

-- Find the line number of the first cell marker (# %%)
-- Returns nil if no cell marker found
-- Does not move cursor - uses buffer inspection
function M.find_first_cell()
	local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
	local pattern = get_cell_pattern()
	for i, line in ipairs(lines) do
		if line:match(pattern) then
			return i
		end
	end
	return nil
end

-- Move cursor below a cell marker
-- If marker is at end of file, adds an empty line first (unless
-- opts.append = false — pure navigation never edits the buffer)
-- @param marker_line: Line number of the cell marker
-- @param opts: Optional table with { insert_mode = true/false (default true),
--   append = true/false (default true) }
function M.enter_cell(marker_line, opts)
	vim.validate({ marker_line = { marker_line, "number", true }, opts = { opts, "table", true } })
	opts = opts or {}
	local insert_mode = opts.insert_mode ~= false
	local append = opts.append ~= false

	local last_line = vim.api.nvim_buf_line_count(0)
	-- Clamp a stale marker_line (from a snapshot of a different/edited
	-- buffer) into the live buffer BEFORE it is used. vim.fn.append() maps
	-- lnum > line count to the CURRENT line (gN semantics), so an unclamped
	-- stale line in the append branch would drop the blank line at the
	-- cursor instead of at the end.
	marker_line = math.min(math.max(marker_line, 1), last_line)
	local next_line = marker_line + 1

	-- If marker is at or past the last line, add an empty line below
	if next_line > last_line then
		if append then
			vim.fn.append(marker_line, "")
			last_line = vim.api.nvim_buf_line_count(0)
		else
			-- Pure navigation (e.g. run-all cursor parking) must not mutate
			-- the buffer; land on the marker itself instead.
			next_line = marker_line
		end
	end

	-- Defense-in-depth: a stale marker_line (from a snapshot taken on a
	-- different/edited buffer) must never throw out-of-range at the window.
	next_line = math.min(math.max(next_line, 1), last_line)

	vim.api.nvim_win_set_cursor(0, { next_line, 0 })
	if insert_mode then
		vim.cmd("startinsert")
	end
end

-- Go to the first cell and position cursor on the line below the marker
-- @param opts: Optional table with { insert_mode = true/false } (default: true)
function M.enter_first_cell(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local insert_mode = opts.insert_mode ~= false

	local marker_line = M.find_first_cell()
	if marker_line then
		M.enter_cell(marker_line, opts)
	else
		-- No cell marker, just go to line 1
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		if insert_mode then
			vim.cmd("startinsert")
		end
	end
end

-- Create a centered floating window with content
-- @param title: Window title (string)
-- @param content: Array of lines to display
-- @param opts: Optional settings { width = 100, height = auto }
-- @return buf, win: Buffer and window handles
function M.create_floating_window(title, content, opts)
	vim.validate({ title = { title, "string" }, content = { content, "table" }, opts = { opts, "table", true } })
	opts = opts or {}

	-- Create buffer
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, content)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].modifiable = false

	-- Calculate window size — clamp width to editor width minus a small
	-- gutter so the window stays visible on narrow terminals.
	local width = math.min(opts.width or 100, math.max(vim.o.columns - 4, 20))
	local height = math.min(opts.height or #content, math.max(vim.o.lines - 4, 5))
	local row = math.floor((vim.o.lines - height) / 2)
	local col = math.floor((vim.o.columns - width) / 2)

	-- Open floating window
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = row,
		col = col,
		style = "minimal",
		border = "rounded",
		title = title,
		title_pos = "center",
	})

	-- Close on q or Escape
	local function close()
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_close(win, true)
		end
	end

	vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
	vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true })

	-- Close when leaving window
	local float_augroup = vim.api.nvim_create_augroup("PyworksFloat_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd("WinLeave", {
		group = float_augroup,
		buffer = buf,
		once = true,
		desc = "Pyworks: close floating window on leave",
		callback = function()
			-- The once-autocmd removes itself; delete the augroup so the
			-- per-float group doesn't accumulate across open/close cycles
			pcall(vim.api.nvim_del_augroup_by_name, "PyworksFloat_" .. buf)
			close()
		end,
	})

	return buf, win
end

return M
