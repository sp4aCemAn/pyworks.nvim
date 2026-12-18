describe("plugin/pyworks", function()
	local plugin_path = vim.fn.fnamemodify(vim.fn.getcwd(), ":p")

	before_each(function()
		vim.g.loaded_pyworks = nil
		vim.cmd("source " .. vim.fn.fnameescape(plugin_path .. "plugin/pyworks.lua"))
	end)

	describe("FileType autocmd", function()
		it("should set pyworks_filetype_setup_done after first run", function()
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. "/test.py")
			vim.api.nvim_set_current_buf(bufnr)

			vim.bo[bufnr].filetype = "python"
			vim.api.nvim_exec_autocmds("FileType", { buffer = bufnr })

			local done = vim.b[bufnr].pyworks_filetype_setup_done
			assert.is_true(done)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("should not re-run setup if already done", function()
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. "/test.py")
			vim.api.nvim_set_current_buf(bufnr)

			vim.b[bufnr].pyworks_filetype_setup_done = true

			local ok = pcall(vim.api.nvim_exec_autocmds, "FileType", { buffer = bufnr })
			assert.is_true(ok)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)
	end)

	describe("LspAttach autocmd", function()
		it("should be registered in the Pyworks group", function()
			local found = vim.api.nvim_get_autocmds({ event = "LspAttach", group = "Pyworks" })
			assert.is_true(#found > 0, "plugin/pyworks.lua must register an LspAttach autocmd")
		end)

		it("should be a safe no-op for unknown client ids", function()
			assert.has_no.errors(function()
				vim.api.nvim_exec_autocmds("LspAttach", {
					buffer = vim.api.nvim_get_current_buf(),
					data = { client_id = 999999 },
				})
			end)
		end)

		it("should detach the client when a notebook buffer attaches in detach mode", function()
			package.loaded["pyworks"] = {
				get_config = function()
					return { notebooks = { lsp = "detach" } }
				end,
			}
			package.loaded["pyworks.notebook.lsp"] = nil

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, vim.fn.tempname() .. ".ipynb")

			local detached = {}
			local fake_client = {
				id = 99,
				detach_buffer = function(_, b)
					table.insert(detached, b)
				end,
			}
			local orig_get = vim.lsp.get_client_by_id
			vim.lsp.get_client_by_id = function(id)
				if id == 99 then
					return fake_client
				end
				return orig_get(id)
			end

			vim.api.nvim_exec_autocmds("LspAttach", { buffer = bufnr, data = { client_id = 99 } })

			vim.lsp.get_client_by_id = orig_get
			package.loaded["pyworks"] = nil
			package.loaded["pyworks.notebook.lsp"] = nil

			assert.same({ bufnr }, detached)
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)
	end)

	describe("PyworksReloadNotebook unsaved-edit guard", function()
		local guard

		before_each(function()
			guard = require("pyworks.core.recursion_guard")
			guard.force_reset()
			vim.g.loaded_pyworks = nil
			vim.cmd("source " .. vim.fn.fnameescape(plugin_path .. "plugin/pyworks.lua"))
		end)

		it("refuses without bang and leaves the modified buffer untouched", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local nb_path = dir .. "/nb.ipynb"
			vim.fn.writefile({ '{"nbformat": 4, "cells": []}' }, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved edit sentinel" })
			vim.bo[bufnr].modified = true
			vim.api.nvim_set_current_buf(bufnr)

			local ok = pcall(vim.cmd, "PyworksReloadNotebook")
			assert.is_true(ok)

			assert.equals("unsaved edit sentinel", vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1])
			assert.is_true(vim.bo[bufnr].modified)

			guard.force_reset()
			vim.api.nvim_buf_delete(bufnr, { force = true })
			vim.fn.delete(dir, "rf")
		end)

		it("with bang, opts.force reaches the guard (no unsaved-edit refusal) and reloads from disk", function()
			-- Regression: `ev.bang` is a boolean for Lua command callbacks, but
			-- the handler compared it to the string "!", so :PyworksReloadNotebook!
			-- silently behaved like the un-banged variant and refused to discard
			-- edits. With the fix, the bang must force the reload.
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local nb_path = dir .. "/nb.ipynb"
			vim.fn.writefile({ '{"nbformat": 4, "cells": []}' }, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved edit sentinel" })
			vim.bo[bufnr].modified = true
			vim.api.nvim_set_current_buf(bufnr)

			local warned = false
			local orig_notify = vim.notify
			vim.notify = function(msg, level)
				if type(msg) == "string" and msg:match("unsaved edits") then
					warned = true
				end
			end
			local ok = pcall(vim.cmd, "PyworksReloadNotebook!")
			vim.notify = orig_notify

			assert.is_true(ok)
			-- The force path must NOT hit the unsaved-edit refusal warning...
			assert.is_false(warned)
			-- ...and the buffer was re-read from disk (sentinel gone).
			local first = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or ""
			assert.is_true(first:match("^%s*{") ~= nil)

			guard.force_reset()
			vim.api.nvim_buf_delete(bufnr, { force = true })
			vim.fn.delete(dir, "rf")
		end)
	end)

	-- Shared stub/cleanup helpers for the loader-gap tests below.
	local function new_env()
		local env = { saved = {}, keys = {}, bufs = {}, dirs = {} }
		env.orig_defer = vim.defer_fn
		env.orig_cmd = vim.cmd
		env.orig_notify = vim.notify
		function env.install(name, mod)
			table.insert(env.keys, name)
			env.saved[name] = package.loaded[name]
			package.loaded[name] = mod
		end
		function env.track_buf(bufnr)
			table.insert(env.bufs, bufnr)
			return bufnr
		end
		function env.new_path(filename)
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			table.insert(env.dirs, dir)
			return dir .. "/" .. filename
		end
		function env.cleanup()
			vim.defer_fn = env.orig_defer
			vim.cmd = env.orig_cmd
			vim.notify = env.orig_notify
			for _, key in ipairs(env.keys) do
				package.loaded[key] = env.saved[key]
			end
			for _, bufnr in ipairs(env.bufs) do
				if vim.api.nvim_buf_is_valid(bufnr) then
					pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
				end
			end
			for _, dir in ipairs(env.dirs) do
				vim.fn.delete(dir, "rf")
			end
		end
		function env.immediate_defer()
			vim.defer_fn = function(fn)
				fn()
			end
		end
		function env.capture_notify()
			local msgs = {}
			vim.notify = function(msg)
				table.insert(msgs, tostring(msg))
			end
			return msgs
		end
		return env
	end

	describe("FileType skip_keymaps", function()
		local env

		before_each(function()
			env = new_env()
			env.immediate_defer()
		end)

		after_each(function()
			env.cleanup()
		end)

		it("skips only keymaps and still sets up UI + notebook handling", function()
			local keymap_calls, ui_calls = 0, 0
			local detector_paths = {}
			env.install("pyworks", {
				get_config = function()
					return { skip_keymaps = true }
				end,
			})
			env.install("pyworks.keymaps", {
				setup_buffer_keymaps = function()
					keymap_calls = keymap_calls + 1
				end,
				setup_molten_keymaps = function()
					keymap_calls = keymap_calls + 2
				end,
			})
			env.install("pyworks.ui", {
				setup_buffer = function()
					ui_calls = ui_calls + 1
				end,
			})
			env.install("pyworks.core.detector", {
				handle_python_notebook = function(path)
					table.insert(detector_paths, path)
				end,
			})

			local nb_path = env.new_path("nb.ipynb")
			local bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(1)" })
			vim.bo[bufnr].filetype = "python"
			vim.api.nvim_exec_autocmds("FileType", { buffer = bufnr })

			assert.equals(0, keymap_calls, "keymaps must be skipped")
			assert.equals(1, ui_calls, "UI setup must still run")
			assert.equals(1, #detector_paths, "notebook handler must still run")
			assert.equals(vim.fn.resolve(vim.api.nvim_buf_get_name(bufnr)), vim.fn.resolve(detector_paths[1]))
			assert.is_true(vim.b[bufnr].pyworks_filetype_setup_done)
		end)

		it("still emits jupytext-missing notices for JSON notebooks when keymaps are skipped", function()
			local keymap_calls, ui_calls, detector_calls = 0, 0, 0
			env.install("pyworks", {
				get_config = function()
					return { skip_keymaps = true }
				end,
			})
			env.install("pyworks.keymaps", {
				setup_buffer_keymaps = function()
					keymap_calls = keymap_calls + 1
				end,
				setup_molten_keymaps = function()
					keymap_calls = keymap_calls + 1
				end,
			})
			env.install("pyworks.ui", {
				setup_buffer = function()
					ui_calls = ui_calls + 1
				end,
			})
			env.install("pyworks.core.detector", {
				handle_python_notebook = function()
					detector_calls = detector_calls + 1
				end,
			})
			env.install("pyworks.utils", {
				get_project_paths = function()
					return "/tmp/proj", "/tmp/proj/.venv"
				end,
				detect_project_type = function()
					return "Python"
				end,
			})
			local msgs = env.capture_notify()

			local nb_path = env.new_path("raw.ipynb")
			local bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": []}' })
			vim.bo[bufnr].filetype = "python"
			vim.api.nvim_exec_autocmds("FileType", { buffer = bufnr })

			assert.equals(0, keymap_calls)
			assert.equals(1, ui_calls)
			assert.equals(0, detector_calls, "JSON fallback must not call handle_python_notebook")
			local saw_missing, saw_hint = false, false
			for _, msg in ipairs(msgs) do
				if msg:match("not converted: jupytext missing") then
					saw_missing = true
				end
				if msg:match("PyworksSetup") then
					saw_hint = true
				end
			end
			assert.is_true(saw_missing)
			assert.is_true(saw_hint)
		end)
	end)

	describe("BufWinEnter re-queue", function()
		local env

		before_each(function()
			env = new_env()
		end)

		after_each(function()
			env.cleanup()
			require("pyworks.core.recursion_guard").force_reset()
		end)

		local function install_guard(is_reloading)
			local gstate = { can_reload = 0, begun = 0, released = 0 }
			env.install("pyworks.core.recursion_guard", {
				is_reloading = is_reloading,
				can_reload = function()
					gstate.can_reload = gstate.can_reload + 1
					return true
				end,
				begin_reload = function()
					gstate.begun = gstate.begun + 1
					return function()
						gstate.released = gstate.released + 1
					end
				end,
			})
			return gstate
		end

		it("re-queues while the guard is busy and reloads once it clears", function()
			local bufnr
			local calls = 0
			local processing_during_busy = {}
			local gstate = install_guard(function()
				calls = calls + 1
				if calls == 1 then
					return false -- top-level BufWinEnter guard check
				end
				if calls == 2 or calls == 3 then
					table.insert(processing_during_busy, vim.b[bufnr].pyworks_notebook_processing)
					return true -- busy across two deferred attempts
				end
				return false
			end)
			env.immediate_defer()
			env.capture_notify()

			local configure_calls = 0
			env.install("pyworks.notebook.jupytext", {
				configure_notebook_handler = function()
					configure_calls = configure_calls + 1
				end,
			})
			local edit_calls = {}
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit") then
					table.insert(edit_calls, cmd)
					vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(1)" })
					return true
				end
				return env.orig_cmd(cmd, ...)
			end

			local nb_path = env.new_path("requeue.ipynb")
			vim.fn.writefile({ '{"cells": [], "nbformat": 4}' }, nb_path)
			bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, "/tmp/pyworks_requeue_scratch_" .. vim.uv.hrtime())
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": [], "nbformat": 4}' })
			vim.bo[bufnr].modified = false
			vim.api.nvim_set_current_buf(bufnr)
			vim.api.nvim_buf_set_name(bufnr, nb_path)

			vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = bufnr })

			assert.equals(4, calls, "should re-check after each busy attempt and reload")
			assert.same({ true, true }, processing_during_busy, "processing flag must survive retries")
			assert.equals(1, configure_calls)
			assert.equals(1, #edit_calls)
			assert.equals(1, gstate.begun)
			assert.equals(1, gstate.released)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_processing)
			assert.equals("# %%", vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1])
		end)

		it("warns only after max retry attempts when the guard stays busy", function()
			local msgs = env.capture_notify()
			local calls = 0
			local guard_state = install_guard(function()
				calls = calls + 1
				if calls == 1 then
					return false -- top-level check
				end
				return true
			end)
			env.immediate_defer()
			local edit_calls = 0
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit") then
					edit_calls = edit_calls + 1
					return true
				end
				return env.orig_cmd(cmd, ...)
			end

			local nb_path = env.new_path("stuck.ipynb")
			vim.fn.writefile({ '{"cells": [], "nbformat": 4}' }, nb_path)
			local bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, "/tmp/pyworks_stuck_scratch_" .. vim.uv.hrtime())
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": [], "nbformat": 4}' })
			vim.bo[bufnr].modified = false
			vim.api.nvim_set_current_buf(bufnr)
			vim.api.nvim_buf_set_name(bufnr, nb_path)

			vim.api.nvim_exec_autocmds("BufWinEnter", { buffer = bufnr })

			assert.equals(6, calls, "1 top-level check + bounded retry attempts")
			assert.equals(0, edit_calls)
			assert.equals(0, guard_state.begun)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_processing)
			local saw_warn = false
			for _, msg in ipairs(msgs) do
				if msg:match("still busy") and msg:match("PyworksReloadNotebook") then
					saw_warn = true
				end
			end
			assert.is_true(saw_warn, "actionable warning must be emitted after max attempts")
		end)

		it("stops retrying cleanly if the buffer becomes invalid", function()
			local calls = 0
			local notify_msgs = env.capture_notify()
			install_guard(function()
				calls = calls + 1
				if calls == 1 then
					return false
				end
				return true
			end)
			env.immediate_defer()
			vim.cmd = function(cmd, ...)
				return env.orig_cmd(cmd, ...)
			end

			local nb_path = env.new_path("gone.ipynb")
			vim.fn.writefile({ '{"cells": [], "nbformat": 4}' }, nb_path)
			local bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, "/tmp/pyworks_gone_scratch_" .. vim.uv.hrtime())
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": [], "nbformat": 4}' })
			vim.bo[bufnr].modified = false
			vim.api.nvim_buf_set_name(bufnr, nb_path)

			-- Delete the buffer during retry: the next attempt must not error.
			local orig_defer = vim.defer_fn
			local defer_count = 0
			vim.defer_fn = function(fn)
				defer_count = defer_count + 1
				if defer_count == 2 and vim.api.nvim_buf_is_valid(bufnr) then
					vim.api.nvim_buf_delete(bufnr, { force = true })
				end
				fn()
			end

			local ok = pcall(vim.api.nvim_exec_autocmds, "BufWinEnter", { buffer = bufnr })
			vim.defer_fn = orig_defer
			assert.is_true(ok)
			assert.equals(0, #notify_msgs, "no busy warning should fire for a deleted buffer")
		end)
	end)

	describe("SessionLoadPost", function()
		local env

		before_each(function()
			env = new_env()
			require("pyworks.core.recursion_guard").force_reset()
		end)

		after_each(function()
			env.cleanup()
			require("pyworks.core.recursion_guard").force_reset()
		end)

		it("retries while guard is busy and restores the user's original buffer/window", function()
			local guard_calls = 0
			local gstate = { begun = 0, released = 0 }
			env.install("pyworks.core.recursion_guard", {
				is_reloading = function()
					guard_calls = guard_calls + 1
					return guard_calls == 1 -- busy on first attempt, clear on retry
				end,
				can_reload = function()
					return true
				end,
				begin_reload = function()
					gstate.begun = gstate.begun + 1
					return function()
						gstate.released = gstate.released + 1
					end
				end,
			})
			env.immediate_defer()
			env.capture_notify()

			local configure_calls = 0
			env.install("pyworks.notebook.jupytext", {
				configure_notebook_handler = function()
					configure_calls = configure_calls + 1
				end,
			})

			local nb_path = env.new_path("session.ipynb")
			vim.fn.writefile({ '{"cells": [], "nbformat": 4}' }, nb_path)

			-- Origin buffer/window is a plain scratch buffer that must stay current.
			local origin = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(origin, "/tmp/pyworks_origin_" .. vim.uv.hrtime())
			vim.api.nvim_buf_set_lines(origin, 0, -1, false, { "origin" })
			vim.api.nvim_set_current_buf(origin)
			local origin_win = vim.api.nvim_get_current_win()

			-- Create notebook buffer under a non-.ipynb name first so renaming
			-- doesn't immediately trigger BufWinEnter.
			local nb_buf = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(nb_buf, "/tmp/pyworks_scratch_" .. vim.uv.hrtime())
			vim.api.nvim_buf_set_lines(nb_buf, 0, -1, false, { '{"cells": [], "nbformat": 4}' })
			vim.api.nvim_buf_set_name(nb_buf, nb_path)

			local edit_calls = 0
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit") then
					edit_calls = edit_calls + 1
					vim.api.nvim_buf_set_lines(nb_buf, 0, -1, false, { "# %%", "print(1)" })
					return true
				end
				return env.orig_cmd(cmd, ...)
			end

			vim.api.nvim_exec_autocmds("SessionLoadPost", {})

			assert.is_true(guard_calls >= 2, "must retry when guard is busy")
			assert.equals(1, edit_calls, "notebook should be reloaded after guard clears")
			assert.equals(1, configure_calls)
			assert.equals(1, gstate.begun)
			assert.equals(1, gstate.released)
			assert.equals("# %%", vim.api.nvim_buf_get_lines(nb_buf, 0, 1, false)[1])
			assert.equals(origin, vim.api.nvim_get_current_buf(), "must restore original buffer")
			assert.equals(origin_win, vim.api.nvim_get_current_win(), "must restore original window")
		end)
	end)

	describe("reload_notebook_buffer error handling", function()
		local env

		before_each(function()
			env = new_env()
			require("pyworks.core.recursion_guard").force_reset()
			require("pyworks.core.notifications").clear_history()
		end)

		after_each(function()
			env.cleanup()
			require("pyworks.core.recursion_guard").force_reset()
		end)

		local function make_notebook_buffer()
			local nb_path = env.new_path("reload.ipynb")
			vim.fn.writefile({ '{"cells": [], "nbformat": 4}' }, nb_path)
			local bufnr = env.track_buf(vim.api.nvim_create_buf(false, true))
			vim.api.nvim_buf_set_name(bufnr, "/tmp/pyworks_reload_scratch_" .. vim.uv.hrtime())
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '{"cells": [], "nbformat": 4}' })
			vim.bo[bufnr].modified = false
			vim.api.nvim_set_current_buf(bufnr)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			return bufnr, nb_path
		end

		local function install_jupytext_stub()
			env.install("pyworks.notebook.jupytext", {
				configure_notebook_handler = function() end,
			})
		end

		it("notifies the inner :edit error and releases the guard", function()
			local bufnr = make_notebook_buffer()
			install_jupytext_stub()
			local msgs = env.capture_notify()
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit ") then
					error("simulated edit failure")
				end
				return env.orig_cmd(cmd, ...)
			end

			env.orig_cmd("PyworksReloadNotebook")

			local saw_err = false
			for _, msg in ipairs(msgs) do
				if msg:match("Failed to reload notebook") and msg:match("simulated edit failure") then
					saw_err = true
				end
			end
			assert.is_true(saw_err)
			local guard = require("pyworks.core.recursion_guard")
			assert.is_false(guard.is_reloading())
			assert.equals(0, guard.get_state().recursion_depth)
			assert.equals(bufnr, vim.api.nvim_get_current_buf())
		end)

		it("notifies the inner edit! retry error and releases the guard", function()
			local bufnr = make_notebook_buffer()
			install_jupytext_stub()
			local msgs = env.capture_notify()
			local edits = 0
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit ") then
					edits = edits + 1
					return true -- leave JSON
				end
				if cmd == "edit!" then
					edits = edits + 1
					error("simulated retry failure")
				end
				return env.orig_cmd(cmd, ...)
			end

			env.orig_cmd("PyworksReloadNotebook")

			assert.equals(2, edits)
			local saw_err = false
			for _, msg in ipairs(msgs) do
				if msg:match("Failed to reload notebook") and msg:match("simulated retry failure") then
					saw_err = true
				end
			end
			assert.is_true(saw_err)
			local guard = require("pyworks.core.recursion_guard")
			assert.is_false(guard.is_reloading())
			assert.equals(0, guard.get_state().recursion_depth)
			assert.equals(bufnr, vim.api.nvim_get_current_buf())
		end)

		it("reports failure when the buffer is still JSON after the retry", function()
			local bufnr = make_notebook_buffer()
			install_jupytext_stub()
			local msgs = env.capture_notify()
			local edits = 0
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit") then
					edits = edits + 1
					return true -- never converts; buffer stays JSON
				end
				return env.orig_cmd(cmd, ...)
			end

			env.orig_cmd("PyworksReloadNotebook")

			assert.equals(2, edits, "must attempt :edit then edit! retry")
			local saw_err = false
			for _, msg in ipairs(msgs) do
				if msg:match("still showing as JSON") then
					saw_err = true
				end
			end
			assert.is_true(saw_err)
			local guard = require("pyworks.core.recursion_guard")
			assert.is_false(guard.is_reloading())
			assert.equals(0, guard.get_state().recursion_depth)
			assert.equals(bufnr, vim.api.nvim_get_current_buf())
		end)

		it("succeeds and reports no error when conversion works", function()
			local bufnr = make_notebook_buffer()
			install_jupytext_stub()
			local msgs = env.capture_notify()
			vim.cmd = function(cmd, ...)
				if cmd:match("^edit") then
					vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(1)" })
					return true
				end
				return env.orig_cmd(cmd, ...)
			end

			env.orig_cmd("PyworksReloadNotebook")

			local saw_err = false
			for _, msg in ipairs(msgs) do
				if msg:match("Reload error") or msg:match("%[pyworks%]") then
					saw_err = true
				end
			end
			assert.is_false(saw_err)
			assert.equals("# %%", vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1])
			local guard = require("pyworks.core.recursion_guard")
			assert.is_false(guard.is_reloading())
			assert.equals(0, guard.get_state().recursion_depth)
		end)
	end)
end)
