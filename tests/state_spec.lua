-- Tests for pyworks.core.state persistence contract (atomic save + safe load)

describe("core/state persistence", function()
	local saved_xdg

	local function fresh_state_module()
		package.loaded["pyworks.core.state"] = nil
		return require("pyworks.core.state")
	end

	before_each(function()
		-- state_file is snapshotted from stdpath("data") at require time; pin
		-- XDG_DATA_HOME to a throwaway dir so tests never touch the real one.
		saved_xdg = vim.env.XDG_DATA_HOME
		vim.env.XDG_DATA_HOME = vim.fn.tempname()
		vim.fn.mkdir(vim.env.XDG_DATA_HOME, "p")
		vim.fn.mkdir(vim.env.XDG_DATA_HOME .. "/nvim", "p")
	end)

	after_each(function()
		package.loaded["pyworks.core.state"] = nil
		if saved_xdg ~= nil then
			vim.env.XDG_DATA_HOME = saved_xdg
		else
			vim.env.XDG_DATA_HOME = nil
		end
	end)

	it("round-trips persistent_/initialized_ keys and ignores session keys", function()
		local state = fresh_state_module()
		state.set("initialized_python", true)
		state.set("persistent_x", "kept")
		state.set("session_id", "ephemeral") -- NOT a persistent prefix
		state.set("env_python", "venv_created") -- NOT a persistent prefix

		-- Wait out the 500ms debounce so save_persistent_state runs.
		local deadline = vim.uv.now() + 3000
		while vim.uv.now() < deadline do
			vim.wait(50)
			if vim.fn.filereadable(vim.fn.stdpath("data") .. "/pyworks_state.json") == 1 then
				break
			end
		end

		-- Reload into a pristine module and re-init from disk.
		local reloaded = fresh_state_module()
		reloaded.init()
		assert.is_true(reloaded.get("initialized_python"))
		assert.equals("kept", reloaded.get("persistent_x"))
		-- session/env keys must NOT come back from disk
		assert.is_nil(reloaded.get("session_id"))
		assert.is_nil(reloaded.get("env_python"))
	end)

	it("does not crash on a non-table JSON payload", function()
		local state_file = vim.fn.stdpath("data") .. "/pyworks_state.json"
		vim.fn.writefile({ "123" }, state_file) -- decodes to a number

		local state = fresh_state_module()
		-- Used to crash in M.init() with pairs(123); now type-guarded.
		assert.has_no.errors(function()
			state.init()
		end)
		assert.is_nil(state.get("initialized_python"))
	end)

	it("quarantines an undecodable file instead of silently wiping it on next save", function()
		local state_file = vim.fn.stdpath("data") .. "/pyworks_state.json"
		vim.fn.writefile({ "this is not json {{{" }, state_file)

		local state = fresh_state_module()
		assert.has_no.errors(function()
			state.init()
		end)
		-- The corrupt original is moved aside (recoverable) rather than left
		-- in place to be overwritten by the next save.
		assert.equals(0, vim.fn.filereadable(state_file))
		local quarantined = vim.fn.glob(vim.fn.stdpath("data") .. "/pyworks_state.json.corrupt-*", false, true)
		assert.equals(1, #quarantined)
	end)

	it("produces valid JSON with only persistent keys", function()
		local state = fresh_state_module()
		state.set("initialized_pynvim", true)
		state.remove("initialized_pynvim") -- removal persists too

		local deadline = vim.uv.now() + 3000
		while vim.uv.now() < deadline do
			vim.wait(50)
			if vim.fn.filereadable(vim.fn.stdpath("data") .. "/pyworks_state.json") == 1 then
				break
			end
		end

		local raw = table.concat(vim.fn.readfile(vim.fn.stdpath("data") .. "/pyworks_state.json"), "")
		local ok, decoded = pcall(vim.json.decode, raw)
		assert.is_true(ok)
		assert.equals("table", type(decoded))
		assert.is_nil(decoded.initialized_pynvim)
		assert.is_nil(decoded.session_id)
	end)
end)
