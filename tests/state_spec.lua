describe("state persistence", function()
	local state
	local temp_root
	local state_file
	local original_xdg
	local original_schedule_wrap
	local scheduled_callbacks

	local function require_state()
		package.loaded["pyworks.core.state"] = nil
		return require("pyworks.core.state")
	end

	local function read_state_file()
		local file = assert(io.open(state_file, "r"))
		local content = file:read("*all")
		file:close()
		local ok, decoded = pcall(vim.json.decode, content)
		assert.is_true(ok)
		return decoded
	end

	before_each(function()
		original_xdg = vim.env.XDG_DATA_HOME
		original_schedule_wrap = vim.schedule_wrap

		temp_root = vim.fn.tempname()
		vim.fn.mkdir(temp_root .. "/nvim", "p")
		vim.env.XDG_DATA_HOME = temp_root

		scheduled_callbacks = {}
		vim.schedule_wrap = function(fn)
			table.insert(scheduled_callbacks, fn)
			return function() end
		end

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
		vim.schedule_wrap = original_schedule_wrap
		if original_xdg == nil then
			vim.env.XDG_DATA_HOME = nil
		else
			vim.env.XDG_DATA_HOME = original_xdg
		end
		if temp_root then
			vim.fn.delete(temp_root, "rf")
		end
	end)

	describe("atomic persistence", function()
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
end)
