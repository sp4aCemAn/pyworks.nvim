-- UI enhancements for pyworks.nvim
-- Cell highlighting, numbering, and folding

local M = {}

local DEBOUNCE_MS = 150
local debounce_timers = {}

local function get_cell_pattern()
	return require("pyworks.core.cell_engine").get_cell_pattern()
end

-- Cell header states and canonical highlight groups (Slice 2, proposal §2.8).
-- `number_cells` performs an O(1) state -> group lookup; every nvim_set_hl /
-- nvim_get_hl call lives in the single owner `setup_cell_highlights()`.
local CELL_STATES = {
	"idle",
	"queued",
	"running",
	"success",
	"error",
	"timeout",
	"interrupted",
	"stale",
	"partial",
}

local STATE_HIGHLIGHTS = {}
local DEFAULT_LINKS = {
	idle = "Comment",
	queued = "DiagnosticInfo",
	running = "DiagnosticInfo",
	success = "DiagnosticOk",
	error = "DiagnosticError",
	timeout = "DiagnosticWarn",
	interrupted = "DiagnosticWarn",
	stale = "Comment",
	partial = "DiagnosticWarn",
}
for _, state in ipairs(CELL_STATES) do
	STATE_HIGHLIGHTS[state] = "PyworksCellHeader" .. state:sub(1, 1):upper() .. state:sub(2)
end
M.STATE_HIGHLIGHTS = STATE_HIGHLIGHTS

local function parse_hex_color(value)
	if type(value) ~= "string" or not value:match("^#%x%x%x%x%x%x$") then
		return nil
	end
	return tonumber(value:sub(2), 16)
end

local function parse_color_value(value)
	if type(value) == "number" then
		if value == math.floor(value) and value >= 0 and value <= 0xffffff then
			return value
		end
		return nil
	end
	return parse_hex_color(value)
end

local function legacy_fallback_attrs(state)
	local is_light = vim.o.background == "light"
	local hex
	if state == "success" then
		hex = is_light and "#121704" or "#00AA00"
	else
		-- Proposal §2.8/§4.1: every non-success state (including error, whose
		-- default target is DiagnosticError) falls back to the legacy unrun
		-- red/blue until a colorscheme target is defined.
		hex = is_light and "#2222DD" or "#FF0000"
	end
	return { fg = parse_hex_color(hex) }
end

local function default_state_attrs(state)
	local target = DEFAULT_LINKS[state]
	if target then
		local probe = vim.api.nvim_get_hl(0, { name = target, link = true })
		if type(probe) == "table" and next(probe) ~= nil then
			local attrs = vim.api.nvim_get_hl(0, { name = target, link = false })
			if type(attrs) == "table" and next(attrs) ~= nil and attrs.link == nil then
				return attrs
			end
		end
	end
	-- Target colorscheme group undefined -> legacy background-dependent hex.
	return legacy_fallback_attrs(state)
end

local function merge_user_attrs(base, value)
	local attrs = vim.deepcopy(base)
	local explicit_bold = false
	for key, attr in pairs(value) do
		if key == "fg" or key == "bg" then
			local parsed = parse_color_value(attr)
			if parsed ~= nil then
				attrs[key] = parsed
			end
		elseif key == "bold" or key == "italic" or key == "underline" then
			if type(attr) == "boolean" then
				if key == "bold" then
					explicit_bold = true
				end
				if attr then
					attrs[key] = true
				else
					attrs[key] = nil
				end
			end
		end
	end
	return attrs, explicit_bold
end

local function cell_header_config()
	local bold = true
	local colors = {}
	local ok, pyworks = pcall(require, "pyworks")
	if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
		local cok, cfg = pcall(pyworks.get_config)
		if cok and type(cfg) == "table" and type(cfg.ui) == "table" and type(cfg.ui.cell_header) == "table" then
			local header = cfg.ui.cell_header
			if type(header.bold) == "boolean" then
				bold = header.bold
			end
			if type(header.colors) == "table" then
				colors = header.colors
			end
		end
	end
	return { bold = bold, colors = colors }
end

local function build_state_attrs(state, value, bold_global)
	if type(value) == "table" and type(value.link) == "string" and value.link ~= "" then
		return { link = value.link }
	end
	local attrs
	local explicit_bold = false
	if type(value) == "string" then
		local parsed = parse_hex_color(value)
		if parsed ~= nil then
			attrs = { fg = parsed }
		else
			attrs = default_state_attrs(state)
		end
	elseif type(value) == "table" then
		-- Attribute-table overrides merge onto the resolved default/colorscheme
		-- attrs so e.g. `{ bold = false }` keeps the default fg.
		attrs, explicit_bold = merge_user_attrs(default_state_attrs(state), value)
	else
		attrs = default_state_attrs(state)
	end
	if not explicit_bold then
		if bold_global then
			attrs.bold = true
		else
			attrs.bold = nil
		end
	end
	return attrs
end

local function legacy_alias_attrs(state, attrs, bold_global)
	local effective
	if type(attrs) == "table" and attrs.link ~= nil then
		local target = vim.api.nvim_get_hl(0, { name = attrs.link, link = false })
		if type(target) == "table" and next(target) ~= nil and target.link == nil then
			effective = vim.deepcopy(target)
		else
			-- Link target missing/undefined: legacy aliases must still be
			-- concrete attribute copies, so fall back to the legacy hex.
			effective = legacy_fallback_attrs(state)
			if bold_global then
				effective.bold = true
			end
		end
	else
		effective = vim.deepcopy(type(attrs) == "table" and attrs or {})
	end
	effective.link = nil
	return effective
end

-- Resolve + apply cell header highlight groups from the merged config.
-- Single owner: called from setup(), ColorScheme and OptionSet background
-- (never per cell in number_cells()).
function M.setup_cell_highlights()
	vim.validate({})
	local cfg = cell_header_config()
	local resolved = {}
	for _, state in ipairs(CELL_STATES) do
		local attrs = build_state_attrs(state, cfg.colors[state], cfg.bold)
		vim.api.nvim_set_hl(0, STATE_HIGHLIGHTS[state], attrs)
		resolved[state] = attrs
	end
	-- Legacy aliases preserved as attribute copies of Idle / Success (Ok),
	-- never as unresolved links.
	local idle_attrs = legacy_alias_attrs("idle", resolved.idle, cfg.bold)
	local success_attrs = legacy_alias_attrs("success", resolved.success, cfg.bold)
	vim.api.nvim_set_hl(0, "PyworksCellNumberUnrun", vim.deepcopy(idle_attrs))
	vim.api.nvim_set_hl(0, "PyworksCellNumberExecuted", vim.deepcopy(success_attrs))
	-- Historical name used in proposal §4.2 migration notes.
	vim.api.nvim_set_hl(0, "PyworksCellHeaderOk", vim.deepcopy(success_attrs))
	return resolved
end

local header_highlight_group = vim.api.nvim_create_augroup("PyworksCellHighlights", { clear = true })
vim.api.nvim_create_autocmd("ColorScheme", {
	group = header_highlight_group,
	desc = "Pyworks: re-apply configurable cell header highlights on ColorScheme",
	callback = function()
		M.setup_cell_highlights()
	end,
})
vim.api.nvim_create_autocmd("OptionSet", {
	group = header_highlight_group,
	pattern = "background",
	desc = "Pyworks: re-apply cell header highlights when background changes",
	callback = function()
		M.setup_cell_highlights()
	end,
})

-- O(1) state -> highlight group lookup for cell headers (Slice 3 uses the
-- full state set; today number_cells maps executed/unrun to success/idle).
function M.cell_header_group(state)
	vim.validate({ state = { state, "string" } })
	return STATE_HIGHLIGHTS[state] or STATE_HIGHLIGHTS.idle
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
		local cell_type = (cell.type == "markdown" or cell.type == "raw") and cell.type or "code"

		-- O(1) state -> group lookup (no per-cell nvim_set_hl/nvim_get_hl).
		-- Header text state machine is unchanged until Slice 3.
		local state = executed[cell.index] and "success" or "idle"
		local hl_group = STATE_HIGHLIGHTS[state]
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

	-- Highlights are owned by setup() + ColorScheme/OptionSet background;
	-- never overwrite them unconditionally per FileType.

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
