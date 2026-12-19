-- Image visibility policy independent of who called image.setup().
--
-- Pyworks owns hiding/showing figure images across editor focus, tmux window
-- switches, suspend/resume and buffer leave/return. The policy operates on
-- image.nvim's public image objects (`get_images`, `image:clear(true)`,
-- `image:render()`), so it works even when the user owns image.nvim's setup
-- via their own lazy.nvim spec.
--
-- tmux:
--   * Startup capture of our pane/window (async; no UI-thread probes).
--   * Toolbox repair: containers strip TMUX while TERM=tmux*, so derive the
--     socket-shaped TMUX marker image.nvim's tmux CLI calls expect and resolve
--     TMUX_PANE so image.nvim's pane-origin lookup targets this pane.
--   * When tmux `focus-events` is off (or cannot be determined), FocusLost /
--     FocusGained never arrive on a window switch, so a 500 ms fallback check
--     compares the active tmux window with the startup window. The timer only
--     runs while figures are rendered/held hidden under tmux — never when idle
--     or outside tmux.

local utils = require("pyworks.utils")

local M = {}

local DEFAULT_POLL_MS = 500
local TMUX_QUERY_TIMEOUT_MS = 1000
local AUGROUP_NAME = "PyworksImageVisibility"

local state = {
	configured = false,
	is_tmux = false,
	capture_started = false,
	capture_ready = false,
	pending = false,
	pane_resolution_pending = false,
	ready_callbacks = {},
	poll_interval_ms = DEFAULT_POLL_MS,
	focus_events = nil,
	allow_passthrough = nil,
	pane_id = nil,
	window_id = nil,
	window_name = nil,
	session_name = nil,
	pane_left = nil,
	pane_top = nil,
	pane_active = nil,
	active_window_id = nil,
	window_matches = nil,
	repaired_tmux_marker = false,
	repaired_marker = nil,
	repaired_tmux_pane = false,
	blurred = false,
	suspended = false,
	timer = nil,
	timer_running = false,
	poll_in_flight = false,
	hidden = {},
	image_hook_installed = false,
	image_module = nil,
	image_original_from_file = nil,
	image_wrapped_from_file = nil,
}

local function trim(value)
	return vim.trim(tostring(value or ""))
end

local function image_key(img)
	if type(img) ~= "table" then
		return nil
	end
	if img.id ~= nil then
		return tostring(img.id)
	end
	if img.internal_id ~= nil then
		return tostring(img.internal_id)
	end
	return tostring(img)
end

local function image_module()
	local ok, image = pcall(require, "image")
	if ok and type(image) == "table" then
		return image
	end
	return nil
end

local function current_images()
	local image = image_module()
	if not image then
		return {}
	end
	if type(image.get_images) == "function" then
		local ok, result = pcall(image.get_images)
		if ok and type(result) == "table" then
			return result
		end
	end
	if type(image.state) == "table" and type(image.state.images) == "table" then
		local result = {}
		for _, img in pairs(image.state.images) do
			if type(img) == "table" then
				result[#result + 1] = img
			end
		end
		table.sort(result, function(a, b)
			local ai = tonumber(a.internal_id) or 0
			local bi = tonumber(b.internal_id) or 0
			if ai ~= bi then
				return ai < bi
			end
			return tostring(a.id or "") < tostring(b.id or "")
		end)
		return result
	end
	return {}
end

local function current_images_by_key()
	local map = {}
	for _, img in ipairs(current_images()) do
		local key = image_key(img)
		if key then
			map[key] = img
		end
	end
	return map
end

local function clear_image(img)
	local ok = pcall(function()
		img:clear(true)
	end)
	if not ok then
		ok = pcall(function()
			img:clear()
		end)
	end
	if ok and img.is_rendered == true then
		img.is_rendered = false
	end
	return ok
end

local function render_image(img)
	local ok = pcall(function()
		img:render()
	end)
	return ok
end

local function stop_fallback_timer()
	if state.timer then
		pcall(function()
			state.timer:stop()
		end)
		pcall(function()
			state.timer:close()
		end)
		state.timer = nil
	end
	state.timer_running = false
end

-- Reconcile our hidden set against image.nvim's live image objects. Images
-- removed by image.nvim/Molten are dropped so the fallback timer can stop.
local function reconcile_hidden()
	local images = current_images_by_key()
	for key in pairs(state.hidden) do
		if not images[key] then
			state.hidden[key] = nil
		end
	end
	return images
end

local function has_active_figures(images)
	if next(state.hidden) ~= nil then
		return true
	end
	for _, img in pairs(images) do
		if img.is_rendered == true then
			return true
		end
	end
	return false
end

local start_fallback_timer
start_fallback_timer = function()
	if state.timer_running and state.timer then
		return
	end
	local ok, timer = pcall(vim.uv.new_timer)
	if not ok or not timer then
		return
	end
	local interval = math.max(1, tonumber(state.poll_interval_ms) or DEFAULT_POLL_MS)
	local function on_timer()
		if not state.timer_running or state.timer ~= timer then
			return
		end
		M._fallback_tick()
	end
	local started = pcall(function()
		timer:start(interval, interval, vim.schedule_wrap(on_timer))
	end)
	if not started then
		pcall(function()
			timer:close()
		end)
		return
	end
	state.timer = timer
	state.timer_running = true
end

local function sync_fallback_timer()
	local images = reconcile_hidden()
	local should_run = state.configured
		and state.is_tmux == true
		and state.focus_events ~= "on"
		and (tonumber(state.poll_interval_ms) or 0) > 0
		and not state.suspended
		and has_active_figures(images)
	if should_run then
		start_fallback_timer()
	else
		stop_fallback_timer()
	end
end

local function hide_images(filter, reason)
	local images = current_images()
	for _, img in ipairs(images) do
		local key = image_key(img)
		if key and (filter == nil or filter(img)) then
			local rendered = img.is_rendered == true
			if rendered then
				clear_image(img)
			end
			if rendered or state.hidden[key] ~= nil then
				state.hidden[key] = { image = img, reason = reason }
			end
		end
	end
end

local function restore_images(filter)
	if state.blurred or state.suspended then
		return
	end
	if state.window_matches == false then
		return
	end
	local images = reconcile_hidden()
	local keys = {}
	for key in pairs(state.hidden) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local entry = state.hidden[key]
		local img = entry and entry.image or images[key]
		if img and (filter == nil or filter(img)) then
			local window_ok = true
			if type(img.window) == "number" then
				local ok, valid = pcall(vim.api.nvim_win_is_valid, img.window)
				if not ok or not valid then
					window_ok = false
				elseif img.buffer ~= nil then
					local showed, win_buf = pcall(vim.api.nvim_win_get_buf, img.window)
					if showed and win_buf ~= img.buffer then
						window_ok = false
					end
				end
			end
			if not window_ok or render_image(img) then
				state.hidden[key] = nil
			end
		end
	end
end

-- Repair a container-stripped tmux environment. When TERM is tmux* and TMUX
-- is absent, image.nvim (and the tmux CLI it shells out to) do not recognize
-- tmux at all. The marker must be socket-shaped because tmux parses the first
-- comma-separated field as the socket path.
function M.repair_tmux_env(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	local image_opts = type(opts.image) == "table" and opts.image or {}
	local repair = opts.tmux_toolbox_repair
	if repair == nil then
		repair = image_opts.tmux_toolbox_repair
	end
	if repair == false or repair == "off" then
		return false
	end
	local tmux = vim.env.TMUX
	local term = vim.env.TERM or ""
	if (tmux == nil or tmux == "") and term:sub(1, 4) == "tmux" then
		local socket_dir = vim.env.TMUX_TMPDIR
		if type(socket_dir) ~= "string" or socket_dir == "" then
			socket_dir = "/tmp"
		end
		socket_dir = socket_dir:gsub("/+$", "")
		local uid = 0
		if type(vim.uv.getuid) == "function" then
			local ok, value = pcall(vim.uv.getuid)
			if ok and type(value) == "number" then
				uid = value
			end
		end
		local marker = string.format("%s/tmux-%d/default,0,main,0", socket_dir, uid)
		vim.env.TMUX = marker
		state.repaired_tmux_marker = true
		state.repaired_marker = marker
		return true
	end
	return false
end

local function run_tmux(args, callback)
	local cmd = { "tmux" }
	for _, arg in ipairs(args) do
		cmd[#cmd + 1] = arg
	end
	local ok, err = pcall(utils.async_system_call, cmd, function(success, stdout, stderr)
		callback(success == true, stdout or "", stderr or "")
	end, { timeout = TMUX_QUERY_TIMEOUT_MS })
	if not ok then
		callback(false, "", tostring(err))
	end
end

local function parse_display_message(output)
	local fields = {}
	for field in (trim(output) .. "|"):gmatch("(.-)|") do
		fields[#fields + 1] = trim(field)
	end
	return {
		pane_id = fields[1],
		window_id = fields[2],
		window_name = fields[3],
		session_name = fields[4],
		pane_left = tonumber(fields[5]),
		pane_top = tonumber(fields[6]),
		pane_active = fields[7],
	}
end

local function finish_capture()
	state.pending = false
	state.pane_resolution_pending = false
	state.capture_ready = true
	sync_fallback_timer()
	local callbacks = state.ready_callbacks
	state.ready_callbacks = {}
	for _, cb in ipairs(callbacks) do
		pcall(cb)
	end
end

local function probe_allow_passthrough(next_fn)
	run_tmux({ "show", "-Apv", "allow-passthrough" }, function(ok, stdout)
		if ok then
			local value = trim(stdout)
			state.allow_passthrough = value ~= "" and value or "unknown"
		else
			state.allow_passthrough = "unknown"
		end
		next_fn()
	end)
end

local function probe_focus_events(next_fn)
	run_tmux({ "show", "-gv", "focus-events" }, function(ok, stdout)
		if ok then
			local value = trim(stdout)
			if value == "on" or value == "off" then
				state.focus_events = value
			else
				state.focus_events = "unknown"
			end
		else
			state.focus_events = "unknown"
		end
		next_fn()
	end)
end

local function probe_pane_window(next_fn)
	local pane = vim.env.TMUX_PANE
	local function query(target)
		local args = { "display-message", "-p" }
		if type(target) == "string" and target ~= "" then
			args[#args + 1] = "-t"
			args[#args + 1] = target
		end
		args[#args + 1] =
			"#{pane_id}|#{window_id}|#{window_name}|#{session_name}|#{pane_left}|#{pane_top}|#{pane_active}"
		run_tmux(args, function(ok, stdout)
			if ok then
				local parsed = parse_display_message(stdout)
				if type(parsed.pane_id) == "string" and parsed.pane_id ~= "" then
					if (pane == nil or pane == "") and parsed.pane_id:match("^%%%d+$") then
						vim.env.TMUX_PANE = parsed.pane_id
						state.repaired_tmux_pane = true
					end
					state.pane_id = parsed.pane_id
					state.window_id = parsed.window_id ~= "" and parsed.window_id or nil
					state.window_name = parsed.window_name
					state.session_name = parsed.session_name
					state.pane_left = parsed.pane_left
					state.pane_top = parsed.pane_top
					state.pane_active = parsed.pane_active
				end
				next_fn()
			elseif type(target) == "string" and target ~= "" then
				-- Stale target pane: retry untargeted at startup instead of
				-- leaving the capture empty.
				query(nil)
			else
				next_fn()
			end
		end)
	end
	query(pane)
end

local function start_capture()
	if state.capture_started then
		return
	end
	state.capture_started = true
	local tmux = vim.env.TMUX
	if tmux == nil or tmux == "" then
		state.is_tmux = false
		state.capture_ready = true
		state.pending = false
		state.pane_resolution_pending = false
		state.focus_events = nil
		state.allow_passthrough = nil
		return
	end
	state.is_tmux = true
	state.capture_ready = false
	state.pending = true
	state.pane_resolution_pending = (vim.env.TMUX_PANE == nil or vim.env.TMUX_PANE == "")
	probe_pane_window(function()
		probe_focus_events(function()
			probe_allow_passthrough(function()
				finish_capture()
			end)
		end)
	end)
end

-- Async tmux environment capture. Callback fires once the startup pane/window
-- and focus-events/passthrough values are known (or the probe failed/timed out).
function M.start_tmux_capture(callback)
	vim.validate({ callback = { callback, "function", true } })
	if not state.is_tmux and (vim.env.TMUX == nil or vim.env.TMUX == "") then
		state.is_tmux = false
		state.capture_ready = true
		state.pending = false
		if callback then
			callback()
		end
		return
	end
	if state.capture_ready and not state.pending then
		if callback then
			callback()
		end
		return
	end
	if callback then
		state.ready_callbacks[#state.ready_callbacks + 1] = callback
	end
	start_capture()
end

-- Invoke cb once the tmux env capture is ready; returns true when cb ran
-- synchronously, false when it was queued.
function M.when_tmux_ready(cb)
	vim.validate({ callback = { cb, "function" } })
	if not state.pending then
		cb()
		return true
	end
	state.ready_callbacks[#state.ready_callbacks + 1] = cb
	return false
end

-- True only while image.setup() must wait for the TMUX_PANE repair to land
-- so image.nvim's module-load pane lookup targets our pane (not the session's
-- active pane).
function M.needs_tmux_env_wait()
	vim.validate({})
	return state.pending == true and state.pane_resolution_pending == true
end

-- Wrap image.nvim's public from_file with a lightweight "a figure was added"
-- hint that re-evaluates the fallback timer. Safe to call repeatedly and when
-- image.from_file is absent (stubs/tests).
function M.attach_image_module(image_module_arg)
	vim.validate({ image_module = { image_module_arg, "table", true } })
	local image = image_module_arg
	if image == nil then
		image = image_module()
	end
	if type(image) ~= "table" then
		return false
	end
	if state.image_module == image then
		return true
	end
	if type(image.from_file) ~= "function" then
		return false
	end
	local original = image.from_file
	local function wrapped(...)
		local result = original(...)
		vim.schedule(function()
			if state.configured then
				sync_fallback_timer()
			end
		end)
		return result
	end
	local ok = pcall(function()
		image.from_file = wrapped
	end)
	if not ok then
		return false
	end
	state.image_module = image
	state.image_original_from_file = original
	state.image_wrapped_from_file = wrapped
	state.image_hook_installed = true
	return true
end

function M.setup(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	if state.configured then
		return true
	end
	local image_opts = type(opts.image) == "table" and opts.image or {}
	local poll_ms = image_opts.tmux_poll_ms
	if poll_ms == nil then
		poll_ms = opts.tmux_poll_ms
	end
	if type(poll_ms) == "number" then
		state.poll_interval_ms = math.max(0, poll_ms)
	end
	M.repair_tmux_env(opts)

	local group = vim.api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
	state.augroup = group

	vim.api.nvim_create_autocmd("FocusLost", {
		group = group,
		desc = "Pyworks: hide rendered figures when the editor loses focus",
		callback = function()
			state.blurred = true
			hide_images(nil, "focus")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("FocusGained", {
		group = group,
		desc = "Pyworks: re-render figures when the editor regains focus",
		callback = function()
			state.blurred = false
			restore_images(nil)
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("VimSuspend", {
		group = group,
		desc = "Pyworks: hide rendered figures before suspend",
		callback = function()
			state.suspended = true
			hide_images(nil, "suspend")
			stop_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("VimResume", {
		group = group,
		desc = "Pyworks: re-render figures after resume",
		callback = function()
			state.suspended = false
			restore_images(nil)
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("BufLeave", {
		group = group,
		desc = "Pyworks: hide figures belonging to the buffer being left",
		callback = function(ev)
			hide_images(function(img)
				return img.buffer == ev.buf
			end, "leave")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		desc = "Pyworks: re-render figures for the entered buffer",
		callback = function(ev)
			restore_images(function(img)
				return img.buffer == ev.buf
			end)
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
		group = group,
		desc = "Pyworks: drop image visibility state for deleted buffers",
		callback = function(ev)
			for key, entry in pairs(state.hidden) do
				if entry.image and entry.image.buffer == ev.buf then
					state.hidden[key] = nil
				end
			end
			for _, img in ipairs(current_images()) do
				if img.buffer == ev.buf then
					if img.is_rendered == true then
						clear_image(img)
					end
					local key = image_key(img)
					if key then
						state.hidden[key] = nil
					end
				end
			end
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		desc = "Pyworks: clear image visibility state when a window closes",
		callback = function(ev)
			local winid = tonumber(ev.match)
			if not winid then
				return
			end
			for key, entry in pairs(state.hidden) do
				if entry.image and entry.image.window == winid then
					state.hidden[key] = nil
				end
			end
			for _, img in ipairs(current_images()) do
				if img.window == winid then
					if img.is_rendered == true then
						clear_image(img)
					end
					local key = image_key(img)
					if key then
						state.hidden[key] = nil
					end
				end
			end
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("User", {
		group = group,
		pattern = "MoltenDeinitPost",
		desc = "Pyworks: clear image visibility state on Molten deinit/reload",
		callback = function()
			for _, img in ipairs(current_images()) do
				if img.is_rendered == true then
					clear_image(img)
				end
			end
			state.hidden = {}
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		desc = "Pyworks: stop the visibility fallback timer on exit",
		callback = function()
			stop_fallback_timer()
			state.hidden = {}
		end,
	})

	state.configured = true
	state.blurred = false
	state.suspended = false
	state.hidden = {}
	start_capture()
	if package.loaded["image"] then
		M.attach_image_module(package.loaded["image"])
	end
	sync_fallback_timer()
	return true
end

-- Refresh the fallback timer state from live image objects (called by events,
-- the image hook and tests).
function M.refresh()
	vim.validate({})
	if not state.configured then
		return
	end
	-- Pick up a user-owned image.nvim module loaded after setup().
	if type(package.loaded["image"]) == "table" then
		M.attach_image_module(package.loaded["image"])
	end
	sync_fallback_timer()
end

-- Public diagnostics snapshot for :PyworksOutputDebug and :checkhealth.
function M.get_tmux_info()
	vim.validate({})
	local tmux = vim.env.TMUX
	local is_tmux = state.is_tmux
	if not state.configured then
		is_tmux = tmux ~= nil and tmux ~= ""
	end
	return {
		is_tmux = is_tmux,
		env = {
			TERM = vim.env.TERM,
			TMUX = vim.env.TMUX,
			TMUX_PANE = vim.env.TMUX_PANE,
		},
		repaired_tmux_marker = state.repaired_tmux_marker,
		repaired_marker = state.repaired_marker,
		repaired_tmux_pane = state.repaired_tmux_pane,
		capture_ready = state.capture_ready,
		capture_pending = state.pending,
		allow_passthrough = state.allow_passthrough,
		focus_events = state.focus_events,
		pane_id = state.pane_id or vim.env.TMUX_PANE,
		window_id = state.window_id,
		window_name = state.window_name,
		session_name = state.session_name,
		pane_left = state.pane_left,
		pane_top = state.pane_top,
		pane_active = state.pane_active,
		active_window_id = state.active_window_id,
		window_matches = state.window_matches,
		poll_interval_ms = state.poll_interval_ms,
		fallback_timer_running = state.timer_running == true,
	}
end

-- Fallback visibility tick: compare the active tmux window with the window
-- captured at startup. Runs only while figures are rendered/held hidden.
function M._fallback_tick()
	if not state.configured then
		return
	end
	if not state.is_tmux then
		sync_fallback_timer()
		return
	end
	local images = reconcile_hidden()
	if not has_active_figures(images) then
		sync_fallback_timer()
		return
	end
	if state.poll_in_flight then
		return
	end
	state.poll_in_flight = true
	run_tmux({ "display-message", "-p", "#{window_id}" }, function(ok, stdout)
		state.poll_in_flight = false
		if not ok then
			sync_fallback_timer()
			return
		end
		local active = trim(stdout)
		if active == "" then
			sync_fallback_timer()
			return
		end
		state.active_window_id = active
		local startup_window = state.window_id
		if startup_window == nil or startup_window == "" then
			sync_fallback_timer()
			return
		end
		if active ~= startup_window then
			state.window_matches = false
			hide_images(nil, "tmux")
		else
			state.window_matches = true
			restore_images(nil)
		end
		sync_fallback_timer()
	end)
end

function M._is_fallback_running()
	return state.timer_running == true
end

function M._hidden_count()
	local count = 0
	for _ in pairs(state.hidden) do
		count = count + 1
	end
	return count
end

-- Stop timers, delete autocmds and unwrap the image hook. Intended for tests
-- and clean teardown; runtime deinit uses the MoltenDeinitPost autocmd.
function M.teardown()
	vim.validate({})
	stop_fallback_timer()
	state.poll_in_flight = false
	if state.augroup then
		pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
	end
	if
		state.image_module
		and state.image_original_from_file
		and state.image_wrapped_from_file
		and state.image_module.from_file == state.image_wrapped_from_file
	then
		pcall(function()
			state.image_module.from_file = state.image_original_from_file
		end)
	end
	state.configured = false
	state.is_tmux = false
	state.capture_started = false
	state.capture_ready = false
	state.pending = false
	state.pane_resolution_pending = false
	state.ready_callbacks = {}
	state.focus_events = nil
	state.allow_passthrough = nil
	state.pane_id = nil
	state.window_id = nil
	state.window_name = nil
	state.session_name = nil
	state.pane_left = nil
	state.pane_top = nil
	state.pane_active = nil
	state.active_window_id = nil
	state.window_matches = nil
	state.repaired_tmux_marker = false
	state.repaired_marker = nil
	state.repaired_tmux_pane = false
	state.blurred = false
	state.suspended = false
	state.hidden = {}
	state.image_hook_installed = false
	state.image_module = nil
	state.image_original_from_file = nil
	state.image_wrapped_from_file = nil
	state.augroup = nil
end

return M
