-- Tests for pyworks.image.visibility: pyworks-owned image visibility policy,
-- toolbox tmux env repair, and the tmux active-window fallback timer.
--
-- Stubs: `image` module (image objects with clear/render call counters) and
-- `pyworks.utils.async_system_call` (synchronous tmux command responder).

describe("image visibility", function()
	local visibility
	local utils_stub
	local image_stub
	local images
	local tmux_state
	local commands
	local saved
	local bufnr
	local winid

	local function list_contains(list, needle)
		for _, item in ipairs(list or {}) do
			if item == needle then
				return true
			end
		end
		return false
	end

	local function make_image(id, opts)
		opts = opts or {}
		local img = {
			id = id,
			internal_id = opts.internal_id or (#images + 1),
			buffer = opts.buffer == nil and bufnr or opts.buffer,
			window = opts.window == nil and winid or opts.window,
			is_rendered = opts.is_rendered ~= false,
			geometry = opts.geometry or { x = 0, y = 4, width = 20, height = 8 },
			rendered_geometry = opts.rendered_geometry,
			inline = true,
			with_virtual_padding = true,
			render_offset_top = 0,
			overlap = false,
			clear_calls = 0,
			render_calls = 0,
			cleared_shallow = nil,
		}
		function img:clear(shallow)
			self.clear_calls = self.clear_calls + 1
			self.cleared_shallow = shallow
			self.is_rendered = false
		end
		function img:render()
			self.render_calls = self.render_calls + 1
			self.is_rendered = true
		end
		table.insert(images, img)
		return img
	end

	local function clear_images()
		images = {}
		image_stub.get_images = function()
			return images
		end
	end

	local function setup_visibility(opts)
		package.loaded["pyworks.image.visibility"] = nil
		visibility = require("pyworks.image.visibility")
		return visibility.setup(opts)
	end

	before_each(function()
		saved = {
			visibility = package.loaded["pyworks.image.visibility"],
			utils = package.loaded["pyworks.utils"],
			image = package.loaded["image"],
			env = {
				TERM = vim.env.TERM,
				TMUX = vim.env.TMUX,
				TMUX_PANE = vim.env.TMUX_PANE,
				TMUX_TMPDIR = vim.env.TMUX_TMPDIR,
			},
		}
		vim.env.TERM = "xterm-256color"
		vim.env.TMUX = "/tmp/tmux-1000/default,1,0"
		vim.env.TMUX_PANE = "%1"
		vim.env.TMUX_TMPDIR = nil

		commands = {}
		tmux_state = {
			focus_events = "off",
			focus_events_error = false,
			allow_passthrough = "on",
			allow_passthrough_error = false,
			pane_id = "%1",
			window_id = "@1",
			window_name = "nvim",
			session_name = "main",
			pane_left = 0,
			pane_top = 0,
			pane_active = "1",
			active_window = "@1",
		}

		utils_stub = {
			async_system_call = function(cmd, cb)
				local copy = {}
				for i, arg in ipairs(cmd) do
					copy[i] = arg
				end
				table.insert(commands, copy)
				if cmd[1] ~= "tmux" then
					cb(false, "", "unexpected command", 1)
					return
				end
				local joined = table.concat(cmd, " ")
				if joined:match("focus%-events") then
					if tmux_state.focus_events_error then
						cb(false, "", "unknown option", 1)
					else
						cb(true, tmux_state.focus_events .. "\n", "", 0)
					end
				elseif joined:match("allow%-passthrough") then
					if tmux_state.allow_passthrough_error then
						cb(false, "", "unknown option", 1)
					else
						cb(true, tmux_state.allow_passthrough .. "\n", "", 0)
					end
				elseif joined:match("#{pane_id}") then
					local out = string.format(
						"%s|%s|%s|%s|%d|%d|%s\n",
						tmux_state.pane_id,
						tmux_state.window_id,
						tmux_state.window_name,
						tmux_state.session_name,
						tmux_state.pane_left,
						tmux_state.pane_top,
						tmux_state.pane_active
					)
					cb(true, out, "", 0)
				elseif joined:match("#{window_id}") then
					cb(true, tmux_state.active_window .. "\n", "", 0)
				else
					cb(false, "", "unexpected tmux query", 1)
				end
			end,
		}
		package.loaded["pyworks.utils"] = utils_stub

		images = {}
		image_stub = {
			state = { images = {}, options = {} },
			get_images = function()
				return images
			end,
			from_file = function()
				return nil
			end,
		}
		package.loaded["image"] = image_stub

		bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "x = 1" })
		winid = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_buf(winid, bufnr)
	end)

	after_each(function()
		if visibility and type(visibility.teardown) == "function" then
			pcall(visibility.teardown)
		end
		if vim.api.nvim_buf_is_valid(bufnr) then
			pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
		end
		package.loaded["pyworks.image.visibility"] = saved.visibility
		package.loaded["pyworks.utils"] = saved.utils
		package.loaded["image"] = saved.image
		for key, value in pairs(saved.env) do
			vim.env[key] = value
		end
	end)

	describe("toolbox tmux repair", function()
		it("derives a socket-shaped TMUX marker and resolves TMUX_PANE", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_PANE = nil
			tmux_state.pane_id = "%7"
			tmux_state.window_id = "@4"

			setup_visibility()

			assert.truthy(vim.env.TMUX, "TMUX marker must be derived")
			assert.truthy(vim.env.TMUX:match("^/tmp/tmux%-%d+/default,0,main,0$"))
			assert.equals("%7", vim.env.TMUX_PANE, "TMUX_PANE must be resolved from tmux")

			local info = visibility.get_tmux_info()
			assert.is_true(info.is_tmux)
			assert.is_true(info.repaired_tmux_marker)
			assert.is_true(info.repaired_tmux_pane)
			assert.equals("%7", info.pane_id)
			assert.equals("@4", info.window_id)

			-- First pane/window query did not target a pane (TMUX_PANE was unset).
			local pane_query
			for _, cmd in ipairs(commands) do
				if table.concat(cmd, " "):match("#{pane_id}") then
					pane_query = cmd
					break
				end
			end
			assert.is_table(pane_query)
			assert.is_false(list_contains(pane_query, "-t"))
		end)

		it("honors TMUX_TMPDIR in the derived socket marker", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_PANE = nil
			vim.env.TMUX_TMPDIR = "/var/run/tmux/"
			setup_visibility()
			assert.truthy(vim.env.TMUX:match("^/var/run/tmux/tmux%-%d+/default,0,main,0$"))
		end)

		it("does not overwrite an existing TMUX/TMUX_PANE and targets the pane query", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = "/tmp/tmux-1000/default,9,0"
			vim.env.TMUX_PANE = "%1"
			setup_visibility()

			assert.equals("/tmp/tmux-1000/default,9,0", vim.env.TMUX)
			assert.equals("%1", vim.env.TMUX_PANE)
			local info = visibility.get_tmux_info()
			assert.is_false(info.repaired_tmux_marker)
			assert.is_false(info.repaired_tmux_pane)
			assert.equals("%1", info.pane_id)
			assert.equals("@1", info.window_id)

			local pane_query
			for _, cmd in ipairs(commands) do
				if table.concat(cmd, " "):match("#{pane_id}") then
					pane_query = cmd
					break
				end
			end
			assert.is_table(pane_query)
			assert.is_true(list_contains(pane_query, "-t"))
			assert.is_true(list_contains(pane_query, "%1"))
		end)

		it("can disable the toolbox repair via tmux_toolbox_repair=false", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_PANE = nil
			setup_visibility({ tmux_toolbox_repair = false })
			assert.is_nil(vim.env.TMUX)
			local info = visibility.get_tmux_info()
			assert.is_false(info.is_tmux)
			assert.equals(0, #commands, "no tmux probes outside tmux")
		end)

		it("captures allow-passthrough and focus-events values", function()
			tmux_state.focus_events = "on"
			tmux_state.allow_passthrough = "all"
			setup_visibility()
			local info = visibility.get_tmux_info()
			assert.equals("on", info.focus_events)
			assert.equals("all", info.allow_passthrough)
		end)

		it("marks focus-events unknown when the tmux probe fails", function()
			tmux_state.focus_events_error = true
			setup_visibility()
			assert.equals("unknown", visibility.get_tmux_info().focus_events)
		end)
	end)

	describe("focus, suspend and buffer-leave policy", function()
		it("clears on FocusLost and re-renders on FocusGained", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.equals(1, img.clear_calls)
			assert.is_true(img.cleared_shallow)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("FocusGained", {})
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("clears on VimSuspend and re-renders on VimResume", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("VimSuspend", {})
			assert.equals(1, img.clear_calls)
			assert.is_false(visibility._is_fallback_running())

			vim.api.nvim_exec_autocmds("VimResume", {})
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
		end)

		it("clears on BufLeave and re-renders on BufEnter", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("BufLeave", { buffer = bufnr })
			assert.equals(1, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("BufEnter", { buffer = bufnr })
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("does not re-render hidden figures on BufEnter while focus is lost", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.is_false(img.is_rendered)
			vim.api.nvim_exec_autocmds("BufEnter", { buffer = bufnr })
			assert.equals(0, img.render_calls)
			assert.equals(1, visibility._hidden_count())
		end)
	end)

	describe("tmux fallback active-window check", function()
		it("starts only while figures are rendered under tmux", function()
			setup_visibility()
			assert.is_false(visibility._is_fallback_running(), "idle startup has no timer")

			make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())
			assert.is_true(visibility.get_tmux_info().fallback_timer_running)

			clear_images()
			visibility.refresh()
			assert.is_false(visibility._is_fallback_running(), "no figures -> timer stops")
		end)

		it("clears figures when the active window differs and re-renders when it matches", function()
			setup_visibility()
			local img = make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			assert.equals(1, img.clear_calls, "window switch must hide the figure")
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())
			local info = visibility.get_tmux_info()
			assert.equals("@2", info.active_window_id)
			assert.is_false(info.window_matches)

			tmux_state.active_window = "@1"
			visibility._fallback_tick()
			assert.equals(1, img.render_calls, "returning to the startup window must re-render")
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			assert.is_true(visibility.get_tmux_info().window_matches)
		end)

		it("does not run a timer when tmux focus-events is on", function()
			tmux_state.focus_events = "on"
			setup_visibility()
			make_image("img-1")
			visibility.refresh()
			assert.is_false(visibility._is_fallback_running())
		end)

		it("runs the fallback when focus-events is unknown", function()
			tmux_state.focus_events_error = true
			setup_visibility()
			make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())
		end)

		it("never runs a timer or clears figures outside tmux", function()
			vim.env.TERM = "xterm-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_PANE = nil
			tmux_state.active_window = "@9"
			setup_visibility()
			assert.is_false(visibility.get_tmux_info().is_tmux)
			assert.equals(0, #commands, "no tmux probes outside tmux")

			local img = make_image("img-1")
			visibility.refresh()
			assert.is_false(visibility._is_fallback_running())
			visibility._fallback_tick()
			assert.equals(0, img.clear_calls)
			assert.equals(0, img.render_calls)
			assert.is_true(img.is_rendered)
		end)

		it("starts the fallback via the image.nvim from_file hook", function()
			setup_visibility()
			make_image("img-1")
			image_stub.from_file("plot.png", {})
			vim.wait(200, function()
				return visibility._is_fallback_running()
			end, 10)
			assert.is_true(visibility._is_fallback_running())
		end)
	end)

	describe("cleanup and teardown", function()
		it("drops state and stops the timer on BufDelete and BufWipeout", function()
			setup_visibility()
			for _, event in ipairs({ "BufDelete", "BufWipeout" }) do
				local img = make_image("img-" .. event)
				visibility.refresh()
				assert.is_true(visibility._is_fallback_running())
				vim.api.nvim_exec_autocmds(event, { buffer = bufnr })
				assert.equals(1, img.clear_calls, event .. " must clear rendered figures")
				assert.is_false(img.is_rendered)
				assert.equals(0, visibility._hidden_count())
				assert.is_false(visibility._is_fallback_running())
			end
		end)

		it("clears images and state for a closed owner window", function()
			setup_visibility()
			local img = make_image("img-1", { window = winid })
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			vim.api.nvim_exec_autocmds("WinClosed", { pattern = tostring(winid) })
			assert.equals(1, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			assert.is_false(visibility._is_fallback_running())
		end)

		it("clears images and state on Molten deinit/reload", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("User", { pattern = "MoltenDeinitPost" })
			assert.equals(0, visibility._hidden_count())
			assert.is_false(visibility._is_fallback_running())

			local img2 = make_image("img-2")
			visibility.refresh()
			vim.api.nvim_exec_autocmds("User", { pattern = "MoltenDeinitPost" })
			assert.equals(1, img2.clear_calls)
			assert.is_false(img2.is_rendered)
			assert.is_false(visibility._is_fallback_running())
		end)

		it("attaches the from_file hook when refresh sees a late-loaded image module", function()
			local original_from_file = image_stub.from_file
			package.loaded["image"] = nil
			setup_visibility()
			package.loaded["image"] = image_stub
			visibility.refresh()
			assert.are_not.equal(original_from_file, image_stub.from_file)
		end)

		it("teardown removes the augroup, stops the timer and unwraps from_file", function()
			local original_from_file = image_stub.from_file
			setup_visibility()
			make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			visibility.teardown()

			assert.is_false(visibility._is_fallback_running())
			assert.equals(original_from_file, image_stub.from_file)
			local ok = pcall(vim.api.nvim_get_autocmds, { group = "PyworksImageVisibility" })
			assert.is_false(ok, "teardown must delete the PyworksImageVisibility augroup")
			assert.equals(0, visibility._hidden_count())
		end)
	end)
end)
