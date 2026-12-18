describe("commands/create", function()
	local create

	before_each(function()
		package.loaded["pyworks.commands.create"] = nil
		create = require("pyworks.commands.create")
	end)

	describe("generate_cell_id", function()
		it("should produce 100 unique IDs without collision", function()
			local ids = {}
			for _ = 1, 100 do
				local id = create.generate_cell_id()
				assert.is_not_nil(id)
				assert.equals(8, #id)
				assert.is_nil(ids[id], "Collision detected: " .. id)
				ids[id] = true
			end
		end)

		it("should produce 8-character alphanumeric IDs", function()
			local id = create.generate_cell_id()
			assert.is_truthy(id:match("^[a-z0-9]+$"))
			assert.equals(8, #id)
		end)
	end)

	describe("get_python_version", function()
		it("should return a version string matching X.Y.Z format", function()
			local version = create.get_python_version()
			assert.is_not_nil(version)
			assert.is_truthy(version:match("^%d+%.%d+%.%d+$"), "Expected X.Y.Z format, got: " .. version)
		end)

		it("should match system python3 version when available", function()
			if vim.fn.executable("python3") == 0 then
				pending("python3 not available")
				return
			end
			local version = create.get_python_version()
			local utils = require("pyworks.utils")
			local success, output, _ = utils.system_with_timeout({ "python3", "--version" }, 5000)
			if success then
				local system_version = output:match("Python (%d+%.%d+%.%d+)")
				if system_version then
					assert.equals(system_version, version)
				end
			end
		end)
	end)
end)

describe("commands/create notebook open guard", function()
	local STUB_KEYS = {
		"pyworks.commands.create",
		"pyworks.notebook.jupytext",
		"pyworks.ui",
		"pyworks.core.notifications",
		"pyworks.core.recursion_guard",
	}
	local saved
	local create
	local guard_state
	local cmds
	local notify_calls
	local edit_behavior
	local orig_cmd
	local orig_notify

	before_each(function()
		saved = {}
		for _, key in ipairs(STUB_KEYS) do
			saved[key] = package.loaded[key]
		end
		guard_state = { busy = false, active = false, begun = 0, released = 0 }
		cmds = {}
		notify_calls = {}
		edit_behavior = nil

		package.loaded["pyworks.notebook.jupytext"] = {
			is_jupytext_installed = function()
				return true
			end,
			configure_notebook_handler = function()
				table.insert(cmds, { cmd = "configure", guard_active = guard_state.active })
			end,
		}
		package.loaded["pyworks.ui"] = {
			enter_first_cell = function() end,
		}
		package.loaded["pyworks.core.notifications"] = {
			notify_error = function(msg)
				table.insert(notify_calls, msg)
			end,
		}
		package.loaded["pyworks.core.recursion_guard"] = {
			can_reload = function()
				return not guard_state.busy
			end,
			begin_reload = function()
				guard_state.begun = guard_state.begun + 1
				guard_state.active = true
				return function()
					guard_state.active = false
					guard_state.released = guard_state.released + 1
				end
			end,
			is_reloading = function()
				return guard_state.active
			end,
		}

		orig_cmd = vim.cmd
		orig_notify = vim.notify
		vim.cmd = function(cmd, ...)
			table.insert(cmds, { cmd = cmd, guard_active = guard_state.active })
			if edit_behavior then
				local handled = edit_behavior(cmd)
				if handled ~= nil then
					return handled
				end
			end
			return orig_cmd(cmd, ...)
		end
		vim.notify = function(msg)
			table.insert(notify_calls, msg)
		end

		package.loaded["pyworks.commands.create"] = nil
		create = require("pyworks.commands.create")
	end)

	after_each(function()
		vim.cmd = orig_cmd
		vim.notify = orig_notify
		for _, key in ipairs(STUB_KEYS) do
			package.loaded[key] = saved[key]
		end
	end)

	local function scratch_json_buffer()
		local bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(bufnr)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": []}' })
		return bufnr
	end

	it("holds the recursion guard active during edit and edit!, releasing after", function()
		local bufnr = scratch_json_buffer()
		edit_behavior = function(cmd)
			if cmd == "edit!" then
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(1)" })
				return true
			end
			if cmd:match("^edit ") then
				return true -- leave JSON so the retry path triggers
			end
		end

		local ok = create._open_and_verify_notebook("/tmp/fake.ipynb", "Python")
		assert.is_true(ok)

		local saw_edit, saw_retry, saw_configure = false, false, false
		for _, entry in ipairs(cmds) do
			if entry.cmd:match("^edit ") then
				saw_edit = true
				assert.is_true(entry.guard_active, "guard must be active during edit")
			elseif entry.cmd == "edit!" then
				saw_retry = true
				assert.is_true(entry.guard_active, "guard must be active during edit!")
			elseif entry.cmd == "configure" then
				saw_configure = true
				assert.is_true(entry.guard_active, "guard must be active during configure/retry")
			end
		end
		assert.is_true(saw_edit)
		assert.is_true(saw_retry)
		assert.is_true(saw_configure)
		assert.equals(1, guard_state.begun)
		assert.equals(1, guard_state.released)
		assert.is_false(guard_state.active)

		vim.api.nvim_buf_delete(bufnr, { force = true })
	end)

	it("releases the guard after an edit error", function()
		local bufnr = scratch_json_buffer()
		edit_behavior = function(cmd)
			if cmd:match("^edit ") then
				error("simulated edit failure")
			end
		end

		local ok = create._open_and_verify_notebook("/tmp/fake.ipynb", "Python")
		assert.is_true(ok)
		assert.equals(1, guard_state.begun)
		assert.equals(1, guard_state.released)
		assert.is_false(guard_state.active)
		local saw_notify = false
		for _, msg in ipairs(notify_calls) do
			if tostring(msg):match("failed to open") then
				saw_notify = true
			end
		end
		assert.is_true(saw_notify)

		vim.api.nvim_buf_delete(bufnr, { force = true })
	end)

	it("releases the guard and notifies after an edit! retry error", function()
		local bufnr = scratch_json_buffer()
		edit_behavior = function(cmd)
			if cmd:match("^edit ") then
				return true -- stays JSON
			end
			if cmd == "edit!" then
				error("simulated retry failure")
			end
		end

		local ok = create._open_and_verify_notebook("/tmp/fake.ipynb", "Python")
		assert.is_true(ok)
		assert.equals(1, guard_state.begun)
		assert.equals(1, guard_state.released)
		assert.is_false(guard_state.active)
		local saw_notify = false
		for _, msg in ipairs(notify_calls) do
			if tostring(msg):match("failed to reload") then
				saw_notify = true
			end
		end
		assert.is_true(saw_notify)

		vim.api.nvim_buf_delete(bufnr, { force = true })
	end)

	it("does not perform an unguarded edit when the guard is busy", function()
		local bufnr = scratch_json_buffer()
		guard_state.busy = true

		create._open_and_verify_notebook("/tmp/fake.ipynb", "Python")

		assert.equals(0, guard_state.begun)
		assert.equals(0, guard_state.released)
		for _, entry in ipairs(cmds) do
			assert.is_nil(entry.cmd:match("^edit"), "no edit may run while the guard is busy")
		end
		assert.is_true(#notify_calls > 0)

		vim.api.nvim_buf_delete(bufnr, { force = true })
	end)
end)
