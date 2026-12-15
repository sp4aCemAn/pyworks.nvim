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
}

-- In-memory state storage
local state = {}

-- Persistent state file path
local state_file = vim.fn.stdpath("data") .. "/pyworks_state.json"

-- Debounce timer for saves
local save_timer = nil
local SAVE_DEBOUNCE_MS = 500

-- Load state from disk
local function load_persistent_state()
	local file = io.open(state_file, "r")
	if not file then
		return {}
	end

	local content = file:read("*all")
	file:close()

	local ok, data = pcall(vim.json.decode, content)
	if ok then
		return data
	end

	return {}
end

-- Save state to disk atomically (write to temp file, then rename)
local function save_persistent_state()
	-- Filter only persistent keys
	local persistent = {}
	for key, value in pairs(state) do
		if key:match("^persistent_") or key:match("^initialized_") then
			persistent[key] = value
		end
	end

	-- Encode to JSON
	local ok, json_content = pcall(vim.json.encode, persistent)
	if not ok then
		return false
	end

	-- Write to temp file first (atomic write pattern)
	local temp_file = state_file .. ".tmp"
	local file = io.open(temp_file, "w")
	if not file then
		return false
	end

	local write_ok = pcall(function()
		file:write(json_content)
		file:flush()
		file:close()
	end)

	if not write_ok then
		pcall(os.remove, temp_file)
		return false
	end

	-- Rename temp file to actual file (atomic on most filesystems)
	local rename_ok = os.rename(temp_file, state_file)
	if not rename_ok then
		pcall(os.remove, temp_file)
		return false
	end

	return true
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
			save_persistent_state()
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
	if key:match("^persistent_") or key:match("^initialized_") then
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
	if key:match("^persistent_") or key:match("^initialized_") then
		schedule_save()
	end
end

-- Track environment status
function M.set_env_status(language, status)
	set_state("env_" .. language, status)
	set_state("env_" .. language .. "_time", os.time())
end

-- Track package installation
function M.mark_package_installed(language, package)
	local key = "installed_" .. language
	local installed = state[key] or {}
	installed[package] = os.time()
	set_state(key, installed)
end

-- Track last check times
function M.set_last_check(check_type, language)
	set_state("last_check_" .. check_type .. "_" .. language, os.time())
end

function M.get_last_check(check_type, language)
	local key = "last_check_" .. check_type .. "_" .. language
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
function M._get_state_file()
	return state_file
end

function M._get_save_timer()
	return save_timer
end

function M._reset()
	state = {}
	if save_timer then
		close_timer(save_timer)
		save_timer = nil
	end
end

return M
