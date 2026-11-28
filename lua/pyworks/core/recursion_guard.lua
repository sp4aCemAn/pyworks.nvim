-- Recursion guard for pyworks.nvim
-- Prevents infinite recursion when notebook reload operations trigger autocmds
-- that could cascade back into more reload operations.
--
-- The problem: BufWinEnter -> reload_notebook_buffer -> :edit -> BufReadCmd ->
-- BufEnter handlers -> Meanwhile: MoltenTick (100ms) ->
-- remote#define#request -> events loop back -> E132 maxfuncdepth error
--
-- Solution: global state tracking with debouncing and per-buffer locking

local M = {}

local notifications = require("pyworks.core.notifications")

-- Constants
local DEFAULT_DEBOUNCE_MS = 500
local DEFAULT_MAX_RECURSION_DEPTH = 3

-- State tracking for reload operations
local state = {
	reloading_buffers = {},
	global_reload_in_progress = false,
	last_reload_time = 0,
	recursion_depth = 0,
}

-- Configuration (can be overridden via M.configure())
local config = {
	debounce_ms = DEFAULT_DEBOUNCE_MS,
	max_recursion_depth = DEFAULT_MAX_RECURSION_DEPTH,
}

-- Clean up buffer state when buffers are deleted (prevents memory leaks)
local cleanup_augroup = vim.api.nvim_create_augroup("PyworksRecursionGuardCleanup", { clear = true })
vim.api.nvim_create_autocmd("BufDelete", {
	group = cleanup_augroup,
	callback = function(ev)
		state.reloading_buffers[ev.buf] = nil
	end,
	desc = "Pyworks: Clean up recursion guard state for deleted buffers",
})

-- Check if a reload operation is safe to execute
-- Returns true if safe, false if should be skipped
function M.can_reload(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })

	local now = vim.uv.now()

	-- Check global lock
	if state.global_reload_in_progress then
		if notifications.is_debug() then
			vim.notify(
				string.format("[recursion_guard] Blocked: global reload in progress (depth=%d)", state.recursion_depth),
				vim.log.levels.DEBUG
			)
		end
		return false
	end

	-- Check per-buffer lock
	if bufnr and state.reloading_buffers[bufnr] then
		if notifications.is_debug() then
			vim.notify(
				string.format("[recursion_guard] Blocked: buffer %d already reloading", bufnr),
				vim.log.levels.DEBUG
			)
		end
		return false
	end

	-- Check debounce
	if state.last_reload_time == 0 then
		return true
	end
	local elapsed = now - state.last_reload_time
	if elapsed < config.debounce_ms then
		if notifications.is_debug() then
			vim.notify(
				string.format("[recursion_guard] Blocked: debounce (%dms since last reload)", elapsed),
				vim.log.levels.DEBUG
			)
		end
		return false
	end

	-- Check recursion depth
	if state.recursion_depth >= config.max_recursion_depth then
		notifications.notify(
			string.format("Recursion limit reached (%d), aborting reload", state.recursion_depth),
			vim.log.levels.WARN,
			{ action_required = true }
		)
		return false
	end

	return true
end

-- Begin a reload operation (call before reload_notebook_buffer)
-- Returns a release function that MUST be called when done
function M.begin_reload(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })

	state.global_reload_in_progress = true
	state.last_reload_time = vim.uv.now()
	state.recursion_depth = state.recursion_depth + 1

	if bufnr then
		state.reloading_buffers[bufnr] = true
	end

	-- NOTE: no Molten tick-rate manipulation here. vim.g.molten_tick_rate is
	-- read ONCE by Molten at host _initialize and cached (MoltenUpdateOption
	-- cannot re-create the running timer), so this mechanism was a no-op for
	-- already-initialized Molten and permanently poisoned tick_rate when
	-- Molten initialized DURING a reload window. The is_reloading() checks in
	-- BufWinEnter/BufEnter handlers plus debounce + depth limits are the
	-- actual E132 protection.

	if notifications.is_debug() then
		vim.notify(
			string.format("[recursion_guard] Begin reload: bufnr=%s, depth=%d", tostring(bufnr), state.recursion_depth),
			vim.log.levels.DEBUG
		)
	end

	-- Return release function
	return function()
		M.end_reload(bufnr)
	end
end

-- End a reload operation (restores state)
function M.end_reload(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })

	state.recursion_depth = math.max(0, state.recursion_depth - 1)

	if bufnr then
		state.reloading_buffers[bufnr] = nil
	end

	-- Only release global lock when all reloads complete
	if state.recursion_depth == 0 then
		state.global_reload_in_progress = false
	end

	if notifications.is_debug() then
		vim.notify(
			string.format("[recursion_guard] End reload: bufnr=%s, depth=%d", tostring(bufnr), state.recursion_depth),
			vim.log.levels.DEBUG
		)
	end
end

-- Check if any reload is currently in progress (for use by other modules)
function M.is_reloading()
	return state.global_reload_in_progress
end

-- Check if a specific buffer is being reloaded
function M.is_buffer_reloading(bufnr)
	vim.validate({ bufnr = { bufnr, "number" } })
	return state.reloading_buffers[bufnr] == true
end

-- Force reset all state (emergency use only, e.g., after errors)
function M.force_reset()
	state.reloading_buffers = {}
	state.global_reload_in_progress = false
	state.recursion_depth = 0
	state.last_reload_time = 0

	if notifications.is_debug() then
		vim.notify("[recursion_guard] Force reset complete", vim.log.levels.DEBUG)
	end
end

-- Get current state for debugging
function M.get_state()
	return vim.deepcopy(state)
end

-- Configure the guard (optional)
function M.configure(opts)
	vim.validate({ opts = { opts, "table", true } })
	if opts then
		config = vim.tbl_deep_extend("force", config, opts)
	end
end

-- NOTE: the PyworksResetReloadGuard user command registers in setup()
-- (init.lua register_manual_commands), like every other command —
-- requiring this module must stay side-effect free (v0.4.1 doctrine).

return M
