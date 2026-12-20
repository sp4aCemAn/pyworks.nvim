-- Reserved inline figure blocks (Slice 1c).
--
-- One pyworks extmark in namespace `pyworks_output` reserves the block rows
-- below a cell while re-parenting the Molten-registered image.nvim objects
-- instead of drawing a second copy. Placement is recomputed from live state on
-- every render; no screen coordinates are cached across renders.

local M = {}

local NAMESPACE_NAME = "pyworks_output"

local namespace_id = nil
local function get_namespace()
	if not namespace_id then
		namespace_id = vim.api.nvim_create_namespace(NAMESPACE_NAME)
	end
	return namespace_id
end

local DEFAULTS = {
	max_height = 30,
	max_height_pct = 60,
	max_width = 0,
	min_height = 4,
	max_figures = 3,
	caption = true,
}

local warned_fallback = {}

-- Per-buffer state:
--   state[bufnr] = {
--     reservations = { [cell_id] = { extmark_id, anchor_row, above, ... } },
--     applied = { [image_id] = signature },
--     hidden = { [image_id] = image_object },
--   }
local state = {}

local function resolve_bufnr(bufnr)
	if not bufnr or bufnr == 0 then
		return vim.api.nvim_get_current_buf()
	end
	return bufnr
end

local function get_state(bufnr)
	local entry = state[bufnr]
	if not entry then
		entry = { reservations = {}, applied = {}, hidden = {} }
		state[bufnr] = entry
	end
	return entry
end

local function notify_fallback(reason)
	local key = tostring(reason)
	if warned_fallback[key] then
		return
	end
	warned_fallback[key] = true
	local message =
		string.format("Pyworks: inline figure reserved block unavailable (%s); falling back to Molten rendering", key)
	local ok, notifications = pcall(require, "pyworks.core.notifications")
	if ok and type(notifications) == "table" and type(notifications.notify) == "function" then
		pcall(notifications.notify, message, vim.log.levels.WARN, { force = true })
	else
		pcall(vim.notify, message, vim.log.levels.WARN)
	end
end

-- Pure geometry --------------------------------------------------------------

function M.compute_sizing(spec)
	vim.validate({ spec = { spec, "table" } })
	local window_text_width = spec.window_text_width or 80
	local window_height = spec.window_height or 24
	local native_width = spec.native_width or 0
	local native_height = spec.native_height or 0
	local max_width = spec.max_width or DEFAULTS.max_width
	local max_height = spec.max_height or DEFAULTS.max_height
	local max_height_pct = spec.max_height_pct or DEFAULTS.max_height_pct
	local min_height = spec.min_height or DEFAULTS.min_height

	if native_width <= 0 or native_height <= 0 then
		return { width = 0, height = 0, placeholder = true, reason = "invalid image dimensions" }
	end

	local available_width = math.max(1, math.floor(window_text_width - 2))
	local max_w = math.min(math.floor(native_width), available_width)
	if type(max_width) == "number" and max_width > 0 then
		max_w = math.min(max_w, math.floor(max_width))
	end
	local pct_cap = math.floor(window_height * max_height_pct / 100)
	local max_h = math.min(math.floor(native_height), math.floor(max_height), math.max(1, pct_cap))
	if max_w < 1 or max_h < 1 then
		return { width = 0, height = 0, placeholder = true, reason = "no space" }
	end

	local width = max_w
	local height = math.max(1, math.floor(width * native_height / native_width + 0.5))
	if height > max_h then
		height = max_h
		width = math.max(1, math.floor(height * native_width / native_height + 0.5))
		if width > max_w then
			width = max_w
		end
	end
	if height < min_height then
		return {
			width = width,
			height = 0,
			requested_height = height,
			placeholder = true,
			reason = "below min_height",
		}
	end
	return { width = width, height = height, placeholder = false }
end

function M.compute_image_top_row(screen_row, molten_rows, preceding_rows)
	vim.validate({
		screen_row = { screen_row, "number" },
		molten_rows = { molten_rows, "number" },
		preceding_rows = { preceding_rows, "number" },
	})
	return screen_row + 1 + molten_rows + preceding_rows
end

function M.compute_render_offset_top(molten_rows, preceding_rows)
	vim.validate({
		molten_rows = { molten_rows, "number" },
		preceding_rows = { preceding_rows, "number" },
	})
	return 1 + molten_rows + preceding_rows
end

function M.compute_anchor(cell_end_line, line_count)
	vim.validate({
		cell_end_line = { cell_end_line, "number" },
		line_count = { line_count, "number" },
	})
	if cell_end_line < line_count then
		return { row = cell_end_line, anchor_line = cell_end_line + 1, above = true }
	end
	return { row = math.max(cell_end_line - 1, 0), anchor_line = cell_end_line, above = false }
end

function M.compute_cell_layout(spec)
	vim.validate({ spec = { spec, "table" } })
	local figures = spec.figures or {}
	local max_figures = spec.max_figures
	if type(max_figures) ~= "number" then
		max_figures = DEFAULTS.max_figures
	end
	max_figures = math.max(0, math.floor(max_figures))
	local total_figures = spec.total_figures or #figures
	local rendered_count = math.min(#figures, max_figures)
	local screen_row = spec.screen_row or 0
	local molten_rows = spec.molten_rows or 0
	local preceding = 0
	local blocks = {}

	for i = 1, rendered_count do
		local figure = figures[i] or {}
		local placeholder = figure.placeholder == true
		local height = placeholder and 0 or math.max(0, math.floor(figure.height or 0))
		local block_rows = placeholder and 1 or (height + 1)
		blocks[i] = {
			index = i,
			placeholder = placeholder,
			width = figure.width or 0,
			height = height,
			image_rows = height,
			block_rows = block_rows,
			first_row_index = preceding,
			image_top_row = M.compute_image_top_row(screen_row, molten_rows, preceding),
			render_offset_top = M.compute_render_offset_top(molten_rows, preceding),
			caption_row_index = placeholder and nil or (preceding + height),
		}
		preceding = preceding + block_rows
	end

	local surplus_count = math.max(0, total_figures - rendered_count)
	local surplus_row_index = nil
	if surplus_count > 0 then
		surplus_row_index = preceding
		preceding = preceding + 1
	end

	return {
		total_rows = preceding,
		blocks = blocks,
		surplus_count = surplus_count,
		surplus_row_index = surplus_row_index,
		screen_row = screen_row,
		molten_rows = molten_rows,
	}
end

-- Molten/anchor helpers -----------------------------------------------------

local function molten_info_at(bufnr, line)
	local namespaces = vim.api.nvim_get_namespaces()
	local ns = namespaces["molten-extmarks"]
	if not ns then
		return { rows = 0, ids = {}, signature = "" }
	end
	local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
	local rows = 0
	local ids = {}
	for _, mark in ipairs(marks) do
		if mark[2] == line - 1 then
			ids[#ids + 1] = tostring(mark[1])
			local details = mark[4]
			if details and type(details.virt_lines) == "table" then
				rows = rows + #details.virt_lines
			end
		end
	end
	table.sort(ids)
	return { rows = rows, ids = ids, signature = table.concat(ids, ",") }
end

local function window_in_current_tab(win)
	local ok, wins = pcall(vim.api.nvim_tabpage_list_wins, 0)
	if not ok or type(wins) ~= "table" then
		return true
	end
	for _, listed in ipairs(wins) do
		if listed == win then
			return true
		end
	end
	return false
end

local function window_shows_buffer(win, bufnr)
	if type(win) ~= "number" or win <= 0 then
		return false
	end
	local ok_valid, valid = pcall(vim.api.nvim_win_is_valid, win)
	if not ok_valid or not valid then
		return false
	end
	if not window_in_current_tab(win) then
		return false
	end
	local ok_buf, buf = pcall(vim.api.nvim_win_get_buf, win)
	return ok_buf and buf == bufnr
end

local function notify_visibility_refresh()
	local ok, visibility = pcall(require, "pyworks.image.visibility")
	if ok and type(visibility) == "table" and type(visibility.refresh) == "function" then
		pcall(visibility.refresh)
	end
end

local function find_window(bufnr)
	local ok_cur, current = pcall(vim.api.nvim_get_current_win)
	if ok_cur and window_shows_buffer(current, bufnr) then
		return current
	end
	local ok_wins, wins = pcall(vim.api.nvim_tabpage_list_wins, 0)
	if not ok_wins or type(wins) ~= "table" then
		return nil
	end
	for _, candidate in ipairs(wins) do
		if candidate ~= current and window_shows_buffer(candidate, bufnr) then
			return candidate
		end
	end
	return nil
end

local function window_metrics(win)
	if win and vim.api.nvim_win_is_valid(win) then
		local info = vim.fn.getwininfo(win)[1] or {}
		local width = vim.api.nvim_win_get_width(win) - (info.textoff or 0)
		local height = vim.api.nvim_win_get_height(win)
		return width, height
	end
	return math.max(1, vim.o.columns - 2), math.max(1, vim.o.lines - 2)
end

local function screen_row_at(win, line)
	if win and vim.api.nvim_win_is_valid(win) then
		local pos = vim.fn.screenpos(win, math.max(1, line), 1)
		return (pos and pos.row) or 0
	end
	return 0
end

-- Capability / image.nvim adapter -------------------------------------------

local function get_image_module(opts)
	if opts and opts.image ~= nil then
		return opts.image ~= false and opts.image or nil
	end
	local ok, mod = pcall(require, "image")
	if ok and type(mod) == "table" then
		return mod
	end
	return nil
end

local function discover_images(image_mod, bufnr)
	if not image_mod then
		return {}
	end
	local raw = {}
	if type(image_mod.get_images) == "function" then
		local ok, list = pcall(image_mod.get_images, { buffer = bufnr })
		if ok and type(list) == "table" then
			for i, img in ipairs(list) do
				raw[#raw + 1] = { img = img, order = i }
			end
		end
	end
	if #raw == 0 and type(image_mod.state) == "table" and type(image_mod.state.images) == "table" then
		local entries = {}
		for key, img in pairs(image_mod.state.images) do
			entries[#entries + 1] = { key = key, img = img }
		end
		table.sort(entries, function(a, b)
			return tostring(a.key) < tostring(b.key)
		end)
		for i, entry in ipairs(entries) do
			raw[#raw + 1] = { img = entry.img, order = i }
		end
	end
	local out = {}
	for _, item in ipairs(raw) do
		local img = item.img
		if
			type(img) == "table"
			and type(img.id) == "string"
			and vim.startswith(img.id, "virt-")
			and (img.buffer == nil or img.buffer == bufnr)
		then
			out[#out + 1] = { img = img, order = item.order }
		end
	end
	return out
end

local function validate_images(images)
	for _, item in ipairs(images) do
		local img = item.img
		if type(img.geometry) ~= "table" then
			return false, string.format("image.geometry missing for %s", tostring(img.id))
		end
		if type(img.render) ~= "function" then
			return false, string.format("image.render missing for %s", tostring(img.id))
		end
		if img.with_virtual_padding == nil then
			return false, string.format("image.with_virtual_padding missing for %s", tostring(img.id))
		end
	end
	return true
end

local function resolve_capability(opts, image_mod, has_figures)
	if opts and opts.capability ~= nil then
		local cap = opts.capability
		if type(cap) == "string" then
			return { level = cap }
		end
		if type(cap) == "table" then
			return cap
		end
	end
	if not image_mod then
		if has_figures then
			return { level = "degraded", reason = "image.nvim unavailable" }
		end
		return { level = "full" }
	end
	if type(image_mod.state) == "table" and image_mod.state.enabled == false then
		return { level = "none", reason = "image backend disabled" }
	end
	return { level = "full" }
end

local function get_term_cells(opts)
	if opts and type(opts.term) == "table" and opts.term.cell_width and opts.term.cell_height then
		return opts.term
	end
	local ok, term = pcall(require, "image.utils.term")
	if ok and type(term) == "table" and type(term.get_size) == "function" then
		local ok_size, size = pcall(term.get_size)
		if
			ok_size
			and type(size) == "table"
			and type(size.cell_width) == "number"
			and type(size.cell_height) == "number"
			and size.cell_width > 0
			and size.cell_height > 0
		then
			return { cell_width = size.cell_width, cell_height = size.cell_height }
		end
	end
	return { cell_width = 8, cell_height = 16 }
end

local function native_cells(img, term)
	local iw, ih = img.image_width, img.image_height
	if type(iw) == "number" and iw > 0 and type(ih) == "number" and ih > 0 then
		return math.max(1, math.floor(iw / term.cell_width)), math.max(1, math.floor(ih / term.cell_height))
	end
	local geometry = img.geometry
	if
		type(geometry) == "table"
		and type(geometry.width) == "number"
		and geometry.width > 0
		and type(geometry.height) == "number"
		and geometry.height > 0
	then
		return math.max(1, math.floor(geometry.width)), math.max(1, math.floor(geometry.height))
	end
	return 1, 1
end

local function hide_image(img, entry)
	if not img then
		return
	end
	if entry.hidden[img.id] ~= img then
		if type(img.clear) == "function" then
			pcall(img.clear, img)
		end
		entry.hidden[img.id] = img
		entry.applied[img.id] = nil
	end
	img.with_virtual_padding = false
	img.overlap = nil
	if type(img.geometry) ~= "table" then
		img.geometry = {}
	end
	img.geometry.x = -10000
	img.geometry.y = -10000
	img.geometry.width = 1
	img.geometry.height = 1
	img.window = nil
end

local function clear_buffer_images(bufnr, entry)
	if entry and type(entry.hidden) == "table" then
		for id, img in pairs(entry.hidden) do
			if type(img) == "table" and type(img.clear) == "function" then
				pcall(img.clear, img)
			end
			entry.hidden[id] = nil
		end
	end
	local image_mod = package.loaded["image"]
	if type(image_mod) == "table" then
		for _, item in ipairs(discover_images(image_mod, bufnr)) do
			local img = item.img
			if img.is_rendered == true and type(img.clear) == "function" then
				pcall(img.clear, img)
			end
		end
	end
end

local function clear_unusable_images(discovered, entry)
	for _, item in ipairs(discovered) do
		local img = item.img
		if type(img) == "table" then
			if type(img.clear) == "function" then
				pcall(img.clear, img)
			end
			if type(img.id) == "string" then
				entry.applied[img.id] = nil
				entry.hidden[img.id] = nil
			end
		end
	end
end

local function apply_image(img, bufnr, win, cell, sizing, offset, entry)
	if not window_shows_buffer(win, bufnr) then
		hide_image(img, entry)
		return false, "window not visible"
	end
	if entry.hidden[img.id] then
		entry.hidden[img.id] = nil
		entry.applied[img.id] = nil
	end
	img.window = win
	img.with_virtual_padding = false
	img.overlap = nil
	if type(img.geometry) ~= "table" then
		img.geometry = {}
	end
	img.geometry.x = 0
	img.geometry.y = math.max(0, (cell.end_line or 1) - 1)
	img.geometry.width = sizing.width
	img.geometry.height = sizing.height
	img.render_offset_top = offset

	local signature = string.format(
		"%d:%d:%d:%d:%d:%s:%d",
		img.geometry.x,
		img.geometry.y,
		img.geometry.width,
		img.geometry.height,
		offset,
		tostring(win),
		cell.end_line or 0
	)
	local needs_render = entry.applied[img.id] ~= signature or img.is_rendered == false
	if needs_render then
		local ok, err = pcall(img.render, img)
		if not ok then
			return false, tostring(err)
		end
		entry.applied[img.id] = signature
	end
	return true
end

-- Reservation extmark management --------------------------------------------

local function build_caption(block_index, total_figures, img, caption_enabled)
	if caption_enabled == false then
		return ""
	end
	local text = string.format("└ Fig %d/%d", block_index, total_figures)
	if img and type(img.image_width) == "number" and type(img.image_height) == "number" then
		text = text .. string.format(" · %d×%d", img.image_width, img.image_height)
	end
	return text
end

local function placeholder_text(block_index, total_figures, reason)
	local text = string.format("🖼 Fig %d/%d — inline images unavailable", block_index, total_figures)
	if type(reason) == "string" and reason ~= "" then
		text = text .. " (" .. reason .. ")"
	end
	return text
end

local function build_filler_lines(entries, layout, config, total_figures)
	local lines = {}
	local caption_enabled = config.caption ~= false
	for _, block in ipairs(layout.blocks) do
		local entry = entries[block.index] or {}
		if block.placeholder then
			lines[#lines + 1] = {
				{ placeholder_text(block.index, total_figures, entry.placeholder_reason), "Comment" },
			}
		else
			for _ = 1, block.height do
				lines[#lines + 1] = { { " ", "" } }
			end
			lines[#lines + 1] = { { build_caption(block.index, total_figures, entry.img, caption_enabled), "Comment" } }
		end
	end
	if layout.surplus_count > 0 then
		lines[#lines + 1] = {
			{
				string.format("… %d more figures — <leader>ji zoom · <leader>jw save", layout.surplus_count),
				"Comment",
			},
		}
	end
	return lines
end

local function remove_reservation(bufnr, entry, cell_id)
	local reservation = entry.reservations[cell_id]
	if not reservation then
		return
	end
	if vim.api.nvim_buf_is_valid(bufnr) and reservation.extmark_id then
		pcall(vim.api.nvim_buf_del_extmark, bufnr, get_namespace(), reservation.extmark_id)
	end
	entry.reservations[cell_id] = nil
end

local function clear_all_reservations(bufnr, entry)
	for cell_id in pairs(entry.reservations) do
		remove_reservation(bufnr, entry, cell_id)
	end
end

local function upsert_reservation(bufnr, entry, record, cell, layout, filler_lines, anchor, molten)
	local ns = get_namespace()
	local existing = entry.reservations[record.cell_id]
	local existing_exists = false
	local actual_row = nil
	if existing and existing.extmark_id then
		local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, existing.extmark_id, {})
		if pos and #pos > 0 and pos[1] ~= nil then
			existing_exists = true
			actual_row = pos[1]
		end
	end

	local need_new = not existing_exists
	if existing_exists then
		-- Same-row virt_lines stack in creation order: recreate after Molten
		-- recreated its status extmark at end-of-buffer.
		need_new = existing.above ~= anchor.above
			or actual_row ~= anchor.row
			or (not anchor.above and existing.molten_signature ~= molten.signature)
	end

	if need_new then
		if existing_exists then
			pcall(vim.api.nvim_buf_del_extmark, bufnr, ns, existing.extmark_id)
		end
		local opts = { virt_lines = filler_lines, strict = false }
		if anchor.above then
			opts.virt_lines_above = true
		end
		local new_id = vim.api.nvim_buf_set_extmark(bufnr, ns, anchor.row, 0, opts)
		entry.reservations[record.cell_id] = {
			extmark_id = new_id,
			anchor_row = anchor.row,
			anchor_line = anchor.anchor_line,
			above = anchor.above,
			molten_signature = molten.signature,
			total_rows = layout.total_rows,
			layout = layout,
			cell_id = record.cell_id,
		}
	else
		local opts = { id = existing.extmark_id, virt_lines = filler_lines, strict = false }
		if anchor.above then
			opts.virt_lines_above = true
		end
		vim.api.nvim_buf_set_extmark(bufnr, ns, anchor.row, 0, opts)
		existing.anchor_row = anchor.row
		existing.anchor_line = anchor.anchor_line
		existing.molten_signature = molten.signature
		existing.total_rows = layout.total_rows
		existing.layout = layout
	end
	return entry.reservations[record.cell_id]
end

-- Public API ----------------------------------------------------------------

function M.get_namespace()
	vim.validate({})
	return get_namespace()
end

--- Render/refresh reserved inline figure blocks for a buffer.
---
--- opts (all optional): window, config (inline defaults), image (image.nvim
--- stub/adapter), capability ({level="full"|"degraded"|"none", reason?}),
--- model, records, term ({cell_width, cell_height}).
function M.render(bufnr, opts)
	vim.validate({
		bufnr = { bufnr, "number", true },
		opts = { opts, "table", true },
	})
	opts = opts or {}
	bufnr = resolve_bufnr(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return { skipped = true, reason = "invalid buffer" }
	end

	local model = opts.model or require("pyworks.core.output_model")
	local records = opts.records or model.observe(bufnr)
	local config = vim.tbl_deep_extend("force", DEFAULTS, opts.config or {})
	local entry = get_state(bufnr)
	local image_mod = get_image_module(opts)

	local win = opts.window
	if win == nil then
		win = find_window(bufnr)
	elseif not window_shows_buffer(win, bufnr) then
		win = nil
	end
	local displayed = win ~= nil

	local discovered = discover_images(image_mod, bufnr)
	local capable, capability_reason = validate_images(discovered)
	if not capable then
		clear_all_reservations(bufnr, entry)
		clear_unusable_images(discovered, entry)
		notify_fallback(capability_reason)
		notify_visibility_refresh()
		return { fallback = true, reason = capability_reason, displayed = displayed, hidden = not displayed }
	end

	-- Map discovered image objects to cells: existing figure records first,
	-- then the live cell model via Molten's anchor row (geometry.y + 1).
	local existing_cell = {}
	local previous_order = {}
	for _, record in ipairs(records) do
		for i, figure in ipairs(record.figures or {}) do
			local image_id = figure.image_id or figure.id
			if image_id then
				existing_cell[image_id] = record.index
				previous_order[image_id] = figure.order or i
			end
		end
	end

	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local groups = {}
	for _, item in ipairs(discovered) do
		local img = item.img
		local cell_index = existing_cell[img.id]
		if cell_index == nil then
			local y = (type(img.geometry) == "table" and type(img.geometry.y) == "number") and img.geometry.y or 0
			local line = math.max(1, math.min(y + 1, line_count))
			local cell = require("pyworks.core.cell_model").cell_at(bufnr, line)
			if cell then
				cell_index = cell.index
			end
		end
		if cell_index ~= nil then
			groups[cell_index] = groups[cell_index] or {}
			table.insert(groups[cell_index], item)
		end
	end

	local cell_model = require("pyworks.core.cell_model")
	local live_cells = {}
	for _, cell in ipairs(cell_model.for_buffer(bufnr)) do
		live_cells[cell.index] = cell
	end

	local records_by_index = {}
	for _, record in ipairs(records) do
		records_by_index[record.index] = record
	end

	for cell_index, items in pairs(groups) do
		table.sort(items, function(a, b)
			local oa, ob = previous_order[a.img.id], previous_order[b.img.id]
			if oa and ob and oa ~= ob then
				return oa < ob
			end
			if oa and not ob then
				return true
			end
			if ob and not oa then
				return false
			end
			local ia = type(a.img.internal_id) == "number" and a.img.internal_id or nil
			local ib = type(b.img.internal_id) == "number" and b.img.internal_id or nil
			if ia and ib and ia ~= ib then
				return ia < ib
			end
			return a.order < b.order
		end)
		local figures = {}
		for i, item in ipairs(items) do
			local img = item.img
			figures[i] = {
				kind = "image",
				index = i,
				id = img.id,
				image_id = img.id,
				path = img.original_path or img.path,
				width = img.image_width,
				height = img.image_height,
				order = previous_order[img.id] or i,
			}
		end
		local updated = model.set_figures(bufnr, cell_index, figures)
		if updated then
			records_by_index[cell_index] = updated
		end
	end

	local any_figures = false
	for _, record in pairs(records_by_index) do
		if #(record.figures or {}) > 0 then
			any_figures = true
			break
		end
	end

	local cap = resolve_capability(opts, image_mod, any_figures)
	if cap.level == "none" then
		clear_all_reservations(bufnr, entry)
		for _, item in ipairs(discovered) do
			hide_image(item.img, entry)
		end
		notify_visibility_refresh()
		return {
			capability = "none",
			reason = cap.reason,
			displayed = displayed,
			hidden = not displayed,
		}
	end

	local text_width, window_height = window_metrics(win)
	local term = get_term_cells(opts)
	local keep = {}
	local summary = {
		cells = {},
		capability = cap.level,
		fallback = false,
		displayed = displayed,
		hidden = not displayed,
	}

	for _, record in pairs(records_by_index) do
		local cell = live_cells[record.index]
		local figures = record.figures or {}
		if not cell or #figures == 0 then
			remove_reservation(bufnr, entry, record.cell_id)
		else
			keep[record.cell_id] = true
			local total_figures = #figures
			local max_figures = config.max_figures
			if type(max_figures) ~= "number" then
				max_figures = DEFAULTS.max_figures
			end
			max_figures = math.max(0, math.floor(max_figures))
			local rendered_count = math.min(total_figures, max_figures)

			local image_object_by_id = {}
			for _, item in ipairs(groups[record.index] or {}) do
				image_object_by_id[item.img.id] = item.img
			end

			local molten = molten_info_at(bufnr, cell.end_line)
			local screen_row = screen_row_at(win, cell.end_line)
			local entries = {}

			for i = 1, total_figures do
				local figure = figures[i]
				local image_id = figure.image_id or figure.id
				local img = image_id and image_object_by_id[image_id] or nil
				if i > rendered_count then
					hide_image(img, entry)
				else
					local item = { index = i, fig = figure, img = img }
					if cap.level == "degraded" then
						item.placeholder = true
						item.placeholder_reason = cap.reason
						hide_image(img, entry)
					elseif not img then
						item.placeholder = true
						item.placeholder_reason = "image object missing"
					else
						local native_width, native_height = native_cells(img, term)
						local sizing = M.compute_sizing({
							window_text_width = text_width,
							window_height = window_height,
							native_width = native_width,
							native_height = native_height,
							max_width = config.max_width,
							max_height = config.max_height,
							max_height_pct = config.max_height_pct,
							min_height = config.min_height,
						})
						item.sizing = sizing
						item.width = sizing.width
						item.height = sizing.height
						item.placeholder = sizing.placeholder
						item.placeholder_reason = sizing.reason
						if item.placeholder then
							hide_image(img, entry)
						elseif not displayed then
							-- Hidden buffer: park the image offscreen so image.nvim
							-- cannot paint absolute coordinates over another buffer.
							item.parked = true
							hide_image(img, entry)
						end
					end
					entries[i] = item
				end
			end

			local function build_layout(heights)
				local figure_specs = {}
				for i = 1, rendered_count do
					local item = entries[i]
					local height = 0
					if not item.placeholder then
						height = heights and heights[i] or item.height or 0
					end
					figure_specs[i] = {
						height = height,
						placeholder = item.placeholder,
						width = item.width or 0,
					}
				end
				return M.compute_cell_layout({
					screen_row = screen_row,
					molten_rows = molten.rows,
					figures = figure_specs,
					max_figures = rendered_count,
					total_figures = total_figures,
				})
			end

			local function apply_pass(layout)
				local degraded = false
				for i, block in ipairs(layout.blocks) do
					local item = entries[i]
					if not item.placeholder and item.img then
						if not displayed then
							hide_image(item.img, entry)
						else
							local ok, err =
								apply_image(item.img, bufnr, win, cell, item.sizing, block.render_offset_top, entry)
							if not ok then
								item.placeholder = true
								item.placeholder_reason = "render failed: " .. tostring(err)
								hide_image(item.img, entry)
								degraded = true
							end
						end
					end
				end
				return degraded
			end

			local layout = build_layout(nil)
			if displayed then
				if apply_pass(layout) then
					layout = build_layout(nil)
					apply_pass(layout)
				end

				-- Reconcile reserved rows to the rendered height after first render.
				local effective = {}
				local any_diff = false
				for i = 1, rendered_count do
					local item = entries[i]
					if not item.placeholder and item.img then
						local rendered = item.img.rendered_geometry
						if type(rendered) == "table" and type(rendered.height) == "number" and rendered.height > 0 then
							local effective_height = math.max(1, math.floor(rendered.height))
							effective[i] = effective_height
							if effective_height ~= item.height then
								any_diff = true
							end
						end
					end
				end
				if any_diff then
					local heights = {}
					for i = 1, rendered_count do
						local item = entries[i]
						if not item.placeholder then
							heights[i] = effective[i] or item.height
						end
					end
					layout = build_layout(heights)
					apply_pass(layout)
				end
			end

			local filler_lines = build_filler_lines(entries, layout, config, total_figures)
			local anchor = M.compute_anchor(cell.end_line, line_count)
			local reservation = upsert_reservation(bufnr, entry, record, cell, layout, filler_lines, anchor, molten)
			summary.cells[record.cell_id] = {
				extmark_id = reservation.extmark_id,
				rows = layout.total_rows,
				blocks = layout.blocks,
				anchor = anchor,
				molten_rows = molten.rows,
				surplus_count = layout.surplus_count,
				entries = entries,
			}
		end
	end

	for cell_id in pairs(entry.reservations) do
		if not keep[cell_id] then
			remove_reservation(bufnr, entry, cell_id)
		end
	end

	notify_visibility_refresh()
	return summary
end

--- Remove all pyworks reservation extmarks/state for a buffer.
function M.clear(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	bufnr = resolve_bufnr(bufnr)
	local entry = state[bufnr]
	if not entry then
		return false
	end
	if vim.api.nvim_buf_is_valid(bufnr) then
		local ns = get_namespace()
		for _, reservation in pairs(entry.reservations) do
			if reservation.extmark_id then
				pcall(vim.api.nvim_buf_del_extmark, bufnr, ns, reservation.extmark_id)
			end
		end
	end
	clear_buffer_images(bufnr, entry)
	state[bufnr] = nil
	notify_visibility_refresh()
	return true
end

function M.get_state(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	return state[resolve_bufnr(bufnr)]
end

M._state = state
M._DEFAULTS = DEFAULTS
M._compute_sizing = M.compute_sizing
M._compute_image_top_row = M.compute_image_top_row
M._compute_render_offset_top = M.compute_render_offset_top
M._compute_anchor = M.compute_anchor
M._compute_cell_layout = M.compute_cell_layout
M._molten_info_at = molten_info_at

local cleanup_group = vim.api.nvim_create_augroup("PyworksInlineFigure", { clear = true })
vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
	group = cleanup_group,
	callback = function(ev)
		M.clear(ev.buf)
	end,
	desc = "Pyworks: clear inline figure reservations on buffer delete/wipeout",
})
vim.api.nvim_create_autocmd("User", {
	group = cleanup_group,
	pattern = "MoltenDeinitPost",
	callback = function(ev)
		local bufnr = ev and type(ev.buf) == "number" and ev.buf > 0 and ev.buf or vim.api.nvim_get_current_buf()
		M.clear(bufnr)
	end,
	desc = "Pyworks: clear inline figure reservations on Molten deinit",
})
vim.api.nvim_create_autocmd("BufReadPost", {
	group = cleanup_group,
	callback = function(ev)
		if state[ev.buf] then
			M.clear(ev.buf)
		end
	end,
	desc = "Pyworks: clear inline figure reservations on buffer reload",
})

return M
