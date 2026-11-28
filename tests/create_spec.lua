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

	describe("open_and_verify_notebook recursion guard", function()
		-- Regression: the notebook :edit / :edit! in open_and_verify_notebook
		-- ran outside core/recursion_guard. The BufReadCmd -> conversion ->
		-- MoltenTick chain can cascade into E132 without the guard, and the
		-- second edit! was not even pcall'd (an error would abort it and leave
		-- a stranded guard). Now both edits are held under one guard that is
		-- released on every path.
		local guard, jupytext, ui_mod
		local saved = {}
		local temp_nb

		before_each(function()
			guard = require("pyworks.core.recursion_guard")
			jupytext = require("pyworks.notebook.jupytext")
			ui_mod = require("pyworks.ui")
			guard.force_reset()

			saved.is_installed = jupytext.is_jupytext_installed
			saved.configure = jupytext.configure_notebook_handler
			saved.enter_first = ui_mod.enter_first_cell
			jupytext.is_jupytext_installed = function()
				return true
			end
			jupytext.configure_notebook_handler = function() end
			ui_mod.enter_first_cell = function() end

			temp_nb = vim.fn.tempname() .. ".ipynb"
			vim.fn.writefile({ '{"nbformat": 4, "cells": []}' }, temp_nb)
		end)
		after_each(function()
			jupytext.is_jupytext_installed = saved.is_installed
			jupytext.configure_notebook_handler = saved.configure
			ui_mod.enter_first_cell = saved.enter_first
			guard.force_reset()
			vim.fn.delete(temp_nb)
		end)

		it("holds the guard during :edit and releases it after", function()
			local reloaded_while_editing = nil
			local orig_cmd = vim.cmd
			vim.cmd = function(...)
				local a = { ... }
				if type(a[1]) == "string" and a[1]:find("^edit") then
					reloaded_while_editing = guard.is_reloading()
				end
				return orig_cmd(...)
			end
			create._open_and_verify_notebook(temp_nb, "python")
			vim.cmd = orig_cmd

			assert.is_true(reloaded_while_editing, "guard must be held while editing the notebook")
			assert.is_false(guard.is_reloading(), "guard must be released after the edits")
		end)

		it("releases the guard even when the first :edit fails", function()
			local orig_cmd = vim.cmd
			vim.cmd = function(...)
				local a = { ... }
				if type(a[1]) == "string" and a[1]:find("^edit ") then
					error("simulated E132")
				end
				return orig_cmd(...)
			end
			-- should not propagate, and must not strand the guard
			local ok = pcall(create._open_and_verify_notebook, temp_nb, "python")
			vim.cmd = orig_cmd
			assert.is_true(ok)
			assert.is_false(guard.is_reloading())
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
