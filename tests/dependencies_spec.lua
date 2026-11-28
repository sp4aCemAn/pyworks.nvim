-- Tests for pyworks.dependencies (first coverage for this module)
-- Focus: terminal image-backend detection honesty (v0.4.1 regression:
-- iTerm2 was claimed kitty-protocol capable and produced broken renders).

describe("dependencies", function()
	local dependencies

	before_each(function()
		package.loaded["pyworks.dependencies"] = nil
		dependencies = require("pyworks.dependencies")
	end)

	-- Backend detection reads env vars at call time; pin the ones the
	-- function consults so the host terminal cannot leak into results.
	local ENV_KEYS = {
		"KITTY_WINDOW_ID",
		"WEZTERM_PANE",
		"ITERM_SESSION_ID",
		"GHOSTTY_RESOURCES_DIR",
		"DISPLAY",
		"TMUX",
		"TERM_PROGRAM",
	}
	local saved_env = {}

	local function pin_env(t)
		for _, key in ipairs(ENV_KEYS) do
			saved_env[key] = vim.env[key]
			vim.env[key] = t[key] -- nil clears
		end
	end

	local function restore_env()
		for _, key in ipairs(ENV_KEYS) do
			vim.env[key] = saved_env[key]
		end
	end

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
