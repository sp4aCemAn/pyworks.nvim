-- Graph/image capability decision table + async matplotlib probe tests
-- (Slice 2). Pure evaluator tests stub env tables; live get/report tests
-- inject probes so they never depend on the host terminal.

local capability = require("pyworks.image.capability")

describe("image.capability", function()
	local ENV_KEYS = {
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

	local function pin_env(t)
		for _, key in ipairs(ENV_KEYS) do
			saved_env[key] = vim.env[key]
			vim.env[key] = t[key]
		end
	end

	local function restore_env()
		for _, key in ipairs(ENV_KEYS) do
			vim.env[key] = saved_env[key]
		end
	end

	after_each(function()
		restore_env()
		capability._reset_matplotlib_probe()
	end)

	describe("terminal and multiplexer detection", function()
		it("identifies kitty, ghostty, wezterm, iTerm2 and unknown terminals", function()
			assert.equals("kitty", capability.detect_terminal({ KITTY_WINDOW_ID = "1" }))
			assert.equals("kitty", capability.detect_terminal({ TERM_PROGRAM = "kitty" }))
			assert.equals("ghostty", capability.detect_terminal({ GHOSTTY_RESOURCES_DIR = "/g" }))
			assert.equals("ghostty", capability.detect_terminal({ TERM_PROGRAM = "ghostty" }))
			assert.equals("wezterm", capability.detect_terminal({ WEZTERM_PANE = "2" }))
			assert.equals("wezterm", capability.detect_terminal({ TERM_PROGRAM = "WezTerm" }))
			assert.equals("iterm2", capability.detect_terminal({ ITERM_SESSION_ID = "w0t0p0" }))
			assert.equals("iterm2", capability.detect_terminal({ TERM_PROGRAM = "iTerm.app" }))
			assert.equals("unknown", capability.detect_terminal({ TERM = "xterm-256color" }))
		end)

		it("identifies tmux (including stripped-box TERM) and zellij", function()
			assert.equals("tmux", capability.detect_multiplexer({ TMUX = "/tmp/tmux-1/default,1,0" }))
			assert.equals("tmux", capability.detect_multiplexer({ TERM = "tmux-256color" }))
			assert.equals("zellij", capability.detect_multiplexer({ ZELLIJ = "0" }))
			assert.equals("zellij", capability.detect_multiplexer({ TERM = "zellij" }))
			assert.equals("none", capability.detect_multiplexer({ TERM = "xterm-256color" }))
		end)
	end)

	describe("evaluate decision table", function()
		local function eval(env, extra)
			local input = vim.tbl_deep_extend("force", {
				env = env or {},
				image = { enabled = true, backend = "auto" },
				image_available = true,
				magick_available = true,
				headless = false,
			}, extra or {})
			return capability.evaluate(input)
		end

		local function has_fix(report, needle)
			for _, fix in ipairs(report.fixes) do
				if fix == needle then
					return true
				end
			end
			return false
		end

		for _, case in ipairs({
			{ name = "kitty", env = { KITTY_WINDOW_ID = "1" }, terminal = "kitty" },
			{ name = "ghostty", env = { GHOSTTY_RESOURCES_DIR = "/g" }, terminal = "ghostty" },
			{ name = "wezterm", env = { TERM_PROGRAM = "WezTerm" }, terminal = "wezterm" },
		}) do
			it(case.name .. " direct is full with kitty backend", function()
				local report = eval(case.env)
				assert.equals("full", report.level)
				assert.equals("kitty", report.backend)
				assert.equals(case.terminal, report.terminal)
				assert.equals("none", report.multiplexer)
				assert.is_nil(report.reason)
				assert.same({}, report.fixes)
			end)
		end

		it("iTerm2 is honestly degraded (no kitty protocol) with non-contradictory fixes", function()
			local report = eval({ ITERM_SESSION_ID = "w0t0p0" })
			assert.equals("degraded", report.level)
			assert.equals("iterm2", report.terminal)
			assert.is_truthy(report.reason:match("iTerm2"))
			assert.is_truthy(report.reason:match("no kitty graphics protocol"))
			assert.is_true(has_fix(report, capability.FIXES.kitty_terminal))
			assert.is_true(has_fix(report, capability.FIXES.sixel))
			for _, fix in ipairs(report.fixes) do
				assert.is_nil(fix:match("iTerm2"), "fixes must not recommend iTerm2")
			end
		end)

		it("unknown terminal is degraded with terminal/sixel fixes", function()
			local report = eval({ TERM = "xterm-256color" })
			assert.equals("degraded", report.level)
			assert.equals("unknown", report.terminal)
			assert.is_truthy(report.reason:match("unknown terminal"))
			assert.is_true(has_fix(report, capability.FIXES.kitty_terminal))
			assert.is_true(has_fix(report, capability.FIXES.sixel))
		end)

		it("tmux passthrough off/unknown is degraded with the exact allow-passthrough fix", function()
			for _, value in ipairs({ "off", "unknown", nil }) do
				local report = eval({
					TMUX = "/tmp/tmux-1/default,1,0",
					TERM_PROGRAM = "ghostty",
				}, {
					tmux = { is_tmux = true, allow_passthrough = value, focus_events = "on" },
				})
				assert.equals("degraded", report.level)
				assert.equals("tmux", report.multiplexer)
				assert.is_truthy(report.reason:match("allow%-passthrough"))
				assert.is_true(has_fix(report, "set -g allow-passthrough on"))
			end
		end)

		it("tmux + kitty-capable client + passthrough on is full; focus-events off is an advisory fix", function()
			local report = eval({
				TMUX = "/tmp/tmux-1/default,1,0",
				TERM_PROGRAM = "ghostty",
			}, {
				tmux = { is_tmux = true, allow_passthrough = "on", focus_events = "off" },
			})
			assert.equals("full", report.level)
			assert.equals("kitty", report.backend)
			assert.equals("tmux", report.multiplexer)
			assert.is_nil(report.reason)
			assert.is_true(has_fix(report, "set -g focus-events on"))
		end)

		it("tmux without an identifiable kitty-capable client is degraded", function()
			local report = eval({
				TMUX = "/tmp/tmux-1/default,1,0",
				TERM = "tmux-256color",
			}, {
				tmux = { is_tmux = true, allow_passthrough = "on", focus_events = "on" },
			})
			assert.equals("degraded", report.level)
			assert.equals("tmux", report.multiplexer)
			assert.is_truthy(report.reason:match("unknown terminal"))
			assert.is_true(has_fix(report, capability.FIXES.kitty_terminal))
		end)

		it("zellij is degraded as an unverified multiplexer", function()
			local report = eval({ ZELLIJ = "0", KITTY_WINDOW_ID = "1" })
			assert.equals("degraded", report.level)
			assert.equals("zellij", report.multiplexer)
			assert.is_truthy(report.reason:match("zellij"))
		end)

		it("headless resolves to none", function()
			local report = eval({ KITTY_WINDOW_ID = "1" }, { headless = true })
			assert.equals("none", report.level)
			assert.equals("headless (no UI)", report.reason)
		end)

		it("image.enabled=false and image.backend=none resolve to none", function()
			local disabled = eval({ KITTY_WINDOW_ID = "1" }, { image = { enabled = false, backend = "auto" } })
			assert.equals("none", disabled.level)
			assert.equals("image.enabled = false", disabled.reason)
			local none_backend = eval({ KITTY_WINDOW_ID = "1" }, { image = { enabled = true, backend = "none" } })
			assert.equals("none", none_backend.level)
			assert.equals("image.backend = none", none_backend.reason)
		end)

		it("missing image.nvim is none", function()
			local report = eval({ KITTY_WINDOW_ID = "1" }, { image_available = false })
			assert.equals("none", report.level)
			assert.equals("image.nvim unavailable", report.reason)
		end)

		it("missing ImageMagick degrades a kitty terminal with the exact install fix", function()
			local report = eval({ KITTY_WINDOW_ID = "1" }, { magick_available = false })
			assert.equals("degraded", report.level)
			assert.is_truthy(report.reason:match("ImageMagick"))
			assert.is_true(has_fix(report, "install ImageMagick (`magick`)"))
		end)

		it("explicit non-auto backend overrides auto terminal detection (except kitty on iTerm2)", function()
			local sixel = eval({ ITERM_SESSION_ID = "w0t0p0" }, { image = { enabled = true, backend = "sixel" } })
			assert.equals("full", sixel.level)
			assert.equals("sixel", sixel.backend)
			local kitty = eval({ TERM_PROGRAM = "iTerm.app" }, { image = { enabled = true, backend = "kitty" } })
			assert.equals("degraded", kitty.level)
			assert.equals("kitty", kitty.backend)
		end)

		it("ueberzug is used on X11/Wayland when available", function()
			local report = eval({
				TERM = "xterm-256color",
				DISPLAY = ":0",
			}, {
				executable = function(name)
					return name == "ueberzugpp" and 1 or 0
				end,
			})
			assert.equals("full", report.level)
			assert.equals("ueberzug", report.backend)
		end)
	end)

	describe("live get/format/json", function()
		it("collects a report with resolved surfaces and matplotlib status", function()
			capability._set_matplotlib_state({ status = "installed", python = "/proj/.venv/bin/python3" })
			local report = capability.get({
				env = { KITTY_WINDOW_ID = "1" },
				config = {
					image = { enabled = true, backend = "auto" },
					execution = { transport = "molten" },
					output = {
						surfaces = { text = "inline", error = "float", image = "inline" },
						float = { enabled = true },
						panel = { enabled = false },
					},
				},
				headless = false,
				image_available = true,
				magick_available = true,
				executable = function()
					return 0
				end,
			})
			assert.equals("pyworks.capabilities/1", report.schema)
			assert.equals("full", report.level)
			assert.equals("kitty", report.backend)
			assert.equals("inline", report.surfaces.image.resolved)
			assert.equals("float", report.surfaces.error.resolved)
			assert.equals("installed", report.matplotlib.status)

			local lines = capability.format(report)
			local text = table.concat(lines, "\n")
			assert.is_truthy(text:match("Image capability: full"))
			assert.is_truthy(text:match("Matplotlib in project venv: installed"))
			assert.is_truthy(text:match("image: configured=inline resolved=inline"))
			assert.is_truthy(text:match("Fixes: none"))
		end)

		it("format renders exact fixes and json encodes the same report", function()
			capability._set_matplotlib_state({ status = "missing", python = "/proj/.venv/bin/python3" })
			local report = capability.evaluate({
				env = { TMUX = "/tmp/tmux-1/default,1,0", TERM_PROGRAM = "ghostty" },
				image = { enabled = true, backend = "auto" },
				tmux = { is_tmux = true, allow_passthrough = "off", focus_events = "off" },
				headless = false,
				image_available = true,
				magick_available = true,
			})
			report.matplotlib = capability.get_matplotlib_status()
			local text = table.concat(capability.format(report), "\n")
			assert.is_truthy(text:match("set %-g allow%-passthrough on"))
			assert.is_truthy(text:match("set %-g focus%-events on"))
			assert.is_truthy(text:match("Matplotlib in project venv: MISSING"))
			local json = capability.to_json(report)
			local decoded = vim.json.decode(json)
			assert.equals("degraded", decoded.level)
			assert.equals("tmux", decoded.multiplexer)
			assert.is_table(decoded.fixes)
		end)
	end)

	describe("async matplotlib-in-project-venv probe", function()
		local saved_utils, saved_utils_loaded

		before_each(function()
			saved_utils_loaded = package.loaded["pyworks.utils"]
			saved_utils = saved_utils_loaded
		end)

		after_each(function()
			package.loaded["pyworks.utils"] = saved_utils_loaded
			capability._reset_matplotlib_probe()
		end)

		it("runs async_system_call against the project venv python and reports installed", function()
			local calls = {}
			package.loaded["pyworks.utils"] = {
				async_system_call = function(cmd, cb, opts)
					calls[#calls + 1] = { cmd = cmd, opts = opts }
					cb(true, "", "", 0)
					return nil
				end,
			}
			capability._reset_matplotlib_probe()
			local seen = nil
			capability.probe_matplotlib({ python = "/proj/.venv/bin/python3" }, function(result)
				seen = result
			end)
			vim.wait(500, function()
				return seen ~= nil
			end, 10)
			assert.is_table(seen)
			assert.equals("installed", seen.status)
			assert.equals("/proj/.venv/bin/python3", seen.python)
			assert.equals(1, #calls)
			assert.equals("/proj/.venv/bin/python3", calls[1].cmd[1])
			assert.is_truthy(calls[1].cmd[3]:match("import matplotlib"))
			assert.is_truthy(calls[1].cmd[3]:match("matplotlib_inline"))
			assert.equals(10000, calls[1].opts.timeout)
		end)

		it("reports missing with probe stderr detail", function()
			package.loaded["pyworks.utils"] = {
				async_system_call = function(_cmd, cb)
					cb(false, "", "ModuleNotFoundError: No module named 'matplotlib'", 1)
					return nil
				end,
			}
			capability._reset_matplotlib_probe()
			local seen = nil
			capability.probe_matplotlib({ python = "/proj/.venv/bin/python3" }, function(result)
				seen = result
			end)
			vim.wait(500, function()
				return seen ~= nil
			end, 10)
			assert.is_table(seen)
			assert.equals("missing", seen.status)
			assert.is_truthy(seen.detail:match("ModuleNotFoundError"))
		end)

		it("reports no_venv asynchronously when no venv python exists", function()
			package.loaded["pyworks.utils"] = {
				async_system_call = function()
					error("must not spawn without a venv python")
				end,
			}
			capability._reset_matplotlib_probe()
			local seen = nil
			capability.probe_matplotlib({
				venv_path = "/definitely/missing-venv",
				executable = function()
					return 0
				end,
			}, function(result)
				seen = result
			end)
			vim.wait(500, function()
				return seen ~= nil
			end, 10)
			assert.is_table(seen)
			assert.equals("no_venv", seen.status)
		end)

		it("ensure_matplotlib_probe caches once resolved and format_matplotlib is honest", function()
			capability._set_matplotlib_state({ status = "missing", python = "/x/python" })
			local status = capability.ensure_matplotlib_probe()
			assert.equals("missing", status.status)
			assert.is_truthy(capability.format_matplotlib(status):match("MISSING"))
			assert.is_truthy(capability.format_matplotlib({ status = "no_venv" }):match("no project venv"))
			assert.is_truthy(capability.format_matplotlib({ status = "pending" }):match("pending"))
		end)
	end)

	describe("honest dependency messaging", function()
		local saved_modules

		before_each(function()
			saved_modules = {
				utils = package.loaded["pyworks.utils"],
				image = package.loaded["image"],
				lazy = package.loaded["lazy.core.config"],
				dependencies = package.loaded["pyworks.dependencies"],
				backend = package.loaded["pyworks.image.backend"],
				notify = vim.notify,
			}
			pin_env({ ITERM_SESSION_ID = "w0t0p0", TERM_PROGRAM = "iTerm.app" })
		end)

		after_each(function()
			package.loaded["pyworks.utils"] = saved_modules.utils
			package.loaded["image"] = saved_modules.image
			package.loaded["lazy.core.config"] = saved_modules.lazy
			package.loaded["pyworks.dependencies"] = saved_modules.dependencies
			package.loaded["pyworks.image.backend"] = saved_modules.backend
			vim.notify = saved_modules.notify
		end)

		it("reports unsupported terminals as capability fixes, never Missing dependencies / :Lazy sync", function()
			local notes = {}
			vim.notify = function(msg)
				notes[#notes + 1] = tostring(msg)
			end
			local utils = {
				is_plugin_installed = function(name)
					return name == "image.nvim"
				end,
				check_python_import = function()
					return false
				end,
				system_with_timeout = function()
					return false, "", ""
				end,
				get_project_paths = function()
					return vim.fn.getcwd(), vim.fn.getcwd() .. "/.venv"
				end,
			}
			package.loaded["pyworks.utils"] = utils
			package.loaded["lazy.core.config"] = { plugins = {} }
			package.loaded["image"] = {
				setup = function() end,
			}
			package.loaded["pyworks.image.backend"] = nil
			package.loaded["pyworks.dependencies"] = nil
			local dependencies = require("pyworks.dependencies")

			local ok = dependencies.ensure_dependencies({
				skip_jupytext = true,
				image = { enabled = true, backend = "auto" },
				execution = { transport = "none" },
			})
			assert.is_true(ok)
			local joined = table.concat(notes, "\n")
			assert.is_nil(joined:match("Missing dependencies"))
			assert.is_nil(joined:match(":Lazy sync"))
			assert.is_nil(joined:match("Try Kitty, Ghostty, WezTerm, or iTerm2"))
			assert.is_truthy(joined:match("iTerm2"))
			assert.is_truthy(joined:match("Image capability: degraded"))
		end)
	end)
end)
