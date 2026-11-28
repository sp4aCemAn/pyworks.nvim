-- Test suite for pyworks.core.detector module
-- Tests kernel detection, creation, and file handling

local detector = require("pyworks.core.detector")

describe("detector", function()
	-- Stub harness for the kernel chain: replaces utils.async_system_call
	-- so no real jupyter/ipykernel subprocess ever runs. Controlled by the
	-- `state` table per test.
	local function stub_kernel_chain(state)
		local utils = require("pyworks.utils")
		local orig_async = utils.async_system_call
		local calls = {}
		utils.async_system_call = function(cmd, callback, _opts)
			table.insert(calls, cmd)
			if cmd[1] == "jupyter" then
				callback(true, '{"kernelspecs":{}}')
			elseif cmd[2] == "-c" and cmd[3] == "import ipykernel" then
				callback(state.ipykernel_ok ~= false)
			else
				-- the ipykernel install dispatch
				callback(true, "")
			end
			return nil
		end
		return {
			calls = calls,
			restore = function()
				utils.async_system_call = orig_async
			end,
		}
	end

	-- Build a fake venv: a real executable script at bin/python so
	-- find_python_in_venv succeeds.
	local function fake_venv()
		local root = vim.fn.tempname()
		vim.fn.mkdir(root .. "/.venv/bin", "p")
		local py = root .. "/.venv/bin/python"
		vim.fn.writefile({ "#!/bin/sh", "exit 0" }, py)
		vim.fn.setfperm(py, "rwxr-xr-x")
		return root, py
	end

	describe("get_kernel_for_language", function()
		local cache = require("pyworks.core.cache")

		before_each(function()
			cache.invalidate("kernel_list")
		end)

		it("returns nil (and never dispatches an install) when ipykernel is missing", function()
			local stub = stub_kernel_chain({ ipykernel_ok = false })
			local root, _py = fake_venv()

			local result, err_result = "__unset__", nil
			detector.get_kernel_for_language("python", root .. "/main.py", function(kernel)
				result = kernel
			end)

			stub.restore()
			vim.fn.delete(root, "rf")

			assert.is_nil(result, "missing ipykernel must resolve to nil")
			assert.equals(2, #stub.calls, "only the kernelspec list and the ipykernel probe may run — no install")
			for _, cmd in ipairs(stub.calls) do
				assert.not_equals("install", cmd[4], "no install may be dispatched when ipykernel is missing")
			end
		end)

		it("creates and returns a kernel when the venv is complete", function()
			local stub = stub_kernel_chain({ ipykernel_ok = true })
			local root, _py = fake_venv()

			local result = "__unset__"
			detector.get_kernel_for_language("python", root .. "/main.py", function(kernel)
				result = kernel
			end)

			stub.restore()

			-- The kernel name mirrors create_kernel_for_project: parent dir
			-- of a tmpdir is a hash-like name, so compute it the same way.
			local project_name = vim.fn.fnamemodify(root, ":t")
			local parent_name = vim.fn.fnamemodify(vim.fn.fnamemodify(root, ":h"), ":t")
			local expected = (parent_name .. "_" .. project_name):lower():gsub("[^%w_]", "_")

			local install_cmd = stub.calls[3]
			assert.is_not_nil(install_cmd, "kernel creation must dispatch an ipykernel install")
			assert.equals("install", install_cmd[4])

			assert.are.equal(expected, result, "the created kernel name must be returned to the caller")
			assert.is_truthy(result:match("^[%w%-_%.]+$"), "kernel name must pass the safety pattern")

			vim.fn.delete(root, "rf")
		end)
	end)

	describe("handle_python", function()
		it("should show warning when venv does not exist", function()
			-- Setup
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project, "p")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			-- Mock notifications
			local notifications_called = false
			local original_notify = vim.notify
			vim.notify = function(msg, level)
				if msg:match("No venv") then
					notifications_called = true
				end
			end

			-- Test
			detector.handle_python(test_file)

			-- Restore
			vim.notify = original_notify

			-- Assert
			assert.is_true(notifications_called)

			-- Cleanup
			vim.fn.delete(temp_project, "rf")
		end)

		it("should set pyworks_filepath buffer variable", function()
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project, "p")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			-- Open the file in a buffer
			vim.cmd("edit " .. test_file)
			local bufnr = vim.api.nvim_get_current_buf()

			detector.handle_python(test_file)

			-- Should set buffer variable for PyworksSetup command
			local filepath = vim.b[bufnr].pyworks_filepath
			assert.equals(test_file, filepath)

			vim.cmd("bdelete!")
			vim.fn.delete(temp_project, "rf")
		end)

		it("should call python.handle_file when venv exists", function()
			-- Setup
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project .. "/.venv/bin", "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "import os" }, test_file)

			-- Mock python module (must include all functions called by handle_python)
			local handle_file_called = false
			package.loaded["pyworks.languages.python"] = {
				setup_python_host = function() end,
				handle_file = function(filepath, opts)
					handle_file_called = true
					assert.equals(test_file, filepath)
					assert.is_nil(opts) -- Not a notebook, so opts should be nil
				end,
			}

			-- Test
			detector.handle_python(test_file)

			-- Assert
			assert.is_true(handle_file_called)

			-- Cleanup
			package.loaded["pyworks.languages.python"] = nil
			vim.fn.delete(temp_project, "rf")
		end)
	end)

	describe("on_file_open", function()
		it("should route .py files to handle_python", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({ "print('test')" }, temp_file)

			-- Mock handle_python
			local handle_python_called = false
			local original_handle_python = detector.handle_python
			detector.handle_python = function(filepath)
				handle_python_called = true
				assert.equals(temp_file, filepath)
			end

			detector.on_file_open(temp_file)

			-- Restore
			detector.handle_python = original_handle_python

			assert.is_true(handle_python_called)
			vim.fn.delete(temp_file)
		end)

		it("should route .ipynb files to handle_python_notebook", function()
			local temp_file = vim.fn.tempname() .. ".ipynb"
			vim.fn.writefile({ '{"cells": []}' }, temp_file)

			-- Mock jupytext check to return true
			local notebook = require("pyworks.notebook.jupytext")
			local original_ensure = notebook.ensure_jupytext
			notebook.ensure_jupytext = function()
				return true
			end

			local handle_notebook_called = false
			local original_handle = detector.handle_python_notebook
			detector.handle_python_notebook = function(filepath)
				handle_notebook_called = true
				assert.equals(temp_file, filepath)
			end

			detector.on_file_open(temp_file)

			-- Wait for async processing
			vim.wait(100, function()
				return handle_notebook_called
			end)

			-- Restore mocks
			detector.handle_python_notebook = original_handle
			notebook.ensure_jupytext = original_ensure
			assert.is_true(handle_notebook_called)
			vim.fn.delete(temp_file)
		end)

		it("should handle invalid file paths gracefully", function()
			-- Should not crash with nil or empty paths (returns nil)
			local result = detector.on_file_open(nil)
			assert.is_nil(result)

			result = detector.on_file_open("")
			assert.is_nil(result)

			-- Non-existent file should still be processed (doesn't crash)
			-- This will show notification but returns nil
			result = detector.on_file_open("/nonexistent/file.py")
			-- Function returns nil, but should not crash
			assert.is_true(true) -- If we got here, it didn't crash
		end)

		it("should detect language from file extension", function()
			local py_file = vim.fn.tempname() .. ".py"

			vim.fn.writefile({ "" }, py_file)

			-- This should not crash
			detector.on_file_open(py_file)

			vim.fn.delete(py_file)
		end)
	end)

	describe("detect_notebook_language", function()
		it("should detect Python from notebook metadata", function()
			local temp_file = vim.fn.tempname() .. ".ipynb"
			local notebook_content = vim.fn.json_encode({
				metadata = {
					kernelspec = {
						language = "python",
						name = "python3",
					},
				},
				cells = {},
			})
			vim.fn.writefile({ notebook_content }, temp_file)

			-- Open in buffer
			vim.cmd("edit " .. temp_file)

			local language = detector.detect_notebook_language(temp_file)

			assert.equals("python", language)

			vim.cmd("bdelete!")
			vim.fn.delete(temp_file)
		end)

		it("should default to python for notebooks without metadata", function()
			local temp_file = vim.fn.tempname() .. ".ipynb"
			vim.fn.writefile({ '{"cells": []}' }, temp_file)

			vim.cmd("edit " .. temp_file)
			local language = detector.detect_notebook_language(temp_file)

			-- Should default to python
			assert.equals("python", language)

			vim.cmd("bdelete!")
			vim.fn.delete(temp_file)
		end)

		it("should handle malformed JSON gracefully", function()
			local temp_file = vim.fn.tempname() .. ".ipynb"
			vim.fn.writefile({ "not valid json" }, temp_file)

			vim.cmd("edit " .. temp_file)
			local language = detector.detect_notebook_language(temp_file)

			-- Should fall back to python
			assert.equals("python", language)

			vim.cmd("bdelete!")
			vim.fn.delete(temp_file)
		end)
	end)

	describe("auto_init_molten", function()
		local cache = require("pyworks.core.cache")
		local stub
		local molten_init_calls
		local molten_init_should_fail

		before_each(function()
			cache.invalidate("kernel_list")
			molten_init_calls = 0
			molten_init_should_fail = false
			stub = stub_kernel_chain({ ipykernel_ok = true })

			-- Molten availability check + init are vim.cmd-driven; a stub
			-- user command makes the guard testable without Molten.
			vim.api.nvim_create_user_command("MoltenInit", function(ev)
				molten_init_calls = molten_init_calls + 1
				if molten_init_should_fail then
					error("stubbed MoltenInit failure")
				end
				vim.g._test_kernel_arg = ev.args
			end, { nargs = "?" })

			-- Run the deferred init dispatch synchronously.
			local orig_defer = vim.defer_fn
			vim.defer_fn = function(fn, _ms)
				fn()
			end
			stub.restore_defer = function()
				vim.defer_fn = orig_defer
			end
		end)

		after_each(function()
			pcall(vim.api.nvim_del_user_command, "MoltenInit")
			stub.restore()
			if stub.restore_defer then
				stub.restore_defer()
			end
		end)

		it("should not init twice for same buffer", function()
			local root = fake_venv()
			local temp_file = root .. "/main.py"
			vim.fn.writefile({ "print('test')" }, temp_file)
			vim.cmd("edit " .. temp_file)
			local bufnr = vim.api.nvim_get_current_buf()

			detector._auto_init_molten("python", temp_file)
			assert.equals(1, molten_init_calls, "first call must initialize")

			-- The guard: a second call on the same buffer is a no-op.
			detector._auto_init_molten("python", temp_file)

			assert.equals(1, molten_init_calls, "the attempted-flag must prevent a second init")
			assert.is_true(vim.b[bufnr].molten_initialized)

			vim.cmd("bdelete!")
			vim.fn.delete(root, "rf")
		end)

		it("should allow retry on failure", function()
			local root = fake_venv()
			local temp_file = root .. "/main.py"
			vim.fn.writefile({ "print('test')" }, temp_file)
			vim.cmd("edit " .. temp_file)
			local bufnr = vim.api.nvim_get_current_buf()

			molten_init_should_fail = true
			detector._auto_init_molten("python", temp_file)

			assert.equals(1, molten_init_calls, "the init attempt must have been dispatched")
			assert.falsy(vim.b[bufnr].molten_initialized, "a failed init must not set the initialized flag")
			assert.is_false(
				vim.b[bufnr].molten_init_attempted,
				"a failed init must reset the attempted flag so the user can retry"
			)

			-- The retry path now succeeds.
			molten_init_should_fail = false
			detector._auto_init_molten("python", temp_file)
			assert.equals(2, molten_init_calls)
			assert.is_true(vim.b[bufnr].molten_initialized)

			vim.cmd("bdelete!")
			vim.fn.delete(root, "rf")
		end)
	end)

	describe("kernel name safety", function()
		it("should only allow safe kernel names", function()
			local safe_pattern = "^[%w%-_%.]+$"
			assert.is_truthy(("python3"):match(safe_pattern))
			assert.is_truthy(("my_project_python"):match(safe_pattern))
			assert.is_truthy(("python-3.12"):match(safe_pattern))
			assert.is_falsy(("python3 | lua vim.cmd('!rm -rf /')"):match(safe_pattern))
			assert.is_falsy(("python3; echo pwned"):match(safe_pattern))
		end)
	end)

	describe("_ensure_jupyter_runtime_dir", function()
		it("creates the runtime dir with 0700 when missing (blank-init ENOENT fix)", function()
			local base = vim.fn.tempname()
			local ok = detector._ensure_jupyter_runtime_dir(base)

			assert.is_true(ok)
			assert.equals(1, vim.fn.isdirectory(base .. "/runtime"), "runtime dir must be created")
			assert.equals("rwx------", vim.fn.getfperm(base .. "/runtime"):sub(1, 9), "runtime dir must be 0700")

			vim.fn.delete(base, "rf")
		end)

		it("is idempotent and does not touch an existing dir", function()
			local base = vim.fn.tempname()
			vim.fn.mkdir(base .. "/runtime", "p")
			vim.fn.writefile({ "keep" }, base .. "/runtime/existing.json")

			assert.is_true(detector._ensure_jupyter_runtime_dir(base))
			assert.equals("keep", vim.fn.readfile(base .. "/runtime/existing.json")[1])
			-- second call: still true, content untouched
			assert.is_true(detector._ensure_jupyter_runtime_dir(base))
			assert.equals("keep", vim.fn.readfile(base .. "/runtime/existing.json")[1])

			vim.fn.delete(base, "rf")
		end)
	end)

	describe("_match_kernel_in_specs", function()
		it("matches a kernel whose python is inside the project venv", function()
			local specs = {
				{ name = "wrong", python = "/other/venv/bin/python" },
				{ name = "right", python = "/proj/.venv/bin/python" },
			}
			assert.equals("right", detector._match_kernel_in_specs(specs, "/proj/.venv", "/proj/.venv/bin/python"))
		end)

		it("requires the path boundary (.venv2 must not match .venv)", function()
			local specs = {
				{ name = "venv2", python = "/proj/.venv2/bin/python" },
			}
			assert.is_nil(detector._match_kernel_in_specs(specs, "/proj/.venv", "/proj/.venv/bin/python"))
		end)

		it("matches an exact python path even outside the venv prefix", function()
			local specs = {
				{ name = "exact", python = "/usr/bin/python3" },
			}
			assert.equals("exact", detector._match_kernel_in_specs(specs, "/proj/.venv", "/usr/bin/python3"))
		end)
	end)

	describe("_find_python_in_venv", function()
		local tmp_base

		before_each(function()
			tmp_base = vim.fn.tempname()
		end)

		after_each(function()
			vim.fn.delete(tmp_base, "rf")
		end)

		it("returns a working interpreter path", function()
			local venv = tmp_base .. "/.venv"
			vim.fn.mkdir(venv .. "/bin", "p")
			vim.fn.writefile({ "#!/bin/sh" }, venv .. "/bin/python3")
			vim.fn.setfperm(venv .. "/bin/python3", "rwxr-xr-x")

			assert.equals(venv .. "/bin/python3", detector._find_python_in_venv(venv))
		end)

		it("returns nil (not a phantom path) for a broken venv", function()
			-- venv directory exists but contains no interpreter
			local venv = tmp_base .. "/.venv"
			vim.fn.mkdir(venv, "p")

			assert.is_nil(detector._find_python_in_venv(venv))
		end)
	end)
end)
