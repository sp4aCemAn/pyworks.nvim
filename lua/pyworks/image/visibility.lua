-- Image visibility policy independent of who called image.setup().
--
-- Pyworks owns hiding/showing figure images across editor focus, tmux window
-- and pane switches, suspend/resume, window/tab switches and buffer
-- leave/return. The policy operates on image.nvim's public image objects
-- (`get_images`, `image:clear(false)`, `image:render()`), so it works even when
-- the user owns image.nvim's setup via their own lazy.nvim spec.
--
-- Hidden images are cleared non-shallow: image.nvim keeps shallow-cleared
-- objects in its shared state table, where its overlap/redraw scheduler can
-- re-render them behind our back. We hold our own object reference in
-- `state.hidden` so we can restore later; `Image:render()` re-registers the
-- object with image.nvim's state table.
--
-- tmux:
--   * Startup capture of our pane/window (async; no UI-thread probes).
--   * Toolbox repair: containers strip TMUX while TERM=tmux*, so derive the
--     socket-shaped TMUX marker image.nvim's tmux CLI calls expect and resolve
--     TMUX_PANE so image.nvim's pane-origin lookup targets this pane.
--   * A poll compares the client-active tmux window AND pane with our startup
--     window/pane. It runs at `tmux_poll_ms` while active figures (including
--     pending async-transform objects and held-hidden images) exist, and at a
--     slower safety interval when tmux `focus-events` is on so a missed focus
--     event cannot strand figures visible/hidden. It never runs when idle or
--     outside tmux.

local utils = require("pyworks.utils")

local M = {}

local DEFAULT_POLL_MS = 500
local SAFETY_POLL_MULTIPLIER = 4
local SAFETY_POLL_MIN_MS = 2000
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
	active_pane_id = nil,
	window_matches = nil,
	pane_matches = nil,
	repaired_tmux_marker = false,
	repaired_marker = nil,
	repaired_tmux_pane = false,
	blurred = false,
	suspended = false,
	timer = nil,
	timer_running = false,
	timer_interval_ms = nil,
	poll_in_flight = false,
	poll_token = 0,
	capture_token = 0,
	generation = 0,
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
			-- Copy: callers/hide paths may clear images, which can mutate
			-- image.nvim's shared state while we iterate.
			local copy = {}
			for i, img in ipairs(result) do
				copy[i] = img
			end
			return copy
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

local function current_tab_windows()
	local ok, wins = pcall(vim.api.nvim_tabpage_list_wins, 0)
	if ok and type(wins) == "table" then
		return wins
	end
	return {}
end

local function window_shows_buffer(winid, buf)
	if type(winid) ~= "number" then
		return false
	end
	local ok, valid = pcall(vim.api.nvim_win_is_valid, winid)
	if not ok or not valid then
		return false
	end
	if type(buf) ~= "number" then
		return true
	end
	local buf_ok, win_buf = pcall(vim.api.nvim_win_get_buf, winid)
	return buf_ok and win_buf == buf
end

-- True when an image's owner window (or buffer, for window-less images) is
-- visible in the current tab. Keeps tab switches / split closes from
-- restoring images that are not actually on screen.
local function image_in_current_tab(img)
	if type(img) ~= "table" then
		return false
	end
	local buf = img.buffer
	if type(buf) == "number" then
		local ok, valid = pcall(vim.api.nvim_buf_is_valid, buf)
		if not ok or not valid then
			return false
		end
	end
	local wins = current_tab_windows()
	if type(img.window) == "number" then
		for _, win in ipairs(wins) do
			if win == img.window then
				return window_shows_buffer(win, buf)
			end
		end
		return false
	end
	if type(buf) == "number" then
		for _, win in ipairs(wins) do
			if window_shows_buffer(win, buf) then
				return true
			end
		end
		return false
	end
	return true
end

local function buffer_visible_elsewhere(buf, leaving_win)
	if type(buf) ~= "number" then
		return false
	end
	for _, win in ipairs(current_tab_windows()) do
		if win ~= leaving_win and window_shows_buffer(win, buf) then
			return true
		end
	end
	return false
end

-- Clear an image. Always non-shallow so image.nvim removes the object from
-- its shared state table (otherwise window_overlap_clear_enabled re-renders
-- `not is_rendered` images on redraw). Returns true only when the clear
-- actually succeeded (no error AND is_rendered is no longer true).
local function clear_image(img)
	if type(img) ~= "table" then
		return false
	end
	local ok = pcall(function()
		img:clear(false)
	end)
	if not ok then
		ok = pcall(function()
			img:clear()
		end)
	end
	-- Cancel any pending async transform defensively: image.nvim's transform
	-- completion callback renders only while pending_transform_key matches.
	if img.pending_transform_key ~= nil then
		img.pending_transform_key = nil
	end
	if not ok then
		return false
	end
	return img.is_rendered ~= true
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
	state.timer_interval_ms = nil
end

local function desired_poll_interval()
	local base = tonumber(state.poll_interval_ms) or 0
	if base <= 0 then
		return 0
	end
	if state.focus_events == "on" then
		-- Focus events are the primary signal, but keep a slow safety poll so
		-- missed FocusLost/FocusGained cannot strand figures visible/hidden.
		return math.max(base * SAFETY_POLL_MULTIPLIER, SAFETY_POLL_MIN_MS)
	end
	return math.max(1, base)
end

local function start_fallback_timer(interval)
	if state.timer_running and state.timer and state.timer_interval_ms == interval then
		return
	end
	if state.timer then
		stop_fallback_timer()
	end
	local ok, timer = pcall(vim.uv.new_timer)
	if not ok or not timer then
		return
	end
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
	state.timer_interval_ms = interval
end

-- Reconcile our hidden set against image.nvim's live image objects. We keep
-- hidden entries even when their key vanished from get_images() because our
-- own non-shallow clear removes them from image.nvim's state; we hold the
-- object reference so restore can re-register it via render().
local function reconcile_hidden()
	local images = current_images_by_key()
	for key, entry in pairs(state.hidden) do
		if type(entry) ~= "table" or type(entry.image) ~= "table" then
			state.hidden[key] = nil
		else
			local live = images[key]
			if live and live ~= entry.image then
				entry.image = live
				entry.needs_clear = true
				entry.restoring = false
			end
		end
	end
	return images
end

-- Keep the poll alive while ANY image object exists (including pending
-- is_rendered=false transforms) or while we are holding hidden images so a
-- late render or window return can be caught.
local function has_active_figures(images)
	if next(state.hidden) ~= nil then
		return true
	end
	for _, img in pairs(images) do
		if type(img) == "table" then
			return true
		end
	end
	return false
end

local function sorted_hidden_keys()
	local keys = {}
	for key in pairs(state.hidden) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	return keys
end

local function sync_fallback_timer()
	local images = reconcile_hidden()
	local interval = desired_poll_interval()
	local should_run = state.configured
		and state.is_tmux == true
		and interval > 0
		and not state.suspended
		and has_active_figures(images)
	if should_run then
		start_fallback_timer(interval)
	else
		stop_fallback_timer()
	end
end

-- Retry clears for hidden entries (failed clear, cleanup tombstone, or an
-- external re-render that resurrected a hidden image). Cleanup tombstones are
-- dropped once the clear finally succeeds.
local function retry_hidden_clears()
	for _, key in ipairs(sorted_hidden_keys()) do
		local entry = state.hidden[key]
		local img = type(entry) == "table" and entry.image or nil
		if type(img) == "table" then
			local should_clear = entry.needs_clear or ((not entry.restoring) and img.is_rendered == true)
			if should_clear then
				if clear_image(img) then
					entry.needs_clear = false
					if entry.cleanup then
						state.hidden[key] = nil
					end
				end
			end
		end
	end
end

local function hide_image(img, reason)
	local key = image_key(img)
	if not key then
		return false
	end
	local entry = state.hidden[key]
	if type(entry) ~= "table" then
		entry = { image = img }
		state.hidden[key] = entry
	end
	entry.image = img
	if reason ~= nil then
		entry.reason = reason
	end
	entry.restoring = false
	local cleared = clear_image(img)
	entry.needs_clear = not cleared
	if cleared and entry.cleanup then
		state.hidden[key] = nil
	end
	return cleared
end

local function hide_images(filter, reason)
	local seen = {}
	local images = current_images()
	for _, img in ipairs(images) do
		if type(img) == "table" and (filter == nil or filter(img)) then
			local key = image_key(img)
			if key then
				seen[key] = true
				hide_image(img, reason)
			end
		end
	end
	-- Retry clears for matching hidden entries not currently exposed by
	-- get_images() (non-shallow clear removed them, or a prior clear failed).
	for _, key in ipairs(sorted_hidden_keys()) do
		if not seen[key] then
			local entry = state.hidden[key]
			local img = entry and entry.image
			if type(img) == "table" and (filter == nil or filter(img)) then
				if entry.needs_clear or ((not entry.restoring) and img.is_rendered == true) then
					if clear_image(img) then
						entry.needs_clear = false
						entry.restoring = false
						if entry.cleanup then
							state.hidden[key] = nil
						end
					end
				end
			end
		end
	end
end

local function restore_images(filter)
	if state.blurred or state.suspended then
		return
	end
	if state.window_matches == false or state.pane_matches == false then
		return
	end
	for _, key in ipairs(sorted_hidden_keys()) do
		local entry = state.hidden[key]
		local img = entry and entry.image
		if type(img) == "table" and entry.cleanup ~= true and (filter == nil or filter(img)) then
			if image_in_current_tab(img) then
				if entry.needs_clear then
					if clear_image(img) then
						entry.needs_clear = false
					end
				end
				if not entry.needs_clear then
					local restored = false
					if img.is_rendered == true then
						-- Already drawn (e.g. async transform completion while we
						-- waited on it): only now is it safe to drop hidden.
						restored = true
					elseif not (entry.restoring and img.pending_transform_key ~= nil) then
						-- Not waiting on an in-flight async transform queued by an
						-- earlier restore (its completion callback will render).
						local ok = render_image(img)
						if ok and img.is_rendered == true then
							restored = true
						elseif ok and img.pending_transform_key ~= nil then
							entry.restoring = true
						else
							entry.restoring = false
						end
					end
					if restored then
						state.hidden[key] = nil
					end
				end
			end
		end
	end
end

-- Permanent cleanup (buffer/window gone, Molten deinit): clear matching
-- images and drop hidden entries only once their clear actually succeeded.
-- Failed clears become cleanup tombstones retained for retry with the timer
-- still alive.
local function cleanup_for_filter(filter, reason)
	local handled = {}
	for _, key in ipairs(sorted_hidden_keys()) do
		local entry = state.hidden[key]
		local img = entry and entry.image
		if type(img) == "table" and filter(img) then
			handled[key] = true
			entry.cleanup = true
			entry.restoring = false
			if entry.needs_clear or img.is_rendered == true then
				if clear_image(img) then
					entry.needs_clear = false
					state.hidden[key] = nil
				else
					entry.needs_clear = true
				end
			else
				state.hidden[key] = nil
			end
		end
	end
	for _, img in ipairs(current_images()) do
		if type(img) == "table" and filter(img) then
			local key = image_key(img)
			if key then
				if not handled[key] then
					handled[key] = true
					local cleared = clear_image(img)
					if cleared then
						state.hidden[key] = nil
					else
						local entry = state.hidden[key]
						if type(entry) ~= "table" then
							entry = { image = img }
							state.hidden[key] = entry
						end
						entry.image = img
						entry.reason = reason
						entry.needs_clear = true
						entry.restoring = false
						entry.cleanup = true
					end
				end
			else
				clear_image(img)
			end
		end
	end
	sync_fallback_timer()
end

local function handle_buffer_leave(ev, reason)
	local buf = ev.buf
	if type(buf) ~= "number" then
		return
	end
	local leaving_win = vim.api.nvim_get_current_win()
	hide_images(function(img)
		if img.buffer ~= buf then
			return false
		end
		if type(img.window) == "number" then
			if img.window == leaving_win then
				return true
			end
			return not window_shows_buffer(img.window, buf)
		end
		return not buffer_visible_elsewhere(buf, leaving_win)
	end, reason)
	sync_fallback_timer()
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

local function finish_capture(guard)
	if guard and not guard() then
		return
	end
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

local function probe_allow_passthrough(next_fn, guard)
	run_tmux({ "show", "-Apv", "allow-passthrough" }, function(ok, stdout)
		if guard and not guard() then
			return
		end
		if ok then
			local value = trim(stdout)
			state.allow_passthrough = value ~= "" and value or "unknown"
		else
			state.allow_passthrough = "unknown"
		end
		next_fn()
	end)
end

local function probe_focus_events(next_fn, guard)
	run_tmux({ "show", "-gv", "focus-events" }, function(ok, stdout)
		if guard and not guard() then
			return
		end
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

local function probe_pane_window(next_fn, guard)
	local pane = vim.env.TMUX_PANE
	local function allowed()
		return guard == nil or guard()
	end
	local function query(target, allow_untargeted)
		if not allowed() then
			return
		end
		local args = { "display-message", "-p" }
		if type(target) == "string" and target ~= "" then
			args[#args + 1] = "-t"
			args[#args + 1] = target
		end
		args[#args + 1] =
			"#{pane_id}|#{window_id}|#{window_name}|#{session_name}|#{pane_left}|#{pane_top}|#{pane_active}"
		run_tmux(args, function(ok, stdout)
			if not allowed() then
				return
			end
			if ok then
				local parsed = parse_display_message(stdout)
				local parsed_pane = type(parsed.pane_id) == "string" and parsed.pane_id or ""
				if parsed_pane ~= "" then
					if (pane == nil or pane == "") and parsed_pane:match("^%%%d+$") then
						vim.env.TMUX_PANE = parsed_pane
						state.repaired_tmux_pane = true
					end
					state.pane_id = parsed_pane
					state.window_id = parsed.window_id ~= "" and parsed.window_id or nil
					state.window_name = parsed.window_name
					state.session_name = parsed.session_name
					state.pane_left = parsed.pane_left
					state.pane_top = parsed.pane_top
					state.pane_active = parsed.pane_active
				end
				if parsed_pane == "" and type(target) == "string" and target ~= "" and allow_untargeted then
					query(nil, false)
					return
				end
				next_fn()
			elseif type(target) == "string" and target ~= "" and allow_untargeted then
				-- Stale target pane: retry untargeted instead of leaving the
				-- capture empty.
				query(nil, false)
			else
				next_fn()
			end
		end)
	end
	query(pane, true)
end

local function start_capture()
	if state.capture_started then
		return
	end
	state.capture_started = true
	state.capture_token = (state.capture_token or 0) + 1
	local token = state.capture_token
	local generation = state.generation
	local function current()
		return state.capture_token == token and state.generation == generation
	end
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
		if not current() then
			return
		end
		probe_focus_events(function()
			if not current() then
				return
			end
			probe_allow_passthrough(function()
				if not current() then
					return
				end
				finish_capture(current)
			end, current)
		end, current)
	end, current)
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
	local generation = state.generation
	local function wrapped(...)
		local result = original(...)
		vim.schedule(function()
			if not state.configured or state.generation ~= generation then
				return
			end
			sync_fallback_timer()
			if state.window_matches == false or state.pane_matches == false or state.blurred or state.suspended then
				local reason = "focus"
				if state.suspended then
					reason = "suspend"
				elseif not state.blurred then
					reason = "tmux"
				end
				hide_images(nil, reason)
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
			if state.is_tmux and state.configured then
				M._fallback_tick()
			end
		end,
	})
	vim.api.nvim_create_autocmd("FocusGained", {
		group = group,
		desc = "Pyworks: re-render figures when the editor regains focus",
		callback = function()
			state.blurred = false
			restore_images(nil)
			sync_fallback_timer()
			if state.is_tmux and (state.window_matches == false or state.pane_matches == false) then
				M._fallback_tick()
			end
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
			if state.is_tmux and (state.window_matches == false or state.pane_matches == false) then
				M._fallback_tick()
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufLeave", {
		group = group,
		desc = "Pyworks: hide figures belonging to the buffer being left",
		callback = function(ev)
			handle_buffer_leave(ev, "leave")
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
	vim.api.nvim_create_autocmd("BufWinEnter", {
		group = group,
		desc = "Pyworks: re-render figures when a buffer is shown in a window",
		callback = function(ev)
			restore_images(function(img)
				return img.buffer == ev.buf
			end)
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("BufWinLeave", {
		group = group,
		desc = "Pyworks: hide figures when a buffer leaves a window",
		callback = function(ev)
			handle_buffer_leave(ev, "bufwinleave")
		end,
	})
	vim.api.nvim_create_autocmd("BufHidden", {
		group = group,
		desc = "Pyworks: hide figures when their buffer becomes hidden",
		callback = function(ev)
			if type(ev.buf) ~= "number" then
				return
			end
			hide_images(function(img)
				return img.buffer == ev.buf and not image_in_current_tab(img)
			end, "bufhidden")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout", "BufUnload" }, {
		group = group,
		desc = "Pyworks: drop image visibility state for deleted buffers",
		callback = function(ev)
			if type(ev.buf) ~= "number" then
				return
			end
			cleanup_for_filter(function(img)
				return img.buffer == ev.buf
			end, "delete")
		end,
	})
	vim.api.nvim_create_autocmd("WinLeave", {
		group = group,
		desc = "Pyworks: hide figures belonging to the window being left",
		callback = function()
			local winid = vim.api.nvim_get_current_win()
			local buf = vim.api.nvim_win_get_buf(winid)
			hide_images(function(img)
				return img.window == winid or (img.window == nil and img.buffer == buf)
			end, "winleave")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("WinEnter", {
		group = group,
		desc = "Pyworks: re-render figures belonging to the entered window",
		callback = function()
			local winid = vim.api.nvim_get_current_win()
			local buf = vim.api.nvim_win_get_buf(winid)
			restore_images(function(img)
				return img.window == winid or (img.window == nil and img.buffer == buf)
			end)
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
			cleanup_for_filter(function(img)
				return img.window == winid
			end, "winclosed")
		end,
	})
	vim.api.nvim_create_autocmd("TabLeave", {
		group = group,
		desc = "Pyworks: hide figures when leaving a tab page",
		callback = function()
			hide_images(function(img)
				return image_in_current_tab(img)
			end, "tableave")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("TabEnter", {
		group = group,
		desc = "Pyworks: refresh figure visibility when entering a tab page",
		callback = function()
			hide_images(function(img)
				return not image_in_current_tab(img)
			end, "tabenter")
			restore_images(nil)
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("QuitPre", {
		group = group,
		desc = "Pyworks: hide figures before quitting",
		callback = function()
			hide_images(nil, "quit")
			sync_fallback_timer()
		end,
	})
	vim.api.nvim_create_autocmd("User", {
		group = group,
		pattern = "MoltenDeinitPost",
		desc = "Pyworks: clear image visibility state on Molten deinit/reload",
		callback = function()
			cleanup_for_filter(function()
				return true
			end, "deinit")
		end,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		desc = "Pyworks: stop the visibility fallback timer on exit",
		callback = function()
			state.generation = (state.generation or 0) + 1
			stop_fallback_timer()
			state.hidden = {}
		end,
	})

	state.configured = true
	state.blurred = false
	state.suspended = false
	state.hidden = {}
	state.pane_matches = nil
	state.active_pane_id = nil
	state.active_window_id = nil
	state.window_matches = nil
	state.poll_token = 0
	state.poll_in_flight = false
	state.timer_interval_ms = nil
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
		active_pane_id = state.active_pane_id,
		window_matches = state.window_matches,
		pane_matches = state.pane_matches,
		poll_interval_ms = state.poll_interval_ms,
		effective_poll_interval_ms = desired_poll_interval(),
		fallback_timer_running = state.timer_running == true,
	}
end

-- Poll tick: compare the client-active tmux window AND pane with the target
-- captured at startup. Runs while any image objects/pending renders/hidden
-- entries exist under tmux. Async callbacks are guarded by a token+generation
-- so stale responses after teardown/new ticks cannot mutate state.
function M._fallback_tick()
	if not state.configured then
		return
	end
	if state.suspended then
		sync_fallback_timer()
		return
	end
	if not state.is_tmux then
		sync_fallback_timer()
		return
	end
	local images = reconcile_hidden()
	if state.pending then
		sync_fallback_timer()
		return
	end
	retry_hidden_clears()
	images = reconcile_hidden()
	if not has_active_figures(images) then
		sync_fallback_timer()
		return
	end
	if state.poll_in_flight then
		return
	end
	local generation = state.generation
	state.poll_token = (state.poll_token or 0) + 1
	local token = state.poll_token
	state.poll_in_flight = true
	local function current()
		return state.configured and state.generation == generation and state.poll_token == token
	end
	local function finish()
		if not current() then
			return
		end
		state.poll_in_flight = false
		sync_fallback_timer()
	end
	local function evaluate(active_window, active_pane)
		if not current() then
			return
		end
		state.active_window_id = active_window
		if active_pane ~= nil and active_pane ~= "" then
			state.active_pane_id = active_pane
		end
		local startup_window = state.window_id
		if startup_window == nil or startup_window == "" then
			finish()
			return
		end
		local window_ok = active_window == startup_window
		local pane_known = type(state.pane_id) == "string" and state.pane_id ~= ""
		if pane_known and (active_pane == nil or active_pane == "") then
			if not window_ok then
				state.window_matches = false
				hide_images(nil, "tmux")
				finish()
			else
				-- Incomplete active pane capture: keep previous state and retry
				-- on the next tick instead of guessing.
				finish()
			end
			return
		end
		local was_mismatch = state.window_matches == false or state.pane_matches == false
		local pane_ok = true
		state.window_matches = window_ok
		if pane_known then
			pane_ok = active_pane == state.pane_id
			state.pane_matches = pane_ok
		else
			state.pane_matches = nil
		end
		local matches = window_ok and pane_ok
		if matches then
			if was_mismatch and state.blurred then
				-- Authoritative tmux evidence that the window/pane switch was
				-- reversed: clear a missed-FocusGained blur latch.
				state.blurred = false
			end
			restore_images(nil)
		else
			hide_images(nil, "tmux")
		end
		finish()
	end
	local function query_active()
		if not current() then
			return
		end
		run_tmux({ "display-message", "-p", "#{window_id}|#{pane_id}" }, function(ok, stdout)
			if not current() then
				return
			end
			if not ok then
				finish()
				return
			end
			local output = trim(stdout)
			local raw_window, raw_pane = output:match("^([^|]*)|?(.*)$")
			local active_window = trim(raw_window)
			local active_pane = trim(raw_pane)
			if active_window == "" then
				finish()
				return
			end
			evaluate(active_window, active_pane ~= "" and active_pane or nil)
		end)
	end
	local startup_known = type(state.window_id) == "string"
		and state.window_id ~= ""
		and type(state.pane_id) == "string"
		and state.pane_id ~= ""
	if startup_known then
		query_active()
	else
		-- Startup capture failed or timed out: re-probe our pane/window target
		-- instead of silently becoming a no-op forever.
		probe_pane_window(function()
			if not current() then
				return
			end
			if
				type(state.window_id) ~= "string"
				or state.window_id == ""
				or type(state.pane_id) ~= "string"
				or state.pane_id == ""
			then
				finish()
				return
			end
			query_active()
		end, current)
	end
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
	state.generation = (state.generation or 0) + 1
	state.configured = false
	stop_fallback_timer()
	state.poll_token = 0
	state.capture_token = 0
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
	state.active_pane_id = nil
	state.window_matches = nil
	state.pane_matches = nil
	state.poll_interval_ms = DEFAULT_POLL_MS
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
