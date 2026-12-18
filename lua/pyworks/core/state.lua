-- State management for pyworks.nvim
-- Manages plugin state and persists important data

local M = {}

-- State key constants (prefixes for dynamic keys)
M.KEYS = {
	PROCESSING = "processing_",
	INITIALIZED = "initialized_",
	INSTALLING_ESSENTIALS = "installing_essentials_",
	MISSING_PACKAGES = "missing_packages_",
	ENV = "env_",
	INSTALLED = "installed_",
	LAST_CHECK = "last_check_",
	PERSISTENT = "persistent_",
}

-- Prefixes persisted to disk (single source of truth for the predicate)
local PERSISTENT_PREFIXES = {
	M.KEYS.PERSISTENT,
	M.KEYS.INITIALIZED,
}

-- Centralized persistence-key predicate
local function is_persistent_key(key)
	if type(key) ~= "string" then
		return false
	end
	for _, prefix in ipairs(PERSISTENT_PREFIXES) do
		if key:sub(1, #prefix) == prefix then
			return true
		end
	end
	return false
end

-- In-memory state storage
local state = {}

-- Persistent state file path
local state_file = vim.fn.stdpath("data") .. "/pyworks_state.json"

-- Debounce timer for saves
local save_timer = nil
local SAVE_DEBOUNCE_MS = 500

-- Whether a save failure has already been surfaced (reset on success)
local save_failure_notified = false
local notifying_save_failure = false

local function is_finite_number(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

-- Check whether a value can be encoded as JSON without throwing (cycles
-- included). Shared table references are fine; only cycles are rejected.
local function is_json_serializable(value, seen)
	local value_type = type(value)
	if value_type == "nil" or value_type == "string" or value_type == "boolean" then
		return true
	end
	if value_type == "number" then
		return is_finite_number(value)
	end
	if value_type ~= "table" then
		return false
	end
	seen = seen or {}
	if seen[value] then
		return false
	end
	seen[value] = true
	for key, child in pairs(value) do
		if not is_finite_number(key) and type(key) ~= "string" then
			seen[value] = nil
			return false
		end
		if not is_json_serializable(child, seen) then
			seen[value] = nil
			return false
		end
	end
	seen[value] = nil
	return true
end

-- Load state from disk
local function load_persistent_state()
	local file = io.open(state_file, "r")
	if not file then
		return {}
	end

	local content = file:read("*all")
	file:close()
	if type(content) ~= "string" then
		return {}
	end

	-- Only JSON objects are valid roots; arrays, primitives (vim.json.decode
	-- SUCCEEDS on them) and malformed payloads cannot hold keyed state and
	-- would otherwise crash pairs() in M.init. Quarantine the bad file (so a
	-- later save can't silently clobber recoverable data) and start clean.
	local trimmed = content:match("^%s*(.-)%s*$")
	local ok, data = false, nil
	if trimmed and trimmed:sub(1, 1) == "{" then
		ok, data = pcall(vim.json.decode, content)
	end
	if ok and type(data) == "table" and data ~= vim.NIL then
		-- Drop non-string keys and non-persistent disk keys (e.g. processing_*,
		-- installing_essentials_*) instead of merging arbitrary keys into state.
		local sanitized = {}
		for key, value in pairs(data) do
			if type(key) == "string" and is_persistent_key(key) then
				sanitized[key] = value
			end
		end
		return sanitized
	end

	pcall(os.rename, state_file, state_file .. ".corrupt-" .. tostring(os.time()))
	return {}
end

-- Save state to disk atomically (write to temp file, then rename)
local function save_persistent_state()
	-- Filter only persistent keys with JSON-serializable values; drop
	-- invalid entries individually instead of failing the whole snapshot.
	local persistent = {}
	for key, value in pairs(state) do
		if type(key) == "string" and is_persistent_key(key) and is_json_serializable(value) then
			persistent[key] = value
		end
	end

	-- Encode to JSON
	local ok, json_content = pcall(vim.json.encode, persistent)
	if not ok or type(json_content) ~= "string" then
		return false
	end

	-- Unique temp name: two Neovim instances sharing stdpath("data") would
	-- otherwise clobber each other's .tmp and rename a half-written file.
	local temp_file = vim.fn.tempname() .. ".pyworks_state.tmp"
	local file = io.open(temp_file, "w")
	if not file then
		return false
	end

	-- io methods RETURN (nil, err) on failure rather than raising, so pcall
	-- alone cannot detect a disk-full/partial write. Check the returns and the
	-- byte count, or a truncated temp file gets renamed over the good state.
	local write_ok, write_err = file:write(json_content)
	local flush_ok = file:flush()
	file:close()

	if not write_ok or not flush_ok then
		pcall(os.remove, temp_file)
		return false
	end

	-- Rename temp file to actual file (atomic on most filesystems)
	local rename_ok = os.rename(temp_file, state_file)
	if not rename_ok then
		pcall(os.remove, temp_file)
		return false
	end

	save_failure_notified = false
	return true
end

-- Surface persistent-save failures once until a save succeeds. Lazy-require
-- notifications (state <-> notifications cycle) behind a recursion guard;
-- force ensures the error is displayed even in silent/ready modes.
local function notify_save_failure()
	if save_failure_notified or notifying_save_failure then
		return
	end
	save_failure_notified = true
	notifying_save_failure = true

	local message = string.format("Failed to save pyworks state to %s", state_file)
	local ok, notifications = pcall(require, "pyworks.core.notifications")
	if ok and type(notifications) == "table" and type(notifications.notify) == "function" then
		pcall(notifications.notify, message, vim.log.levels.ERROR, { force = true })
	else
		pcall(vim.notify, "[Pyworks] " .. message, vim.log.levels.ERROR)
	end

	notifying_save_failure = false
end

local function close_timer(timer)
	if timer and not timer:is_closing() then
		timer:stop()
		timer:close()
	end
end

-- Debounced save (coalesces multiple rapid saves into one)
local function schedule_save()
	if save_timer then
		close_timer(save_timer)
		save_timer = nil
	end

	local timer = vim.uv.new_timer()
	if not timer then
		return
	end
	save_timer = timer
	timer:start(
		SAVE_DEBOUNCE_MS,
		0,
		vim.schedule_wrap(function()
			local saved = save_persistent_state()
			if not saved then
				notify_save_failure()
			end
			-- Close only this timer handle; a newer timer may have superseded
			-- us while this callback was waiting in the schedule queue.
			close_timer(timer)
			if save_timer == timer then
				save_timer = nil
			end
		end)
	)
end

-- Initialize state from disk
function M.init()
	local persistent = load_persistent_state()
	for key, value in pairs(persistent) do
		state[key] = value
	end
end

-- Get state value
function M.get(key)
	vim.validate({ key = { key, "string" } })
	return state[key]
end

-- Central setter honoring the persistence contract: direct state writes
-- (including the convenience helpers below) must go through this so a key
-- that ever becomes persistent actually schedules its save.
local function set_state(key, value)
	state[key] = value

	-- Schedule debounced save if it's a persistent key
	if is_persistent_key(key) then
		schedule_save()
	end
end

-- Set state value
function M.set(key, value)
	vim.validate({ key = { key, "string" } })
	set_state(key, value)
end

-- Remove state value
function M.remove(key)
	vim.validate({ key = { key, "string" } })
	state[key] = nil
	if is_persistent_key(key) then
		schedule_save()
	end
end

-- Track environment status
function M.set_env_status(language, status)
	set_state(M.KEYS.ENV .. language, status)
	set_state(M.KEYS.ENV .. language .. "_time", os.time())
end

-- Track package installation
function M.mark_package_installed(language, package)
	local key = M.KEYS.INSTALLED .. language
	local installed = state[key]
	if type(installed) ~= "table" then
		installed = {}
	end
	installed[package] = os.time()
	set_state(key, installed)
end

-- Track last check times
function M.set_last_check(check_type, language)
	set_state(M.KEYS.LAST_CHECK .. check_type .. "_" .. language, os.time())
end

function M.get_last_check(check_type, language)
	local key = M.KEYS.LAST_CHECK .. check_type .. "_" .. language
	return state[key]
end

function M.should_check(check_type, language, interval)
	interval = interval or 300 -- 5 minutes default
	local last_check = M.get_last_check(check_type, language)
	if not last_check then
		return true
	end
	return os.time() - last_check > interval
end

-- Session tracking
function M.start_session()
	set_state("session_start", os.time())
	set_state("session_id", vim.fn.tempname())
end

function M.get_session_duration()
	if state.session_start then
		return os.time() - state.session_start
	end
	return 0
end

-- Test helpers (M._name convention)
M._is_persistent_key = is_persistent_key
M._is_json_serializable = is_json_serializable

function M._get_state_file()
	return state_file
end

function M._get_save_timer()
	return save_timer
end

function M._stop_save_timer()
	if save_timer then
		close_timer(save_timer)
		save_timer = nil
	end
end

function M._flush_save()
	if save_timer then
		close_timer(save_timer)
		save_timer = nil
	end
	return save_persistent_state()
end

function M._reset()
	state = {}
	if save_timer then
		close_timer(save_timer)
		save_timer = nil
	end
	save_failure_notified = false
	notifying_save_failure = false
end

return M
