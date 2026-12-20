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
			capability = package.loaded["pyworks.image.capability"],
			visibility = package.loaded["pyworks.image.visibility"],
			diagnostics = package.loaded["pyworks.diagnostics"],
			image = package.loaded["image"],
			vim_health = vim.health,
			notify = vim.notify,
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
			is_plugin_installed = function()
				return false
			end,
			check_python_import = function()
				return false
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

		-- Deterministic capability state: reset anything left by an earlier
		-- test and pin matplotlib so ensure_matplotlib_probe never schedules a
		-- stray async probe callback.
		local cap_ok, capability = pcall(require, "pyworks.image.capability")
		if cap_ok and type(capability) == "table" then
			if type(capability._reset_matplotlib_probe) == "function" then
				capability._reset_matplotlib_probe()
			end
			if type(capability._set_matplotlib_state) == "function" then
				capability._set_matplotlib_state({ status = "no_venv", detail = "test stub" })
			end
		end
	end)

	after_each(function()
		local cap_ok, capability = pcall(require, "pyworks.image.capability")
		if cap_ok and type(capability) == "table" and type(capability._reset_matplotlib_probe) == "function" then
			capability._reset_matplotlib_probe()
		end
		package.loaded["pyworks.health"] = saved.health
		package.loaded["pyworks.utils"] = saved.utils
		package.loaded["pyworks.dependencies"] = saved.dependencies
		package.loaded["pyworks.languages.python"] = saved.python
		package.loaded["pyworks.notebook.jupytext"] = saved.jupytext
		package.loaded["pyworks.core.cache"] = saved.cache
		package.loaded["pyworks.core.state"] = saved.state
		package.loaded["pyworks"] = saved.pyworks
		package.loaded["pyworks.image.capability"] = saved.capability
		package.loaded["pyworks.image.visibility"] = saved.visibility
		package.loaded["pyworks.diagnostics"] = saved.diagnostics
		package.loaded["image"] = saved.image
		vim.health = saved.vim_health
		vim.notify = saved.notify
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

	it("reports the focus-events-on visibility safety poll", function()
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
					focus_events = "on",
					allow_passthrough = "on",
					poll_interval_ms = 500,
					effective_poll_interval_ms = 2000,
					capture_pending = false,
					fallback_timer_running = true,
				}
			end,
		}
		package.loaded["image"] = nil

		health.check()

		package.loaded["pyworks.image.visibility"] = saved_visibility
		package.loaded["image"] = saved_image

		local oks = table.concat(messages("ok"), "\n")
		assert.is_truthy(
			oks:match("focus%-events: on %(event%-driven hide/show; 2000 ms safety poll while figures exist%)")
		)
		local infos = table.concat(messages("info"), "\n")
		assert.is_truthy(infos:match("Visibility poll timer active %(figures or pending renders under tmux%)"))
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
					effective_poll_interval_ms = 500,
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
		assert.is_truthy(warns:match("active window/pane fallback"))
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

	it("survives a capability module missing headline/format_matplotlib hooks", function()
		local saved_cap = package.loaded["pyworks.image.capability"]
		package.loaded["pyworks.image.capability"] = {
			ensure_matplotlib_probe = function() end,
			get = function()
				return {
					level = "degraded",
					backend = "kitty",
					terminal = "ghostty",
					multiplexer = "tmux",
					reason = "tmux: allow-passthrough off",
					fixes = { "set -g allow-passthrough on" },
					matplotlib = { status = "missing" },
					surfaces = {
						text = { configured = "inline", resolved = "inline", reason = "default" },
					},
				}
			end,
		}
		local ok, err = pcall(health.check)
		package.loaded["pyworks.image.capability"] = saved_cap
		assert.is_true(ok, tostring(err))

		local warned = table.concat(messages("warn"), "\n")
		assert.is_truthy(
			warned:match("Image capability: degraded %(backend=kitty, terminal=ghostty, multiplexer=tmux%)")
		)
		assert.is_truthy(warned:match("Matplotlib in project venv: MISSING"))
		local infos = table.concat(messages("info"), "\n")
		assert.is_truthy(infos:match("output%.surfaces%.text: configured=inline resolved=inline %(default%)"))

		-- A capability module with no get() at all is reported unavailable, not a crash.
		package.loaded["pyworks.image.capability"] = {}
		local ok2, err2 = pcall(health.check)
		package.loaded["pyworks.image.capability"] = saved_cap
		assert.is_true(ok2, tostring(err2))
		assert.is_truthy(table.concat(messages("info"), "\n"):match("Capability probe unavailable"))
	end)

	it("reports identical verdict/fixes/surfaces/matplotlib across health, diagnostics and capability.run", function()
		local saved_cap = package.loaded["pyworks.image.capability"]
		local saved_vis = package.loaded["pyworks.image.visibility"]
		local saved_image = package.loaded["image"]
		local saved_diag = package.loaded["pyworks.diagnostics"]
		local saved_surface = package.loaded["pyworks.core.output_surface"]
		local saved_notify = vim.notify
		local saved_list_uis = vim.api.nvim_list_uis
		local saved_executable = vim.fn.executable
		local env_keys = {
			"TERM",
			"TERM_PROGRAM",
			"KITTY_WINDOW_ID",
			"GHOSTTY_RESOURCES_DIR",
			"WEZTERM_PANE",
			"ITERM_SESSION_ID",
			"TMUX",
			"TMUX_PANE",
			"ZELLIJ",
			"ZELLIJ_SESSION_NAME",
			"DISPLAY",
			"WAYLAND_DISPLAY",
		}
		local saved_env = {}
		for _, key in ipairs(env_keys) do
			saved_env[key] = vim.env[key]
		end

		local ok_h, err_h, ok_d, err_d, ok_c, err_c, cap_report
		local json_output = ""
		local diag_content = ""
		local diag_buf = nil

		local run_ok, run_err = pcall(function()
			for _, key in ipairs(env_keys) do
				vim.env[key] = nil
			end
			vim.env.TERM = "xterm-256color"
			vim.env.TERM_PROGRAM = "ghostty"
			vim.env.TMUX = "/tmp/tmux-1000/default,1,0"
			package.loaded["pyworks.image.visibility"] = {
				get_tmux_info = function()
					return {
						is_tmux = true,
						allow_passthrough = "off",
						focus_events = "off",
						poll_interval_ms = 500,
						capture_pending = false,
						fallback_timer_running = false,
						env = { TMUX_PANE = "%1" },
					}
				end,
			}
			package.loaded["image"] = {
				state = {
					options = {
						window_overlap_clear_enabled = true,
						tmux_show_only_in_active_window = true,
					},
				},
			}
			vim.api.nvim_list_uis = function()
				return { {} }
			end
			vim.fn.executable = function(name)
				if name == "python3" or name == "python" or name == "magick" then
					return 1
				end
				return 0
			end
			package.loaded["pyworks.diagnostics"] = nil
			package.loaded["pyworks.core.output_surface"] = nil
			package.loaded["pyworks.image.capability"] = nil
			local capability = require("pyworks.image.capability")
			capability._reset_matplotlib_probe()
			capability._set_matplotlib_state({ status = "missing", python = "/proj/.venv/bin/python3" })

			ok_h, err_h = pcall(health.check)

			local diagnostics = require("pyworks.diagnostics")
			vim.notify = function() end
			ok_d, err_d = pcall(diagnostics.run_diagnostics)
			if ok_d then
				diag_buf = vim.api.nvim_get_current_buf()
				diag_content = table.concat(vim.api.nvim_buf_get_lines(diag_buf, 0, -1, false), "\n")
			end

			local ok_inner, json_text, report = pcall(capability.run, { json = true })
			if ok_inner then
				ok_c = true
				json_output = json_text or ""
				cap_report = report
			else
				ok_c = false
				err_c = json_text
			end
			return capability
		end)

		-- Restore everything before asserting so a failure cannot leak state.
		pcall(vim.cmd, "silent! only!")
		if diag_buf and vim.api.nvim_buf_is_valid(diag_buf) then
			pcall(vim.api.nvim_buf_delete, diag_buf, { force = true })
		end
		for _, key in ipairs(env_keys) do
			vim.env[key] = saved_env[key]
		end
		package.loaded["pyworks.image.capability"] = saved_cap
		package.loaded["pyworks.image.visibility"] = saved_vis
		package.loaded["image"] = saved_image
		package.loaded["pyworks.diagnostics"] = saved_diag
		package.loaded["pyworks.core.output_surface"] = saved_surface
		vim.notify = saved_notify
		vim.api.nvim_list_uis = saved_list_uis
		vim.fn.executable = saved_executable

		assert.is_true(run_ok, tostring(run_err))
		assert.is_true(ok_h, tostring(err_h))
		assert.is_true(ok_d, tostring(err_d))
		assert.is_true(ok_c, tostring(err_c))
		assert.is_table(cap_report)
		assert.equals("degraded", cap_report.level)
		assert.equals("kitty", cap_report.backend)
		assert.equals("ghostty", cap_report.terminal)
		assert.equals("tmux", cap_report.multiplexer)
		assert.equals("tmux: allow-passthrough off", cap_report.reason)
		assert.same({ "set -g focus-events on", "set -g allow-passthrough on" }, cap_report.fixes)

		local headline = string.format(
			"Image capability: %s (backend=%s, terminal=%s, multiplexer=%s)",
			cap_report.level,
			cap_report.backend,
			cap_report.terminal,
			cap_report.multiplexer
		)
		local matplotlib_text =
			"Matplotlib in project venv: MISSING (/proj/.venv/bin/python3) — install with `pip install matplotlib`"

		-- :checkhealth pyworks reports the verdict, reason, fixes, surfaces and matplotlib status.
		local warned = table.concat(messages("warn"), "\n")
		assert.is_truthy(warned:find(headline, 1, true))
		assert.is_truthy(warned:find(cap_report.reason, 1, true))
		local health_advice = {}
		for _, args in ipairs(calls.warn) do
			if type(args[2]) == "table" then
				for _, line in ipairs(args[2]) do
					health_advice[#health_advice + 1] = tostring(line)
				end
			end
		end
		local advice_text = table.concat(health_advice, "\n")
		for _, fix in ipairs(cap_report.fixes) do
			assert.is_truthy(advice_text:find(fix, 1, true), "health missing fix: " .. fix)
		end
		assert.is_truthy(warned:find(matplotlib_text, 1, true))
		local infos = table.concat(messages("info"), "\n")
		for _, kind in ipairs({ "text", "error", "image" }) do
			local entry = cap_report.surfaces[kind]
			assert.is_table(entry)
			local line = string.format(
				"output.surfaces.%s: configured=%s resolved=%s (%s)",
				kind,
				tostring(entry.configured),
				tostring(entry.resolved),
				tostring(entry.reason)
			)
			assert.is_truthy(infos:find(line, 1, true), "health missing surface line: " .. line)
		end

		-- :PyworksDiagnostics carries the exact same verdict/fixes/surfaces/matplotlib.
		assert.is_truthy(diag_content:find(headline, 1, true))
		assert.is_truthy(diag_content:find("Capability reason: " .. cap_report.reason, 1, true))
		for _, fix in ipairs(cap_report.fixes) do
			assert.is_truthy(diag_content:find("Capability fix: " .. fix, 1, true), "diagnostics missing fix: " .. fix)
		end
		assert.is_truthy(diag_content:find(matplotlib_text, 1, true))
		for _, kind in ipairs({ "text", "error", "image" }) do
			local entry = cap_report.surfaces[kind]
			local line = string.format(
				"output.surfaces.%s: configured=%s resolved=%s (%s)",
				kind,
				tostring(entry.configured),
				tostring(entry.resolved),
				tostring(entry.reason)
			)
			assert.is_truthy(diag_content:find(line, 1, true), "diagnostics missing surface line: " .. line)
		end

		-- capability.run({ json = true }) encodes the exact same report fields.
		local decoded = vim.json.decode(json_output)
		assert.equals(cap_report.schema, decoded.schema)
		assert.equals(cap_report.level, decoded.level)
		assert.equals(cap_report.backend, decoded.backend)
		assert.equals(cap_report.terminal, decoded.terminal)
		assert.equals(cap_report.multiplexer, decoded.multiplexer)
		assert.equals(cap_report.reason, decoded.reason)
		assert.same(cap_report.fixes, decoded.fixes)
		for _, kind in ipairs({ "text", "error", "image" }) do
			assert.same(cap_report.surfaces[kind], decoded.surfaces[kind])
		end
		assert.same(cap_report.matplotlib, decoded.matplotlib)
	end)
end)
