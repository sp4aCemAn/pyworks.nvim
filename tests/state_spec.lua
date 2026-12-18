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

describe("state persistence", function()
	local state
	local temp_root
	local state_file
	local original_xdg
	local original_schedule_wrap
	local original_notify
	local original_json_encode
	local scheduled_callbacks

	local function require_state()
		package.loaded["pyworks.core.state"] = nil
		return require("pyworks.core.state")
	end

	local function write_state_raw(content)
		local file = assert(io.open(state_file, "w"))
		file:write(content)
		file:close()
	end

	local function read_state_file()
		local file = assert(io.open(state_file, "r"))
		local content = file:read("*all")
		file:close()
		local ok, decoded = pcall(vim.json.decode, content)
		assert.is_true(ok)
		return decoded
	end

	local function new_instance()
		state = require_state()
		state._reset()
		state.init()
		state_file = state._get_state_file()
	end

	before_each(function()
		original_xdg = vim.env.XDG_DATA_HOME
		original_schedule_wrap = vim.schedule_wrap
		original_notify = vim.notify
		original_json_encode = vim.json.encode

		temp_root = vim.fn.tempname()
		vim.fn.mkdir(temp_root .. "/nvim", "p")
		vim.env.XDG_DATA_HOME = temp_root

		scheduled_callbacks = {}
		vim.schedule_wrap = function(fn)
			table.insert(scheduled_callbacks, fn)
			return function() end
		end

		package.loaded["pyworks.core.notifications"] = nil
		state = require_state()
		state._reset()
		state.init()
		state_file = state._get_state_file()
		assert.is_truthy(state_file:find(temp_root, 1, true) == 1)
		assert.is_truthy(state_file:find("pyworks_state.json$") ~= nil)
	end)

	after_each(function()
		if state then
			state._reset()
		end
		package.loaded["pyworks.core.state"] = nil
		package.loaded["pyworks.core.notifications"] = nil
		vim.schedule_wrap = original_schedule_wrap
		vim.notify = original_notify
		vim.json.encode = original_json_encode
		if original_xdg == nil then
			vim.env.XDG_DATA_HOME = nil
		else
			vim.env.XDG_DATA_HOME = original_xdg
		end
		if temp_root then
			vim.fn.delete(temp_root, "rf")
		end
	end)

	describe("key registry and persistence predicate", function()
		it("exposes the key registry including PERSISTENT without changing key strings", function()
			assert.are.equal("processing_", state.KEYS.PROCESSING)
			assert.are.equal("initialized_", state.KEYS.INITIALIZED)
			assert.are.equal("installing_essentials_", state.KEYS.INSTALLING_ESSENTIALS)
			assert.are.equal("missing_packages_", state.KEYS.MISSING_PACKAGES)
			assert.are.equal("env_", state.KEYS.ENV)
			assert.are.equal("installed_", state.KEYS.INSTALLED)
			assert.are.equal("last_check_", state.KEYS.LAST_CHECK)
			assert.are.equal("persistent_", state.KEYS.PERSISTENT)
		end)

		it("matches only persistent_ and initialized_ prefixes", function()
			assert.is_true(state._is_persistent_key("persistent_foo"))
			assert.is_true(state._is_persistent_key("initialized_foo"))
			assert.is_true(state._is_persistent_key(state.KEYS.PERSISTENT .. "x"))
			assert.is_true(state._is_persistent_key(state.KEYS.INITIALIZED .. "x"))
			assert.is_false(state._is_persistent_key("processing_x"))
			assert.is_false(state._is_persistent_key("installing_essentials_python"))
			assert.is_false(state._is_persistent_key("missing_packages_python"))
			assert.is_false(state._is_persistent_key("env_python"))
			assert.is_false(state._is_persistent_key("installed_python"))
			assert.is_false(state._is_persistent_key("last_check_imports_python"))
			assert.is_false(state._is_persistent_key("session_start"))
			assert.is_false(state._is_persistent_key(nil))
			assert.is_false(state._is_persistent_key(42))
		end)

		it("uses M.KEYS prefixes in helpers without changing key strings", function()
			state.set_env_status("python", "venv_created")
			assert.are.equal("venv_created", state.get("env_python"))
			assert.is_number(state.get("env_python_time"))

			state.mark_package_installed("python", "numpy")
			local installed = state.get("installed_python")
			assert.is_table(installed)
			assert.is_number(installed.numpy)

			state.set_last_check("imports", "python")
			assert.is_number(state.get("last_check_imports_python"))
			assert.are.equal(state.get("last_check_imports_python"), state.get_last_check("imports", "python"))
		end)
	end)

	describe("atomic persistence", function()
		it("writes persistent state atomically and removes the temp file", function()
			state.set("persistent_alpha", "value")
			state.set("initialized_flag", true)

			assert.is_true(state._flush_save())
			local decoded = read_state_file()
			assert.are.equal("value", decoded.persistent_alpha)
			assert.is_true(decoded.initialized_flag)
			assert.are.equal(0, vim.fn.filereadable(state_file .. ".tmp"))
		end)

		it("persists only persistent_ and initialized_ keys", function()
			state.set("persistent_keep", "yes")
			state.set("initialized_keep", true)
			state.set("processing_file", true)
			state.set("installing_essentials_python", true)
			state.set("missing_packages_python", { "numpy" })
			state.set("env_python", "done")
			state.set("installed_python", { numpy = 1 })
			state.set("last_check_imports_python", 123)
			state.set("session_start", 99)

			assert.is_true(state._flush_save())
			local decoded = read_state_file()
			assert.are.equal("yes", decoded.persistent_keep)
			assert.is_true(decoded.initialized_keep)
			local count = 0
			for _ in pairs(decoded) do
				count = count + 1
			end
			assert.are.equal(2, count)
		end)

		it("coalesces rapid persistent writes into the latest debounce timer", function()
			state.set("persistent_counter", 1)
			local timer1 = state._get_save_timer()
			assert.is_not_nil(timer1)

			state.set("persistent_counter", 2)
			local timer2 = state._get_save_timer()
			assert.is_not_nil(timer2)
			assert.are_not.equal(timer1, timer2)

			state.set("persistent_counter", 3)
			local timer3 = state._get_save_timer()
			assert.is_not_nil(timer3)
			assert.are_not.equal(timer2, timer3)

			assert.are.equal(3, #scheduled_callbacks)
			assert.is_true(timer1:is_closing())
			assert.is_true(timer2:is_closing())
			assert.is_false(timer3:is_closing())

			-- Only the latest timer's callback performs the save.
			scheduled_callbacks[#scheduled_callbacks]()
			assert.is_nil(state._get_save_timer())
			assert.are.equal(3, read_state_file().persistent_counter)
			assert.are.equal(0, vim.fn.filereadable(state_file .. ".tmp"))
		end)

		it("stale scheduled callback does not cancel a newer timer's save", function()
			state.set("persistent_value", "first")
			local old_timer = state._get_save_timer()
			local old_callback = scheduled_callbacks[#scheduled_callbacks]
			assert.is_not_nil(old_timer)

			state.set("persistent_value", "second")
			local new_timer = state._get_save_timer()
			local new_callback = scheduled_callbacks[#scheduled_callbacks]
			assert.is_not_nil(new_timer)
			assert.are_not.equal(old_timer, new_timer)

			-- The old timer already fired and queued its callback before the
			-- newer schedule_save replaced the module timer. Running the stale
			-- callback must not clear/close the newer timer.
			old_callback()
			assert.are.equal(new_timer, state._get_save_timer())
			assert.is_true(old_timer:is_closing())
			assert.is_false(new_timer:is_closing())

			-- Remove the file written by the stale callback so the newer
			-- timer's callback must deliver the save itself.
			os.remove(state_file)
			new_callback()
			assert.is_nil(state._get_save_timer())
			assert.is_true(new_timer:is_closing())
			assert.are.equal("second", read_state_file().persistent_value)
			assert.are.equal(0, vim.fn.filereadable(state_file .. ".tmp"))
		end)
	end)

	describe("load hardening", function()
		local invalid_roots = {
			{ name = "number", raw = "123" },
			{ name = "string", raw = '"hello"' },
			{ name = "boolean", raw = "true" },
			{ name = "null", raw = "null" },
			{ name = "array", raw = "[1,2]" },
			{ name = "empty array", raw = "[]" },
			{ name = "malformed", raw = "{not json" },
		}

		for _, case in ipairs(invalid_roots) do
			it("ignores non-object JSON root: " .. case.name, function()
				write_state_raw(case.raw)
				assert.has_no.errors(function()
					new_instance()
				end)
				assert.is_nil(state.get("persistent_anything"))
				state.set("persistent_after", "ok")
				assert.are.equal("ok", state.get("persistent_after"))
			end)
		end

		it("drops non-persistent disk keys instead of merging them into state", function()
			write_state_raw(vim.json.encode({
				persistent_ok = "yes",
				initialized_ok = true,
				processing_file = true,
				installing_essentials_python = true,
				missing_packages_python = { "numpy" },
				env_python = "ready",
				installed_python = { numpy = 1 },
				last_check_imports_python = 123,
				arbitrary_key = "nope",
			}))

			new_instance()
			assert.are.equal("yes", state.get("persistent_ok"))
			assert.is_true(state.get("initialized_ok"))
			for _, key in ipairs({
				"processing_file",
				"installing_essentials_python",
				"missing_packages_python",
				"env_python",
				"installed_python",
				"last_check_imports_python",
				"arbitrary_key",
			}) do
				assert.is_nil(state.get(key))
			end
		end)
	end)

	describe("serialization hardening", function()
		it("drops non-serializable values individually while valid entries persist", function()
			local cyclic = {}
			cyclic.self = cyclic
			local thread = coroutine.create(function() end)

			state.set("persistent_good", "kept")
			state.set("persistent_number", 42)
			state.set("persistent_fn", function() end)
			state.set("persistent_cyclic", cyclic)
			state.set("persistent_nan", 0 / 0)
			state.set("persistent_inf", math.huge)
			state.set("persistent_vimnil", vim.NIL)
			state.set("persistent_nested_bad", { ok = 1, fn = function() end })
			state.set("persistent_nested_nan", { 1, 0 / 0 })
			state.set("persistent_thread", thread)

			assert.is_true(state._flush_save())
			local decoded = read_state_file()
			assert.are.equal("kept", decoded.persistent_good)
			assert.are.equal(42, decoded.persistent_number)
			assert.is_nil(decoded.persistent_fn)
			assert.is_nil(decoded.persistent_cyclic)
			assert.is_nil(decoded.persistent_nan)
			assert.is_nil(decoded.persistent_inf)
			assert.is_nil(decoded.persistent_vimnil)
			assert.is_nil(decoded.persistent_nested_bad)
			assert.is_nil(decoded.persistent_nested_nan)
			assert.is_nil(decoded.persistent_thread)
			assert.are.equal(0, vim.fn.filereadable(state_file .. ".tmp"))

			new_instance()
			assert.are.equal("kept", state.get("persistent_good"))
			assert.are.equal(42, state.get("persistent_number"))
		end)
	end)

	describe("failure surfacing", function()
		it("notifies once on save failure and resets after a successful save", function()
			local notified = {}
			vim.notify = function(message, level)
				table.insert(notified, { message = message, level = level })
			end

			-- Make the destination a directory so the atomic rename fails.
			vim.fn.mkdir(state_file, "p")
			state.set("persistent_value", "x")
			scheduled_callbacks[#scheduled_callbacks]()

			assert.are.equal(1, #notified)
			assert.are.equal(vim.log.levels.ERROR, notified[1].level)
			assert.is_truthy(notified[1].message:find("Failed to save pyworks state", 1, true))
			assert.are.equal(0, vim.fn.filereadable(state_file .. ".tmp"))

			-- Repeated failures do not spam.
			state.set("persistent_value", "y")
			scheduled_callbacks[#scheduled_callbacks]()
			assert.are.equal(1, #notified)

			-- Recovering with a successful save resets the warning latch.
			vim.fn.delete(state_file, "rf")
			state.set("persistent_value", "z")
			scheduled_callbacks[#scheduled_callbacks]()
			assert.are.equal(1, #notified)
			assert.are.equal("z", read_state_file().persistent_value)

			-- A later failure warns again after the reset.
			vim.fn.delete(state_file, "rf")
			vim.fn.mkdir(state_file, "p")
			state.set("persistent_value", "w")
			scheduled_callbacks[#scheduled_callbacks]()
			assert.are.equal(2, #notified)
		end)

		it("notifies when JSON encoding fails", function()
			local notified = {}
			vim.notify = function(message, level)
				table.insert(notified, { message = message, level = level })
			end
			vim.json.encode = function()
				error("encode failed")
			end

			state.set("persistent_value", "x")
			assert.has_no.errors(function()
				scheduled_callbacks[#scheduled_callbacks]()
			end)
			assert.are.equal(1, #notified)
			assert.are.equal(vim.log.levels.ERROR, notified[1].level)
		end)
	end)

	describe("mark_package_installed shape guard", function()
		it("replaces non-table installed state with a table before recording", function()
			state.set("installed_python", "corrupt")
			assert.has_no.errors(function()
				state.mark_package_installed("python", "numpy")
			end)
			local installed = state.get("installed_python")
			assert.is_table(installed)
			assert.is_number(installed.numpy)

			state.set("installed_python", { existing = 1 })
			state.mark_package_installed("python", "pandas")
			installed = state.get("installed_python")
			assert.is_table(installed)
			assert.is_number(installed.pandas)
			assert.are.equal(1, installed.existing)
		end)
	end)
end)
