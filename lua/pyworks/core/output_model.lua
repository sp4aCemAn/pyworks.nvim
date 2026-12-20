-- First cut of the pyworks output model (Slice 1c).
--
-- Responsibilities:
--   * stable per-cell identity via zero-width extmarks in the `pyworks_output`
--     namespace (marker line for cells, line 1 for the preamble) planted when
--     a cell is dispatched or observed;
--   * per-cell records: layout copied read-only from core/cell_model, status
--     parsed from Molten's status row, figure records, and seeded output kind +
--     error-history fields ready for Slice 3 classification.
--
-- No UI, no rendering, no Molten dispatch decisions. The model only observes
-- buffer content and (for this first cut) Molten's status/out extmarks. All
-- state is keyed by bufnr and cleaned up on BufDelete, BufWipeout, reload
-- (BufReadPost), and Molten deinit.

local M = {}

local cell_model = require("pyworks.core.cell_model")

local NAMESPACE_NAME = "pyworks_output"
local ERROR_HISTORY_LIMIT = 20

local namespace_id = nil

local function get_namespace()
	if not namespace_id then
		namespace_id = vim.api.nvim_create_namespace(NAMESPACE_NAME)
	end
	return namespace_id
end

local function resolve_bufnr(bufnr)
	if not bufnr or bufnr == 0 then
		return vim.api.nvim_get_current_buf()
	end
	return bufnr
end

-- Per-buffer state:
--   state[bufnr] = {
--     tick = changedtick of the last layout re-index,
--     records = { [extmark_id] = record },
--   }
local state = {}

local function hash_text(text)
	local h = 5381
	for i = 1, #text do
		h = (h * 33 + string.byte(text, i)) % 4294967296
	end
	return string.format("%08x:%d", h, #text)
end

local function cell_fingerprint(bufnr, cell)
	local line_count = vim.api.nvim_buf_line_count(bufnr)
	local start_line = math.max(1, cell.start_line or 1)
	local end_line = math.min(cell.end_line or 0, line_count)
	local content = {}
	if start_line <= end_line then
		content = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
	end
	local body = table.concat(content, "\n")
	local meta = string.format("%s|%s", cell.type or "", cell.marker_text or "")
	return hash_text(meta .. "\0" .. body)
end

local function compute_output_kind(record)
	local has_text = false
	local has_error = record.error ~= nil
	local has_image = #(record.figures or {}) > 0
	for _, output in ipairs(record.outputs or {}) do
		if output.kind == "text" then
			has_text = true
		elseif output.kind == "error" then
			has_error = true
		elseif output.kind == "image" then
			has_image = true
		end
	end
	if has_image and (has_text or has_error) then
		return "mixed"
	end
	if has_image then
		return "image"
	end
	if has_error then
		return "error"
	end
	if has_text then
		return "text"
	end
	return "none"
end

local function apply_cell_layout(record, cell)
	record.index = cell.index
	record.type = cell.type
	record.marker_line = cell.marker_line
	record.marker_text = cell.marker_text
	record.start_line = cell.start_line
	record.end_line = cell.end_line
	record.empty = (cell.start_line or 0) > (cell.end_line or 0)
end

local function new_record(bufnr, id, cell)
	local is_preamble = cell.marker_line == 0
	local record = {
		id = id,
		cell_id = "c" .. tostring(id),
		-- seeded output/error fields ready for Slice 3 classification
		status = "idle",
		exec_count = nil,
		duration_ms = nil,
		old = false,
		raw_status = nil,
		stale = false,
		outputs = {},
		output_kind = "none",
		error = nil,
		error_history = {},
		error_dedupe_key = nil,
		figures = {},
	}
	apply_cell_layout(record, cell)
	record._preamble = is_preamble
	record._fingerprint = cell_fingerprint(bufnr, cell)
	record._had_observation = false
	record._error_keys = {}
	return record
end

local function get_state(bufnr)
	local entry = state[bufnr]
	if not entry then
		entry = { tick = nil, records = {} }
		state[bufnr] = entry
	end
	return entry
end

local function record_matches_cell(record, cell, row)
	if record._preamble then
		return cell.marker_line == 0 and row == 0
	end
	return cell.marker_line > 0 and (row + 1) == cell.marker_line
end

-- Re-index our identity marks against the live cell model. Extmarks follow
-- their marker line through edits above; a deleted marker (merge) leaves its
-- mark off the marker line, so the record is dropped (output cleared).
local function reindex(entry, bufnr)
	local ns = get_namespace()
	local ids = {}
	for id in pairs(entry.records) do
		ids[#ids + 1] = id
	end
	table.sort(ids)

	local claimed = {}
	local removed = {}
	for _, id in ipairs(ids) do
		local record = entry.records[id]
		local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, id, {})
		if not pos or #pos == 0 or pos[1] == nil then
			removed[#removed + 1] = id
		else
			local row = pos[1]
			local cell = cell_model.cell_at(bufnr, row + 1)
			if not cell or not record_matches_cell(record, cell, row) or claimed[cell.index] then
				pcall(vim.api.nvim_buf_del_extmark, bufnr, ns, id)
				removed[#removed + 1] = id
			else
				claimed[cell.index] = id
				apply_cell_layout(record, cell)
				local fingerprint = cell_fingerprint(bufnr, cell)
				if record._fingerprint and record._fingerprint ~= fingerprint then
					record.stale = true
				end
				record._fingerprint = fingerprint
			end
		end
	end

	for _, id in ipairs(removed) do
		entry.records[id] = nil
	end
end

local function sync_layout(entry, bufnr)
	local tick = vim.api.nvim_buf_get_changedtick(bufnr)
	if entry.tick ~= tick then
		reindex(entry, bufnr)
		entry.tick = tick
	end
end

local function find_live_cell_by_index(bufnr, index)
	for _, cell in ipairs(cell_model.for_buffer(bufnr)) do
		if cell.index == index then
			return cell
		end
	end
	return nil
end

local function find_record_for_cell(entry, cell)
	for _, record in pairs(entry.records) do
		local preamble = cell.marker_line == 0
		if record._preamble == preamble and record.index == cell.index then
			if preamble then
				return record
			end
			if record.marker_line == cell.marker_line then
				return record
			end
		end
	end
	return nil
end

local function ensure_identity(entry, bufnr, cell)
	local existing = find_record_for_cell(entry, cell)
	if existing then
		return existing
	end
	local row
	if cell.marker_line == 0 then
		row = 0
	else
		row = cell.marker_line - 1
	end
	local line_count = vim.api.nvim_buf_line_count(bufnr)
	if row < 0 or row >= line_count then
		return nil
	end
	local ns = get_namespace()
	-- Preamble identity stays on line 1; marker-cell identities follow the
	-- marker text when a line is inserted at the very start of the buffer.
	local right_gravity = cell.marker_line > 0
	local id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, { right_gravity = right_gravity })
	local record = new_record(bufnr, id, cell)
	entry.records[id] = record
	return record
end

local function concat_virt_text(chunks)
	local parts = {}
	for i, chunk in ipairs(chunks or {}) do
		parts[i] = chunk[1] or ""
	end
	return table.concat(parts)
end

local function parse_duration_ms(text)
	if type(text) ~= "string" or text == "" then
		return nil
	end
	local total = 0
	local found = false
	for value, unit in text:gmatch("(%d+%.?%d*)%s*([%a]+)") do
		local n = tonumber(value)
		if n then
			if unit == "d" then
				total = total + n * 86400000
				found = true
			elseif unit == "hr" then
				total = total + n * 3600000
				found = true
			elseif unit == "m" then
				total = total + n * 60000
				found = true
			elseif unit == "s" then
				total = total + n * 1000
				found = true
			end
		end
	end
	if not found then
		return nil
	end
	return math.floor(total + 0.5)
end

-- Parse one Molten status row. Accepts:
--   Out[_]: Never Run
--   Out[...}: * On Hold
--   Out[N]: ... Running <time>
--   Out[N]: ✓ Done <time>
--   Out[N]: ✗ Failed <time>
--   [OLD] Out[N]: ...
local function parse_status_row(text)
	if type(text) ~= "string" then
		return nil
	end
	local trimmed = text:match("^%s*(.-)%s*$") or text
	local old = false
	local body = trimmed
	if body:match("^%[OLD%]%s*") then
		old = true
		body = body:gsub("^%[OLD%]%s*", "", 1)
	end
	local exec_str, rest = body:match("^Out%[([^%]]*)%]:%s*(.*)$")
	if not rest then
		return nil
	end
	local exec_count = nil
	if exec_str:match("^%d+$") then
		exec_count = tonumber(exec_str)
	end

	local status, tail
	if rest:match("^Never Run") then
		status = "idle"
		tail = rest:sub(#"Never Run" + 1)
	elseif rest:match("^%* On Hold") then
		status = "queued"
		tail = rest:sub(#"* On Hold" + 1)
	elseif rest:match("^%.%.%. Running") then
		status = "running"
		tail = rest:sub(#"... Running" + 1)
	elseif rest:match("^Running") then
		status = "running"
		tail = rest:sub(#"Running" + 1)
	elseif rest:match("^✓ Done") then
		status = "success"
		tail = rest:sub(#"✓ Done" + 1)
	elseif rest:match("^Done") then
		status = "success"
		tail = rest:sub(#"Done" + 1)
	elseif rest:match("^✗ Failed") then
		status = "error"
		tail = rest:sub(#"✗ Failed" + 1)
	elseif rest:match("^Failed") then
		status = "error"
		tail = rest:sub(#"Failed" + 1)
	else
		return nil
	end

	return {
		raw = trimmed,
		status = status,
		exec_count = exec_count,
		duration_ms = parse_duration_ms(tail),
		old = old,
	}
end

local function push_error_history(record, error_record)
	record._error_keys = record._error_keys or {}
	local key = error_record.key or tostring(#record.error_history + 1)
	if record._error_keys[key] then
		return
	end
	record._error_keys[key] = true
	record.error_history[#record.error_history + 1] = vim.deepcopy(error_record)
	while #record.error_history > ERROR_HISTORY_LIMIT do
		table.remove(record.error_history, 1)
	end
end

local function apply_observation(record, observation)
	local prev_status = record.status
	local parsed = observation.status
	record.status = parsed.status
	record.exec_count = parsed.exec_count
	record.duration_ms = parsed.duration_ms
	record.old = parsed.old
	record.raw_status = parsed.raw
	record._had_observation = true

	if prev_status ~= parsed.status or parsed.status == "running" or parsed.status == "queued" then
		record.stale = false
	end

	record.outputs = {}
	local body = observation.body_text or ""
	if body ~= "" then
		record.outputs[#record.outputs + 1] = {
			kind = "text",
			text = body,
			located = true,
			truncated = false,
		}
	end

	if parsed.status == "error" then
		local key = string.format("%s:%s:0", record.cell_id, tostring(parsed.exec_count or "-"))
		local error_record = {
			kind = "error",
			name = nil,
			message = nil,
			text = "",
			located = false,
			truncated = false,
			missing_lines = nil,
			exec_id = parsed.exec_count,
			key = key,
		}
		record.error = error_record
		record.error_dedupe_key = key
		record.outputs[#record.outputs + 1] = vim.deepcopy(error_record)
		push_error_history(record, error_record)
	else
		record.error = nil
	end

	record.output_kind = compute_output_kind(record)
end

local function molten_namespace()
	local namespaces = vim.api.nvim_get_namespaces()
	return namespaces["molten-extmarks"]
end

local function collect_observations(bufnr)
	local observations = {}
	local ns = molten_namespace()
	if not ns then
		return observations
	end
	local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
	for _, mark in ipairs(marks) do
		local details = mark[4]
		if details then
			local lines = {}
			if type(details.virt_lines) == "table" then
				for _, virt_line in ipairs(details.virt_lines) do
					lines[#lines + 1] = concat_virt_text(virt_line)
				end
			end
			if #lines == 0 and type(details.virt_text) == "table" then
				lines[#lines + 1] = concat_virt_text(details.virt_text)
			end
			if #lines > 0 then
				local status_index, parsed = nil, nil
				for i, line in ipairs(lines) do
					local candidate = parse_status_row(line)
					if candidate then
						status_index = i
						parsed = candidate
						break
					end
				end
				if parsed then
					local row = mark[2]
					local cell = cell_model.cell_at(bufnr, row + 1)
					if cell then
						local body_lines = {}
						for i, line in ipairs(lines) do
							if i ~= status_index then
								body_lines[#body_lines + 1] = line
							end
						end
						local body = table.concat(body_lines, "\n"):gsub("%s+$", "")
						observations[cell.index] = {
							status = parsed,
							body_text = body,
							row = row,
						}
					end
				end
			end
		end
	end
	return observations
end

local function sorted_records(entry)
	local list = {}
	for _, record in pairs(entry.records) do
		list[#list + 1] = record
	end
	table.sort(list, function(a, b)
		if a.marker_line == b.marker_line then
			return a.index < b.index
		end
		if a.marker_line == 0 then
			return true
		end
		if b.marker_line == 0 then
			return false
		end
		return a.marker_line < b.marker_line
	end)
	return list
end

-- Public API ----------------------------------------------------------------

function M.get_namespace()
	vim.validate({})
	return get_namespace()
end

function M.parse_status_row(text)
	vim.validate({ text = { text, "string" } })
	return parse_status_row(text)
end

--- Observe the buffer and (for the first cut) Molten's status rows. Re-indexes
--- identity extmarks, plants identities for observed cells, updates per-cell
--- records, and clears records whose Molten output disappeared. Returns the
--- ordered list of live cell records.
function M.observe(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	bufnr = resolve_bufnr(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return {}
	end
	local entry = get_state(bufnr)
	sync_layout(entry, bufnr)

	local observations = collect_observations(bufnr)
	local observed_ids = {}
	for cell_index, observation in pairs(observations) do
		local cell = find_live_cell_by_index(bufnr, cell_index)
		if cell then
			local record = ensure_identity(entry, bufnr, cell)
			if record then
				apply_observation(record, observation)
				observed_ids[record.id] = true
			end
		end
	end

	-- Output that vanished from Molten (clear/delete/cell removed) is cleared
	-- on the model; identity marks stay for dispatched cells.
	for _, record in pairs(entry.records) do
		if record._had_observation and not observed_ids[record.id] then
			record.status = "idle"
			record.exec_count = nil
			record.duration_ms = nil
			record.old = false
			record.raw_status = nil
			record.outputs = {}
			record.figures = {}
			record.error = nil
			record.error_dedupe_key = nil
			record.output_kind = "none"
			record._had_observation = false
		end
	end

	return sorted_records(entry)
end

-- Alias used by callers that treat observation as a state sync.
function M.sync(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	return M.observe(bufnr)
end

--- Ensure a cell has a stable identity extmark/record. `cell_ref` may be a
--- cell table from core/cell_model (read-only) or its numeric index.
function M.plant_cell(bufnr, cell_ref)
	vim.validate({
		bufnr = { bufnr, "number", true },
		cell_ref = { cell_ref, { "number", "table" } },
	})
	bufnr = resolve_bufnr(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return nil
	end
	local entry = get_state(bufnr)
	sync_layout(entry, bufnr)
	local cell
	if type(cell_ref) == "number" then
		cell = find_live_cell_by_index(bufnr, cell_ref)
	else
		cell = find_live_cell_by_index(bufnr, cell_ref.index)
		if not cell then
			cell = cell_ref
		end
	end
	if not cell then
		return nil
	end
	return ensure_identity(entry, bufnr, cell)
end

--- Record the current figure list for a cell (indexed by the live cell model
--- index). Figure records are copied and seeded with `kind = "image"`.
function M.set_figures(bufnr, cell_index, figures)
	vim.validate({
		bufnr = { bufnr, "number", true },
		cell_index = { cell_index, "number" },
		figures = { figures, "table" },
	})
	bufnr = resolve_bufnr(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return nil
	end
	local entry = get_state(bufnr)
	sync_layout(entry, bufnr)
	local cell = find_live_cell_by_index(bufnr, cell_index)
	if not cell then
		return nil
	end
	local record = ensure_identity(entry, bufnr, cell)
	if not record then
		return nil
	end
	local copied = {}
	for i, figure in ipairs(figures) do
		local item = {}
		for key, value in pairs(figure) do
			if type(key) == "string" and type(value) ~= "function" then
				item[key] = value
			end
		end
		item.kind = figure.kind or "image"
		item.index = figure.index or i
		copied[i] = item
	end
	record.figures = copied
	record.output_kind = compute_output_kind(record)
	return record
end

--- Clear all model state for a buffer and delete its identity extmarks.
function M.reset(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	bufnr = resolve_bufnr(bufnr)
	local entry = state[bufnr]
	if not entry then
		return false
	end
	if vim.api.nvim_buf_is_valid(bufnr) then
		local ns = get_namespace()
		for id in pairs(entry.records) do
			pcall(vim.api.nvim_buf_del_extmark, bufnr, ns, id)
		end
	end
	state[bufnr] = nil
	return true
end

function M.clear(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	return M.reset(bufnr)
end

-- Lookup helper for presentation/tests.
function M.get_record(bufnr, cell_id)
	vim.validate({
		bufnr = { bufnr, "number", true },
		cell_id = { cell_id, { "string", "number" } },
	})
	local bufnr_resolved = resolve_bufnr(bufnr)
	local entry = state[bufnr_resolved]
	if not entry then
		return nil
	end
	if type(cell_id) == "string" then
		for _, record in pairs(entry.records) do
			if record.cell_id == cell_id then
				return record
			end
		end
		return nil
	end
	return entry.records[cell_id]
end

M._state = state
M._parse_status_row = parse_status_row
M._compute_output_kind = compute_output_kind

local cleanup_group = vim.api.nvim_create_augroup("PyworksOutputModel", { clear = true })
vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
	group = cleanup_group,
	callback = function(ev)
		M.reset(ev.buf)
	end,
	desc = "Pyworks: clear output model state on buffer delete/wipeout",
})
vim.api.nvim_create_autocmd("User", {
	group = cleanup_group,
	pattern = "MoltenDeinitPost",
	callback = function(ev)
		local bufnr = ev and type(ev.buf) == "number" and ev.buf > 0 and ev.buf or vim.api.nvim_get_current_buf()
		M.reset(bufnr)
	end,
	desc = "Pyworks: clear output model state on Molten deinit",
})
vim.api.nvim_create_autocmd("BufReadPost", {
	group = cleanup_group,
	callback = function(ev)
		if state[ev.buf] then
			M.reset(ev.buf)
		end
	end,
	desc = "Pyworks: clear output model state on buffer reload",
})

return M
