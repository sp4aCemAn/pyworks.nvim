-- Test suite for pyworks init module
-- Tests setup function and command registration

describe("pyworks", function()
	-- Reset state before each test
	before_each(function()
		-- Clear setup flag to allow re-running setup
		vim.g.pyworks_setup_complete = nil
		-- Clear any cached modules
		package.loaded["pyworks"] = nil
		package.loaded["pyworks.init"] = nil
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
			require("pyworks")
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
end)
