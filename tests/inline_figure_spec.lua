-- Tests for reserved inline figure blocks (Slice 1c).

describe("notebook inline_figure", function()
	local inline_figure
	local presentation
	local output_model
	local cell_engine
	local bufnr
	local win
	local molten_ns
	local images
	local render_calls
	local clear_calls
	local stub_image_module
	local original_notify

	local function make_lines(lines)
		bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
		vim.api.nvim_set_current_buf(bufnr)
		win = vim.api.nvim_get_current_win()
		return bufnr
	end

	local function stamp_molten(row, lines, id)
		local virt_lines = {}
		for _, line in ipairs(lines) do
			virt_lines[#virt_lines + 1] = { { line, "Comment" } }
		end
		return vim.api.nvim_buf_set_extmark(bufnr, molten_ns, row, 0, {
			id = id,
			virt_lines = virt_lines,
		})
	end

	local function make_image(id, opts)
		opts = opts or {}
		local path = "/tmp/" .. tostring(id) .. ".png"
		local img = {
			id = "virt-" .. path,
			buffer = bufnr,
			window = win,
			image_width = opts.image_width or 160,
			image_height = opts.image_height or 80,
			original_path = path,
			path = path,
			geometry = { x = 0, y = opts.y or 0 },
			rendered_geometry = {},
			with_virtual_padding = true,
			render_offset_top = 0,
			overlap = nil,
			is_rendered = false,
			internal_id = opts.internal_id,
		}
		function img:render(geometry)
			if geometry then
				self.geometry = vim.tbl_deep_extend("force", self.geometry, geometry)
			end
			render_calls[#render_calls + 1] = {
				id = self.id,
				geometry = vim.deepcopy(self.geometry),
				with_virtual_padding = self.with_virtual_padding,
				render_offset_top = self.render_offset_top,
				overlap = self.overlap,
			}
			self.rendered_geometry = {
				x = 0,
				y = 0,
				width = self.geometry.width,
				height = opts.rendered_height or self.geometry.height,
			}
			self.is_rendered = true
			return true
		end
		function img:clear()
			clear_calls[#clear_calls + 1] = self.id
			self.is_rendered = false
		end
		images[img.id] = img
		return img
	end

	local function install_stub(images_table)
		images = images_table or images
		stub_image_module = {
			state = { enabled = true, images = images },
			get_images = function(filter)
				local out = {}
				for _, img in pairs(stub_image_module.state.images) do
					if not filter or not filter.buffer or img.buffer == nil or img.buffer == filter.buffer then
						out[#out + 1] = img
					end
				end
				table.sort(out, function(a, b)
					return tostring(a.id) < tostring(b.id)
				end)
				return out
			end,
		}
		package.loaded["image"] = stub_image_module
		return stub_image_module
	end

	local function make_image_opts(extra)
		local opts = extra or {}
		if opts.image == nil then
			opts.image = stub_image_module
		end
		opts.window = opts.window or win
		opts.term = opts.term or { cell_width = 8, cell_height = 16 }
		return opts
	end

	local function render_inline(extra)
		local opts = make_image_opts(extra)
		return inline_figure.render(bufnr, opts)
	end

	local function render_presentation(extra)
		local opts = make_image_opts(extra)
		-- Plenary runs Neovim headless with no UI; explicit overrides model a
		-- normal UI session with a capable image backend for these rendering tests.
		if opts.headless == nil then
			opts.headless = false
		end
		if opts.capability == nil then
			opts.capability = { level = "full" }
		end
		return presentation.render(bufnr, opts)
	end

	local function reservation_marks()
		local ns = inline_figure.get_namespace()
		local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
		local out = {}
		for _, mark in ipairs(marks) do
			local details = mark[4]
			if details and type(details.virt_lines) == "table" then
				local rows = {}
				for _, line in ipairs(details.virt_lines) do
					local parts = {}
					for _, chunk in ipairs(line) do
						parts[#parts + 1] = chunk[1] or ""
					end
					rows[#rows + 1] = table.concat(parts)
				end
				out[#out + 1] = {
					id = mark[1],
					row = mark[2],
					above = details.virt_lines_above,
					rows = rows,
					details = details,
				}
			end
		end
		return out
	end

	local function current_text_width()
		local info = vim.fn.getwininfo(win)[1] or {}
		return vim.api.nvim_win_get_width(win) - (info.textoff or 0)
	end

	local function current_window_height()
		return vim.api.nvim_win_get_height(win)
	end

	before_each(function()
		package.loaded["pyworks"] = nil
		package.loaded["pyworks.core.cell_model"] = nil
		package.loaded["pyworks.core.cell_engine"] = nil
		package.loaded["pyworks.core.output_model"] = nil
		package.loaded["pyworks.notebook.inline_figure"] = nil
		package.loaded["pyworks.notebook.presentation"] = nil
		cell_engine = require("pyworks.core.cell_engine")
		cell_engine.configure({ cell_marker = "# %%" })
		output_model = require("pyworks.core.output_model")
		inline_figure = require("pyworks.notebook.inline_figure")
		presentation = require("pyworks.notebook.presentation")
		molten_ns = vim.api.nvim_create_namespace("molten-extmarks")
		images = {}
		render_calls = {}
		clear_calls = {}
		original_notify = vim.notify
		package.loaded["pyworks"] = {
			get_config = function()
				return {}
			end,
		}
		bufnr = make_lines({
			"# %%",
			"plot()",
			"# %%",
			"x = 1",
		})
	end)

	after_each(function()
		vim.notify = original_notify
		if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		package.loaded["image"] = nil
		cell_engine.configure({ cell_marker = "# %%" })
	end)

	describe("pure geometry", function()
		it("computes sizing with width clamps, aspect ratio, caps and placeholder", function()
			local sized = inline_figure.compute_sizing({
				window_text_width = 100,
				window_height = 40,
				native_width = 80,
				native_height = 40,
				max_width = 20,
				max_height = 30,
				max_height_pct = 60,
				min_height = 4,
			})
			assert.is_false(sized.placeholder)
			assert.equals(20, sized.width)
			assert.equals(10, sized.height, "aspect ratio follows width")

			local never_upscale = inline_figure.compute_sizing({
				window_text_width = 100,
				window_height = 40,
				native_width = 10,
				native_height = 5,
				max_width = 0,
				max_height = 30,
				max_height_pct = 60,
				min_height = 4,
			})
			assert.equals(10, never_upscale.width)
			assert.equals(5, never_upscale.height)

			local height_capped = inline_figure.compute_sizing({
				window_text_width = 80,
				window_height = 20,
				native_width = 80,
				native_height = 40,
				max_width = 0,
				max_height = 8,
				max_height_pct = 60,
				min_height = 4,
			})
			assert.equals(8, height_capped.height)
			assert.equals(16, height_capped.width, "width shrinks to preserve aspect ratio")

			local too_small = inline_figure.compute_sizing({
				window_text_width = 80,
				window_height = 40,
				native_width = 20,
				native_height = 2,
				max_width = 0,
				max_height = 30,
				max_height_pct = 60,
				min_height = 4,
			})
			assert.is_true(too_small.placeholder)
			assert.equals(0, too_small.height)
			assert.equals("below min_height", too_small.reason)
		end)

		it("computes anchors for mid-buffer and end-of-buffer cells", function()
			local mid = inline_figure.compute_anchor(2, 4)
			assert.equals(2, mid.row)
			assert.equals(3, mid.anchor_line)
			assert.is_true(mid.above)
			local eof = inline_figure.compute_anchor(4, 4)
			assert.equals(3, eof.row)
			assert.equals(4, eof.anchor_line)
			assert.is_false(eof.above)
		end)

		it("computes the image top row formula for mid/end/two-figure cells", function()
			assert.equals(12, inline_figure.compute_image_top_row(10, 1, 0))
			assert.equals(18, inline_figure.compute_image_top_row(10, 1, 6))
			assert.equals(2, inline_figure.compute_render_offset_top(1, 0))
			assert.equals(8, inline_figure.compute_render_offset_top(1, 6))

			local layout = inline_figure.compute_cell_layout({
				figures = {
					{ height = 5, placeholder = false, width = 20 },
					{ height = 10, placeholder = false, width = 20 },
				},
				max_figures = 3,
				screen_row = 10,
				molten_rows = 1,
			})
			assert.equals(17, layout.total_rows, "(5+1) + (10+1)")
			assert.equals(12, layout.blocks[1].image_top_row)
			assert.equals(18, layout.blocks[2].image_top_row)
			assert.equals(2, layout.blocks[1].render_offset_top)
			assert.equals(8, layout.blocks[2].render_offset_top)
			assert.equals(5, layout.blocks[1].caption_row_index)
			assert.equals(16, layout.blocks[2].caption_row_index)
		end)
	end)

	describe("reserved block rendering (red -> green)", function()
		it(
			"converts Molten's stock image to the reserved block: with_virtual_padding false, H+1 filler rows",
			function()
				stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
				install_stub()
				local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
				-- Red state: stock Molten image keeps padding and no pyworks filler exists.
				assert.is_true(img.with_virtual_padding)
				assert.equals(0, #render_calls)
				assert.equals(0, #reservation_marks())

				render_presentation()

				-- Green: image re-parented and rendered once with reserved-block geometry.
				assert.equals(1, #render_calls)
				local call = render_calls[1]
				assert.equals(img.id, call.id)
				assert.is_false(call.with_virtual_padding)
				assert.equals(2, call.render_offset_top, "1 + m(1) + preceding(0)")
				assert.equals(1, call.geometry.y, "anchored on cell end line row (end_line - 1)")
				assert.equals(20, call.geometry.width)
				assert.equals(5, call.geometry.height)
				assert.is_nil(call.overlap)
				assert.is_false(img.with_virtual_padding)

				local marks = reservation_marks()
				assert.equals(1, #marks)
				assert.equals(2, marks[1].row, "mid-buffer: virt_lines_above on the line after the cell")
				assert.is_true(marks[1].above)
				assert.equals(6, #marks[1].rows, "H(5) + caption(1)")
				for i = 1, 5 do
					assert.equals(" ", marks[1].rows[i])
				end
				assert.is_truthy(marks[1].rows[6]:match("Fig 1/1"))
				assert.is_truthy(marks[1].rows[6]:match("160×80"))

				-- Model picked up the figure record with kind=image.
				local records = output_model.observe(bufnr)
				assert.equals(1, #records[1].figures)
				assert.equals("image", records[1].figures[1].kind)
			end
		)

		it(
			"anchors at end-of-buffer with plain virt_lines and recreates after Molten recreates its status extmark",
			function()
				if vim.api.nvim_buf_is_valid(bufnr) then
					vim.api.nvim_buf_delete(bufnr, { force = true })
				end
				bufnr = make_lines({ "# %%", "plot()" })
				local molten_id = stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
				install_stub()
				local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })

				render_presentation()
				local first = reservation_marks()
				assert.equals(1, #first)
				assert.equals(1, first[1].row, "last line row (line_count - 1)")
				assert.is_falsy(first[1].above)
				assert.equals(6, #first[1].rows)
				local first_id = first[1].id

				-- Molten recreates its status extmark on the same row (new extmark id).
				vim.api.nvim_buf_del_extmark(bufnr, molten_ns, molten_id)
				local new_molten_id = stamp_molten(1, { "Out[1]: ✓ Done 0.2s" })
				assert.is_not_equal(molten_id, new_molten_id)
				render_presentation()

				local second = reservation_marks()
				assert.equals(1, #second)
				assert.is_not_equal(
					first_id,
					second[1].id,
					"reservation must be recreated after Molten's status extmark"
				)
				local old_pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, inline_figure.get_namespace(), first_id, {})
				assert.equals(0, #old_pos)
				assert.is_falsy(second[1].above)
			end
		)

		it("orders two figures in one cell with the sum of preceding (H+1) blocks", function()
			stamp_molten(1, { "Out[2]: ✓ Done 0.3s" })
			install_stub()
			local img1 = make_image("a", { y = 1, image_width = 160, image_height = 80, internal_id = 1 })
			local img2 = make_image("b", { y = 1, image_width = 160, image_height = 160, internal_id = 2 })

			render_inline()

			assert.equals(2, #render_calls)
			local call1, call2 = render_calls[1], render_calls[2]
			assert.equals(img1.id, call1.id)
			assert.equals(img2.id, call2.id)
			assert.equals(2, call1.render_offset_top)
			assert.equals(8, call2.render_offset_top, "1 + m(1) + preceding(H1+1=6)")
			assert.equals(1, call1.geometry.y)
			assert.equals(1, call2.geometry.y)
			assert.equals(5, call1.geometry.height)
			assert.equals(10, call2.geometry.height)

			local marks = reservation_marks()
			assert.equals(1, #marks)
			local rows = marks[1].rows
			assert.equals(17, #rows, "(5+1) + (10+1)")
			assert.is_truthy(rows[6]:match("Fig 1/2"))
			assert.is_truthy(rows[17]:match("Fig 2/2"))
		end)

		it("block follows edits above the cell (live state, no cached coordinates)", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			render_inline()
			local before = reservation_marks()[1]
			assert.equals(2, before.row)
			assert.equals(1, img.geometry.y)
			local before_calls = #render_calls

			vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { "# new top", "# second top" })
			render_inline()

			local after = reservation_marks()[1]
			assert.equals(4, after.row, "anchor follows the next marker line down")
			assert.equals(3, img.geometry.y, "image anchor row follows cell end_line")
			assert.is_true(#render_calls > before_calls, "image re-rendered at the new anchor")
			local last = render_calls[#render_calls]
			assert.equals(3, last.geometry.y)
			assert.equals(2, last.render_offset_top)
		end)

		it("reconciles filler height to rendered_geometry.height after first render", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			-- Image asks for 5 rows but image.nvim/user limits render it at 3 rows.
			make_image("a", { y = 1, image_width = 160, image_height = 80, rendered_height = 3 })
			make_image("b", { y = 1, image_width = 160, image_height = 80, internal_id = 2 })

			render_inline()

			local marks = reservation_marks()
			assert.equals(1, #marks)
			-- block1 reconciled to 3+1=4 rows, block2 5+1=6 rows => 10 rows
			assert.equals(10, #marks[1].rows)
			local last_call_for_b
			for _, call in ipairs(render_calls) do
				if call.id == images["virt-/tmp/b.png"].id then
					last_call_for_b = call
				end
			end
			assert.is_not_nil(last_call_for_b)
			-- block2 offset = 1 + m(1) + reconciled block1(4) = 6
			assert.equals(6, last_call_for_b.render_offset_top)
		end)

		it("max_figures hides surplus figures and renders the surplus row", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img1 = make_image("a", { y = 1, image_width = 160, image_height = 80, internal_id = 1 })
			local img2 = make_image("b", { y = 1, image_width = 160, image_height = 80, internal_id = 2 })
			package.loaded["pyworks"] = {
				get_config = function()
					return { output = { inline = { max_figures = 1 } } }
				end,
			}

			render_presentation()

			assert.equals(1, #render_calls)
			assert.equals(img1.id, render_calls[1].id)
			local marks = reservation_marks()
			assert.equals(1, #marks)
			assert.equals(7, #marks[1].rows, "(5+1) visible block + 1 surplus row")
			assert.equals("… 1 more figures — <leader>ji zoom · <leader>jw save", marks[1].rows[7])
			assert.is_true(#clear_calls >= 1)
			local found_hidden = false
			for _, id in ipairs(clear_calls) do
				if id == img2.id then
					found_hidden = true
				end
			end
			assert.is_true(found_hidden, "surplus image must be cleared/hidden")
		end)
	end)

	describe("hidden buffer and window guards", function()
		it("parks images without rendering when the buffer is not displayed in the current tab", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			local dashboard = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_set_current_buf(dashboard)

			local result = render_inline()
			assert.equals(0, #render_calls, "hidden buffer must not draw pixels")
			assert.is_nil(img.window, "parked image has no window")
			assert.equals(-10000, img.geometry.x)
			assert.equals(-10000, img.geometry.y)
			assert.is_true(result.hidden)
			assert.is_false(result.displayed)
			local entry = inline_figure.get_state(bufnr)
			assert.is_not_nil(entry)
			assert.equals(img, entry.hidden[img.id], "hidden bookkeeping tracks parked image")
			assert.is_nil(entry.applied[img.id], "parked image must not stay marked applied")
			local marks = reservation_marks()
			assert.equals(1, #marks, "reservation block is preserved while hidden")
			assert.equals(6, #marks[1].rows)
			assert.is_true(#clear_calls >= 1, "parking clears rendered pixels")

			vim.api.nvim_set_current_buf(bufnr)
			local restored = render_inline()
			assert.equals(1, #render_calls, "becoming visible renders again")
			assert.equals(img.id, render_calls[1].id)
			assert.equals(win, img.window)
			assert.is_false(restored.hidden)
			assert.is_true(restored.displayed)
			entry = inline_figure.get_state(bufnr)
			assert.is_nil(entry.hidden[img.id])
			assert.is_not_nil(entry.applied[img.id])
			assert.equals(0, img.geometry.x)
			assert.equals(1, img.geometry.y)
			vim.api.nvim_buf_delete(dashboard, { force = true })
		end)

		it("presentation.render returns a parked result for a hidden buffer without drawing", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			local dashboard = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_set_current_buf(dashboard)

			local result = render_presentation()
			assert.is_true(result.hidden)
			assert.is_false(result.displayed)
			assert.equals(0, #render_calls)
			assert.is_nil(img.window)
			assert.equals(1, #reservation_marks())
			vim.api.nvim_buf_delete(dashboard, { force = true })
		end)

		it("never renders with an invalid window and always records the live window on success", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })

			local bogus = render_inline({ window = 999999 })
			assert.is_true(bogus.hidden)
			assert.equals(0, #render_calls)
			assert.is_nil(img.window)
			assert.equals(-10000, img.geometry.x)
			assert.is_true(1 <= #clear_calls)

			img.window = 12345
			local visible = render_inline({ window = win })
			assert.is_false(visible.hidden)
			assert.equals(1, #render_calls)
			assert.equals(win, img.window, "img.window is updated to the valid visible window")
		end)
	end)

	describe("capability and fallback", function()
		it("renders one placeholder row for degraded capability without drawing images", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })

			render_inline({ capability = { level = "degraded", reason = "tmux: allow-passthrough off" } })

			assert.equals(0, #render_calls)
			local marks = reservation_marks()
			assert.equals(1, #marks)
			assert.equals(1, #marks[1].rows)
			assert.is_truthy(marks[1].rows[1]:match("Fig 1/1"))
			assert.is_truthy(marks[1].rows[1]:match("inline images unavailable"))
			assert.is_truthy(marks[1].rows[1]:match("allow%-passthrough off"))
			local found_clear = false
			for _, id in ipairs(clear_calls) do
				if id == img.id then
					found_clear = true
				end
			end
			assert.is_true(found_clear)
		end)

		it("capability none leaves only the Molten status row (no reservation extmark)", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			render_inline()
			assert.equals(1, #reservation_marks())

			render_inline({ capability = { level = "none", reason = "headless" } })
			assert.equals(0, #reservation_marks())
			assert.equals(1, #render_calls, "capability none must not draw")
			assert.equals(img, inline_figure.get_state(bufnr).hidden[img.id], "capability none parks the image")
			assert.is_true(vim.tbl_contains(clear_calls, img.id), "capability none clears rendered pixels")
		end)

		it("missing image.nvim falls back to one-line placeholders from model figures", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			output_model.set_figures(bufnr, 1, {
				{ kind = "image", index = 1, id = "virt-/tmp/a.png", image_id = "virt-/tmp/a.png" },
			})
			local result = inline_figure.render(bufnr, make_image_opts({ image = false }))
			assert.equals("degraded", result.capability)
			local marks = reservation_marks()
			assert.equals(1, #marks)
			assert.equals(1, #marks[1].rows)
			assert.is_truthy(marks[1].rows[1]:match("image%.nvim unavailable"))
		end)

		it("falls back to stock Molten rendering with a warning when expected image fields are absent", function()
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			local notes = {}
			vim.notify = function(msg)
				notes[#notes + 1] = tostring(msg)
			end
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			img.render = nil -- capability check fails: expected field absent

			local result = render_presentation()

			assert.is_true(result.fallback)
			assert.equals(0, #reservation_marks())
			assert.is_true(img.with_virtual_padding, "stock Molten rendering left untouched")
			assert.is_true(vim.tbl_contains(clear_calls, img.id), "discovered image pixels cleared on fallback")
			local entry = inline_figure.get_state(bufnr)
			assert.is_not_nil(entry)
			assert.is_nil(entry.applied[img.id])
			assert.is_nil(entry.hidden[img.id])
			local joined = table.concat(notes, "\n")
			assert.is_truthy(joined:match("inline figure reserved block unavailable"))
			assert.is_truthy(joined:match("falling back to Molten rendering"))
		end)
	end)

	describe("cleanup and triggers", function()
		local function assert_cleaned(label)
			assert.is_nil(inline_figure.get_state(bufnr), label .. ": inline state cleared")
			assert.is_nil(output_model._state[bufnr], label .. ": model state cleared")
			local ns = inline_figure.get_namespace()
			local marks = vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })
			for _, mark in ipairs(marks) do
				assert.is_nil(mark[4].virt_lines, label .. ": reservation extmark removed")
			end
		end

		local function prime()
			if vim.api.nvim_buf_is_valid(bufnr) then
				vim.api.nvim_buf_delete(bufnr, { force = true })
			end
			bufnr = make_lines({ "# %%", "plot()", "# %%", "x = 1" })
			stamp_molten(1, { "Out[1]: ✓ Done 0.1s" })
			install_stub()
			local img = make_image("a", { y = 1, image_width = 160, image_height = 80 })
			render_presentation()
			assert.equals(1, #reservation_marks())
			return img
		end

		it("cleans up on BufDelete and BufWipeout", function()
			prime()
			vim.api.nvim_exec_autocmds("BufDelete", { buffer = bufnr })
			assert_cleaned("BufDelete")

			prime()
			vim.api.nvim_exec_autocmds("BufWipeout", { buffer = bufnr })
			assert_cleaned("BufWipeout")
		end)

		it("cleans up on Molten deinit, reload and explicit clear", function()
			prime()
			vim.cmd("doautocmd User MoltenDeinitPost")
			assert_cleaned("MoltenDeinitPost")

			prime()
			vim.api.nvim_exec_autocmds("BufReadPost", { buffer = bufnr })
			assert_cleaned("BufReadPost")

			local img = prime()
			local before_clear = #clear_calls
			assert.is_true(inline_figure.clear(bufnr))
			assert.is_nil(inline_figure.get_state(bufnr))
			assert.is_true(#clear_calls > before_clear, "clear removes rendered image pixels")
			assert.is_true(vim.tbl_contains(clear_calls, img.id))
		end)

		it("MoltenDeinitPost targets the event buffer rather than the current buffer", function()
			prime()
			local other = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(other, 0, -1, false, { "# %%", "y = 2" })
			output_model.plant_cell(other, 1)
			vim.api.nvim_set_current_buf(other)
			assert.equals(other, vim.api.nvim_get_current_buf())

			local events = {
				{ group = "PyworksInlineFigure" },
				{ group = "PyworksPresentation" },
				{ group = "PyworksOutputModel" },
			}
			for _, spec in ipairs(events) do
				local autocmds = vim.api.nvim_get_autocmds({
					group = spec.group,
					event = "User",
					pattern = "MoltenDeinitPost",
				})
				assert.is_true(#autocmds > 0, spec.group .. " must register MoltenDeinitPost")
				for _, au in ipairs(autocmds) do
					assert.is_function(au.callback)
					au.callback({ buf = bufnr })
				end
			end
			assert_cleaned("MoltenDeinitPost ev.buf")
			assert.is_not_nil(output_model._state[other], "non-target buffer state must stay intact")
			assert.equals(other, vim.api.nvim_get_current_buf(), "event buffer must not change current buffer")
			vim.api.nvim_buf_delete(other, { force = true })
		end)

		it("presentation owns VimResized/WinScrolled triggers and refreshes active buffers", function()
			prime()
			local original_render = inline_figure.render
			local calls = 0
			inline_figure.render = function(b, opts)
				calls = calls + 1
				return original_render(b, opts)
			end
			-- Trigger-driven refreshes pass no opts; simulate a UI session with
			-- a capable backend so the default headless/no-UI path does not
			-- short-circuit before inline_figure.render.
			local original_list_uis = vim.api.nvim_list_uis
			local original_capability = package.loaded["pyworks.image.capability"]
			vim.api.nvim_list_uis = function()
				return { { id = 1 } }
			end
			package.loaded["pyworks.image.capability"] = {
				get = function()
					return { level = "full" }
				end,
			}
			local ok, err = pcall(function()
				vim.api.nvim_exec_autocmds("VimResized", {})
				vim.wait(500, function()
					return calls > 0
				end, 10)
				assert.is_true(calls > 0, "VimResized must refresh active presentation buffers")
				calls = 0
				vim.api.nvim_exec_autocmds("WinScrolled", {})
				vim.wait(500, function()
					return calls > 0
				end, 10)
				assert.is_true(calls > 0, "WinScrolled must refresh active presentation buffers")
			end)
			vim.api.nvim_list_uis = original_list_uis
			package.loaded["pyworks.image.capability"] = original_capability
			inline_figure.render = original_render
			assert.is_true(ok, tostring(err))
			local found_resize, found_scroll = false, false
			for _, au in ipairs(vim.api.nvim_get_autocmds({ group = "PyworksPresentation" })) do
				if au.desc and au.desc:match("^Pyworks:") then
					if au.event == "VimResized" then
						found_resize = true
					elseif au.event == "WinScrolled" then
						found_scroll = true
					end
				end
			end
			assert.is_true(found_resize)
			assert.is_true(found_scroll)
		end)

		it("does not refresh buffers hidden behind another buffer or in another tab", function()
			prime()
			local original_render = inline_figure.render
			local calls = 0
			inline_figure.render = function(b, opts)
				calls = calls + 1
				return original_render(b, opts)
			end
			local original_list_uis = vim.api.nvim_list_uis
			local original_capability = package.loaded["pyworks.image.capability"]
			vim.api.nvim_list_uis = function()
				return { { id = 1 } }
			end
			package.loaded["pyworks.image.capability"] = {
				get = function()
					return { level = "full" }
				end,
			}
			local dashboard = vim.api.nvim_create_buf(false, true)
			local other_tab_buf = vim.api.nvim_create_buf(false, true)
			local ok, err = pcall(function()
				vim.api.nvim_set_current_buf(dashboard)
				vim.wait(100)
				calls = 0
				vim.api.nvim_exec_autocmds("VimResized", {})
				vim.wait(200)
				assert.equals(0, calls, "hidden buffer must not refresh on VimResized")
				vim.api.nvim_exec_autocmds("WinScrolled", {})
				vim.wait(200)
				assert.equals(0, calls, "hidden buffer must not refresh on WinScrolled")

				-- Notebook still displayed in tab 1, but current tab is tab 2.
				vim.api.nvim_set_current_buf(bufnr)
				local original_tab = vim.api.nvim_get_current_tabpage()
				vim.cmd("tabnew")
				vim.api.nvim_set_current_buf(other_tab_buf)
				vim.wait(100)
				calls = 0
				vim.api.nvim_exec_autocmds("VimResized", {})
				vim.wait(200)
				assert.equals(0, calls, "buffer visible only in another tab must not refresh")
				vim.cmd("tabclose")
				assert.equals(original_tab, vim.api.nvim_get_current_tabpage())
				vim.wait(500, function()
					return calls > 0
				end, 10)
				assert.is_true(calls > 0, "returning to the tab restores/refreshes the visible buffer")
			end)
			vim.api.nvim_list_uis = original_list_uis
			package.loaded["pyworks.image.capability"] = original_capability
			inline_figure.render = original_render
			if vim.api.nvim_buf_is_valid(dashboard) then
				vim.api.nvim_buf_delete(dashboard, { force = true })
			end
			if vim.api.nvim_buf_is_valid(other_tab_buf) then
				vim.api.nvim_buf_delete(other_tab_buf, { force = true })
			end
			assert.is_true(ok, tostring(err))
		end)
	end)
end)
