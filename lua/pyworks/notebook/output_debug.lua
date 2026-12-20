-- Placement-and-visibility inspector for inline figure output.
--
-- :PyworksOutputDebug dumps, for the current cell:
--   * extmarks in both namespaces (`molten-extmarks`, `pyworks_output`) on
--     the cell's anchor rows (creation order, virt_lines/virt_text counts),
--   * every image.nvim image object (id, geometry, rendered_geometry, flags),
--   * the computed expected top row from the §2.1 reserved-block formula,
--   * the tmux environment (TMUX/TMUX_PANE, allow-passthrough, focus-events,
--     captured pane/window and the visibility fallback state).
--
-- `collect()` may be called from any context; all optional modules/probes are
-- pcall-guarded and tmux values come from the async capture owned by
-- `pyworks.image.visibility` — no subprocess runs on the UI thread here.
-- `format()` is a pure formatter over the report table; `to_json()` returns
-- the machine-readable report for agents.

local M = {}

local SCHEMA = "pyworks.output_debug/1"
local FORMULA = "screenpos(win, L, 1).row + 1 + m + sum(H + 1 for preceding figures)"

local function as_table(value)
	return type(value) == "table" and value or {}
end

local function format_value(value)
	if value == nil then
		return "nil"
	end
	if type(value) == "string" then
		return value
	end
	if type(value) == "table" then
		local parts = {}
		for _, item in ipairs(value) do
			parts[#parts + 1] = tostring(item)
		end
		return table.concat(parts, ",")
	end
	return tostring(value)
end

local function format_geometry(geometry)
	if type(geometry) ~= "table" then
		return "nil"
	end
	return string.format(
		"x=%s y=%s w=%s h=%s",
		format_value(geometry.x),
		format_value(geometry.y),
		format_value(geometry.width),
		format_value(geometry.height)
	)
end

local function normalize_geometry(geometry)
	if type(geometry) ~= "table" then
		return nil
	end
	return {
		x = tonumber(geometry.x),
		y = tonumber(geometry.y),
		width = tonumber(geometry.width),
		height = tonumber(geometry.height),
	}
end

local function normalize_extmark(entry, order)
	local details = type(entry[4]) == "table" and entry[4] or {}
	local item = {
		id = entry[1],
		order = order,
		row0 = entry[2],
		row = (tonumber(entry[2]) or 0) + 1,
		col = entry[3],
		priority = tonumber(details.priority),
		right_gravity = details.right_gravity,
		invalid = details.invalid,
		virt_text_pos = details.virt_text_pos,
		end_col = details.end_col,
	}
	if details.end_row ~= nil then
		item.end_row = details.end_row + 1
		item.end_row0 = details.end_row
	end
	if type(details.virt_lines) == "table" then
		local lines = {}
		for _, line in ipairs(details.virt_lines) do
			local parts = {}
			if type(line) == "table" then
				for _, chunk in ipairs(line) do
					if type(chunk) == "table" then
						parts[#parts + 1] = tostring(chunk[1] or "")
					else
						parts[#parts + 1] = tostring(chunk)
					end
				end
			end
			lines[#lines + 1] = table.concat(parts)
		end
		item.virt_lines_count = #lines
		item.virt_lines_first = lines[1]
		item.virt_lines = lines
	end
	if type(details.virt_text) == "table" then
		local parts = {}
		for _, chunk in ipairs(details.virt_text) do
			if type(chunk) == "table" then
				parts[#parts + 1] = tostring(chunk[1] or "")
			else
				parts[#parts + 1] = tostring(chunk)
			end
		end
		item.virt_text = table.concat(parts)
	end
	return item
end

local function collect_ns_extmarks(bufnr, ns_id, first_row0, last_row0, note_prefix, notes)
	if type(ns_id) ~= "number" then
		notes[#notes + 1] = note_prefix .. " namespace absent"
		return {}
	end
	local ok, raw = pcall(vim.api.nvim_buf_get_extmarks, bufnr, ns_id, 0, -1, { details = true })
	if not ok then
		notes[#notes + 1] = note_prefix .. " extmark read failed: " .. tostring(raw)
		return {}
	end
	local result = {}
	for _, entry in ipairs(raw or {}) do
		local row0 = entry[2]
		if type(row0) == "number" and row0 >= first_row0 and row0 <= last_row0 then
			result[#result + 1] = normalize_extmark(entry, #result + 1)
		end
	end
	return result
end

local function image_height(img)
	local rendered = img.rendered_geometry
	if type(rendered) == "table" and type(rendered.height) == "number" and rendered.height > 0 then
		return rendered.height, "rendered_geometry"
	end
	if type(img.geometry) == "table" and type(img.geometry.height) == "number" and img.geometry.height > 0 then
		return img.geometry.height, "geometry"
	end
	return 0, "none"
end

-- Pure expected-top-row computation per proposal §2.1:
--   image top row = screenpos(win, L, 1).row + 1 + m
--                   + sum over preceding figures of (H + 1)
-- `input = { screen_row?, molten_rows?, figures = { { id?, height?, height_source? } } }`.
function M.compute_expected(input)
	vim.validate({ input = { input, "table" } })
	local screen_row = tonumber(input.screen_row)
	if screen_row and screen_row <= 0 then
		screen_row = nil
	end
	local molten_rows = tonumber(input.molten_rows) or 0
	local base = nil
	if screen_row then
		base = screen_row + 1 + molten_rows
	end
	local expected = {
		formula = FORMULA,
		screen_row = screen_row,
		molten_rows = molten_rows,
		base_top_row = base,
		total_preceding_rows = 0,
		figures = {},
	}
	local running = 0
	for _, fig in ipairs(as_table(input.figures)) do
		local height = tonumber(fig.height) or 0
		expected.figures[#expected.figures + 1] = {
			id = fig.id,
			height = height,
			height_source = fig.height_source,
			preceding_rows = running,
			expected_top_row = base and (base + running) or nil,
		}
		running = running + height + 1
	end
	expected.total_preceding_rows = running
	return expected
end

local function collect_images(image_module, notes)
	local list = {}
	if type(image_module) ~= "table" then
		notes[#notes + 1] = "image module unavailable"
		return list
	end
	local raw = nil
	if type(image_module.get_images) == "function" then
		local ok, result = pcall(image_module.get_images)
		if ok and type(result) == "table" then
			raw = result
		end
	end
	if not raw and type(image_module.state) == "table" and type(image_module.state.images) == "table" then
		raw = {}
		for _, img in pairs(image_module.state.images) do
			if type(img) == "table" then
				raw[#raw + 1] = img
			end
		end
	end
	if not raw then
		notes[#notes + 1] = "image module exposes no images accessor"
		return list
	end
	for index, img in ipairs(raw) do
		if type(img) == "table" then
			list[#list + 1] = {
				order = index,
				id = img.id ~= nil and tostring(img.id) or nil,
				internal_id = tonumber(img.internal_id),
				buffer = tonumber(img.buffer),
				window = tonumber(img.window),
				geometry = normalize_geometry(img.geometry),
				rendered_geometry = normalize_geometry(img.rendered_geometry),
				inline = img.inline == true,
				with_virtual_padding = img.with_virtual_padding == true,
				is_rendered = img.is_rendered == true,
				render_offset_top = tonumber(img.render_offset_top),
				overlap = img.overlap,
				path = img.original_path or img.path,
			}
		end
	end
	table.sort(list, function(a, b)
		if a.internal_id and b.internal_id and a.internal_id ~= b.internal_id then
			return a.internal_id < b.internal_id
		end
		return a.order < b.order
	end)
	return list
end

local function collect_tmux(notes)
	local ok, visibility = pcall(require, "pyworks.image.visibility")
	if ok and type(visibility) == "table" and type(visibility.get_tmux_info) == "function" then
		local call_ok, info = pcall(visibility.get_tmux_info)
		if call_ok and type(info) == "table" then
			return info
		end
	end
	notes[#notes + 1] = "visibility module unavailable; tmux info from environment only"
	return {
		is_tmux = vim.env.TMUX ~= nil and vim.env.TMUX ~= "",
		env = {
			TERM = vim.env.TERM,
			TMUX = vim.env.TMUX,
			TMUX_PANE = vim.env.TMUX_PANE,
		},
		source = "environment",
	}
end

-- Collect a structured report for the current cell. `opts = { bufnr?, winid?, line?, image_module? }`.
function M.collect(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local notes = {}
	local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
	if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) then
		notes[#notes + 1] = "invalid or missing buffer"
		return {
			schema = SCHEMA,
			bufnr = bufnr,
			cursor = {},
			cell = nil,
			namespaces = {},
			extmarks = { molten_extmarks = {}, pyworks_output = {}, on_anchor_row = { molten = {}, pyworks = {} } },
			expected = M.compute_expected({ figures = {} }),
			images = {},
			tmux = collect_tmux(notes),
			notes = notes,
		}
	end

	local current = bufnr == vim.api.nvim_get_current_buf()
	local winid = opts.winid
	if winid == nil then
		winid = current and vim.api.nvim_get_current_win() or nil
		if winid == nil then
			local bufwin = vim.fn.bufwinid(bufnr)
			if type(bufwin) == "number" and bufwin > 0 then
				winid = bufwin
			end
		end
	end
	if type(winid) ~= "number" or not vim.api.nvim_win_is_valid(winid) then
		winid = nil
	end

	local cursor_line = opts.line
	if type(cursor_line) ~= "number" then
		if current then
			cursor_line = vim.api.nvim_win_get_cursor(0)[1]
		else
			cursor_line = 1
		end
	end
	local cursor_col = current and vim.api.nvim_win_get_cursor(0)[2] or 0

	local cell = nil
	local empty_model = false
	local ok_model, cell_model = pcall(require, "pyworks.core.cell_model")
	if ok_model and type(cell_model) == "table" and type(cell_model.cell_at) == "function" then
		local ok_cell, found = pcall(cell_model.cell_at, bufnr, cursor_line)
		if ok_cell and type(found) == "table" then
			cell = found
		elseif not ok_cell then
			notes[#notes + 1] = "cell_model.cell_at failed: " .. tostring(found)
		end
	else
		empty_model = true
		notes[#notes + 1] = "cell_model unavailable; inspecting current line only"
	end

	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local anchor_line = cursor_line
	if cell then
		local candidate = cell.end_line
		if type(candidate) ~= "number" or candidate < 1 then
			candidate = cell.marker_line
		end
		if type(candidate) ~= "number" or candidate < 1 then
			candidate = cursor_line
		end
		anchor_line = candidate
	end
	anchor_line = math.max(1, math.min(anchor_line, math.max(line_count, 1)))

	local cell_start_line = cursor_line
	if cell then
		local candidate = cell.start_line
		if type(candidate) ~= "number" or candidate < 1 or candidate > anchor_line then
			candidate = cell.marker_line
		end
		if type(candidate) ~= "number" or candidate < 1 then
			candidate = anchor_line
		end
		cell_start_line = candidate
	end
	local first_row0 = math.max(0, math.min(cell_start_line, anchor_line) - 1)
	local last_row0 = math.max(first_row0, anchor_line - 1)
	if empty_model then
		first_row0 = math.max(0, anchor_line - 1)
		last_row0 = first_row0
	end

	local namespaces = vim.api.nvim_get_namespaces()
	local molten_ns = namespaces["molten-extmarks"]
	local pyworks_ns = namespaces["pyworks_output"]
	local molten_marks = collect_ns_extmarks(bufnr, molten_ns, first_row0, last_row0, "molten-extmarks", notes)
	local pyworks_marks = collect_ns_extmarks(bufnr, pyworks_ns, first_row0, last_row0, "pyworks_output", notes)

	local on_anchor = { molten = {}, pyworks = {} }
	local molten_status_rows = 0
	for _, mark in ipairs(molten_marks) do
		if mark.row0 == anchor_line - 1 then
			on_anchor.molten[#on_anchor.molten + 1] = mark
			molten_status_rows = molten_status_rows + (tonumber(mark.virt_lines_count) or 0)
		end
	end
	for _, mark in ipairs(pyworks_marks) do
		if mark.row0 == anchor_line - 1 then
			on_anchor.pyworks[#on_anchor.pyworks + 1] = mark
		end
	end

	local screen = nil
	if winid then
		local ok_pos, pos = pcall(vim.fn.screenpos, winid, anchor_line, 1)
		if ok_pos and type(pos) == "table" and tonumber(pos.row) and pos.row > 0 then
			screen = { row = pos.row, col = pos.col or 0 }
		else
			notes[#notes + 1] = "screenpos unavailable (headless or anchor line not visible)"
		end
	else
		notes[#notes + 1] = "no window displaying buffer; screenpos unavailable"
	end

	local image_module = opts.image_module
	if image_module == nil then
		local ok_img, loaded = pcall(require, "image")
		if ok_img then
			image_module = loaded
		end
	end
	local images = collect_images(image_module, notes)
	local expected_figures = {}
	for _, img in ipairs(images) do
		img.in_current_cell = img.buffer == bufnr
			and img.geometry ~= nil
			and img.geometry.y ~= nil
			and img.geometry.y >= first_row0
			and img.geometry.y <= last_row0
		img.on_anchor_row = img.in_current_cell and img.geometry.y == anchor_line - 1
		if img.on_anchor_row and (winid == nil or img.window == nil or img.window == winid) then
			local height, source = image_height(img)
			expected_figures[#expected_figures + 1] = {
				id = img.id,
				height = height,
				height_source = source,
			}
		end
	end

	local expected = M.compute_expected({
		screen_row = screen and screen.row or nil,
		molten_rows = molten_status_rows,
		figures = expected_figures,
	})

	return {
		schema = SCHEMA,
		bufnr = bufnr,
		winid = winid,
		cursor = { line = cursor_line, col = cursor_col },
		cell = cell and {
			index = cell.index,
			type = cell.type,
			marker_line = cell.marker_line,
			start_line = cell.start_line,
			end_line = cell.end_line,
			anchor_line = anchor_line,
			anchor_row0 = anchor_line - 1,
		} or nil,
		namespaces = {
			molten_extmarks = molten_ns,
			pyworks_output = pyworks_ns,
		},
		extmarks = {
			first_row = first_row0 + 1,
			last_row = last_row0 + 1,
			anchor_row = anchor_line,
			molten_extmarks = molten_marks,
			pyworks_output = pyworks_marks,
			on_anchor_row = on_anchor,
		},
		molten_status_rows = molten_status_rows,
		screen = screen,
		expected = expected,
		images = images,
		tmux = collect_tmux(notes),
		notes = notes,
	}
end

-- Pure formatter over the report table. Never errors on missing fields.
function M.format(report)
	vim.validate({ report = { report, "table" } })
	report = as_table(report)
	local lines = {}
	local function add(line)
		lines[#lines + 1] = line
	end
	local function add_list(label, items, render)
		local list = as_table(items)
		add(string.format("%s (%d):", label, #list))
		for index, item in ipairs(list) do
			add(string.format("  [%d] %s", index, render(item)))
		end
	end

	add(string.format("Pyworks output debug (%s)", format_value(report.schema or SCHEMA)))
	local cursor = as_table(report.cursor)
	add(
		string.format(
			"Buffer %s window %s cursor %s:%s",
			format_value(report.bufnr),
			format_value(report.winid),
			format_value(cursor.line),
			format_value(cursor.col)
		)
	)

	local cell = report.cell
	if type(cell) == "table" then
		add(
			string.format(
				"Cell %s [%s] lines %s-%s anchor line %s (row0 %s)",
				format_value(cell.index),
				format_value(cell.type),
				format_value(cell.start_line),
				format_value(cell.end_line),
				format_value(cell.anchor_line),
				format_value(cell.anchor_row0)
			)
		)
	else
		add("Cell: none")
	end

	local namespaces = as_table(report.namespaces)
	add(
		string.format(
			"Namespaces: molten-extmarks=%s pyworks_output=%s",
			format_value(namespaces.molten_extmarks),
			format_value(namespaces.pyworks_output)
		)
	)

	local extmarks = as_table(report.extmarks)
	local function render_mark(mark)
		local details = {
			string.format("id=%s", format_value(mark.id)),
			string.format("row=%s", format_value(mark.row)),
			string.format("col=%s", format_value(mark.col)),
			string.format("order=%s", format_value(mark.order)),
		}
		if mark.virt_lines_count ~= nil then
			details[#details + 1] = string.format("virt_lines=%s", format_value(mark.virt_lines_count))
		end
		if mark.virt_lines_first ~= nil then
			details[#details + 1] = string.format("first=%q", tostring(mark.virt_lines_first))
		end
		if mark.virt_text ~= nil then
			details[#details + 1] = string.format("virt_text=%q", tostring(mark.virt_text))
		end
		if mark.priority ~= nil then
			details[#details + 1] = string.format("priority=%s", format_value(mark.priority))
		end
		return table.concat(details, " ")
	end
	add(
		string.format(
			"Extmark rows inspected: %s-%s (anchor row %s)",
			format_value(extmarks.first_row),
			format_value(extmarks.last_row),
			format_value(extmarks.anchor_row)
		)
	)
	add_list("Extmarks molten-extmarks", extmarks.molten_extmarks, render_mark)
	add_list("Extmarks pyworks_output", extmarks.pyworks_output, render_mark)
	local on_anchor = as_table(extmarks.on_anchor_row)
	add_list("Anchor-row molten-extmarks", on_anchor.molten, render_mark)
	add_list("Anchor-row pyworks_output", on_anchor.pyworks, render_mark)
	add(string.format("Molten status rows (m): %s", format_value(report.molten_status_rows)))

	local screen = report.screen
	if type(screen) == "table" then
		add(string.format("screenpos(win, L, 1): row=%s col=%s", format_value(screen.row), format_value(screen.col)))
	else
		add("screenpos(win, L, 1): unavailable")
	end

	local expected = as_table(report.expected)
	add(string.format("Expected top row: %s", format_value(expected.base_top_row)))
	add(string.format("  formula: %s", format_value(expected.formula or FORMULA)))
	add_list("  expected figures", expected.figures, function(fig)
		return string.format(
			"id=%s height=%s (%s) preceding_rows=%s expected_top_row=%s",
			format_value(fig.id),
			format_value(fig.height),
			format_value(fig.height_source),
			format_value(fig.preceding_rows),
			format_value(fig.expected_top_row)
		)
	end)

	add_list("Images", report.images, function(img)
		return table.concat({
			string.format("id=%s", format_value(img.id)),
			string.format("internal_id=%s", format_value(img.internal_id)),
			string.format("buffer=%s", format_value(img.buffer)),
			string.format("window=%s", format_value(img.window)),
			"geometry=(" .. format_geometry(img.geometry) .. ")",
			"rendered=(" .. format_geometry(img.rendered_geometry) .. ")",
			string.format("inline=%s", format_value(img.inline)),
			string.format("with_virtual_padding=%s", format_value(img.with_virtual_padding)),
			string.format("is_rendered=%s", format_value(img.is_rendered)),
			string.format("render_offset_top=%s", format_value(img.render_offset_top)),
			string.format("overlap=%s", format_value(img.overlap)),
			string.format("in_current_cell=%s", format_value(img.in_current_cell)),
			string.format("on_anchor_row=%s", format_value(img.on_anchor_row)),
			string.format("path=%s", format_value(img.path)),
		}, " ")
	end)

	local tmux = as_table(report.tmux)
	local env = as_table(tmux.env)
	add("Tmux:")
	add(
		string.format(
			"  is_tmux=%s TERM=%s TMUX=%s TMUX_PANE=%s",
			format_value(tmux.is_tmux),
			format_value(env.TERM),
			format_value(env.TMUX),
			format_value(env.TMUX_PANE)
		)
	)
	add(
		string.format(
			"  allow_passthrough=%s focus_events=%s",
			format_value(tmux.allow_passthrough),
			format_value(tmux.focus_events)
		)
	)
	add(
		string.format(
			"  pane=%s window=%s session=%s pane_pos=(%s,%s) captured_window=%s active_window=%s matches=%s",
			format_value(tmux.pane_id),
			format_value(tmux.window_name),
			format_value(tmux.session_name),
			format_value(tmux.pane_left),
			format_value(tmux.pane_top),
			format_value(tmux.window_id),
			format_value(tmux.active_window_id),
			format_value(tmux.window_matches)
		)
	)
	add(
		string.format(
			"  capture_ready=%s pending=%s repaired_marker=%s repaired_pane=%s poll_ms=%s fallback_timer=%s",
			format_value(tmux.capture_ready),
			format_value(tmux.capture_pending),
			format_value(tmux.repaired_tmux_marker),
			format_value(tmux.repaired_tmux_pane),
			format_value(tmux.poll_interval_ms),
			format_value(tmux.fallback_timer_running)
		)
	)
	add(
		string.format(
			"  active_pane=%s pane_matches=%s effective_poll_ms=%s",
			format_value(tmux.active_pane_id),
			format_value(tmux.pane_matches),
			format_value(tmux.effective_poll_interval_ms)
		)
	)

	local notes = as_table(report.notes)
	if #notes > 0 then
		add("Notes:")
		for _, note in ipairs(notes) do
			add("  - " .. tostring(note))
		end
	end
	return lines
end

-- Machine-readable report for agents.
function M.to_json(report)
	vim.validate({ report = { report, "table" } })
	local ok, encoded = pcall(vim.json.encode, report)
	if ok and type(encoded) == "string" then
		return encoded
	end
	local fallback_ok, fallback = pcall(vim.json.encode, { schema = SCHEMA, error = tostring(encoded) })
	if fallback_ok and type(fallback) == "string" then
		return fallback
	end
	return '{"schema":"' .. SCHEMA .. '","error":"encode failed"}'
end

-- Collect + render. `opts = { json?: boolean, bufnr?, winid?, line?, image_module? }`.
function M.run(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local report = M.collect(opts)
	if opts.json then
		return M.to_json(report), report
	end
	return table.concat(M.format(report), "\n"), report
end

M._normalize_extmark = normalize_extmark
M._collect_images = collect_images

return M
