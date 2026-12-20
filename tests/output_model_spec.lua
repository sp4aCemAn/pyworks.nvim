-- Tests for the first-cut pyworks output model (Slice 1c).

describe("core output_model", function()
	local model
	local cell_model
	local cell_engine
	local bufnr
	local molten_ns

	local function make_buf(lines)
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.api.nvim_set_current_buf(buf)
		return buf
	end

	local function stamp_molten(buf, row, lines, id)
		local virt_lines = {}
		for _, line in ipairs(lines) do
			virt_lines[#virt_lines + 1] = { { line, "Comment" } }
		end
		return vim.api.nvim_buf_set_extmark(buf, molten_ns, row, 0, {
			id = id,
			virt_lines = virt_lines,
		})
	end

	before_each(function()
		package.loaded["pyworks.core.cell_model"] = nil
		package.loaded["pyworks.core.cell_engine"] = nil
		package.loaded["pyworks.core.output_model"] = nil
		cell_engine = require("pyworks.core.cell_engine")
		cell_engine.configure({ cell_marker = "# %%" })
		cell_model = require("pyworks.core.cell_model")
		model = require("pyworks.core.output_model")
		molten_ns = vim.api.nvim_create_namespace("molten-extmarks")
		bufnr = make_buf({
			"p = 0",
			"# %%",
			"a = 1",
			"# %%",
			"b = 2",
		})
	end)

	after_each(function()
		if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		cell_engine.configure({ cell_marker = "# %%" })
	end)

	describe("parse_status_row", function()
		it("parses all Molten status-row shapes", function()
			local cases = {
				{ "Out[_]: Never Run", status = "idle", exec = nil, old = false, duration = nil },
				{ "Out[...]: * On Hold", status = "queued", exec = nil, old = false, duration = nil },
				{ "Out[3]: ... Running 1.2s", status = "running", exec = 3, old = false, duration = 1200 },
				{ "Out[7]: ✓ Done 1.2s", status = "success", exec = 7, old = false, duration = 1200 },
				{ "Out[7]: ✓ Done 1m 2.3s", status = "success", exec = 7, old = false, duration = 62300 },
				{ "Out[8]: ✗ Failed 0.8s", status = "error", exec = 8, old = false, duration = 800 },
				{ "[OLD] Out[12]: ✓ Done 0.10s", status = "success", exec = 12, old = true, duration = 100 },
				{ "Out[2]: Done", status = "success", exec = 2, old = false, duration = nil },
				{ "Out[4]: Failed", status = "error", exec = 4, old = false, duration = nil },
			}
			for _, case in ipairs(cases) do
				local parsed = model.parse_status_row(case[1])
				assert.is_not_nil(parsed, "expected parse for " .. case[1])
				assert.equals(case.status, parsed.status)
				assert.equals(case.exec, parsed.exec_count)
				assert.equals(case.old, parsed.old)
				assert.equals(case.duration, parsed.duration_ms)
			end
		end)

		it("returns nil for non-status text", function()
			assert.is_nil(model.parse_status_row("hello"))
			assert.is_nil(model.parse_status_row("Traceback (most recent call last):"))
			assert.is_nil(model.parse_status_row("Out[1]: something else"))
		end)
	end)

	describe("stable cell identity", function()
		it("plants zero-width identity extmarks on marker lines (and line 1 for the preamble)", function()
			model.plant_cell(bufnr, 0)
			model.plant_cell(bufnr, 1)
			model.plant_cell(bufnr, 2)
			local ns = model.get_namespace()
			local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
			-- preamble line 1 (row 0), cell 1 marker line 2 (row 1), cell 2 marker line 4 (row 3)
			local rows = {}
			for _, mark in ipairs(marks) do
				rows[mark[2]] = true
				assert.equals(0, mark[3], "identity extmarks are zero-width at col 0")
				assert.is_nil(mark[4].virt_lines)
				assert.is_nil(mark[4].virt_text)
			end
			assert.is_true(rows[0])
			assert.is_true(rows[1])
			assert.is_true(rows[3])
		end)

		it("keeps the same cell_id and follows edits above", function()
			model.plant_cell(bufnr, 1)
			model.plant_cell(bufnr, 2)
			local records = model.observe(bufnr)
			assert.equals(2, #records)
			local c1, c2 = records[1], records[2]
			assert.equals("c" .. c1.id, c1.cell_id)
			assert.equals("c" .. c2.id, c2.cell_id)
			local id1, id2 = c1.cell_id, c2.cell_id
			local marker1 = c1.marker_line
			assert.equals(2, marker1)

			-- Insert two lines above everything: identities move with their cells.
			vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "# top", "# top2" })
			local moved = model.observe(bufnr)
			local find = function(cell_id)
				for _, r in ipairs(moved) do
					if r.cell_id == cell_id then
						return r
					end
				end
			end
			local m1, m2 = find(id1), find(id2)
			assert.is_not_nil(m1)
			assert.is_not_nil(m2)
			assert.equals(marker1 + 2, m1.marker_line)
			assert.equals(id2, m2.cell_id)
		end)

		it("does not mutate read-only cell_model cells", function()
			local before = vim.deepcopy(cell_model.for_buffer(bufnr))
			model.plant_cell(bufnr, 1)
			model.observe(bufnr)
			local after = cell_model.for_buffer(bufnr)
			assert.same(before, after)
		end)

		it("drops a cell record when its marker line is deleted (merge)", function()
			model.plant_cell(bufnr, 1)
			model.plant_cell(bufnr, 2)
			local records = model.observe(bufnr)
			assert.equals(2, #records)
			local id2 = records[2].id
			assert.is_not_nil(model._state[bufnr].records[id2])

			-- Remove the second cell's marker line (line 4).
			vim.api.nvim_buf_set_lines(bufnr, 3, 4, false, {})
			local remaining = model.observe(bufnr)
			assert.equals(1, #remaining)
			assert.is_nil(model._state[bufnr].records[id2])
		end)
	end)

	describe("observations", function()
		it("observes status/body from Molten and seeds text output kind", function()
			model.plant_cell(bufnr, 1)
			stamp_molten(bufnr, 2, { "Out[7]: ✓ Done 1.2s", "hello" })
			local records = model.observe(bufnr)
			local rec
			for _, r in ipairs(records) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.is_not_nil(rec)
			assert.equals("success", rec.status)
			assert.equals(7, rec.exec_count)
			assert.equals(1200, rec.duration_ms)
			assert.equals("text", rec.output_kind)
			assert.equals(1, #rec.outputs)
			assert.equals("text", rec.outputs[1].kind)
			assert.equals("hello", rec.outputs[1].text)
			assert.is_false(rec.outputs[1].truncated)
		end)

		it("seeds error output + error_history ready for Slice 3 classification", function()
			model.plant_cell(bufnr, 1)
			local id = stamp_molten(bufnr, 2, { "Out[8]: ✗ Failed 0.8s", "[Error] E: x", "Traceback:" })
			local records = model.observe(bufnr)
			local rec
			for _, r in ipairs(records) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.equals("error", rec.status)
			assert.equals("error", rec.output_kind)
			assert.is_not_nil(rec.error)
			assert.equals("error", rec.error.kind)
			assert.is_false(rec.error.located)
			assert.is_false(rec.error.truncated)
			assert.equals(8, rec.error.exec_id)
			local has_error_output = false
			for _, output in ipairs(rec.outputs) do
				if output.kind == "error" then
					has_error_output = true
				end
			end
			assert.is_true(has_error_output, "outputs list must carry a seeded error entry")
			assert.equals(1, #rec.error_history)
			assert.equals(rec.error.key, rec.error_history[1].key)
			assert.is_truthy(rec.error_dedupe_key)

			-- Re-observing the same row does not duplicate history.
			model.observe(bufnr)
			assert.equals(1, #rec.error_history)

			-- New failed execution adds a history entry.
			stamp_molten(bufnr, 2, { "Out[9]: ✗ Failed 0.2s" }, id)
			rec = nil
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.equals(9, rec.exec_count)
			assert.equals(2, #rec.error_history)
		end)

		it("marks a cell stale when its source changes but not when only lines above move", function()
			model.plant_cell(bufnr, 1)
			local rec
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.is_false(rec.stale)
			vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "# inserted above" })
			rec = nil
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.is_false(rec.stale, "line shifts above must not mark the cell stale")
			-- Edit content line of cell 1 (now line 4).
			vim.api.nvim_buf_set_lines(bufnr, 3, 4, false, { "a = 99" })
			rec = nil
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.is_true(rec.stale, "editing the cell source marks it stale")
		end)
	end)

	describe("figure records", function()
		it("stores figure records with kind=image and reports output_kind", function()
			model.set_figures(bufnr, 1, {
				{
					id = "virt-/tmp/a.png",
					image_id = "virt-/tmp/a.png",
					path = "/tmp/a.png",
					width = 640,
					height = 480,
				},
			})
			local records = model.observe(bufnr)
			local rec
			for _, r in ipairs(records) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.is_not_nil(rec)
			assert.equals(1, #rec.figures)
			assert.equals("image", rec.figures[1].kind)
			assert.equals("virt-/tmp/a.png", rec.figures[1].image_id)
			assert.equals("image", rec.output_kind)
			assert.is_not_nil(rec.error_history)
			assert.same({}, rec.error_history)
		end)

		it("clears figures/outputs when Molten output disappears", function()
			local id = stamp_molten(bufnr, 2, { "Out[1]: ✓ Done 0.1s" })
			model.set_figures(bufnr, 1, { { id = "virt-/tmp/a.png", image_id = "virt-/tmp/a.png" } })
			local rec
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.equals(1, #rec.figures)
			vim.api.nvim_buf_del_extmark(bufnr, molten_ns, id)
			for _, r in ipairs(model.observe(bufnr)) do
				if r.index == 1 then
					rec = r
				end
			end
			assert.equals("idle", rec.status)
			assert.same({}, rec.figures)
			assert.same({}, rec.outputs)
			assert.equals("none", rec.output_kind)
		end)
	end)

	describe("cleanup", function()
		it("cleans up on BufDelete and BufWipeout (F16)", function()
			model.plant_cell(bufnr, 1)
			assert.is_not_nil(model._state[bufnr])
			vim.api.nvim_exec_autocmds("BufDelete", { buffer = bufnr })
			assert.is_nil(model._state[bufnr])

			model.plant_cell(bufnr, 1)
			assert.is_not_nil(model._state[bufnr])
			vim.api.nvim_exec_autocmds("BufWipeout", { buffer = bufnr })
			assert.is_nil(model._state[bufnr])
		end)

		it("cleans up on Molten deinit and buffer reload, keeping other buffers intact", function()
			local other = make_buf({ "# %%", "x = 1" })
			vim.api.nvim_set_current_buf(bufnr)
			model.plant_cell(bufnr, 1)
			model.plant_cell(other, 1)
			assert.is_not_nil(model._state[bufnr])
			assert.is_not_nil(model._state[other])

			vim.api.nvim_set_current_buf(bufnr)
			vim.cmd("doautocmd User MoltenDeinitPost")
			assert.is_nil(model._state[bufnr])
			assert.is_not_nil(model._state[other], "other buffers must not be cleared by deinit")

			model.plant_cell(bufnr, 1)
			vim.api.nvim_exec_autocmds("BufReadPost", { buffer = bufnr })
			assert.is_nil(model._state[bufnr])
			vim.api.nvim_set_current_buf(other)
			vim.api.nvim_buf_delete(other, { force = true })
		end)

		it("MoltenDeinitPost cleans the event buffer rather than the current buffer", function()
			local target = make_buf({ "# %%", "x = 1" })
			local current = make_buf({ "# %%", "y = 2" })
			vim.api.nvim_set_current_buf(current)
			model.plant_cell(target, 1)
			model.plant_cell(current, 1)
			assert.is_not_nil(model._state[target])
			assert.is_not_nil(model._state[current])

			local autocmds = vim.api.nvim_get_autocmds({
				group = "PyworksOutputModel",
				event = "User",
				pattern = "MoltenDeinitPost",
			})
			assert.is_true(#autocmds > 0)
			for _, au in ipairs(autocmds) do
				assert.is_function(au.callback)
				au.callback({ buf = target })
			end
			assert.is_nil(model._state[target])
			assert.is_not_nil(model._state[current], "current buffer must not be cleared")
			assert.equals(current, vim.api.nvim_get_current_buf())
			vim.api.nvim_set_current_buf(bufnr)
			vim.api.nvim_buf_delete(target, { force = true })
			vim.api.nvim_buf_delete(current, { force = true })
		end)

		it("state is keyed by bufnr", function()
			local other = make_buf({ "# %%", "x = 1" })
			vim.api.nvim_set_current_buf(bufnr)
			model.plant_cell(bufnr, 1)
			model.plant_cell(other, 1)
			assert.is_not_equal(model._state[bufnr], model._state[other])
			vim.api.nvim_buf_delete(other, { force = true })
			assert.is_not_nil(model._state[bufnr])
		end)
	end)
end)
