-- Tests for pyworks.dependencies (first coverage for this module)
-- Focus: terminal image-backend detection honesty (v0.4.1 regression:
-- iTerm2 was claimed kitty-protocol capable and produced broken renders).

describe("dependencies", function()
	local dependencies

	before_each(function()
		package.loaded["pyworks.dependencies"] = nil
		dependencies = require("pyworks.dependencies")
	end)

	-- Backend/capability detection reads env vars at call time; pin every
	-- input (including TERM/ZELLIJ/WAYLAND/TMUX_PANE) in every test so a
	-- host shell (TERM=xterm-kitty|ghostty|tmux-256color) cannot leak in.
	local ENV_KEYS = {
		"TERM",
		"TERM_PROGRAM",
		"KITTY_WINDOW_ID",
		"WEZTERM_PANE",
		"ITERM_SESSION_ID",
		"GHOSTTY_RESOURCES_DIR",
		"DISPLAY",
		"WAYLAND_DISPLAY",
		"TMUX",
		"TMUX_PANE",
		"TMUX_TMPDIR",
		"ZELLIJ",
		"ZELLIJ_SESSION_NAME",
	}
	local saved_env = {}
	local env_saved = false

	local function pin_env(t)
		if not env_saved then
			env_saved = true
			for _, key in ipairs(ENV_KEYS) do
				saved_env[key] = vim.env[key]
			end
		end
		t = t or {}
		for _, key in ipairs(ENV_KEYS) do
			vim.env[key] = t[key] -- nil clears
		end
	end

	local function restore_env()
		if not env_saved then
			return
		end
		for _, key in ipairs(ENV_KEYS) do
			vim.env[key] = saved_env[key]
		end
		saved_env = {}
		env_saved = false
	end

	before_each(function()
		pin_env({})
	end)

	after_each(function()
		restore_env()
	end)

	describe("ensure_dependencies :Lazy sync hint", function()
		-- Regression: ensure_dependencies() re-declared `local needs_lazy_sync`
		-- AFTER the fix() closures (which captured the outer binding), so the
		-- read at the reporting site always saw `false` and the ":Lazy sync"
		-- hint could never appear even when a real plugin was missing.
		local utils, saved_ipi
		before_each(function()
			utils = require("pyworks.utils")
			saved_ipi = utils.is_plugin_installed
		end)
		after_each(function()
			utils.is_plugin_installed = saved_ipi
			package.loaded["image"] = nil
		end)

		local function capture_notify()
			local captured
			local orig = vim.notify
			vim.notify = function(msg)
				captured = msg
			end
			return function()
				vim.notify = orig
				return captured
			end
		end

		it("shows the :Lazy sync hint when a real plugin is missing", function()
			utils.is_plugin_installed = function()
				return false
			end
			local stop = capture_notify()
			dependencies.ensure_dependencies()
			local msg = stop()
			assert.is_string(msg)
			assert.is_true(msg:find(":Lazy sync", 1, true) ~= nil)
		end)

		it("does NOT blame :Lazy sync when the only blocker is the python host (pynvim)", function()
			utils.is_plugin_installed = function(name)
				return name == "molten-nvim" or name == "image.nvim"
			end
			package.loaded["image"] = {
				state = { backend = "kitty" },
				setup = function()
					return true
				end,
			}
			local orig_exists = vim.fn.exists
			vim.fn.exists = function(x)
				if x == ":MoltenInit" then
					return 0
				end
				return orig_exists(x)
			end
			local orig_reg = dependencies.register_molten
			dependencies.register_molten = function()
				return false
			end
			local stop = capture_notify()
			dependencies.ensure_dependencies()
			local msg = stop()
			vim.fn.exists = orig_exists
			dependencies.register_molten = orig_reg
			assert.is_true(msg:find("pynvim", 1, true) ~= nil)
			assert.is_true(msg:find(":Lazy sync", 1, true) == nil)
		end)
	end)

	describe("_detect_image_backend", function()
		it("detects kitty via KITTY_WINDOW_ID", function()
			pin_env({ KITTY_WINDOW_ID = "1" })
			local backend, supported = dependencies._detect_image_backend()
			assert.equals("kitty", backend)
			assert.is_true(supported)
		end)

		it("detects wezterm as kitty-protocol", function()
			pin_env({ WEZTERM_PANE = "2" })
			local backend, supported, info = dependencies._detect_image_backend()
			assert.equals("kitty", backend)
			assert.is_true(supported)
			assert.truthy(info:match("WezTerm"))
		end)

		it("no longer claims kitty support for iTerm2 (v0.4.1)", function()
			pin_env({ ITERM_SESSION_ID = "w0t0p0:ABC" })
			local backend, supported, info = dependencies._detect_image_backend()
			assert.equals("kitty", backend, "kitty backend is still what image.nvim gets configured with")
			assert.is_false(supported, "iTerm2 does not speak the kitty graphics protocol")
			assert.truthy(info:match("iTerm2"))
		end)

		it("treats tmux as unsupported (passthrough is best-effort)", function()
			pin_env({ TMUX = "/tmp/tmux-1000/default,123,0" })
			local _, supported = dependencies._detect_image_backend()
			assert.is_false(supported)
		end)

		it("falls back to unsupported kitty for unknown terminals", function()
			pin_env({})
			local backend, supported, info = dependencies._detect_image_backend()
			assert.equals("kitty", backend)
			assert.is_false(supported)
			assert.truthy(info:match("may not work"))
		end)
	end)

	describe("register_molten", function()
		-- register_molten shells out to the python host via
		-- utils.system_with_timeout; stub it to control the pynvim probe.
		local utils
		local orig_probe

		local function stub_pynvim(ok)
			utils.system_with_timeout = function(cmd, _timeout)
				if cmd[2] == "-c" and cmd[3] == "import pynvim" then
					return ok, ok and "pynvim ok" or "ModuleNotFoundError: No module named 'pynvim'"
				end
				return true, ""
			end
		end

		before_each(function()
			package.loaded["pyworks.dependencies"] = nil
			dependencies = require("pyworks.dependencies")
			utils = require("pyworks.utils")
			orig_probe = utils.system_with_timeout
			vim.g.pyworks_molten_registration_attempted = nil
		end)

		after_each(function()
			utils.system_with_timeout = orig_probe
			vim.g.pyworks_molten_registration_attempted = nil
		end)

		it("fails WITHOUT latching the attempt flag when pynvim is missing", function()
			stub_pynvim(false)

			local ok = dependencies.register_molten()

			assert.is_false(ok)
			assert.is_nil(
				vim.g.pyworks_molten_registration_attempted,
				"a failed probe must not latch the one-shot flag — a mid-session pynvim install must be picked up"
			)
		end)

		it("schedules registration exactly once when pynvim works", function()
			stub_pynvim(true)

			assert.is_true(dependencies.register_molten())
			assert.is_true(vim.g.pyworks_molten_registration_attempted)
		end)

		it("treats a repeat call as in-flight success, not failure", function()
			-- The old behavior returned FALSE here, which the dependency
			-- fixer surfaced as "Molten registration failed" — a spurious
			-- error on every second check in a session.
			stub_pynvim(true)
			vim.g.pyworks_molten_registration_attempted = true

			assert.is_true(dependencies.register_molten())
		end)
	end)
end)

-- Tests for pyworks.dependencies: image.nvim single-owner config, ensure/fix
-- return semantics, skip flags, setup/install opts forwarding.

describe("dependencies (configure/fix/health semantics)", function()
	local dependencies
	local utils_stub
	local notes
	local setup_calls
	local saved

	local function fresh_dependencies()
		package.loaded["pyworks.dependencies"] = nil
		dependencies = require("pyworks.dependencies")
	end

	before_each(function()
		saved = {
			utils = package.loaded["pyworks.utils"],
			dependencies = package.loaded["pyworks.dependencies"],
			image = package.loaded["image"],
			lazy_config = package.loaded["lazy.core.config"],
			pyworks = package.loaded["pyworks"],
			notify = vim.notify,
			defer_fn = vim.defer_fn,
			env = {
				TERM = vim.env.TERM,
				TERM_PROGRAM = vim.env.TERM_PROGRAM,
				KITTY_WINDOW_ID = vim.env.KITTY_WINDOW_ID,
				WEZTERM_PANE = vim.env.WEZTERM_PANE,
				ITERM_SESSION_ID = vim.env.ITERM_SESSION_ID,
				GHOSTTY_RESOURCES_DIR = vim.env.GHOSTTY_RESOURCES_DIR,
				DISPLAY = vim.env.DISPLAY,
				WAYLAND_DISPLAY = vim.env.WAYLAND_DISPLAY,
				TMUX = vim.env.TMUX,
				TMUX_PANE = vim.env.TMUX_PANE,
				TMUX_TMPDIR = vim.env.TMUX_TMPDIR,
				ZELLIJ = vim.env.ZELLIJ,
				ZELLIJ_SESSION_NAME = vim.env.ZELLIJ_SESSION_NAME,
			},
		}
		for key in pairs(saved.env) do
			vim.env[key] = nil
		end

		utils_stub = {
			is_plugin_installed = function()
				return false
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
		package.loaded["pyworks.utils"] = utils_stub
		package.loaded["pyworks"] = {
			get_config = function()
				return { python = { preferred_venv_name = ".venv" } }
			end,
		}
		-- Simulate lazy.nvim loaded with no image.nvim spec (deterministic,
		-- independent of what is installed on the machine).
		package.loaded["lazy.core.config"] = { plugins = {} }

		setup_calls = {}
		package.loaded["image"] = {
			setup = function(cfg)
				table.insert(setup_calls, cfg)
			end,
		}
		notes = {}
		vim.notify = function(msg, _level)
			table.insert(notes, tostring(msg))
		end
		fresh_dependencies()
	end)

	after_each(function()
		package.loaded["pyworks.utils"] = saved.utils
		package.loaded["pyworks.dependencies"] = saved.dependencies
		package.loaded["image"] = saved.image
		package.loaded["lazy.core.config"] = saved.lazy_config
		package.loaded["pyworks"] = saved.pyworks
		vim.notify = saved.notify
		vim.defer_fn = saved.defer_fn
		for k, v in pairs(saved.env) do
			vim.env[k] = v
		end
	end)

	describe("configure_image", function()
		it("configures image.nvim with the canonical settings and explicit backend", function()
			local ok, status, meta = dependencies.configure_image({ image_backend = "ueberzug" })
			assert.is_true(ok)
			assert.is_truthy(status:match("ueberzug"))
			assert.is_true(meta.did_setup)
			assert.is_false(meta.is_supported == false)
			assert.equals(1, #setup_calls)

			local cfg = setup_calls[1]
			assert.equals("ueberzug", cfg.backend)
			assert.equals(150, cfg.max_width)
			assert.equals(40, cfg.max_height)
			assert.equals(math.huge, cfg.max_height_window_percentage)
			assert.equals(math.huge, cfg.max_width_window_percentage)
			assert.is_true(cfg.integrations.markdown.enabled)
			assert.is_false(cfg.integrations.markdown.clear_in_insert_mode)
			assert.same({ "markdown", "vimwiki" }, cfg.integrations.markdown.filetypes)
			assert.same({ enabled = false }, cfg.integrations.html)
			assert.same({ enabled = false }, cfg.integrations.css)
			assert.is_true(cfg.window_overlap_clear_enabled)
			assert.is_false(cfg.editor_only_render_when_focused)
			assert.is_true(cfg.tmux_show_only_in_active_window)
		end)

		it("forwards image option overrides (overlap_clear, tmux_active_window_only, max_width/max_height)", function()
			local ok, _status, meta = dependencies.configure_image({
				image = {
					backend = "kitty",
					overlap_clear = false,
					tmux_active_window_only = false,
					max_width = 123,
					max_height = 27,
				},
			})
			assert.is_true(ok)
			assert.is_true(meta.did_setup)
			local cfg = setup_calls[1]
			assert.equals(123, cfg.max_width)
			assert.equals(27, cfg.max_height)
			assert.is_false(cfg.window_overlap_clear_enabled)
			assert.is_false(cfg.tmux_show_only_in_active_window)
		end)

		it("treats image.backend=none as a clean disabled skip", function()
			local ok, status, meta = dependencies.configure_image({ image = { backend = "none" } })
			assert.is_true(ok)
			assert.is_false(meta.did_setup)
			assert.is_true(meta.disabled)
			assert.equals("none", meta.backend)
			assert.is_truthy(status:match("skipped"))
			assert.is_truthy(status:match("image%.backend = none"))
			assert.equals(0, #setup_calls)
		end)

		it("treats legacy image_backend=none the same way", function()
			local ok, status, meta = dependencies.configure_image({ image_backend = "none" })
			assert.is_true(ok)
			assert.is_false(meta.did_setup)
			assert.is_true(meta.disabled)
			assert.is_truthy(status:match("image%.backend = none"))
			assert.equals(0, #setup_calls)
		end)

		it("skips backend none before tmux toolbox repair", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_TMPDIR = nil
			local ok, status, meta = dependencies.configure_image({ image = { backend = "none" } })
			assert.is_true(ok)
			assert.is_false(meta.did_setup)
			assert.is_truthy(status:match("none"))
			assert.is_nil(vim.env.TMUX, "backend none must skip before toolbox repair")
			assert.equals(0, #setup_calls)
		end)

		it("honors image.tmux_toolbox_repair=false without repairing TMUX", function()
			vim.env.TERM = "tmux-256color"
			vim.env.TMUX = nil
			vim.env.TMUX_PANE = nil
			vim.env.TMUX_TMPDIR = nil
			local visibility = require("pyworks.image.visibility")
			assert.is_false(visibility.needs_tmux_env_wait())
			local ok, _status, meta = dependencies.configure_image({
				image = { backend = "kitty", tmux_toolbox_repair = false },
			})
			assert.is_true(ok)
			assert.is_true(meta.did_setup)
			assert.is_nil(vim.env.TMUX, "repair disabled must leave TMUX untouched")
			assert.equals(1, #setup_calls)
		end)

		it("aligns explicit kitty on iTerm2 with the degraded capability verdict", function()
			vim.env.TERM_PROGRAM = "iTerm.app"
			vim.env.ITERM_SESSION_ID = "w0t0p0"
			local ok, _status, meta = dependencies.configure_image({ image = { backend = "kitty" } })
			assert.is_true(ok)
			assert.equals("kitty", meta.backend)
			assert.is_false(meta.is_supported)
			assert.equals("degraded", meta.level)
			assert.is_truthy(tostring(meta.reason or ""):match("iTerm2"))
			local capability = require("pyworks.image.capability")
			local verdict = capability.evaluate({
				env = capability.env_snapshot(),
				image = { enabled = true, backend = "kitty" },
				backend = "kitty",
				headless = false,
				image_available = true,
				magick_available = true,
			})
			assert.equals(verdict.level, meta.level)
			assert.equals(verdict.supported, meta.is_supported)
		end)

		it(
			"keeps explicit kitty-on-unknown-terminal, sixel and ueberzug consistent with the capability verdict",
			function()
				for _, name in ipairs({ "kitty", "sixel", "ueberzug" }) do
					package.loaded["pyworks.dependencies"] = nil
					dependencies = require("pyworks.dependencies")
					setup_calls = {}
					local ok, _status, meta = dependencies.configure_image({ image = { backend = name } })
					assert.is_true(ok)
					assert.is_true(meta.did_setup)
					assert.equals(name, meta.backend)
					assert.equals(name, setup_calls[1].backend)
					assert.is_true(meta.is_supported)
					local capability = require("pyworks.image.capability")
					local verdict = capability.evaluate({
						env = capability.env_snapshot(),
						image = { enabled = true, backend = name },
						backend = name,
						headless = false,
						image_available = true,
						magick_available = true,
					})
					assert.equals(verdict.level, meta.level)
					assert.equals(verdict.supported, meta.is_supported)
				end
			end
		)

		it("auto-selects live ueberzug on X11/Wayland when installed", function()
			vim.env.TERM = "xterm-256color"
			vim.env.DISPLAY = ":0"
			local orig_exec = vim.fn.executable
			vim.fn.executable = function(name)
				if name == "ueberzugpp" or name == "magick" then
					return 1
				end
				return 0
			end
			local ok_call, ok, _status, meta = pcall(dependencies.configure_image, { image = { backend = "auto" } })
			vim.fn.executable = orig_exec
			assert.is_true(ok_call)
			assert.is_true(ok)
			assert.equals("ueberzug", setup_calls[1].backend)
			assert.equals("ueberzug", meta.backend)
			assert.is_true(meta.is_supported)
		end)

		it("detects the backend when opts.image_backend is absent", function()
			vim.env.TERM_PROGRAM = "WezTerm"
			vim.env.KITTY_WINDOW_ID = nil
			vim.env.WEZTERM_PANE = nil
			vim.env.ITERM_SESSION_ID = nil
			vim.env.GHOSTTY_RESOURCES_DIR = nil
			vim.env.DISPLAY = nil
			vim.env.TMUX = nil

			local ok, status, meta = dependencies.configure_image()
			assert.is_true(ok)
			assert.equals("kitty", setup_calls[1].backend)
			assert.is_true(meta.did_setup)
			assert.is_truthy(status:match("WezTerm"))
		end)

		it("respects skip_image without calling setup", function()
			local ok, status, meta = dependencies.configure_image({ skip_image = true })
			assert.is_false(ok)
			assert.is_truthy(status:match("skip"))
			assert.is_false(meta.did_setup)
			assert.equals(0, #setup_calls)
		end)

		it("does not setup when lazy spec is absent (proceeds with ours)", function()
			package.loaded["lazy.core.config"] = { plugins = {} }
			local ok, _status, meta = dependencies.configure_image({ image_backend = "kitty" })
			assert.is_true(ok)
			assert.is_true(meta.did_setup)
			assert.equals(1, #setup_calls)
		end)

		it("defers to a lazy spec with opts", function()
			package.loaded["lazy.core.config"] = {
				plugins = {
					{ "image.nvim", opts = { backend = "kitty" } },
				},
			}
			local ok, status, meta = dependencies.configure_image()
			assert.is_true(ok)
			assert.is_truthy(status:match("deferred"))
			assert.is_false(meta.did_setup)
			assert.equals(0, #setup_calls)
		end)

		it("defers to a lazy spec with a config function", function()
			package.loaded["lazy.core.config"] = {
				plugins = {
					{ name = "image.nvim", config = function() end },
				},
			}
			local ok, status, meta = dependencies.configure_image()
			assert.is_true(ok)
			assert.is_truthy(status:match("deferred"))
			assert.is_false(meta.did_setup)
			assert.equals(0, #setup_calls)
		end)

		it("reports setup failure truthfully and allows a later retry", function()
			local attempts = 0
			package.loaded["image"] = {
				setup = function()
					attempts = attempts + 1
					error("boom")
				end,
			}
			local ok, status, meta = dependencies.configure_image({ image_backend = "kitty" })
			assert.is_false(ok)
			assert.is_truthy(status:match("boom"))
			assert.is_false(meta.did_setup)
			assert.equals(1, attempts)

			-- Failed setup must not set the configured flag.
			local ok2 = dependencies.configure_image({ image_backend = "kitty" })
			assert.is_false(ok2)
			assert.equals(2, attempts)
		end)

		it("is idempotent (no double setup)", function()
			local ok1, _s1, meta1 = dependencies.configure_image({ image_backend = "kitty" })
			local ok2, status2, meta2 = dependencies.configure_image({ image_backend = "kitty" })
			assert.is_true(ok1)
			assert.is_true(meta1.did_setup)
			assert.is_true(ok2)
			assert.is_false(meta2.did_setup)
			assert.is_truthy(status2:match("already configured"))
			assert.equals(1, #setup_calls)
		end)

		it("configure_image then ensure_dependencies performs a single setup", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			-- Stub has no state.backend, so the ensure check always fails and
			-- exercises the fix closure too.
			assert.is_true(dependencies.configure_image({ image_backend = "kitty" }))
			local ok = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_true(ok)
			assert.equals(1, #setup_calls)

			-- Reverse call order is also single-setup.
			fresh_dependencies()
			setup_calls = {}
			local ok2 = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_true(ok2)
			assert.is_true(dependencies.configure_image({ image_backend = "kitty" }))
			assert.equals(1, #setup_calls)
		end)
	end)

	describe("ensure_dependencies", function()
		it("returns true when a failing check's fix succeeds", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			local ok = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_true(ok)
			assert.equals(1, #setup_calls)
		end)

		it("returns false when a failing check's fix fails", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			package.loaded["image"] = {
				setup = function()
					error("setup exploded")
				end,
			}
			local ok = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_false(ok)
			assert.is_true(#notes > 0, "failed fix should notify the issue")
			assert.is_truthy(notes[1]:match("setup exploded"))
		end)

		it("honors skip_molten, skip_jupytext, and skip_image", function()
			utils_stub.is_plugin_installed = function()
				return false
			end
			local ok = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				skip_image = true,
			})
			assert.is_true(ok)
			assert.equals(0, #setup_calls)
			assert.same({}, notes)
		end)

		it("skip_image prevents image setup even when other checks run", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			local ok = dependencies.ensure_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				skip_image = true,
			})
			assert.is_true(ok)
			assert.equals(0, #setup_calls)
		end)

		it("treats image.backend=none as disabled (no plugin check, Lazy sync, or setup error)", function()
			local asked = {}
			utils_stub.is_plugin_installed = function(name)
				asked[#asked + 1] = name
				return false
			end
			for _, opts in ipairs({
				{ skip_molten = true, skip_jupytext = true, image = { backend = "none" } },
				{ skip_molten = true, skip_jupytext = true, image_backend = "none" },
			}) do
				notes = {}
				asked = {}
				local ok = dependencies.ensure_dependencies(opts)
				assert.is_true(ok)
				assert.same({}, notes)
				for _, name in ipairs(asked) do
					assert.is_nil(tostring(name):match("image%.nvim"))
				end
			end
			assert.equals(0, #setup_calls)
		end)

		it("warns with exact capability fixes when ImageMagick is missing (no :Lazy sync)", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			vim.env.KITTY_WINDOW_ID = "1"
			local orig_exec = vim.fn.executable
			vim.fn.executable = function(name)
				if name == "magick" then
					return 0
				end
				return orig_exec(name)
			end
			local ok_call, ok = pcall(dependencies.ensure_dependencies, {
				skip_molten = true,
				skip_jupytext = true,
				image = { backend = "kitty" },
			})
			vim.fn.executable = orig_exec
			assert.is_true(ok_call)
			assert.is_true(ok)
			assert.equals(1, #setup_calls)
			local joined = table.concat(notes, "\n")
			assert.is_truthy(joined:match("Image capability: degraded"))
			assert.is_truthy(joined:match("ImageMagick"))
			assert.is_truthy(joined:match("install ImageMagick"))
			assert.is_nil(joined:match("Missing dependencies"))
			assert.is_nil(joined:match(":Lazy sync"))
		end)

		it("warns for tmux allow-passthrough=off from the live tmux snapshot (no :Lazy sync)", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			vim.env.TMUX = "/tmp/tmux-1000/default,1,0"
			vim.env.TERM_PROGRAM = "ghostty"
			local visibility = require("pyworks.image.visibility")
			local orig_info = visibility.get_tmux_info
			visibility.get_tmux_info = function()
				return { is_tmux = true, allow_passthrough = "off", focus_events = "on" }
			end
			local ok_call, ok = pcall(dependencies.ensure_dependencies, {
				skip_molten = true,
				skip_jupytext = true,
				image = { backend = "auto" },
			})
			visibility.get_tmux_info = orig_info
			assert.is_true(ok_call)
			assert.is_true(ok)
			assert.equals(1, #setup_calls)
			local joined = table.concat(notes, "\n")
			assert.is_truthy(joined:match("Image capability: degraded"))
			assert.is_truthy(joined:match("allow%-passthrough"))
			assert.is_truthy(joined:match("set %-g allow%-passthrough on"))
			assert.is_nil(joined:match("Missing dependencies"))
			assert.is_nil(joined:match(":Lazy sync"))
		end)

		it("setup validates opts and forwards them to ensure_dependencies", function()
			local received
			local orig_ensure = dependencies.ensure_dependencies
			dependencies.ensure_dependencies = function(o)
				received = o
				return true
			end
			vim.defer_fn = function(fn)
				fn()
				return 1
			end
			local ok = pcall(dependencies.setup, { skip_molten = true, image_backend = "kitty" })
			dependencies.ensure_dependencies = orig_ensure
			assert.is_true(ok)
			assert.is_table(received)
			assert.is_true(received.skip_molten)
			assert.equals("kitty", received.image_backend)

			assert.has_error(function()
				dependencies.setup("not-a-table")
			end)
		end)
	end)

	describe("install_dependencies", function()
		it("forwards validated opts to ensure_dependencies and returns its result", function()
			local received
			local orig_ensure = dependencies.ensure_dependencies
			dependencies.ensure_dependencies = function(o)
				received = o
				return true
			end
			local ok = dependencies.install_dependencies({ skip_image = true, skip_molten = true })
			dependencies.ensure_dependencies = orig_ensure
			assert.is_true(ok)
			assert.is_table(received)
			assert.is_true(received.skip_image)
			assert.is_true(received.skip_molten)
			assert.is_truthy(notes[1]:match("All dependencies are properly configured"))
		end)

		it("returns true on check-ok/fix-true via real ensure_dependencies", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			local ok = dependencies.install_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_true(ok)
			assert.equals(1, #setup_calls)
		end)

		it("returns false when ensure_dependencies reports a failed fix", function()
			utils_stub.is_plugin_installed = function(name)
				return name == "image.nvim"
			end
			package.loaded["image"] = {
				setup = function()
					error("nope")
				end,
			}
			local ok = dependencies.install_dependencies({
				skip_molten = true,
				skip_jupytext = true,
				image_backend = "kitty",
			})
			assert.is_false(ok)
			for _, note in ipairs(notes) do
				assert.is_nil(note:match("All dependencies are properly configured"))
			end
		end)

		it("rejects non-table opts", function()
			assert.has_error(function()
				dependencies.install_dependencies("not-a-table")
			end)
		end)
	end)

	describe("check_health", function()
		it("reports jupytext CLI only once (no duplicated PATH probe)", function()
			package.loaded["image"] = {}
			local entries = dependencies.check_health()
			local jupytext_entries = 0
			for _, line in ipairs(entries) do
				if line:match("jupytext CLI") then
					jupytext_entries = jupytext_entries + 1
				end
			end
			assert.equals(1, jupytext_entries)
		end)
	end)
end)
