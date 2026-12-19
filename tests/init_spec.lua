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
			vim.g.molten_virt_lines_off_by_1 = nil

			local pyworks = require("pyworks")
			pyworks.configure_dependencies({ skip_image = true, skip_jupytext = true })

			pcall(vim.api.nvim_del_user_command, "MoltenInit")

			assert.equals("image.nvim", vim.g.molten_image_provider)
			assert.equals(40, vim.g.molten_output_win_max_height)
			assert.is_nil(vim.g.molten_virt_lines_off_by_1, "pyworks must no longer default molten_virt_lines_off_by_1")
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

	describe("Slice 2 config schema defaults", function()
		it("provides proposed image/output/execution/ui defaults and preserves existing sections", function()
			local _, config = setup_with_capture()
			assert.same({
				enabled = true,
				backend = "auto",
				overlap_clear = true,
				tmux_active_window_only = true,
				tmux_poll_ms = 500,
				tmux_toolbox_repair = "auto",
				max_width = 150,
				max_height = 40,
			}, config.image)
			assert.same({ text = "inline", error = "float", image = "inline" }, config.output.surfaces)
			assert.same({
				mode = "reserve",
				max_text_lines = 500,
				max_height = 30,
				max_height_pct = 60,
				max_width = 0,
				min_height = 4,
				max_figures = 3,
				caption = true,
			}, config.output.inline)
			assert.equals(true, config.output.float.enabled)
			assert.equals("manual", config.output.float.focus)
			assert.equals(true, config.output.float.auto_close)
			assert.equals("rounded", config.output.float.border)
			assert.equals("on-error", config.output.float.error.mode)
			assert.equals(true, config.output.float.error.history)
			assert.equals("off", config.output.float.text.auto_open)
			assert.equals("off", config.output.float.image.auto_open)
			assert.same({
				enabled = false,
				kind = "split",
				position = "right",
				size = 60,
				auto_open = "never",
				focus = false,
				figures = "thumbnails",
				wrap = true,
				border = "rounded",
				width = 80,
				max_width_pct = 90,
				max_height = 20,
				max_height_pct = 50,
			}, config.output.panel)
			assert.same({ enabled = true, dir = nil, keep_history = false }, config.output.artifacts)
			assert.equals(true, config.output.stale_on_edit)
			assert.same({
				transport = "auto",
				cell_timeout_ms = 30000,
				on_timeout = "continue",
				abort_run_all_on_repeat = true,
				auto_init = true,
				ready_hook = "pandas_width",
				poll_interval_ms = 100,
			}, config.execution)
			assert.same({ bold = true, colors = {} }, config.ui.cell_header)
			assert.equals(false, config.skip_keymaps)
			assert.equals(false, config.skip_jupytext)
			assert.is_nil(config.auto_detect)
			assert.is_table(config.python)
			assert.is_table(config.notebooks)
			assert.is_table(config.keymaps)
			assert.is_table(config.molten)
		end)

		it("accepts valid non-default schema values", function()
			local notifications, config = setup_with_capture({
				output = {
					surfaces = { text = "inline", error = "notify", image = "placeholder" },
					inline = { mode = "placeholder", max_text_lines = 2, max_figures = 0 },
					float = { enabled = true, focus = "never", text = { auto_open = "manual" } },
					panel = {
						enabled = true,
						kind = "float",
						position = "left",
						size = 30,
						auto_open = "on-run",
						figures = "paths",
					},
				},
				image = { enabled = true, backend = "sixel", tmux_toolbox_repair = false, tmux_poll_ms = 0 },
				execution = { transport = "molten", on_timeout = "interrupt", ready_hook = false },
				ui = {
					cell_header = {
						bold = false,
						colors = {
							idle = "#112233",
							success = { fg = "#00aa00", bold = false },
							error = { link = "DiagnosticError" },
						},
					},
				},
			})
			assert.is_false(has_warning(notifications, "should be"))
			assert.equals("notify", config.output.surfaces.error)
			assert.equals("placeholder", config.output.surfaces.image)
			assert.equals("placeholder", config.output.inline.mode)
			assert.equals(2, config.output.inline.max_text_lines)
			assert.equals(0, config.output.inline.max_figures)
			assert.equals("never", config.output.float.focus)
			assert.equals("manual", config.output.float.text.auto_open)
			assert.equals("float", config.output.panel.kind)
			assert.equals("left", config.output.panel.position)
			assert.equals("sixel", config.image.backend)
			assert.equals(false, config.image.tmux_toolbox_repair)
			assert.equals(0, config.image.tmux_poll_ms)
			assert.equals("interrupt", config.execution.on_timeout)
			assert.equals(false, config.ui.cell_header.bold)
			assert.equals("#112233", config.ui.cell_header.colors.idle)
			assert.same({ fg = "#00aa00", bold = false }, config.ui.cell_header.colors.success)
			assert.same({ link = "DiagnosticError" }, config.ui.cell_header.colors.error)
		end)
	end)

	describe("Slice 2 config validation warn+fallback", function()
		local cases = {
			{
				name = "surfaces.text enum",
				opts = { output = { surfaces = { text = "bogus" } } },
				path = "surfaces%.text",
				get = function(c)
					return c.output.surfaces.text
				end,
				expected = "inline",
			},
			{
				name = "surfaces.error enum",
				opts = { output = { surfaces = { error = "bogus" } } },
				path = "surfaces%.error",
				get = function(c)
					return c.output.surfaces.error
				end,
				expected = "float",
			},
			{
				name = "surfaces.image enum",
				opts = { output = { surfaces = { image = "notify" } } },
				path = "surfaces%.image",
				get = function(c)
					return c.output.surfaces.image
				end,
				expected = "inline",
			},
			{
				name = "inline.mode enum",
				opts = { output = { inline = { mode = "bogus" } } },
				path = "inline%.mode",
				get = function(c)
					return c.output.inline.mode
				end,
				expected = "reserve",
			},
			{
				name = "inline.max_text_lines < 2",
				opts = { output = { inline = { max_text_lines = 1 } } },
				path = "inline%.max_text_lines",
				get = function(c)
					return c.output.inline.max_text_lines
				end,
				expected = 500,
			},
			{
				name = "inline.max_height_pct range",
				opts = { output = { inline = { max_height_pct = 101 } } },
				path = "inline%.max_height_pct",
				get = function(c)
					return c.output.inline.max_height_pct
				end,
				expected = 60,
			},
			{
				name = "inline.max_figures negative",
				opts = { output = { inline = { max_figures = -1 } } },
				path = "inline%.max_figures",
				get = function(c)
					return c.output.inline.max_figures
				end,
				expected = 3,
			},
			{
				name = "float.enabled bool",
				opts = { output = { float = { enabled = "yes" } } },
				path = "output%.float%.enabled",
				get = function(c)
					return c.output.float.enabled
				end,
				expected = true,
			},
			{
				name = "float.focus enum",
				opts = { output = { float = { focus = "always" } } },
				path = "float%.focus",
				get = function(c)
					return c.output.float.focus
				end,
				expected = "manual",
			},
			{
				name = "float.error.mode enum",
				opts = { output = { float = { error = { mode = "bogus" } } } },
				path = "float%.error%.mode",
				get = function(c)
					return c.output.float.error.mode
				end,
				expected = "on-error",
			},
			{
				name = "float.width positive",
				opts = { output = { float = { width = 0 } } },
				path = "float%.width",
				get = function(c)
					return c.output.float.width
				end,
				expected = 80,
			},
			{
				name = "panel.kind enum",
				opts = { output = { panel = { kind = "bogus" } } },
				path = "panel%.kind",
				get = function(c)
					return c.output.panel.kind
				end,
				expected = "split",
			},
			{
				name = "panel.size positive",
				opts = { output = { panel = { size = -5 } } },
				path = "panel%.size",
				get = function(c)
					return c.output.panel.size
				end,
				expected = 60,
			},
			{
				name = "panel.auto_open enum",
				opts = { output = { panel = { auto_open = "bogus" } } },
				path = "panel%.auto_open",
				get = function(c)
					return c.output.panel.auto_open
				end,
				expected = "never",
			},
			{
				name = "panel.figures enum",
				opts = { output = { panel = { figures = "bogus" } } },
				path = "panel%.figures",
				get = function(c)
					return c.output.panel.figures
				end,
				expected = "thumbnails",
			},
			{
				name = "image.backend enum",
				opts = { image = { backend = "bogus" } },
				path = "image%.backend",
				get = function(c)
					return c.image.backend
				end,
				expected = "auto",
			},
			{
				name = "image.tmux_poll_ms negative",
				opts = { image = { tmux_poll_ms = -1 } },
				path = "image%.tmux_poll_ms",
				get = function(c)
					return c.image.tmux_poll_ms
				end,
				expected = 500,
			},
			{
				name = "image.max_height positive",
				opts = { image = { max_height = 0 } },
				path = "image%.max_height",
				get = function(c)
					return c.image.max_height
				end,
				expected = 40,
			},
			{
				name = "execution.transport enum",
				opts = { execution = { transport = "bogus" } },
				path = "execution%.transport",
				get = function(c)
					return c.execution.transport
				end,
				expected = "auto",
			},
			{
				name = "execution.cell_timeout_ms positive",
				opts = { execution = { cell_timeout_ms = 0 } },
				path = "execution%.cell_timeout_ms",
				get = function(c)
					return c.execution.cell_timeout_ms
				end,
				expected = 30000,
			},
			{
				name = "execution.on_timeout enum",
				opts = { execution = { on_timeout = "bogus" } },
				path = "execution%.on_timeout",
				get = function(c)
					return c.execution.on_timeout
				end,
				expected = "continue",
			},
			{
				name = "execution.poll_interval_ms positive",
				opts = { execution = { poll_interval_ms = 0 } },
				path = "execution%.poll_interval_ms",
				get = function(c)
					return c.execution.poll_interval_ms
				end,
				expected = 100,
			},
			{
				name = "ui.cell_header.bold bool",
				opts = { ui = { cell_header = { bold = "yes" } } },
				path = "cell_header%.bold",
				get = function(c)
					return c.ui.cell_header.bold
				end,
				expected = true,
			},
			{
				name = "ui.cell_header.colors hex",
				opts = { ui = { cell_header = { colors = { idle = "red" } } } },
				path = "colors%.idle",
				get = function(c)
					return c.ui.cell_header.colors.idle
				end,
				expected = nil,
			},
			{
				name = "ui.cell_header.colors mixed link",
				opts = { ui = { cell_header = { colors = { error = { link = "Error", bold = true } } } } },
				path = "colors%.error",
				get = function(c)
					return c.ui.cell_header.colors.error
				end,
				expected = nil,
			},
			{
				name = "ui.cell_header.colors unknown state",
				opts = { ui = { cell_header = { colors = { bogus = "#ff0000" } } } },
				path = "colors%.bogus",
				get = function(c)
					return c.ui.cell_header.colors.bogus
				end,
				expected = nil,
			},
			{
				name = "skip_keymaps boolean",
				opts = { skip_keymaps = "yes" },
				path = "skip_keymaps",
				get = function(c)
					return c.skip_keymaps
				end,
				expected = false,
			},
			{
				name = "skip_jupytext boolean",
				opts = { skip_jupytext = 1 },
				path = "skip_jupytext",
				get = function(c)
					return c.skip_jupytext
				end,
				expected = false,
			},
			{
				name = "output.stale_on_edit bool",
				opts = { output = { stale_on_edit = "yes" } },
				path = "output%.stale_on_edit",
				get = function(c)
					return c.output.stale_on_edit
				end,
				expected = true,
			},
			{
				name = "image.overlap_clear bool",
				opts = { image = { overlap_clear = 1 } },
				path = "image%.overlap_clear",
				get = function(c)
					return c.image.overlap_clear
				end,
				expected = true,
			},
			{
				name = "image.tmux_active_window_only bool",
				opts = { image = { tmux_active_window_only = "yes" } },
				path = "image%.tmux_active_window_only",
				get = function(c)
					return c.image.tmux_active_window_only
				end,
				expected = true,
			},
			{
				name = "image.tmux_toolbox_repair enum/bool",
				opts = { image = { tmux_toolbox_repair = "sometimes" } },
				path = "image%.tmux_toolbox_repair",
				get = function(c)
					return c.image.tmux_toolbox_repair
				end,
				expected = "auto",
			},
			{
				name = "image.max_width positive",
				opts = { image = { max_width = 0 } },
				path = "image%.max_width",
				get = function(c)
					return c.image.max_width
				end,
				expected = 150,
			},
			{
				name = "inline.caption bool",
				opts = { output = { inline = { caption = "yes" } } },
				path = "inline%.caption",
				get = function(c)
					return c.output.inline.caption
				end,
				expected = true,
			},
			{
				name = "inline.min_height positive",
				opts = { output = { inline = { min_height = 0 } } },
				path = "inline%.min_height",
				get = function(c)
					return c.output.inline.min_height
				end,
				expected = 4,
			},
			{
				name = "inline.max_width non-negative",
				opts = { output = { inline = { max_width = -1 } } },
				path = "inline%.max_width",
				get = function(c)
					return c.output.inline.max_width
				end,
				expected = 0,
			},
			{
				name = "execution.abort_run_all_on_repeat bool",
				opts = { execution = { abort_run_all_on_repeat = "yes" } },
				path = "execution%.abort_run_all_on_repeat",
				get = function(c)
					return c.execution.abort_run_all_on_repeat
				end,
				expected = true,
			},
			{
				name = "execution.auto_init bool",
				opts = { execution = { auto_init = 1 } },
				path = "execution%.auto_init",
				get = function(c)
					return c.execution.auto_init
				end,
				expected = true,
			},
			{
				name = "execution.ready_hook string/boolean",
				opts = { execution = { ready_hook = 123 } },
				path = "execution%.ready_hook",
				get = function(c)
					return c.execution.ready_hook
				end,
				expected = "pandas_width",
			},
		}
		for _, case in ipairs(cases) do
			it("warns and falls back for " .. case.name, function()
				local notifications, config = setup_with_capture(case.opts)
				assert.is_true(
					has_warning(notifications, case.path),
					"expected warning mentioning " .. case.path .. " for " .. case.name
				)
				assert.same(case.expected, case.get(config))
			end)
		end

		it("falls back cross-field surfaces with warnings naming dotted keys", function()
			local notifications, config = setup_with_capture({
				output = {
					surfaces = { text = "float", error = "split", image = "split" },
				},
			})
			assert.is_true(has_warning(notifications, "output%.surfaces%.text"))
			assert.is_true(has_warning(notifications, "output%.surfaces%.error"))
			assert.is_true(has_warning(notifications, "output%.surfaces%.image"))
			assert.equals("inline", config.output.surfaces.text, "Molten-era text falls back to inline")
			assert.equals(
				"float",
				config.output.surfaces.error,
				"split while panel disabled falls back to kind default"
			)
			assert.equals("inline", config.output.surfaces.image)
		end)

		it("gates text/image float on output.float.enabled while keeping split when panel enabled", function()
			local notifications, config = setup_with_capture({
				output = {
					surfaces = { text = "inline", error = "float", image = "float" },
					float = { enabled = false },
					panel = { enabled = true },
				},
			})
			assert.is_true(has_warning(notifications, "output%.surfaces%.image"))
			assert.is_true(has_warning(notifications, "output%.float%.enabled"))
			assert.equals("inline", config.output.surfaces.image)

			local notifications2, config2 = setup_with_capture({
				output = {
					surfaces = { image = "split" },
					panel = { enabled = true },
				},
			})
			assert.is_false(has_warning(notifications2, "output%.surfaces%.image"))
			assert.equals("split", config2.output.surfaces.image)
		end)

		it("normalizes an invalid execution.transport before the text cross-field fallback", function()
			local notifications, config = setup_with_capture({
				execution = { transport = "bogus" },
				output = { surfaces = { text = "float" } },
			})
			assert.is_true(has_warning(notifications, "execution%.transport"))
			assert.is_true(has_warning(notifications, "output%.surfaces%.text"))
			assert.equals("auto", config.execution.transport)
			assert.equals("inline", config.output.surfaces.text)
		end)

		it("warns on an invalid output.float.enabled type with its own dotted key", function()
			local notifications, config = setup_with_capture({ output = { float = { enabled = "yes" } } })
			assert.is_true(has_warning(notifications, "output%.float%.enabled should be boolean"))
			assert.equals(true, config.output.float.enabled)
			assert.is_false(has_warning(notifications, "requires output%.float%.enabled"))
		end)

		it("warns and falls back on non-table section/subsection shapes", function()
			local shape_cases = {
				{
					path = "python",
					opts = { python = "bad" },
					check = function(c)
						assert.equals(".venv", c.python.preferred_venv_name)
					end,
				},
				{
					path = "packages",
					opts = { packages = "bad" },
					check = function(c)
						assert.equals("project", c.packages.sync_scope)
					end,
				},
				{
					path = "cache",
					opts = { cache = "bad" },
					check = function(c)
						assert.equals(60, c.cache.kernel_list)
					end,
				},
				{
					path = "notifications",
					opts = { notifications = "bad" },
					check = function(c)
						assert.equals(true, c.notifications.show_progress)
					end,
				},
				{
					path = "notebooks",
					opts = { notebooks = "bad" },
					check = function(c)
						assert.equals("silence", c.notebooks.lsp)
					end,
				},
				{
					path = "keymaps",
					opts = { keymaps = "bad" },
					check = function(c)
						assert.equals("<leader>jl", c.keymaps.run_line)
					end,
				},
				{
					path = "molten",
					opts = { molten = "bad" },
					check = function(c)
						assert.equals(500, c.molten.virt_text_max_lines)
					end,
				},
				{
					path = "output",
					opts = { output = "bad" },
					check = function(c)
						assert.equals(500, c.output.inline.max_text_lines)
					end,
				},
				{
					path = "output.surfaces",
					opts = { output = { surfaces = "bad" } },
					check = function(c)
						assert.equals("inline", c.output.surfaces.text)
					end,
				},
				{
					path = "output.float",
					opts = { output = { float = "bad" } },
					check = function(c)
						assert.equals(true, c.output.float.enabled)
						assert.equals("manual", c.output.float.focus)
					end,
				},
				{
					path = "output.panel",
					opts = { output = { panel = "bad" } },
					check = function(c)
						assert.equals(false, c.output.panel.enabled)
					end,
				},
				{
					path = "output.artifacts",
					opts = { output = { artifacts = "bad" } },
					check = function(c)
						assert.equals(true, c.output.artifacts.enabled)
					end,
				},
				{
					path = "image",
					opts = { image = "bad" },
					check = function(c)
						assert.equals(true, c.image.enabled)
					end,
				},
				{
					path = "execution",
					opts = { execution = "bad" },
					check = function(c)
						assert.equals("auto", c.execution.transport)
					end,
				},
				{
					path = "ui",
					opts = { ui = "bad" },
					check = function(c)
						assert.equals(true, c.ui.cell_header.bold)
					end,
				},
				{
					path = "ui.cell_header",
					opts = { ui = { cell_header = "bad" } },
					check = function(c)
						assert.equals(true, c.ui.cell_header.bold)
					end,
				},
			}
			for _, case in ipairs(shape_cases) do
				local notifications, config = setup_with_capture(case.opts)
				local warning_path = case.warning_path or case.path
				local pattern = vim.pesc(warning_path) .. " should be a table"
				assert.is_true(
					has_warning(notifications, pattern),
					"expected warning '" .. pattern .. "' for non-table " .. warning_path
				)
				case.check(config)
			end
		end)
	end)

	describe("Slice 2 legacy migration", function()
		it("migrates image_backend, skip_image, skip_molten and molten.virt_text_max_lines with notices", function()
			local notifications, config = setup_with_capture({
				image_backend = "ueberzug",
				skip_image = true,
				skip_molten = true,
				molten = { virt_text_max_lines = 800 },
				skip_keymaps = true,
				skip_jupytext = true,
			})
			assert.equals("ueberzug", config.image.backend)
			assert.equals(false, config.image.enabled)
			assert.equals("none", config.execution.transport)
			assert.equals(800, config.output.inline.max_text_lines)
			assert.equals(800, config.molten.virt_text_max_lines)
			assert.is_true(config.skip_keymaps)
			assert.is_true(config.skip_jupytext)
			assert.is_nil(config.image_backend)
			assert.is_nil(config.skip_image)
			assert.is_nil(config.skip_molten)
			assert.is_nil(config.auto_detect)
			assert.is_true(has_warning(notifications, "image_backend is deprecated"))
			assert.is_true(has_warning(notifications, "skip_image is deprecated"))
			assert.is_true(has_warning(notifications, "skip_molten is deprecated"))
			assert.is_true(has_warning(notifications, "molten%.virt_text_max_lines is deprecated"))
		end)

		it("new keys win when both legacy and new options are provided", function()
			local notifications, config = setup_with_capture({
				image_backend = "ueberzug",
				image = { backend = "sixel", enabled = true },
				skip_image = true,
				skip_molten = true,
				execution = { transport = "molten" },
				molten = { virt_text_max_lines = 800 },
				output = { inline = { max_text_lines = 300 } },
			})
			assert.equals("sixel", config.image.backend)
			assert.equals(true, config.image.enabled)
			assert.equals("molten", config.execution.transport)
			assert.equals(300, config.output.inline.max_text_lines)
			assert.equals(300, config.molten.virt_text_max_lines)
			assert.is_true(has_warning(notifications, "image_backend ignored"))
			assert.is_true(has_warning(notifications, "skip_image ignored"))
			assert.is_true(has_warning(notifications, "skip_molten ignored"))
			assert.is_true(has_warning(notifications, "molten%.virt_text_max_lines ignored"))
		end)

		it("warns and falls back on invalid legacy alias types", function()
			local notifications, config = setup_with_capture({
				skip_image = "yes",
				skip_molten = "yes",
				molten = { virt_text_max_lines = "lots" },
			})
			assert.is_true(has_warning(notifications, "skip_image should be boolean"))
			assert.is_true(has_warning(notifications, "skip_molten should be boolean"))
			assert.is_true(has_warning(notifications, "molten%.virt_text_max_lines should be a number"))
			assert.is_true(has_warning(notifications, "output%.inline%.max_text_lines"))
			assert.equals(true, config.image.enabled)
			assert.equals("auto", config.execution.transport)
			assert.equals(500, config.output.inline.max_text_lines)
			assert.equals(500, config.molten.virt_text_max_lines)
			assert.is_nil(config.skip_image)
			assert.is_nil(config.skip_molten)
		end)
	end)

	describe("Slice 2 merged-config plumbing (F10)", function()
		it(
			"passes only normalized merged config to dependencies, visibility, keymaps and configure_dependencies",
			function()
				local calls = {}
				local notifications = {}
				local orig_notify = vim.notify
				local orig_defer = vim.defer_fn
				local deps = require("pyworks.dependencies")
				local vis = require("pyworks.image.visibility")
				local km = require("pyworks.keymaps")
				local orig_dep_setup, orig_dep_img = deps.setup, deps.configure_image
				local orig_vis_setup, orig_vis_refresh = vis.setup, vis.refresh
				local orig_km_setup = km.setup_global_keymaps
				local pyworks = require("pyworks")
				local orig_configure_deps = pyworks.configure_dependencies
				local saved_molten_max = vim.g.molten_virt_text_max_lines
				vim.g.molten_virt_text_max_lines = nil

				local ok, err = pcall(function()
					vim.notify = function(msg)
						notifications[#notifications + 1] = tostring(msg)
					end
					vim.defer_fn = function(fn)
						fn()
						return 1
					end
					deps.setup = function(o)
						calls.dependencies_setup = o
					end
					deps.configure_image = function(o)
						calls.configure_image = o
						return true, "stub", { did_setup = false }
					end
					vis.setup = function(o)
						calls.visibility_setup = o
						return true
					end
					vis.refresh = function() end
					km.setup_global_keymaps = function(o)
						calls.keymap_setup = o
					end
					pyworks.configure_dependencies = function(o)
						calls.configure_dependencies = o
						return orig_configure_deps(o)
					end
					pyworks.setup({
						image_backend = "ueberzug",
						skip_jupytext = true,
						output = { surfaces = { error = "bogus" }, inline = { max_text_lines = 222 } },
					})
				end)

				deps.setup, deps.configure_image = orig_dep_setup, orig_dep_img
				vis.setup, vis.refresh = orig_vis_setup, orig_vis_refresh
				km.setup_global_keymaps = orig_km_setup
				pyworks.configure_dependencies = orig_configure_deps
				vim.defer_fn = orig_defer
				vim.notify = orig_notify
				vim.g.molten_virt_text_max_lines = saved_molten_max

				assert.is_true(ok, tostring(err))
				for _, name in ipairs({
					"dependencies_setup",
					"configure_dependencies",
					"configure_image",
					"visibility_setup",
					"keymap_setup",
				}) do
					local got = calls[name]
					assert.is_table(got, name .. " must receive a config table")
					assert.equals("ueberzug", got.image.backend, name .. " must receive normalized image.backend")
					assert.equals("float", got.output.surfaces.error, name .. " must receive normalized surfaces.error")
					assert.equals(222, got.output.inline.max_text_lines, name .. " must receive merged max_text_lines")
					assert.equals(true, got.skip_jupytext)
					assert.is_nil(got.image_backend, name .. " must not receive raw legacy keys")
					assert.is_table(got.image)
					assert.is_table(got.output)
					assert.is_table(got.execution)
					assert.is_table(got.ui)
				end
				-- setup() wrote the merged max_text_lines as the early molten default.
				-- (Restored above; assert via the consumer config instead of leaking.)
				assert.is_true(
					has_warning({ { msg = table.concat(notifications, "\n") } }, "image_backend is deprecated")
				)
				assert.is_true(has_warning({ { msg = table.concat(notifications, "\n") } }, "surfaces%.error"))
			end
		)
	end)

	describe("Slice 2 config isolation and partial callers", function()
		it("does not mutate default_config or alias defaults through prepare_config/get_config", function()
			local pyworks = require("pyworks")
			local notifications = {}
			local notify_orig = vim.notify
			vim.notify = function(msg)
				table.insert(notifications, tostring(msg))
			end
			local ok, err = pcall(function()
				pyworks.setup({
					skip_image = true,
					skip_molten = true,
					skip_jupytext = true,
					molten = { virt_text_max_lines = 777 },
				})
			end)
			assert.is_true(ok, tostring(err))
			local cfg1 = pyworks.get_config()
			assert.is_false(cfg1.image.enabled)
			assert.equals("none", cfg1.execution.transport)
			assert.equals(777, cfg1.output.inline.max_text_lines)

			-- Mutating the returned config must not mutate defaults either.
			cfg1.image.max_width = 9999
			cfg1.output.float.focus = "never"
			cfg1.ui.cell_header.colors.idle = "#123456"

			vim.g.pyworks_setup_complete = nil
			local ok2, err2 = pcall(pyworks.setup, { skip_jupytext = true })
			vim.notify = notify_orig
			assert.is_true(ok2, tostring(err2))
			local cfg2 = pyworks.get_config()
			assert.equals(true, cfg2.image.enabled, "skip_image alias must not mutate default image.enabled")
			assert.equals(150, cfg2.image.max_width, "get_config must not alias default image table")
			assert.equals("auto", cfg2.execution.transport, "skip_molten alias must not mutate default transport")
			assert.equals(500, cfg2.output.inline.max_text_lines, "legacy alias must not mutate default inline table")
			assert.equals(500, cfg2.molten.virt_text_max_lines)
			assert.equals("manual", cfg2.output.float.focus, "get_config must not alias default float table")
			assert.is_nil(cfg2.ui.cell_header.colors.idle, "get_config must not alias default colors table")
		end)

		it("normalizes a partial table that happens to contain merged-looking sections", function()
			local pyworks = require("pyworks")
			local deps = require("pyworks.dependencies")
			local orig_configure_image = deps.configure_image
			local captured
			deps.configure_image = function(cfg)
				captured = cfg
				return false, "stub", { did_setup = false }
			end
			local made_molten = false
			if vim.fn.exists(":MoltenInit") == 0 then
				vim.api.nvim_create_user_command("MoltenInit", function() end, { nargs = "?" })
				made_molten = true
			end
			local molten_globals = {
				"molten_image_provider",
				"molten_auto_open_output",
				"molten_virt_text_output",
				"molten_output_win_max_height",
				"molten_virt_text_max_lines",
				"molten_output_win_max_width",
				"molten_output_crop_border",
				"molten_wrap_output",
				"molten_output_show_more",
				"molten_output_win_border",
				"molten_auto_open_html_in_browser",
				"molten_auto_image_popup",
				"molten_tick_rate",
			}
			local saved_globals = {}
			for _, name in ipairs(molten_globals) do
				saved_globals[name] = vim.g[name]
				vim.g[name] = nil
			end

			local ok, err = pcall(pyworks.configure_dependencies, {
				output = { surfaces = {} },
				image = { enabled = false },
				execution = { ready_hook = false },
				ui = {},
				skip_jupytext = true,
			})

			deps.configure_image = orig_configure_image
			if made_molten then
				pcall(vim.api.nvim_del_user_command, "MoltenInit")
			end
			for name, value in pairs(saved_globals) do
				vim.g[name] = value
			end

			assert.is_true(ok, tostring(err))
			assert.is_table(captured)
			assert.equals("inline", captured.output.surfaces.text)
			assert.equals("float", captured.output.surfaces.error)
			assert.equals("inline", captured.output.surfaces.image)
			assert.equals("reserve", captured.output.inline.mode)
			assert.equals(500, captured.output.inline.max_text_lines)
			assert.equals(true, captured.output.float.enabled)
			assert.equals(false, captured.output.panel.enabled)
			assert.equals(false, captured.image.enabled)
			assert.equals("auto", captured.execution.transport)
			assert.equals("continue", captured.execution.on_timeout)
			assert.equals(true, captured.ui.cell_header.bold)
		end)
	end)
end)
