-- Smart notification system for pyworks.nvim
-- Provides context-aware notifications based on user state

local M = {}

local state = require("pyworks.core.state")

-- Constants
local HISTORY_TTL_SECONDS = 10 -- Time-to-live for notification deduplication
local MAX_HISTORY_SIZE = 100 -- Maximum notifications to track (prevents unbounded growth)

-- Configuration
local config = {
	verbose_first_time = true,
	silent_when_ready = true,
	show_progress = true,
	debug_mode = false,
}

-- Track notification history to avoid duplicates
local notification_history = {}

-- Check if this is first time for a given context
local function is_first_time(context)
	return not state.get(state.KEYS.INITIALIZED .. context)
end

-- Mark context as initialized
local function mark_initialized(context)
	state.set(state.KEYS.INITIALIZED .. context, true)
end

-- Debug switch, unified: on via either the notifications.debug_mode config OR the
-- legacy vim.g.pyworks_debug global (documented in doc/pyworks.txt). Library code
-- should consult this instead of reading vim.g.pyworks_debug directly.
local function is_debug()
	return config.debug_mode == true or vim.g.pyworks_debug == true or vim.g.pyworks_debug == 1
end

-- Check if we should suppress duplicate notifications. A same-message entry
-- only suppresses an incoming notification of equal or lower severity; a
-- higher-severity repeat is shown and upgrades the recorded entry.
local function should_suppress(message, level)
	local now = vim.uv.now()

	-- Collect indices to remove (expired entries)
	local to_remove = {}
	for i = #notification_history, 1, -1 do
		local entry = notification_history[i]
		if now - entry.time > HISTORY_TTL_SECONDS * 1000 then
			table.insert(to_remove, i)
		end
	end

	-- Remove expired entries (already in reverse order)
	for _, i in ipairs(to_remove) do
		table.remove(notification_history, i)
	end

	local duplicate_index = nil
	for i = 1, #notification_history do
		if notification_history[i].message == message then
			duplicate_index = i
			break
		end
	end

	if duplicate_index then
		local entry = notification_history[duplicate_index]
		if entry.level >= level then
			return true
		end
		-- Lower-severity earlier entry: show the escalation and record its
		-- upgraded level so equal/higher repeats dedup against it.
		entry.level = level
		entry.time = now
		return false
	end

	-- Enforce max size (remove oldest if at limit)
	while #notification_history >= MAX_HISTORY_SIZE do
		table.remove(notification_history, 1)
	end

	-- Add to history
	table.insert(notification_history, {
		message = message,
		level = level,
		time = now,
	})

	return false
end

-- Main notification function
function M.notify(message, level, options)
	vim.validate({
		message = { message, "string" },
		level = { level, "number", true },
		options = { options, "table", true },
	})
	options = options or {}
	level = level or vim.log.levels.INFO

	-- Debug mode - always show (bypasses dedup: each occurrence is shown)
	if is_debug() then
		vim.notify("[Pyworks] " .. message, level)
		return
	end

	-- Determine if we should show the notification
	local should_show = false

	-- Check force/always flags first (highest priority)
	if options.force or options.always then
		should_show = true
	elseif options.error then
		should_show = true
		level = vim.log.levels.ERROR
	elseif options.action_required then
		should_show = true
		level = vim.log.levels.WARN
	elseif options.first_time then
		should_show = config.verbose_first_time
	elseif options.progress then
		should_show = config.show_progress
	elseif config.silent_when_ready then
		-- Silent mode when everything is ready
		should_show = false
	else
		-- Default behavior
		should_show = level >= vim.log.levels.WARN
	end

	if not should_show then
		return
	end

	-- Dedup BEFORE display (a suppressed-undisplayed message must not
	-- poison the dedup window for an actually-shown duplicate later)
	if not options.force and should_suppress(message, level) then
		return
	end

	vim.notify(message, level)
end

-- Progress notification with optional spinner
local progress_handles = {}

function M.progress_start(id, title, message)
	vim.validate({
		id = { id, "string" },
		title = { title, "string" },
		message = { message, "string", true },
	})
	if not config.show_progress then
		return
	end

	-- Check if we have a progress extension (like fidget.nvim)
	local has_progress = pcall(require, "fidget")

	if has_progress then
		local fidget = require("fidget")
		progress_handles[id] = fidget.progress.handle.create({
			title = title,
			message = message,
			percentage = 0,
		})
	else
		-- Fallback to simple notification
		M.notify(title .. ": " .. message, vim.log.levels.INFO, { progress = true })
	end
end

-- Update an in-progress fidget/notify progress (UNWIRED: only progress_start and
-- progress_finish have callers today; kept for callers that want live progress.)
function M.progress_update(id, message, percentage)
	vim.validate({
		id = { id, "string" },
		message = { message, "string" },
		percentage = { percentage, "number" },
	})
	if not config.show_progress then
		return
	end

	local handle = progress_handles[id]
	if handle then
		handle:report({
			message = message,
			percentage = percentage,
		})
	end
end

function M.progress_finish(id, message)
	vim.validate({
		id = { id, "string" },
		message = { message, "string", true },
	})
	if not config.show_progress then
		return
	end

	local handle = progress_handles[id]
	if handle then
		handle:finish()
		progress_handles[id] = nil
	else
		-- Fallback notification
		if message then
			M.notify(message, vim.log.levels.INFO, { progress = true })
		end
	end
end

-- Context-aware notification helpers
-- notify_first_time is UNWIRED (notify_environment_ready hand-rolls the same
-- is_first_time/mark_initialized dance) — a consolidation candidate, not dead.
function M.notify_first_time(context, message, level)
	vim.validate({
		context = { context, "string" },
		message = { message, "string" },
		level = { level, "number", true },
	})
	if is_first_time(context) then
		M.notify(message, level, { first_time = true })
		mark_initialized(context)
	end
end

function M.notify_missing_packages(packages, language)
	vim.validate({
		packages = { packages, "table" },
		language = { language, "string" },
	})
	if #packages == 0 then
		return
	end

	local message
	if #packages == 1 then
		message = string.format("[%s] Missing package: %s", language, packages[1])
	else
		message = string.format("[%s] Missing %d packages: %s", language, #packages, table.concat(packages, ", "))
	end

	-- Hint via the user COMMAND, not a keymap: <leader>pi is the default
	-- mapping but disappears under skip_keymaps/remaps; :PyworksSync is
	-- the stable interface.
	message = message .. "\nRun :PyworksSync to install"

	M.notify(message, vim.log.levels.WARN, { action_required = true })
end

function M.notify_environment_ready(language)
	vim.validate({ language = { language, "string" } })
	local context = language .. "_env"
	if is_first_time(context) then
		M.notify(
			string.format("%s environment ready", language:gsub("^%l", string.upper)),
			vim.log.levels.INFO,
			{ first_time = true }
		)
		mark_initialized(context)
	end
end

function M.notify_package_installed(package, language)
	vim.validate({
		package = { package, "string" },
		language = { language, "string" },
	})
	M.notify(string.format("[%s] Installed: %s", language, package), vim.log.levels.INFO, { progress = true })
end

function M.notify_error(message)
	vim.validate({ message = { message, "string" } })
	M.notify(message, vim.log.levels.ERROR, { error = true })
end

-- Configure the notification system
function M.configure(opts)
	vim.validate({ opts = { opts, "table", true } })
	config = vim.tbl_deep_extend("force", config, opts or {})
end

-- Get current configuration
function M.get_config()
	vim.validate({})
	return config
end

-- Clear notification history
function M.clear_history()
	vim.validate({})
	notification_history = {}
end

-- Debug helpers
function M.set_debug(enabled)
	vim.validate({ enabled = { enabled, "boolean" } })
	config.debug_mode = enabled
end

-- Unified debug predicate (config.debug_mode OR vim.g.pyworks_debug). Library
-- code uses this instead of reading vim.g.pyworks_debug directly.
function M.is_debug()
	vim.validate({})
	return is_debug()
end

-- Debug-only notification. No-ops unless the debug switch is on; does not touch
-- the dedup history (debug lines are intentionally every-occurrence).
function M.debug(message)
	vim.validate({ message = { message, "string" } })
	if not is_debug() then
		return
	end
	vim.notify("[Pyworks] " .. message, vim.log.levels.DEBUG)
end

function M.get_history()
	vim.validate({})
	return notification_history
end

return M
