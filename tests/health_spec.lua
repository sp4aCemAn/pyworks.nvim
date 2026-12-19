-- Tests for pyworks.health: vim.health.info() takes a single message (no
-- advice table), advisories are inlined, and venv display honors config.

describe("health", function()
	local health
	local calls
	local stubs
	local saved

	local function record(kind)
		return function(...)
			local args = { ... }
			table.insert(calls[kind], args)
		end
	end

	local function messages(kind)
		local out = {}
		for _, args in ipairs(calls[kind]) do
			table.insert(out, tostring(args[1]))
		end
		return out
	end

	before_each(function()
		saved = {
			health = package.loaded["pyworks.health"],
			utils = package.loaded["pyworks.utils"],
			dependencies = package.loaded["pyworks.dependencies"],
			python = package.loaded["pyworks.languages.python"],
			jupytext = package.loaded["pyworks.notebook.jupytext"],
			cache = package.loaded["pyworks.core.cache"],
			state = package.loaded["pyworks.core.state"],
			pyworks = package.loaded["pyworks"],
			vim_health = vim.health,
			executable = vim.fn.executable,
			loaded_pyworks = vim.g.loaded_pyworks,
			setup_complete = vim.g.pyworks_setup_complete,
			host_prog = vim.g.python3_host_prog,
		}

		calls = { start = {}, ok = {}, warn = {}, error = {}, info = {} }
		vim.health = {
			start = record("start"),
			ok = record("ok"),
			warn = record("warn"),
			error = record("error"),
			info = record("info"),
		}

		stubs = {
			has_venv = false,
			jupytext_installed = false,
			project_dir = "/proj",
			venv_path = "/proj/.venv",
			preferred_venv_name = ".venv",
		}

		package.loaded["pyworks.utils"] = {
			system_with_timeout = function()
				return true, "Python 3.12.0\n", ""
			end,
			get_project_paths = function()
				return stubs.project_dir, stubs.venv_path
			end,
		}
		package.loaded["pyworks.dependencies"] = {
			check_health = function()
				return { "OK: molten-nvim: Installed and loaded", "ERROR: image.nvim: Not available" }
			end,
		}
		package.loaded["pyworks.languages.python"] = {
			has_venv = function()
				return stubs.has_venv
			end,
			is_package_installed = function()
				return true
			end,
		}
		package.loaded["pyworks.notebook.jupytext"] = {
			is_jupytext_installed = function()
				return stubs.jupytext_installed
			end,
		}
		package.loaded["pyworks.core.cache"] = {
			stats = function()
				return { total = 0, active = 0, expired = 0 }
			end,
		}
		package.loaded["pyworks.core.state"] = {
			get_session_duration = function()
				return 0
			end,
		}
		package.loaded["pyworks"] = {
			get_config = function()
				return { python = { preferred_venv_name = stubs.preferred_venv_name } }
			end,
		}
		for _, mod in ipairs({
			"pyworks.core.detector",
			"pyworks.core.cache",
			"pyworks.core.notifications",
			"pyworks.core.state",
			"pyworks.core.packages",
		}) do
			package.loaded[mod] = package.loaded[mod] or {}
		end
		vim.g.loaded_pyworks = true
		vim.g.pyworks_setup_complete = true
		vim.g.python3_host_prog = nil
		vim.fn.executable = function(name)
			if name == "python3" or name == "python" then
				return 1
			end
			return 0
		end
		vim.api.nvim_create_augroup("Pyworks", { clear = true })
		package.loaded["pyworks.health"] = nil
		health = require("pyworks.health")
	end)

	after_each(function()
		package.loaded["pyworks.health"] = saved.health
		package.loaded["pyworks.utils"] = saved.utils
		package.loaded["pyworks.dependencies"] = saved.dependencies
		package.loaded["pyworks.languages.python"] = saved.python
		package.loaded["pyworks.notebook.jupytext"] = saved.jupytext
		package.loaded["pyworks.core.cache"] = saved.cache
		package.loaded["pyworks.core.state"] = saved.state
		package.loaded["pyworks"] = saved.pyworks
		vim.health = saved.vim_health
		vim.fn.executable = saved.executable
		vim.g.loaded_pyworks = saved.loaded_pyworks
		vim.g.pyworks_setup_complete = saved.setup_complete
		vim.g.python3_host_prog = saved.host_prog
	end)

	it("calls info() with exactly one message and inlines all advisories", function()
		health.check()

		assert.is_true(#calls.info >= 3, "expected info calls for the three advisory branches")
		for _, args in ipairs(calls.info) do
			assert.equals(1, #args, "health.info must receive exactly one argument/message")
			assert.is_string(args[1])
			assert.is_true(#args[1] > 0)
		end

		local combined = table.concat(messages("info"), "\n")
		assert.is_truthy(combined:match("Will be created automatically when you open a Python file"))
		assert.is_truthy(combined:match("Will prompt to install when you open a %.ipynb file"))
		assert.is_truthy(combined:match("pip install jupytext"))
		assert.is_truthy(combined:match("Neovim will search for Python automatically"))
	end)

	it("displays the configured venv path instead of hardcoded .venv", function()
		stubs.has_venv = true
		stubs.preferred_venv_name = ".myvenv"
		-- Simulate pre-merge utils.get_project_paths that still returns .venv;
		-- diagnostics/health should fall back to the configured name.
		stubs.project_dir = "/proj"
		stubs.venv_path = "/proj/.venv"

		health.check()

		local combined = table.concat(messages("ok"), "\n")
		assert.is_truthy(combined:match("Python virtual environment found at /proj/%.myvenv"))
		assert.is_nil(combined:match("found at /proj/%.venv"))

		-- When get_project_paths already resolves the configured path, use it.
		calls.ok = {}
		stubs.venv_path = "/proj/.myvenv"
		health.check()
		combined = table.concat(messages("ok"), "\n")
		assert.is_truthy(combined:match("Python virtual environment found at /proj/%.myvenv"))
	end)

	it("reports tmux visibility state honestly with exact fixes", function()
		local saved_visibility = package.loaded["pyworks.image.visibility"]
		local saved_image = package.loaded["image"]
		package.loaded["pyworks.image.visibility"] = {
			get_tmux_info = function()
				return {
					is_tmux = true,
					env = { TMUX_PANE = "%1" },
					session_name = "main",
					window_name = "nvim",
					pane_id = "%1",
					window_id = "@1",
					focus_events = "off",
					allow_passthrough = "off",
					poll_interval_ms = 500,
					capture_pending = false,
					fallback_timer_running = false,
				}
			end,
		}
		package.loaded["image"] = {
			state = { options = { window_overlap_clear_enabled = true, tmux_show_only_in_active_window = true } },
		}

		health.check()

		package.loaded["pyworks.image.visibility"] = saved_visibility
		package.loaded["image"] = saved_image

		local warns = table.concat(messages("warn"), "\n")
		assert.is_truthy(warns:match("focus%-events: off"))
		assert.is_truthy(warns:match("allow%-passthrough: off"))
		local advice_lines = {}
		for _, args in ipairs(calls.warn) do
			if type(args[2]) == "table" then
				for _, line in ipairs(args[2]) do
					table.insert(advice_lines, tostring(line))
				end
			end
		end
		local advice = table.concat(advice_lines, "\n")
		assert.is_truthy(advice:match("set %-g focus%-events on"))
		assert.is_truthy(advice:match("set %-g allow%-passthrough on"))
		local infos = table.concat(messages("info"), "\n")
		assert.is_truthy(infos:match("window_overlap_clear_enabled=true"))
		assert.is_truthy(infos:match("tmux_show_only_in_active_window=true"))
	end)

	it("reports the same capability verdict/fixes and matplotlib status as capability.get", function()
		local saved_cap = package.loaded["pyworks.image.capability"]
		local verdict = {
			schema = "pyworks.capabilities/1",
			level = "degraded",
			backend = "kitty",
			terminal = "ghostty",
			multiplexer = "tmux",
			reason = "tmux: allow-passthrough off",
			fixes = { "set -g allow-passthrough on", "set -g focus-events on" },
			image_enabled = true,
			configured_backend = "auto",
			headless = false,
			image_available = true,
			magick_available = true,
			matplotlib = { status = "missing", python = "/proj/.venv/bin/python3" },
		}
		package.loaded["pyworks.image.capability"] = {
			ensure_matplotlib_probe = function()
				return verdict.matplotlib
			end,
			get = function()
				return verdict
			end,
			headline = function(r)
				return string.format(
					"Image capability: %s (backend=%s, terminal=%s, multiplexer=%s)",
					r.level,
					r.backend,
					r.terminal,
					r.multiplexer
				)
			end,
			format_matplotlib = function()
				return "Matplotlib in project venv: MISSING (/proj/.venv/bin/python3) — install with `pip install matplotlib`"
			end,
		}
		local ok, err = pcall(health.check)
		package.loaded["pyworks.image.capability"] = saved_cap
		assert.is_true(ok, tostring(err))

		local warned = table.concat(messages("warn"), "\n")
		assert.is_truthy(
			warned:match("Image capability: degraded %(backend=kitty, terminal=ghostty, multiplexer=tmux%)")
		)
		assert.is_truthy(warned:match("tmux: allow%-passthrough off"))
		local advice_lines = {}
		for _, args in ipairs(calls.warn) do
			if type(args[2]) == "table" then
				for _, line in ipairs(args[2]) do
					table.insert(advice_lines, tostring(line))
				end
			end
		end
		local advice = table.concat(advice_lines, "\n")
		assert.is_truthy(advice:match("set %-g allow%-passthrough on"))
		assert.is_truthy(advice:match("set %-g focus%-events on"))
		assert.is_truthy(advice:match("pip install matplotlib"))
		-- Section heading is the shared "Graph & image output" section.
		local starts = table.concat(messages("start"), "\n")
		assert.is_truthy(starts:match("Graph & image output"))
	end)
end)
