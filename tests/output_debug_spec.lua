-- Tests for pyworks.notebook.output_debug: pure expected-top-row math and the
-- pure report formatter/JSON encoder, plus a collector smoke test with real
-- extmarks and a stub image module.

describe("output_debug", function()
	local output_debug

	before_each(function()
		package.loaded["pyworks.notebook.output_debug"] = nil
		output_debug = require("pyworks.notebook.output_debug")
	end)

	describe("compute_expected (proposal §2.1 formula)", function()
		it("computes base top row and per-figure rows with preceding H + 1", function()
			local expected = output_debug.compute_expected({
				screen_row = 10,
				molten_rows = 1,
				figures = {
					{ id = "a", height = 4, height_source = "rendered_geometry" },
					{ id = "b", height = 6, height_source = "geometry" },
				},
			})
			-- screen_row + 1 + m = 10 + 1 + 1 = 12
			assert.equals(12, expected.base_top_row)
			assert.equals(0, expected.figures[1].preceding_rows)
			assert.equals(12, expected.figures[1].expected_top_row)
			assert.equals(5, expected.figures[2].preceding_rows)
			assert.equals(17, expected.figures[2].expected_top_row)
			assert.equals(12, expected.total_preceding_rows)
			assert.truthy(expected.formula:match("screenpos"))
		end)

		it("has no base row when screenpos is unavailable, but keeps heights", function()
			local expected = output_debug.compute_expected({
				screen_row = nil,
				molten_rows = 2,
				figures = { { id = "a", height = 3 } },
			})
			assert.is_nil(expected.base_top_row)
			assert.is_nil(expected.figures[1].expected_top_row)
			assert.equals(4, expected.total_preceding_rows)
		end)

		it("treats a zero screen row as unavailable", function()
			local expected = output_debug.compute_expected({ screen_row = 0, molten_rows = 0, figures = {} })
			assert.is_nil(expected.base_top_row)
		end)
	end)

	describe("format (pure formatter)", function()
		local function sample_report()
			return {
				schema = "pyworks.output_debug/1",
				bufnr = 3,
				winid = 1000,
				cursor = { line = 12, col = 4 },
				cell = {
					index = 2,
					type = "code",
					marker_line = 10,
					start_line = 11,
					end_line = 12,
					anchor_line = 12,
					anchor_row0 = 11,
				},
				namespaces = { molten_extmarks = 7, pyworks_output = 9 },
				extmarks = {
					first_row = 11,
					last_row = 12,
					anchor_row = 12,
					molten_extmarks = {
						{
							id = 1,
							order = 1,
							row = 12,
							col = 0,
							virt_lines_count = 1,
							virt_lines_first = "Out[3]: ✓ Done 0.4s",
							priority = 4096,
						},
					},
					pyworks_output = {
						{ id = 2, order = 1, row = 12, col = 0, virt_lines_count = 2, virt_lines_first = " " },
					},
					on_anchor_row = {
						molten = {
							{
								id = 1,
								order = 1,
								row = 12,
								col = 0,
								virt_lines_count = 1,
								virt_lines_first = "Out[3]: ✓ Done 0.4s",
							},
						},
						pyworks = {
							{ id = 2, order = 1, row = 12, col = 0, virt_lines_count = 2 },
						},
					},
				},
				molten_status_rows = 1,
				screen = { row = 20, col = 1 },
				expected = output_debug.compute_expected({
					screen_row = 20,
					molten_rows = 1,
					figures = { { id = "virt-/tmp/a.png", height = 8, height_source = "rendered_geometry" } },
				}),
				images = {
					{
						id = "virt-/tmp/a.png",
						internal_id = 4,
						buffer = 3,
						window = 1000,
						geometry = { x = 0, y = 11, width = 40, height = 10 },
						rendered_geometry = { x = 2, y = 22, width = 40, height = 8 },
						inline = true,
						with_virtual_padding = true,
						is_rendered = true,
						render_offset_top = 0,
						overlap = false,
						in_current_cell = true,
						on_anchor_row = true,
						path = "/tmp/a.png",
					},
				},
				tmux = {
					is_tmux = true,
					env = { TERM = "tmux-256color", TMUX = "/tmp/tmux-1000/default,0,main,0", TMUX_PANE = "%3" },
					allow_passthrough = "on",
					focus_events = "off",
					pane_id = "%3",
					window_id = "@1",
					window_name = "nvim",
					session_name = "main",
					pane_left = 0,
					pane_top = 0,
					active_window_id = "@2",
					active_pane_id = "%5",
					window_matches = false,
					pane_matches = false,
					capture_ready = true,
					capture_pending = false,
					repaired_tmux_marker = true,
					repaired_tmux_pane = true,
					poll_interval_ms = 500,
					effective_poll_interval_ms = 500,
					fallback_timer_running = true,
				},
				notes = { "example note" },
			}
		end

		it("renders every inspector section without erroring", function()
			local lines = output_debug.format(sample_report())
			local text = table.concat(lines, "\n")
			assert.truthy(text:match("Pyworks output debug %(pyworks%.output_debug/1%)"))
			assert.truthy(text:match("Cell 2 %[code%] lines 11%-12 anchor line 12"))
			assert.truthy(text:match("Namespaces: molten%-extmarks=7 pyworks_output=9"))
			assert.truthy(text:match("virt_lines=1"))
			assert.truthy(text:match('first="Out%[3%]: ✓ Done 0.4s"'))
			assert.truthy(text:match("Molten status rows %(m%): 1"))
			assert.truthy(text:match("screenpos%(win, L, 1%): row=20 col=1"))
			-- 20 + 1 + 1 = 22
			assert.truthy(text:match("Expected top row: 22"))
			assert.truthy(text:match("expected_top_row=22"))
			assert.truthy(text:match("id=virt%-/tmp/a%.png"))
			assert.truthy(text:match("with_virtual_padding=true"))
			assert.truthy(text:match("rendered=%("))
			assert.truthy(text:match("allow_passthrough=on focus_events=off"))
			assert.truthy(text:match("captured_window=@1 active_window=@2 matches=false"))
			assert.truthy(text:match("repaired_marker=true repaired_pane=true"))
			assert.truthy(text:match("active_pane=%%5 pane_matches=false effective_poll_ms=500"))
			assert.truthy(text:match("example note"))
		end)

		it("formats a minimal/empty report without erroring", function()
			local lines = output_debug.format({})
			assert.truthy(table.concat(lines, "\n"):match("Cell: none"))
		end)

		it("encodes JSON that decodes back to the schema", function()
			local report = sample_report()
			local json = output_debug.to_json(report)
			local decoded = vim.json.decode(json)
			assert.equals("pyworks.output_debug/1", decoded.schema)
			assert.equals(3, decoded.bufnr)
			assert.equals("virt-/tmp/a.png", decoded.images[1].id)
			assert.equals(22, decoded.expected.base_top_row)
		end)
	end)

	describe("collect (headless smoke)", function()
		it("collects both namespaces' extmarks and image objects for the current cell", function()
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
				"# %%",
				"x = 1",
				"plt.show()",
			})
			vim.api.nvim_set_current_buf(bufnr)
			vim.api.nvim_win_set_cursor(0, { 3, 0 })

			local molten_ns = vim.api.nvim_create_namespace("molten-extmarks")
			local output_ns = vim.api.nvim_create_namespace("pyworks_output")
			vim.api.nvim_buf_set_extmark(bufnr, molten_ns, 2, 0, {
				virt_lines = { { { "Out[1]: ✓ Done 0.1s", "Comment" } } },
			})
			vim.api.nvim_buf_set_extmark(bufnr, output_ns, 2, 0, {
				virt_lines = { { { " ", "" } }, { { " ", "" } } },
			})

			local stub_image = {
				get_images = function()
					return {
						{
							id = "virt-/tmp/plot.png",
							internal_id = 1,
							buffer = bufnr,
							window = vim.api.nvim_get_current_win(),
							geometry = { x = 0, y = 2, width = 20, height = 8 },
							rendered_geometry = { x = 1, y = 3, width = 20, height = 6 },
							inline = true,
							with_virtual_padding = true,
							is_rendered = true,
							render_offset_top = 0,
							overlap = false,
							path = "/tmp/plot.png",
						},
					}
				end,
			}

			local report = output_debug.collect({ bufnr = bufnr, image_module = stub_image })
			assert.equals("pyworks.output_debug/1", report.schema)
			assert.equals(1, report.cell.index)
			assert.equals(3, report.cell.anchor_line)
			assert.equals(1, report.molten_status_rows)
			assert.equals(1, #report.extmarks.on_anchor_row.molten)
			assert.equals(1, #report.extmarks.on_anchor_row.pyworks)
			assert.equals(2, report.extmarks.on_anchor_row.pyworks[1].virt_lines_count)
			assert.equals(1, #report.images)
			assert.equals("virt-/tmp/plot.png", report.images[1].id)
			assert.is_true(report.images[1].inline)
			assert.is_true(report.images[1].with_virtual_padding)
			assert.is_true(report.images[1].on_anchor_row)
			assert.equals(1, #report.expected.figures)
			assert.equals(6, report.expected.figures[1].height)
			assert.equals("rendered_geometry", report.expected.figures[1].height_source)

			local rendered = output_debug.run({ bufnr = bufnr, image_module = stub_image, json = true })
			assert.is_string(rendered)
			assert.equals("pyworks.output_debug/1", vim.json.decode(rendered).schema)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)
	end)
end)
