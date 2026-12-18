-- Test suite for pyworks init module
-- Tests setup function and command registration

describe("pyworks", function()
	local function clear_pyworks_commands()
		local commands = vim.api.nvim_get_commands({ builtin = false })
		for name in pairs(commands) do
			if name:match("^Pyworks") then
				pcall(vim.api.nvim_del_user_command, name)
			end
		end
	end

	local function setup_with_capture(opts)
		vim.g.pyworks_setup_complete = nil
		package.loaded["pyworks"] = nil
		package.loaded["pyworks.init"] = nil
		local notifications = {}
		local notify_orig = vim.notify
		vim.notify = function(msg, level)
			table.insert(notifications, { msg = tostring(msg), level = level })
		end
		local ok, err = pcall(function()
			require("pyworks").setup(opts)
		end)
		vim.notify = notify_orig
		assert.is_true(ok, "setup() must not error: " .. tostring(err))
		return notifications, require("pyworks").get_config()
	end

	local function has_warning(notifications, pattern)
		for _, n in ipairs(notifications) do
			if n.msg:match(pattern) then
				return true
			end
		end
		return false
	end

	-- Reset state before each test
	before_each(function()
		-- Clear setup flag to allow re-running setup
		vim.g.pyworks_setup_complete = nil
		-- Clear any cached modules (fresh config/module state per test)
		package.loaded["pyworks"] = nil
		package.loaded["pyworks.init"] = nil
		package.loaded["pyworks.utils"] = nil
		package.loaded["pyworks.languages.python"] = nil
		package.loaded["pyworks.core.packages"] = nil
		package.loaded["pyworks.core.cache"] = nil
		package.loaded["pyworks.core.cell_engine"] = nil
		package.loaded["pyworks.commands.create"] = nil
		package.loaded["pyworks.commands.format_cell"] = nil
		vim.env.VIRTUAL_ENV = nil
		vim.env.CONDA_PREFIX = nil
		clear_pyworks_commands()
	end)

	describe("setup", function()
		it("should not error when called without arguments", function()
			local pyworks = require("pyworks")

			-- This should NOT throw an error
			local ok, err = pcall(function()
				pyworks.setup()
			end)

			assert.is_true(ok, "setup() without arguments should not error: " .. tostring(err))
		end)

		it("should not error when called with empty table", function()
			local pyworks = require("pyworks")

			local ok, err = pcall(function()
				pyworks.setup({})
			end)

			assert.is_true(ok, "setup({}) should not error: " .. tostring(err))
		end)

		it("should not error when called with nil", function()
			local pyworks = require("pyworks")
			local ok, err = pcall(function()
				pyworks.setup(nil)
			end)

			assert.is_true(ok, "setup(nil) should not error: " .. tostring(err))
		end)

		it("should accept partial configuration", function()
			local pyworks = require("pyworks")

			local ok, err = pcall(function()
				pyworks.setup({
					python = {
						use_uv = false,
					},
				})
			end)

			assert.is_true(ok, "setup() with partial config should not error: " .. tostring(err))
		end)

		it("should set pyworks_setup_complete flag", function()
			local pyworks = require("pyworks")

			pyworks.setup()

			assert.is_true(vim.g.pyworks_setup_complete, "setup() should set pyworks_setup_complete flag")
		end)

		it("should not run twice when called multiple times", function()
			local pyworks = require("pyworks")

			-- First setup should complete
			pyworks.setup()
			assert.is_true(vim.g.pyworks_setup_complete, "first setup should complete")

			-- Second setup should be a no-op (guard check)
			local ok, err = pcall(function()
				pyworks.setup()
				pyworks.setup()
			end)

			assert.is_true(ok, "subsequent setup() calls should not error: " .. tostring(err))
			assert.is_true(vim.g.pyworks_setup_complete, "flag should remain set")
		end)
	end)

	describe("commands", function()
		it("should register PyworksNewPython command after setup", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			-- Check if command exists
			local exists = vim.fn.exists(":PyworksNewPython") == 2

			assert.is_true(exists, "PyworksNewPython command should be registered")
		end)

		it("should register PyworksNewPythonNotebook command after setup", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			-- Check if command exists
			local exists = vim.fn.exists(":PyworksNewPythonNotebook") == 2

			assert.is_true(exists, "PyworksNewPythonNotebook command should be registered")
		end)

		it("should register PyworksSetup command after setup", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local exists = vim.fn.exists(":PyworksSetup") == 2

			assert.is_true(exists, "PyworksSetup command should be registered")
		end)

		it("should register PyworksHelp command after setup", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local exists = vim.fn.exists(":PyworksHelp") == 2

			assert.is_true(exists, "PyworksHelp command should be registered")
		end)

		it("should register PyworksDiagnostics command", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local exists = vim.fn.exists(":PyworksDiagnostics") == 2

			assert.is_true(exists, "PyworksDiagnostics command should be registered")
		end)
	end)

	describe("get_config", function()
		it("should return configuration after setup", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local config = pyworks.get_config()

			assert.is_table(config, "get_config() should return a table")
			assert.is_table(config.python, "config should have python section")
			assert.is_table(config.notifications, "config should have notifications section")
		end)

		it("should merge user config with defaults", function()
			local pyworks = require("pyworks")
			pyworks.setup({
				python = {
					use_uv = false,
				},
			})

			local config = pyworks.get_config()

			assert.equals(false, config.python.use_uv, "user config should override default")
			assert.equals(".venv", config.python.preferred_venv_name, "defaults should be preserved")
		end)
	end)

	describe("notebooks config", function()
		it("should default notebooks.lsp to silence", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local config = pyworks.get_config()
			assert.equals("silence", config.notebooks.lsp)
		end)

		it("should default md_formatter to a pandoc argv array", function()
			local pyworks = require("pyworks")
			pyworks.setup()

			local formatter = pyworks.get_config().notebooks.md_formatter
			assert.is_table(formatter)
			assert.equals("pandoc", formatter[1])
		end)

		it("should replace (not index-merge) a user md_formatter list", function()
			local pyworks = require("pyworks")
			pyworks.setup({
				notebooks = {
					md_formatter = { "prettier", "--parser", "markdown" },
				},
			})

			local formatter = pyworks.get_config().notebooks.md_formatter
			assert.equals(3, #formatter, "user list must not leak default tail entries")
			assert.equals("prettier", formatter[1])
			assert.equals("markdown", formatter[3])
		end)

		it("should accept valid lsp modes and warn without erroring on invalid ones", function()
			local pyworks = require("pyworks")

			pyworks.setup({ notebooks = { lsp = "detach" } })
			assert.equals("detach", pyworks.get_config().notebooks.lsp)

			-- invalid value must only warn (validate_config contract), not crash
			vim.g.pyworks_setup_complete = nil -- allow the second setup() to run
			local notifications_seen = {}
			local notify_orig = vim.notify
			vim.notify = function(msg, level)
				table.insert(notifications_seen, { msg = tostring(msg), level = level })
			end
			local ok = pcall(pyworks.setup, { notebooks = { lsp = "bogus" } })
			vim.notify = notify_orig

			assert.is_true(ok, "invalid notebooks.lsp must not error")
			local found = false
			for _, n in ipairs(notifications_seen) do
				if n.msg:match("notebooks%.lsp") then
					found = true
				end
			end
			assert.is_true(found, "expected a config warning mentioning notebooks.lsp")
		end)
	end)

	describe("packages config", function()
		it("should default packages.sync_scope to project", function()
			local pyworks = require("pyworks")
			pyworks.setup()
			assert.equals("project", pyworks.get_config().packages.sync_scope)
		end)

		it("should warn on an invalid sync_scope without erroring", function()
			local pyworks = require("pyworks")

			vim.g.pyworks_setup_complete = nil
			local notifications_seen = {}
			local notify_orig = vim.notify
			vim.notify = function(msg, level)
				table.insert(notifications_seen, { msg = tostring(msg), level = level })
			end
			local ok = pcall(pyworks.setup, { packages = { sync_scope = "bogus" } })
			vim.notify = notify_orig

			assert.is_true(ok, "invalid packages.sync_scope must not error")
			local found = false
			for _, n in ipairs(notifications_seen) do
				if n.msg:match("packages%.sync_scope") then
					found = true
				end
			end
			assert.is_true(found, "expected a config warning mentioning packages.sync_scope")
		end)
	end)

	describe("user config is never stomped (v0.4.1 no-stomp contract)", function()
		local saved_g = {}
		local notify_orig

		before_each(function()
			saved_g = {}
			for _, name in ipairs({
				"molten_image_provider",
				"molten_auto_open_output",
				"molten_virt_lines_off_by_1",
				"molten_output_win_max_height",
				"molten_virt_text_max_lines",
				"molten_output_win_max_width",
			}) do
				saved_g[name] = vim.g[name]
			end
			notify_orig = vim.notify
		end)

		after_each(function()
			for name, value in pairs(saved_g) do
				vim.g[name] = value
			end
			vim.notify = notify_orig
		end)

		it("configure_dependencies keeps pre-set molten globals", function()
			local pyworks = require("pyworks")
			vim.g.molten_auto_open_output = false -- user tuned this
			vim.g.molten_virt_lines_off_by_1 = true -- user tuned this (image overlap)
			vim.g.molten_output_win_max_height = 20

			pyworks.configure_dependencies({ skip_image = true, skip_jupytext = true })

			assert.is_false(vim.g.molten_auto_open_output, "user value must survive")
			assert.is_true(vim.g.molten_virt_lines_off_by_1, "user value must survive")
			assert.equals(20, vim.g.molten_output_win_max_height, "user value must survive")
		end)

		it("configure_dependencies fills unset molten globals with defaults", function()
			-- The molten block only runs when Molten is present; stub the
			-- remote command like detector_spec does for MoltenInit. Nil the
			-- globals first: earlier setup() tests leak deferred
			-- configure_dependencies runs and cross-test global state.
			vim.api.nvim_create_user_command("MoltenInit", function() end, { nargs = "?" })
			vim.g.molten_image_provider = nil
			vim.g.molten_output_win_max_height = nil

			local pyworks = require("pyworks")
			pyworks.configure_dependencies({ skip_image = true, skip_jupytext = true })

			pcall(vim.api.nvim_del_user_command, "MoltenInit")

			assert.equals("image.nvim", vim.g.molten_image_provider)
			assert.equals(40, vim.g.molten_output_win_max_height)
		end)

		it("skips image.nvim setup when the user has their own lazy config", function()
			-- Fake lazy's plugin registry with a user-spec that carries its
			-- own `config` — exactly what a real image.lua spec looks like.
			package.loaded["lazy.core.config"] = {
				plugins = {
					["image.nvim"] = { "3rd/image.nvim", config = function() end },
				},
			}

			local setup_calls = 0
			package.loaded["image"] = {
				state = nil,
				setup = function()
					setup_calls = setup_calls + 1
				end,
			}

			local pyworks = require("pyworks")
			pyworks.configure_dependencies({ skip_molten = true, skip_jupytext = true })

			package.loaded["lazy.core.config"] = nil
			package.loaded["image"] = nil

			assert.equals(0, setup_calls, "pyworks must not re-setup a user-configured image.nvim")
		end)
	end)

	describe("preferred_venv_name config", function()
		it("accepts a valid single-segment custom name", function()
			local notifications, config = setup_with_capture({ python = { preferred_venv_name = ".myvenv" } })
			assert.equals(".myvenv", config.python.preferred_venv_name)
			assert.is_false(has_warning(notifications, "preferred_venv_name"))
		end)

		it("warns and falls back to .venv on invalid names", function()
			local invalid_names = { 123, false, {}, "", "   ", "a/b", "a\\b", ".", ".." }
			for _, name in ipairs(invalid_names) do
				local notifications, config = setup_with_capture({ python = { preferred_venv_name = name } })
				assert.equals(
					".venv",
					config.python.preferred_venv_name,
					"invalid name " .. vim.inspect(name) .. " must fall back to .venv"
				)
				assert.is_true(
					has_warning(notifications, "preferred_venv_name"),
					"expected a config warning for " .. vim.inspect(name)
				)
			end
		end)

		it("setup_python_host resolves the configured venv during setup", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir .. "/.myvenv/bin", "p")
			local python_bin = temp_dir .. "/.myvenv/bin/python3"
			vim.fn.writefile({ "#!/bin/sh\nexit 0\n" }, python_bin)
			vim.uv.fs_chmod(python_bin, 493) -- 0755

			local saved_cwd = vim.fn.getcwd()
			local saved_host = vim.g.python3_host_prog
			local saved_package_path = package.path
			local repo_root = vim.fn.fnamemodify(saved_cwd, ":p")
			package.path = repo_root .. "lua/?.lua;" .. repo_root .. "lua/?/init.lua;" .. package.path
			vim.fn.chdir(temp_dir)
			local cwd = vim.fn.getcwd()
			local expected_python = cwd .. "/.myvenv/bin/python3"
			vim.g.python3_host_prog = nil

			local ok, err = pcall(function()
				local pyworks = require("pyworks")
				pyworks.setup({ python = { preferred_venv_name = ".myvenv", auto_install_essentials = false } })
				assert.equals(".myvenv", pyworks.get_config().python.preferred_venv_name)
				assert.equals(expected_python, vim.g.python3_host_prog)
				local project_dir, venv_path = require("pyworks.utils").get_project_paths()
				assert.equals(cwd, project_dir)
				assert.equals(cwd .. "/.myvenv", venv_path)
			end)

			vim.fn.chdir(saved_cwd)
			package.path = saved_package_path
			vim.g.python3_host_prog = saved_host
			vim.fn.delete(temp_dir, "rf")
			assert.is_true(ok, tostring(err))
		end)
	end)

	describe("cell_marker config", function()
		it("accepts a valid custom marker", function()
			local notifications, config = setup_with_capture({ cell_marker = "# COMMAND ----------" })
			assert.equals("# COMMAND ----------", config.cell_marker)
			assert.equals("# COMMAND ----------", require("pyworks.core.cell_engine").get_marker())
			assert.is_false(has_warning(notifications, "cell_marker"))
		end)

		it("warns and falls back to default on invalid markers", function()
			local invalid_markers = { 123, false, {}, "", "   ", "# %%\n" }
			for _, marker in ipairs(invalid_markers) do
				local notifications, config = setup_with_capture({ cell_marker = marker })
				assert.equals(
					"# %%",
					config.cell_marker,
					"invalid marker " .. vim.inspect(marker) .. " must fall back to # %%"
				)
				assert.equals("# %%", require("pyworks.core.cell_engine").get_marker())
				assert.is_true(
					has_warning(notifications, "cell_marker"),
					"expected a config warning for " .. vim.inspect(marker)
				)
			end
		end)
	end)

	describe("cache config validation", function()
		it("warns on non-numeric, non-positive, and non-finite TTLs without erroring", function()
			local invalid_values = { "oops", 0, -5, math.huge, 0 / 0 }
			for _, value in ipairs(invalid_values) do
				local notifications = setup_with_capture({ cache = { kernel_list = value } })
				assert.is_true(
					has_warning(notifications, "cache%.kernel_list"),
					"expected a config warning for " .. vim.inspect(value)
				)
			end
		end)

		it("ignores an invalid cache TTL so set/get still works", function()
			local notifications = setup_with_capture({ cache = { kernel_list = "oops" } })
			assert.is_true(has_warning(notifications, "cache%.kernel_list"))
			local cache = require("pyworks.core.cache")
			assert.has_no.errors(function()
				cache.set("kernel_list_probe", "ok")
			end)
			assert.equals("ok", cache.get("kernel_list_probe"))
		end)
	end)

	describe("list replacement", function()
		it("replaces python.essentials wholesale (shorter and empty)", function()
			local _, config = setup_with_capture({ python = { essentials = { "pynvim" } } })
			assert.same({ "pynvim" }, config.python.essentials)

			local _, empty_config = setup_with_capture({ python = { essentials = {} } })
			assert.same({}, empty_config.python.essentials)

			-- module-level python.configure has the same replace semantics
			package.loaded["pyworks.languages.python"] = nil
			local python = require("pyworks.languages.python")
			python.configure({ essentials = { "only_pkg" } })
			assert.same({ "only_pkg" }, python._get_config().essentials)
			python.configure({ essentials = {} })
			assert.same({}, python._get_config().essentials)
		end)

		it("replaces packages.custom_package_prefixes wholesale (shorter and empty)", function()
			local _, config = setup_with_capture({ packages = { custom_package_prefixes = { "^only_" } } })
			assert.same({ "^only_" }, config.packages.custom_package_prefixes)
			local packages = require("pyworks.core.packages")
			assert.is_false(packages.is_custom_package("my_thing", "python"))
			assert.is_true(packages.is_custom_package("only_thing", "python"))

			local _, empty_config = setup_with_capture({ packages = { custom_package_prefixes = {} } })
			assert.same({}, empty_config.packages.custom_package_prefixes)
		end)

		it("packages.configure module-level replaces arrays", function()
			package.loaded["pyworks.core.packages"] = nil
			local packages = require("pyworks.core.packages")
			packages.configure({ custom_package_prefixes = { "^only_" } })
			assert.is_false(packages.is_custom_package("my_thing", "python"))
			assert.is_true(packages.is_custom_package("only_thing", "python"))
			packages.configure({ custom_package_prefixes = {} })
			assert.is_false(packages.is_custom_package("only_thing", "python"))
		end)
	end)
end)
