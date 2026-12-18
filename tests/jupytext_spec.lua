-- Test suite for pyworks.notebook.jupytext module
-- Tests notebook handling, jupytext.nvim detection, and CLI integration

local jupytext = require("pyworks.notebook.jupytext")

describe("jupytext", function()
	describe("is_jupytext_installed", function()
		it("should return boolean", function()
			local result = jupytext.is_jupytext_installed()
			assert.is_boolean(result)
		end)

		it("should check PATH for jupytext executable", function()
			-- This test verifies the function doesn't error
			-- Actual result depends on system state
			local ok, result = pcall(jupytext.is_jupytext_installed)
			assert.is_true(ok)
			assert.is_boolean(result)
		end)

		it("caches per PROJECT, not globally (no cross-project masking)", function()
			-- Regression: the cache key was a single global "jupytext_installed"
			-- while the probe is project-scoped. Project A's cached `true` masked
			-- project B (and vice-versa) for the whole 1h TTL. The key is now
			-- "jupytext_installed_<project_root>".
			local cache = require("pyworks.core.cache")
			local utils = require("pyworks.utils")
			local store = {}
			local orig = {
				get = cache.get,
				set = cache.set,
				invalidate_pattern = cache.invalidate_pattern,
				gpp = utils.get_project_paths,
				exec = vim.fn.executable,
				isdir = vim.fn.isdirectory,
				gpfj = jupytext.get_python_for_jupytext,
			}
			cache.get = function(k)
				return store[k]
			end
			cache.set = function(k, v)
				store[k] = v
			end
			cache.invalidate_pattern = function() end
			-- No PATH jupytext, no venv dir, no python fallback -> pure cache path
			vim.fn.executable = function()
				return 0
			end
			vim.fn.isdirectory = function()
				return 0
			end
			jupytext.get_python_for_jupytext = function()
				return nil
			end
			utils.get_project_paths = function(fp)
				local root = (fp or "global"):match("^(.-/proj[A-Z]/)")
				return root or "global", (root or "global/") .. "venv"
			end

			-- Project A is installed, project B is not. Seed A's per-project key.
			store["jupytext_installed_/x/projA/"] = true
			local a = jupytext.is_jupytext_installed("/x/projA/nb.ipynb")
			local b = jupytext.is_jupytext_installed("/x/projB/nb.ipynb")

			cache.get = orig.get
			cache.set = orig.set
			cache.invalidate_pattern = orig.invalidate_pattern
			utils.get_project_paths = orig.gpp
			vim.fn.executable = orig.exec
			vim.fn.isdirectory = orig.isdir
			jupytext.get_python_for_jupytext = orig.gpfj

			assert.is_true(a, "project A should read its own cached true")
			assert.is_false(b, "project B must NOT be masked by project A's cache")
		end)
	end)

	describe("find_jupytext_cli", function()
		it("should return string or nil", function()
			local result = jupytext.find_jupytext_cli()
			if result then
				assert.is_string(result)
			else
				assert.is_nil(result)
			end
		end)
	end)

	describe("get_python_for_jupytext", function()
		it("should return a python path", function()
			local result = jupytext.get_python_for_jupytext()
			assert.is_string(result)
			-- Should end with python or python3
			assert.is_true(result:match("python") ~= nil)
		end)

		it("should handle nil filepath", function()
			local ok, result = pcall(jupytext.get_python_for_jupytext, nil)
			assert.is_true(ok)
			assert.is_string(result)
		end)
	end)

	describe("configure_notebook_handler", function()
		it("should return boolean indicating success", function()
			local result = jupytext.configure_notebook_handler()
			assert.is_boolean(result)
		end)

		it("should set up BufReadCmd autocmd for .ipynb files", function()
			jupytext.configure_notebook_handler()

			-- Check that autocmd was created
			local autocmds = vim.api.nvim_get_autocmds({
				group = "PyworksNotebook",
				event = "BufReadCmd",
				pattern = "*.ipynb",
			})
			assert.is_true(#autocmds > 0)
		end)

		it("should set up BufWriteCmd autocmd for .ipynb files", function()
			jupytext.configure_notebook_handler()

			-- Check that autocmd was created
			local autocmds = vim.api.nvim_get_autocmds({
				group = "PyworksNotebook",
				event = "BufWriteCmd",
				pattern = "*.ipynb",
			})
			assert.is_true(#autocmds > 0)
		end)
	end)

	describe("setup_notebook_handler", function()
		it("should create PyworksNotebook augroup", function()
			jupytext.setup_notebook_handler()

			-- Verify augroup exists by trying to get autocmds from it
			local ok = pcall(vim.api.nvim_get_autocmds, { group = "PyworksNotebook" })
			assert.is_true(ok)
		end)

		it("should clear existing autocmds before creating new ones", function()
			-- Call twice to ensure no duplicate autocmds
			jupytext.setup_notebook_handler()
			jupytext.setup_notebook_handler()

			local autocmds = vim.api.nvim_get_autocmds({
				group = "PyworksNotebook",
				event = "BufReadCmd",
				pattern = "*.ipynb",
			})
			-- Should only have one autocmd, not two
			assert.equals(1, #autocmds)
		end)
	end)

	describe("reload_notebook", function()
		it("should return false for non-notebook files", function()
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, "/tmp/test.py")
			vim.api.nvim_set_current_buf(bufnr)

			local result = jupytext.reload_notebook(bufnr)
			assert.is_false(result)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("refuses a modified buffer without force and leaves its content untouched", function()
			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, "/tmp/some_notebook.ipynb")
			vim.bo[bufnr].buftype = "" -- nofile buffers don't track 'modified'
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved edit sentinel" })
			vim.bo[bufnr].modified = true

			local result = jupytext.reload_notebook(bufnr)
			assert.is_false(result)
			assert.equals("unsaved edit sentinel", vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1])
			assert.is_true(vim.bo[bufnr].modified)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("force=true discards unsaved edits and converts a real .ipynb", function()
			if jupytext.find_jupytext_cli() == nil then
				return
			end

			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local nb_path = dir .. "/nb.ipynb"
			vim.fn.writefile({
				'{"cells": [{"cell_type": "code", "source": ["print(1)"], "metadata": {}, "outputs": [], "execution_count": null}], "metadata": {}, "nbformat": 4, "nbformat_minor": 5}',
			}, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = "" -- nofile buffers don't track 'modified'
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "unsaved edit sentinel" })
			vim.bo[bufnr].modified = true

			local result = jupytext.reload_notebook(bufnr, true)
			assert.is_true(result)
			local first = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1]
			assert.is_false(first:match("^%s*{") ~= nil, "buffer should be percent-format, not JSON")
			assert.is_false(vim.bo[bufnr].modified)
			assert.is_true(vim.bo[bufnr].modifiable)
			assert.is_true(vim.b[bufnr].pyworks_notebook_loaded)
			assert.equals(nb_path, vim.b[bufnr].pyworks_notebook_path)

			vim.api.nvim_buf_delete(bufnr, { force = true })
			vim.fn.delete(dir, "rf")
		end)
	end)

	describe("notebook write/reload safety", function()
		local notifications = require("pyworks.core.notifications")
		local orig_find, orig_notify_error, orig_notify
		local notify_calls
		local tmp_dir
		local valid_ipynb = '{"cells": [], "metadata": {}, "nbformat": 4, "nbformat_minor": 5}'

		before_each(function()
			tmp_dir = vim.fn.tempname()
			vim.fn.mkdir(tmp_dir, "p")
			orig_find = jupytext.find_jupytext_cli
			orig_notify_error = notifications.notify_error
			orig_notify = notifications.notify
			notify_calls = {}
			notifications.notify = function(msg, level)
				table.insert(notify_calls, { msg = msg, level = level })
			end
			notifications.notify_error = function(msg)
				table.insert(notify_calls, { msg = msg, level = vim.log.levels.ERROR })
			end
			jupytext.setup_notebook_handler()
		end)

		after_each(function()
			jupytext.find_jupytext_cli = orig_find
			notifications.notify_error = orig_notify_error
			notifications.notify = orig_notify
			vim.fn.delete(tmp_dir, "rf")
		end)

		it("sets safe fallback buffer flags and returns false when conversion fails", function()
			local nb_path = tmp_dir .. "/fallback.ipynb"
			vim.fn.writefile({ valid_ipynb }, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.b[bufnr].pyworks_notebook_loaded = true
			vim.b[bufnr].pyworks_notebook_path = nb_path
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "stale converted text" })
			vim.bo[bufnr].modified = true

			jupytext.find_jupytext_cli = function()
				return nil
			end
			local ok = jupytext.reload_notebook(bufnr, true)

			assert.is_false(ok)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_loaded)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_path)
			assert.equals("json", vim.bo[bufnr].filetype)
			assert.is_false(vim.bo[bufnr].modifiable)
			assert.is_false(vim.bo[bufnr].modified)
			assert.equals(valid_ipynb, vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1])

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("clears fallback flags when the conversion and file read both fail", function()
			local nb_path = tmp_dir .. "/missing.ipynb"

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.b[bufnr].pyworks_notebook_loaded = true
			vim.b[bufnr].pyworks_notebook_path = nb_path
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "stale" })
			vim.bo[bufnr].modified = true

			jupytext.find_jupytext_cli = function()
				return nil
			end
			local ok = jupytext.reload_notebook(bufnr, true)

			assert.is_false(ok)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_loaded)
			assert.is_nil(vim.b[bufnr].pyworks_notebook_path)
			assert.equals("text", vim.bo[bufnr].filetype)
			assert.is_false(vim.bo[bufnr].modifiable)
			assert.is_false(vim.bo[bufnr].modified)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("BufWriteCmd refuses a non-loaded buffer and leaves the file byte-identical", function()
			local nb_path = tmp_dir .. "/refuse.ipynb"
			local sentinel = '{"sentinel": "original bytes"}'
			vim.fn.writefile({ sentinel }, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.b[bufnr].pyworks_notebook_loaded = nil
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(999)" })
			vim.bo[bufnr].modified = true

			pcall(vim.api.nvim_buf_call, bufnr, function()
				vim.cmd("silent write!")
			end)

			assert.equals(sentinel, table.concat(vim.fn.readfile(nb_path), "\n"))
			local refused = false
			for _, call in ipairs(notify_calls) do
				if tostring(call.msg):match("Refusing to overwrite notebook") then
					refused = true
					assert.equals(vim.log.levels.ERROR, call.level)
				end
			end
			assert.is_true(refused, "refusal must notify via notify_error")
			assert.is_true(vim.bo[bufnr].modified)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)

		it("BufWriteCmd writes converted notebook when buffer is loaded", function()
			if jupytext.find_jupytext_cli() == nil then
				return
			end

			local nb_path = tmp_dir .. "/write_ok.ipynb"
			vim.fn.writefile({ valid_ipynb }, nb_path)

			local bufnr = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_name(bufnr, nb_path)
			vim.bo[bufnr].buftype = ""
			vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "print(1)" })
			vim.bo[bufnr].filetype = "python"
			vim.b[bufnr].pyworks_notebook_loaded = true
			vim.b[bufnr].pyworks_notebook_path = nb_path
			vim.bo[bufnr].modified = true

			pcall(vim.api.nvim_buf_call, bufnr, function()
				vim.cmd("silent write!")
			end)

			local decoded = vim.fn.json_decode(vim.fn.readfile(nb_path))
			assert.equals(4, decoded.nbformat)
			assert.is_true(#decoded.cells >= 1)
			assert.is_false(vim.bo[bufnr].modified)

			vim.api.nvim_buf_delete(bufnr, { force = true })
		end)
	end)
end)

describe("jupytext atomic save (write_ipynb_content)", function()
	local tmp_base
	local valid_ipynb

	before_each(function()
		tmp_base = vim.fn.tempname()
		vim.fn.mkdir(tmp_base, "p")
		valid_ipynb = '{"cells": [], "metadata": {}, "nbformat": 4, "nbformat_minor": 5}'
	end)

	after_each(function()
		vim.fn.delete(tmp_base, "rf")
	end)

	it("writes valid notebook JSON to the target and leaves no temp file", function()
		local target = tmp_base .. "/nb.ipynb"
		local ok, err = jupytext._write_ipynb_content(target, valid_ipynb)
		assert.is_true(ok)
		assert.is_nil(err)
		assert.equals(1, vim.fn.filereadable(target))
		local decoded = vim.fn.json_decode(vim.fn.readfile(target))
		assert.equals(4, decoded.nbformat)
		assert.equals(0, vim.fn.filereadable(target .. ".tmp"))
	end)

	it("refuses content that is not JSON and leaves the original untouched", function()
		local target = tmp_base .. "/nb.ipynb"
		local original = "original sentinel"
		vim.fn.writefile({ original }, target)

		local ok, err = jupytext._write_ipynb_content(target, "not json at all {{{")
		assert.is_false(ok)
		assert.is_string(err)
		assert.equals(original, table.concat(vim.fn.readfile(target), "\n"))
		assert.equals(0, vim.fn.filereadable(target .. ".tmp"))
	end)

	it("refuses JSON that is not a notebook (no nbformat key)", function()
		local target = tmp_base .. "/nb.ipynb"
		local original = "original sentinel"
		vim.fn.writefile({ original }, target)

		local ok, err = jupytext._write_ipynb_content(target, '{"not": "a notebook"}')
		assert.is_false(ok)
		assert.matches("notebook JSON", err)
		assert.equals(original, table.concat(vim.fn.readfile(target), "\n"))
		assert.equals(0, vim.fn.filereadable(target .. ".tmp"))
	end)

	it("refuses empty and non-string content without touching anything", function()
		local target = tmp_base .. "/nb.ipynb"
		assert.is_false(jupytext._write_ipynb_content(target, ""))
		assert.is_false(jupytext._write_ipynb_content(target, nil))
		assert.equals(0, vim.fn.filereadable(target))
		assert.equals(0, vim.fn.filereadable(target .. ".tmp"))
	end)

	it("fails cleanly when the temp file cannot be created", function()
		local ok, err = jupytext._write_ipynb_content("/nonexistent_dir_no_chance/nb.ipynb", valid_ipynb)
		assert.is_false(ok)
		assert.matches("temp file", err)
	end)
end)

describe("jupytext atomic save (write_notebook end-to-end)", function()
	it("converts a percent buffer and lands valid nbformat JSON with no temp leftovers", function()
		if jupytext.find_jupytext_cli() == nil then
			return
		end

		local dir = vim.fn.tempname()
		vim.fn.mkdir(dir, "p")
		local target = dir .. "/nb.ipynb"

		local bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(bufnr, target)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {
			"# %% [markdown]",
			"# # Title",
			"#",
			"# body",
			"",
			"# %%",
			"print(1)",
		})

		local ok = jupytext._write_notebook(bufnr, target)
		assert.is_true(ok)
		local decoded = vim.fn.json_decode(vim.fn.readfile(target))
		assert.equals(4, decoded.nbformat)
		assert.equals(0, vim.fn.filereadable(target .. ".tmp"))

		vim.api.nvim_buf_delete(bufnr, { force = true })
		vim.fn.delete(dir, "rf")
	end)
end)

describe("_build_install_command (uv-aware)", function()
	local tmp_base
	local orig_path

	before_each(function()
		tmp_base = vim.fn.tempname()
		vim.fn.mkdir(tmp_base .. "/bin", "p")
		orig_path = vim.env.PATH
	end)

	after_each(function()
		vim.env.PATH = orig_path
		vim.fn.delete(tmp_base, "rf")
	end)

	local function fake_executable(name)
		local path = tmp_base .. "/bin/" .. name
		vim.fn.writefile({ "#!/bin/sh" }, path)
		vim.fn.setfperm(path, "rwxr-xr-x")
		vim.env.PATH = tmp_base .. "/bin:" .. (vim.env.PATH or "")
	end

	it("uses venv/bin/pip when pip exists in the venv", function()
		local venv = tmp_base .. "/.venv"
		vim.fn.mkdir(venv .. "/bin", "p")
		vim.fn.writefile({ "#!/bin/sh" }, venv .. "/bin/pip")
		vim.fn.setfperm(venv .. "/bin/pip", "rwxr-xr-x")
		local cmd = jupytext._build_install_command(venv .. "/bin/python", venv)
		assert.same({ venv .. "/bin/pip", "install", "jupytext" }, cmd)
	end)

	it("routes uv venvs (no pip) through `uv pip --python`", function()
		fake_executable("uv")
		local venv = tmp_base .. "/.venv"
		local cmd = jupytext._build_install_command(venv .. "/bin/python", venv)
		assert.same({ "uv", "pip", "install", "--python", venv .. "/bin/python", "jupytext" }, cmd)
	end)

	it("falls back to -m pip outside a venv", function()
		local cmd = jupytext._build_install_command("/usr/bin/python3", nil)
		assert.same({ "/usr/bin/python3", "-m", "pip", "install", "jupytext" }, cmd)
	end)

	it("falls back to -m pip when the venv has neither pip nor uv", function()
		-- Strip uv from PATH (the container ships it)
		vim.env.PATH = tmp_base .. "/bin"
		local venv = tmp_base .. "/.venv"
		local cmd = jupytext._build_install_command(venv .. "/bin/python", venv)
		assert.same({ venv .. "/bin/python", "-m", "pip", "install", "jupytext" }, cmd)
	end)

	it("treats an unrelated python as out-of-venv", function()
		fake_executable("pip")
		local venv = tmp_base .. "/.venv"
		local cmd = jupytext._build_install_command("/usr/bin/python3", venv)
		assert.same({ "/usr/bin/python3", "-m", "pip", "install", "jupytext" }, cmd)
	end)
end)

describe("jupytext security", function()
	it("should not contain sh -c wrapping pattern", function()
		local source_path = "lua/pyworks/notebook/jupytext.lua"
		local lines = vim.fn.readfile(source_path)
		local source = table.concat(lines, "\n")
		assert.is_nil(source:match('"sh",%s*"-c"'), "jupytext.lua should not use sh -c wrapping")
	end)
end)

describe("read_notebook re-open safety (blank-notebook regression)", function()
	local filepath, bufnr

	before_each(function()
		-- A minimal valid .ipynb: conversion may fail (no jupytext in the
		-- unit env) and take the JSON-fallback path — exactly the state
		-- that locked the buffer in the live bug.
		filepath = vim.fn.tempname() .. ".ipynb"
		vim.fn.writefile({
			"{",
			' "cells": [],',
			' "metadata": {},',
			' "nbformat": 4,',
			' "nbformat_minor": 5',
			"}",
		}, filepath)
		bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(bufnr)
	end)

	after_each(function()
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		vim.fn.delete(filepath)
	end)

	it("writes fallback content into a buffer a previous open LOCKED", function()
		-- Simulate open #1: JSON fallback ran and locked the buffer.
		vim.bo[bufnr].modifiable = false

		-- Open #2: BufReadCmd refires on the wiped buffer. Branch-agnostic:
		-- with jupytext present this converts, without it the JSON fallback
		-- runs — either way content MUST land in the (formerly locked)
		-- buffer; the live bug left it blank.
		local ok, err = pcall(jupytext._read_notebook, bufnr, filepath)
		assert.is_true(ok, "re-open must not error: " .. tostring(err))

		local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
		assert.is_true(#lines > 1, "re-open must never leave the buffer BLANK (got " .. #lines .. " lines)")
	end)

	it("leaves the buffer unlocked on the conversion-error text fallback", function()
		-- Force the readfile failure branch: a nonexistent file makes
		-- readfile error, exercising the final error-buffer branch.
		local missing = vim.fn.tempname() .. ".ipynb"

		local ok, err = pcall(jupytext._read_notebook, bufnr, missing)
		assert.is_true(ok, "error fallback must not raise: " .. tostring(err))

		local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
		assert.is_true(#lines > 1, "error fallback must render its guidance text, not a blank buffer")
		assert.truthy(lines[1]:match("Error: Could not read notebook file"))
	end)
end)
