-- Tests for pyworks.dependencies: image.nvim single-owner config, ensure/fix
-- return semantics, skip flags, setup/install opts forwarding.

describe("dependencies", function()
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
				TMUX = vim.env.TMUX,
			},
		}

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
			assert.is_false(cfg.window_overlap_clear_enabled)
			assert.is_false(cfg.editor_only_render_when_focused)
			assert.is_false(cfg.tmux_show_only_in_active_window)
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
