-- Tests for pyworks.image.visibility: pyworks-owned image visibility policy,
-- toolbox tmux env repair, and the tmux active-window/pane poll.
--
-- Stubs: `image` module (image objects with clear/render call counters and a
-- shared `state.images` table modelling image.nvim's non-shallow clear and
-- re-render re-registration) and `pyworks.utils.async_system_call`
-- (synchronous tmux command responder).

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
			pending_transform_key = opts.pending_transform_key,
			clear_calls = 0,
			render_calls = 0,
			cleared_shallow = nil,
			render_noop = false,
			render_error = false,
			clear_fail_times = 0,
			clear_noop = false,
		}
		function img:clear(shallow)
			self.clear_calls = self.clear_calls + 1
			if self.clear_fail_times > 0 then
				self.clear_fail_times = self.clear_fail_times - 1
				error("clear failed")
			end
			self.cleared_shallow = shallow
			if not self.clear_noop then
				self.is_rendered = false
			end
			if not shallow and image_stub.state.images[self.id] == self then
				image_stub.state.images[self.id] = nil
			end
		end
		function img:render()
			self.render_calls = self.render_calls + 1
			if self.render_error then
				error("render failed")
			end
			if self.render_noop then
				return
			end
			self.is_rendered = true
			image_stub.state.images[self.id] = self
		end
		table.insert(images, img)
		if opts.registered ~= false then
			image_stub.state.images[img.id] = img
		end
		return img
	end

	local function clear_images()
		images = {}
		image_stub.state.images = {}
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
			active_pane = "%1",
			active_error = false,
			pane_query_fail_times = 0,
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
				elseif joined:find("#{window_id}|#{pane_id}", 1, true) then
					if tmux_state.active_error then
						cb(false, "", "active query failed", 1)
					else
						local out = tmux_state.active_window
						if tmux_state.active_pane ~= nil then
							out = out .. "|" .. tmux_state.active_pane
						end
						cb(true, out .. "\n", "", 0)
					end
				elseif joined:match("#{pane_id}") then
					if tmux_state.pane_query_fail_times > 0 then
						tmux_state.pane_query_fail_times = tmux_state.pane_query_fail_times - 1
						cb(false, "", "pane query failed", 1)
					else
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
					end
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
				local result = {}
				for _, img in ipairs(images) do
					if image_stub.state.images[img.id] == img then
						result[#result + 1] = img
					end
				end
				return result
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
			assert.is_false(img.cleared_shallow, "hidden images must be cleared non-shallow")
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

		it("keeps figures visible in another split when BufLeave fires for the leaving window", function()
			setup_visibility()
			local old_ei = vim.o.eventignore
			vim.o.eventignore = "all"
			vim.cmd("noautocmd split")
			local other_win = vim.api.nvim_get_current_win()
			vim.api.nvim_set_current_win(winid)
			vim.o.eventignore = old_ei
			local leaving_img = make_image("img-leaving", { window = winid })
			local other_img = make_image("img-other", { window = other_win })

			vim.api.nvim_exec_autocmds("BufLeave", { buffer = bufnr })
			assert.equals(1, leaving_img.clear_calls)
			assert.is_false(leaving_img.is_rendered)
			assert.equals(0, other_img.clear_calls)
			assert.is_true(other_img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.o.eventignore = "all"
			pcall(vim.api.nvim_win_close, other_win, true)
			vim.o.eventignore = old_ei
		end)

		it("hides on WinLeave and restores on WinEnter", function()
			setup_visibility()
			local img = make_image("img-1", { window = winid })
			visibility.refresh()
			vim.api.nvim_exec_autocmds("WinLeave", {})
			assert.equals(1, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("WinEnter", {})
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("hides on TabLeave and restores on TabEnter for the current tab", function()
			setup_visibility()
			local img = make_image("img-1")
			visibility.refresh()
			vim.api.nvim_exec_autocmds("TabLeave", {})
			assert.equals(1, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("TabEnter", {})
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("covers BufHidden and BufWinEnter visibility", function()
			setup_visibility()
			local img = make_image("img-1")
			local other_buf = vim.api.nvim_create_buf(false, true)
			local old_ei = vim.o.eventignore
			vim.o.eventignore = "all"
			vim.api.nvim_win_set_buf(winid, other_buf)
			vim.o.eventignore = old_ei

			vim.api.nvim_exec_autocmds("BufHidden", { buffer = bufnr })
			assert.equals(1, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			vim.o.eventignore = "all"
			vim.api.nvim_win_set_buf(winid, bufnr)
			vim.o.eventignore = old_ei
			vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = bufnr })
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			pcall(vim.api.nvim_buf_delete, other_buf, { force = true })
		end)
	end)

	describe("tmux fallback active-window/pane poll", function()
		it("starts while figures exist (including pending) and stops when they are gone", function()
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

		it("arms the timer for a pending image created by the from_file hook", function()
			image_stub.from_file = function()
				return make_image("img-pending", { is_rendered = false })
			end
			setup_visibility()
			local pending = image_stub.from_file("plot.png", {})
			assert.is_table(pending)
			vim.wait(200, function()
				return visibility._is_fallback_running()
			end, 10)
			assert.is_true(visibility._is_fallback_running(), "pending image must arm the timer")
			assert.is_false(pending.is_rendered)
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running(), "pending image keeps the poll alive")

			clear_images()
			visibility.refresh()
			assert.is_false(visibility._is_fallback_running(), "no images/pending/hidden -> timer stops")
		end)

		it("keeps the timer alive while hidden entries remain after clear", function()
			setup_visibility()
			local img = make_image("img-1")
			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			assert.equals(1, img.clear_calls)
			assert.equals(1, visibility._hidden_count())
			assert.is_true(visibility._is_fallback_running(), "hidden entry must keep poll alive")
			-- Non-shallow clear removed the object from get_images().
			assert.equals(0, #image_stub.get_images())
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())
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

		it("hides when the same window has a different active pane and restores on our pane", function()
			setup_visibility()
			local img = make_image("img-1")
			visibility.refresh()

			tmux_state.active_window = "@1"
			tmux_state.active_pane = "%2"
			visibility._fallback_tick()
			assert.equals(1, img.clear_calls, "pane switch must hide the figure")
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())
			local info = visibility.get_tmux_info()
			assert.is_true(info.window_matches)
			assert.is_false(info.pane_matches)
			assert.equals("%2", info.active_pane_id)

			tmux_state.active_pane = "%1"
			visibility._fallback_tick()
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			info = visibility.get_tmux_info()
			assert.is_true(info.window_matches)
			assert.is_true(info.pane_matches)
		end)

		it("retries startup target capture when window capture initially failed", function()
			tmux_state.pane_query_fail_times = 2
			setup_visibility()
			assert.is_nil(visibility.get_tmux_info().window_id)
			local img = make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			local info = visibility.get_tmux_info()
			assert.equals("@1", info.window_id, "tick must re-probe a failed startup capture")
			assert.equals("%1", info.pane_id)
			assert.equals("@2", info.active_window_id)
			assert.is_false(info.window_matches)
			assert.equals(1, img.clear_calls)
			assert.equals(1, visibility._hidden_count())

			tmux_state.active_window = "@1"
			visibility._fallback_tick()
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("hides and cancels pending images on tmux mismatch; late render cannot resurrect", function()
			setup_visibility()
			local img = make_image("img-pending", {
				is_rendered = false,
				pending_transform_key = "transform-key",
			})
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			assert.equals(1, img.clear_calls)
			assert.is_nil(img.pending_transform_key, "clear must cancel the pending transform")
			assert.equals(1, visibility._hidden_count())

			-- Simulate image.nvim's late transform completion callback: it only
			-- renders while its pending key still matches.
			if img.pending_transform_key == "transform-key" then
				img:render()
			end
			assert.equals(0, img.render_calls, "cancelled transform must not render")

			-- Even a stray external render while hidden is cleared again.
			img:render()
			assert.is_true(img.is_rendered)
			visibility._fallback_tick()
			assert.is_false(img.is_rendered)
			assert.is_true(img.clear_calls >= 2)
			assert.equals(1, visibility._hidden_count())
			assert.is_true(visibility._is_fallback_running())

			tmux_state.active_window = "@1"
			visibility._fallback_tick()
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("keeps a slower safety poll when tmux focus-events is on", function()
			tmux_state.focus_events = "on"
			setup_visibility()
			local img = make_image("img-1")
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())
			local info = visibility.get_tmux_info()
			assert.equals("on", info.focus_events)
			assert.is_true(info.effective_poll_interval_ms >= 2000)
			assert.is_true(info.effective_poll_interval_ms > info.poll_interval_ms)

			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			assert.equals(1, img.clear_calls)
			assert.is_false(visibility.get_tmux_info().window_matches)
		end)

		it("clears a missed-FocusGained blur latch when the poll confirms we are back", function()
			tmux_state.focus_events = "on"
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())

			tmux_state.active_window = "@2"
			visibility._fallback_tick()
			assert.is_false(visibility.get_tmux_info().window_matches)
			assert.equals(1, visibility._hidden_count())

			-- Return without FocusGained: authoritative poll clears the latch.
			tmux_state.active_window = "@1"
			visibility._fallback_tick()
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			assert.is_true(visibility.get_tmux_info().window_matches)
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

	describe("clear/restore robustness", function()
		it("retains hidden state and timer when clear fails, then retries", function()
			setup_visibility()
			local img = make_image("img-1")
			img.clear_fail_times = 4
			vim.api.nvim_exec_autocmds("FocusLost", {})
			-- Hide attempt (2 pcall paths) + FocusLost poll retry (2 paths).
			assert.equals(4, img.clear_calls)
			assert.is_true(img.is_rendered)
			assert.equals(1, visibility._hidden_count())
			assert.is_true(visibility._is_fallback_running())

			visibility._fallback_tick()
			assert.equals(5, img.clear_calls, "hidden retry must clear once backend recovers")
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count(), "still hidden while blurred")
			assert.is_true(visibility._is_fallback_running())

			vim.api.nvim_exec_autocmds("FocusGained", {})
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("keeps hidden state when restore render fails or does not draw", function()
			setup_visibility()
			local img = make_image("img-1")
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.equals(1, visibility._hidden_count())

			img.render_noop = true
			vim.api.nvim_exec_autocmds("FocusGained", {})
			assert.equals(1, img.render_calls)
			assert.is_false(img.is_rendered)
			assert.equals(1, visibility._hidden_count())
			assert.is_true(visibility._is_fallback_running())

			visibility._fallback_tick()
			assert.equals(2, img.render_calls)
			assert.equals(1, visibility._hidden_count())

			img.render_noop = false
			img.render_error = true
			visibility._fallback_tick()
			assert.equals(3, img.render_calls)
			assert.equals(1, visibility._hidden_count())

			img.render_error = false
			visibility._fallback_tick()
			assert.is_true(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
		end)

		it("retains hidden cleanup state when BufDelete clear fails and retries", function()
			setup_visibility()
			local img = make_image("img-1")
			img.clear_fail_times = 2
			visibility.refresh()
			assert.is_true(visibility._is_fallback_running())

			vim.api.nvim_exec_autocmds("BufDelete", { buffer = bufnr })
			assert.equals(2, img.clear_calls)
			assert.is_true(img.is_rendered)
			assert.equals(1, visibility._hidden_count())
			assert.is_true(visibility._is_fallback_running())

			visibility._fallback_tick()
			assert.equals(3, img.clear_calls)
			assert.is_false(img.is_rendered)
			assert.equals(0, visibility._hidden_count())
			assert.is_false(visibility._is_fallback_running())
		end)

		it("clears hidden images non-shallow so overlap/redraw cannot resurrect them", function()
			setup_visibility()
			local img = make_image("img-1")
			assert.equals(img, image_stub.state.images["img-1"])
			vim.api.nvim_exec_autocmds("FocusLost", {})
			assert.is_false(img.cleared_shallow)
			assert.is_nil(image_stub.state.images["img-1"], "non-shallow clear must remove image state")

			-- Simulate image.nvim's window_overlap_clear_enabled redraw loop.
			image_stub.state.options.window_overlap_clear_enabled = true
			for _, current in ipairs(image_stub.get_images()) do
				if not current.is_rendered then
					current:render()
				end
			end
			assert.equals(0, img.render_calls)
			assert.equals(1, visibility._hidden_count())

			vim.api.nvim_exec_autocmds("FocusGained", {})
			assert.equals(1, img.render_calls)
			assert.is_true(img.is_rendered)
			assert.equals(img, image_stub.state.images["img-1"], "restore must re-register image state")
			assert.equals(0, visibility._hidden_count())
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
			local info = visibility.get_tmux_info()
			assert.is_nil(info.window_id)
			assert.is_nil(info.active_pane_id)
			assert.is_nil(info.pane_matches)
			assert.is_false(info.capture_ready)
		end)

		it("ignores stale async poll callbacks after teardown", function()
			setup_visibility()
			local img = make_image("img-1")
			visibility.refresh()
			local stale_cb
			utils_stub.async_system_call = function(cmd, cb)
				table.insert(commands, cmd)
				stale_cb = cb
				return nil
			end
			visibility._fallback_tick()
			assert.is_function(stale_cb)

			visibility.teardown()
			stale_cb(true, "@2|%1\n", "", 0)
			assert.is_true(img.is_rendered, "stale callback must not mutate/hide images")
			assert.equals(0, visibility._hidden_count())
			assert.is_false(visibility._is_fallback_running())
		end)
	end)
end)
