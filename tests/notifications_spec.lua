describe("notifications level-aware dedup", function()
	local notifications
	local shown
	local original_notify
	local original_xdg
	local temp_root

	before_each(function()
		original_notify = vim.notify
		original_xdg = vim.env.XDG_DATA_HOME
		temp_root = vim.fn.tempname()
		vim.fn.mkdir(temp_root .. "/nvim", "p")
		vim.env.XDG_DATA_HOME = temp_root

		shown = {}
		vim.notify = function(message, level)
			table.insert(shown, { message = message, level = level })
		end

		package.loaded["pyworks.core.notifications"] = nil
		package.loaded["pyworks.core.state"] = nil
		local state = require("pyworks.core.state")
		state._reset()
		state.init()
		notifications = require("pyworks.core.notifications")
		notifications.configure({
			verbose_first_time = true,
			silent_when_ready = false,
			show_progress = true,
			debug_mode = false,
		})
		notifications.clear_history()
	end)

	after_each(function()
		if notifications then
			notifications.clear_history()
		end
		local state = package.loaded["pyworks.core.state"]
		if state and state._reset then
			state._reset()
		end
		package.loaded["pyworks.core.notifications"] = nil
		package.loaded["pyworks.core.state"] = nil
		vim.notify = original_notify
		if original_xdg == nil then
			vim.env.XDG_DATA_HOME = nil
		else
			vim.env.XDG_DATA_HOME = original_xdg
		end
		if temp_root then
			vim.fn.delete(temp_root, "rf")
		end
	end)

	it("shows a higher-severity repeat over an earlier WARN and upgrades history", function()
		notifications.notify("env issue", vim.log.levels.WARN)
		assert.are.equal(1, #shown)
		assert.are.equal(vim.log.levels.WARN, shown[1].level)

		notifications.notify("env issue", vim.log.levels.ERROR)
		assert.are.equal(2, #shown)
		assert.are.equal(vim.log.levels.ERROR, shown[2].level)

		local history = notifications.get_history()
		assert.are.equal(1, #history)
		assert.are.equal(vim.log.levels.ERROR, history[1].level)

		-- Upgraded entry suppresses equal and lower severities.
		notifications.notify("env issue", vim.log.levels.ERROR)
		notifications.notify("env issue", vim.log.levels.WARN)
		assert.are.equal(2, #shown)
	end)

	it("shows ERROR after an action_required WARN for the same message", function()
		notifications.notify("missing pkg", nil, { action_required = true })
		assert.are.equal(1, #shown)
		assert.are.equal(vim.log.levels.WARN, shown[1].level)

		notifications.notify("missing pkg", vim.log.levels.ERROR)
		assert.are.equal(2, #shown)
		assert.are.equal(vim.log.levels.ERROR, shown[2].level)
	end)

	it("suppresses same-level duplicates within the window", function()
		notifications.notify("dup warn", vim.log.levels.WARN)
		notifications.notify("dup warn", vim.log.levels.WARN)
		assert.are.equal(1, #shown)

		notifications.notify("dup err", vim.log.levels.ERROR)
		notifications.notify("dup err", vim.log.levels.ERROR)
		assert.are.equal(2, #shown)
	end)

	it("suppresses a lower-severity repeat after an ERROR", function()
		notifications.notify("err first", vim.log.levels.ERROR)
		notifications.notify("err first", vim.log.levels.WARN)
		assert.are.equal(1, #shown)
		local history = notifications.get_history()
		assert.are.equal(1, #history)
		assert.are.equal(vim.log.levels.ERROR, history[1].level)
	end)

	it("dedups repeated identical errors within the window without blanket force", function()
		notifications.notify_error("same failure")
		notifications.notify_error("same failure")
		assert.are.equal(1, #shown)
		assert.are.equal(vim.log.levels.ERROR, shown[1].level)
	end)

	it("force shows twice and bypasses history recording", function()
		notifications.notify("forced msg", vim.log.levels.INFO, { force = true })
		notifications.notify("forced msg", vim.log.levels.INFO, { force = true })
		assert.are.equal(2, #shown)
		assert.are.equal(0, #notifications.get_history())
	end)

	it("does not record undisplayed messages in history", function()
		notifications.configure({ silent_when_ready = true })
		notifications.notify("initially silent", vim.log.levels.INFO)
		assert.are.equal(0, #shown)
		assert.are.equal(0, #notifications.get_history())

		notifications.configure({ silent_when_ready = false })
		notifications.notify("initially silent", vim.log.levels.WARN)
		assert.are.equal(1, #shown)
	end)

	it("expires history entries after the TTL", function()
		notifications.notify("expiring msg", vim.log.levels.WARN)
		assert.are.equal(1, #shown)
		local history = notifications.get_history()
		assert.are.equal(1, #history)
		history[1].time = vim.uv.now() - 11000

		notifications.notify("expiring msg", vim.log.levels.WARN)
		assert.are.equal(2, #shown)
		assert.are.equal(1, #notifications.get_history())
	end)

	it("bounds history to MAX_HISTORY_SIZE", function()
		for i = 1, 105 do
			notifications.notify("msg-" .. i, vim.log.levels.WARN)
		end
		local history = notifications.get_history()
		assert.are.equal(105, #shown)
		assert.are.equal(100, #history)
		assert.are.equal("msg-6", history[1].message)
		assert.are.equal("msg-105", history[#history].message)
	end)
end)
