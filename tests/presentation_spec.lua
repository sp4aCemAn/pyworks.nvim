-- Presentation composition-root routing tests (Slice 2 resolver wiring).
-- Covers live capability/headless consumption, explicit overrides, placeholder
-- enforcement, reason accuracy, and no-lazy-image.nvim-load behavior.

describe("notebook presentation routing", function()
	local presentation
	local inline_figure
	local cell_engine
	local bufnr
	local saved_pyworks
	local saved_capability
	local saved_image
	local saved_visibility
	local original_render
	local original_clear
	local render_calls
	local clear_calls

	local function set_config(cfg)
		package.loaded["pyworks"] = {
			get_config = function()
				return cfg
			end,
		}
	end

	local function stub_capability(report, calls)
		local getter = function(opts)
			if calls then
				calls[#calls + 1] = opts
			end
			if type(report) == "function" then
				return report(opts)
			end
			return report
		end
		package.loaded["pyworks.image.capability"] = { get = getter }
		return getter
	end

	local function render_with(opts)
		local before_render = #render_calls
		local before_clear = #clear_calls
		local result = presentation.render(bufnr, opts)
		local call = #render_calls > before_render and render_calls[#render_calls] or nil
		local cleared = #clear_calls > before_clear
		return result, call, cleared
	end

	before_each(function()
		saved_pyworks = package.loaded["pyworks"]
		saved_capability = package.loaded["pyworks.image.capability"]
		saved_image = package.loaded["image"]
		saved_visibility = package.loaded["pyworks.image.visibility"]
		cell_engine = require("pyworks.core.cell_engine")
		cell_engine.configure({ cell_marker = "# %%" })
		package.loaded["pyworks.notebook.presentation"] = nil
		inline_figure = require("pyworks.notebook.inline_figure")
		original_render = inline_figure.render
		original_clear = inline_figure.clear
		render_calls = {}
		clear_calls = {}
		inline_figure.render = function(buf, opts)
			render_calls[#render_calls + 1] = { bufnr = buf, opts = opts }
			return {
				mock = true,
				capability = type(opts.capability) == "table" and opts.capability.level or opts.capability,
			}
		end
		inline_figure.clear = function(buf)
			clear_calls[#clear_calls + 1] = buf
			return true
		end
		presentation = require("pyworks.notebook.presentation")
		bufnr = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "# %%", "plot()" })
		vim.api.nvim_set_current_buf(bufnr)
		set_config({})
		stub_capability({ level = "full" })
	end)

	after_each(function()
		inline_figure.render = original_render
		inline_figure.clear = original_clear
		if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
		package.loaded["pyworks"] = saved_pyworks
		package.loaded["pyworks.image.capability"] = saved_capability
		package.loaded["image"] = saved_image
		package.loaded["pyworks.image.visibility"] = saved_visibility
		cell_engine.configure({ cell_marker = "# %%" })
	end)

	describe("default routing and overrides", function()
		it("uses live capability in the default non-headless path", function()
			local calls = {}
			stub_capability({ level = "full" }, calls)
			local _, call = render_with({ headless = false })
			assert.is_not_nil(call)
			assert.equals("full", call.opts.capability.level)
			local cfg = presentation._read_config({ headless = false })
			assert.equals("inline", cfg.surface)
			assert.same({ configured = "inline", resolved = "inline", reason = "default" }, cfg.resolution)
			assert.equals(1, #calls, "capability is cached across reads with the same config/headless/image state")
			assert.is_false(calls[1].headless)
			assert.is_boolean(calls[1].image_available)
		end)

		it("honors live degraded and none verdicts and propagates them to rendering", function()
			set_config({})
			stub_capability({ level = "degraded", reason = "tmux: allow-passthrough off" })
			local cfg = presentation._read_config({ headless = false })
			assert.same({ configured = "inline", resolved = "inline", reason = "default" }, cfg.resolution)
			assert.same({ level = "degraded", reason = "tmux: allow-passthrough off" }, cfg.capabilities)
			local _, call = render_with({ headless = false })
			assert.is_not_nil(call)
			assert.equals("degraded", call.opts.capability.level)
			assert.equals("tmux: allow-passthrough off", call.opts.capability.reason)

			stub_capability({ level = "none", reason = "image.nvim unavailable" })
			presentation._reset_capability_cache()
			local cfg_none = presentation._read_config({ headless = false })
			assert.same({ configured = "inline", resolved = "none", reason = "capability none" }, cfg_none.resolution)
			local skipped, no_call, cleared = render_with({ headless = false })
			assert.is_nil(no_call)
			assert.is_true(cleared)
			assert.is_true(skipped.skipped)
			assert.equals("capability none", skipped.reason)
		end)

		it("falls back safely to full when capability.get is unavailable or errors", function()
			package.loaded["pyworks.image.capability"] = {
				get = function()
					error("boom")
				end,
			}
			local cfg = presentation._read_config({ headless = false })
			assert.equals("full", cfg.capabilities.level)
			assert.equals("inline", cfg.resolution.resolved)
			local _, call = render_with({ headless = false })
			assert.is_not_nil(call)
			assert.equals("full", call.opts.capability.level)

			package.loaded["pyworks.image.capability"] = {}
			presentation._reset_capability_cache()
			local cfg2 = presentation._read_config({ headless = false })
			assert.equals("full", cfg2.capabilities.level)
		end)

		it("honors explicit opts.capability and opts.headless overrides", function()
			set_config({ image = { enabled = false } })
			local calls = {}
			stub_capability({ level = "none", reason = "should not be used" }, calls)
			local cfg = presentation._read_config({ headless = false, capability = { level = "full" } })
			assert.equals(0, #calls)
			assert.same({ level = "full" }, cfg.capabilities)
			assert.equals("inline", cfg.resolution.resolved)
			local _, call = render_with({ headless = false, capability = { level = "full" } })
			assert.is_not_nil(call)
			assert.equals("full", call.opts.capability.level)

			local cfg_none = presentation._read_config({ headless = false, capability = { level = "none" } })
			assert.same({ configured = "inline", resolved = "none", reason = "capability none" }, cfg_none.resolution)
			local skipped, no_call = render_with({ headless = false, capability = { level = "none" } })
			assert.is_nil(no_call)
			assert.equals("capability none", skipped.reason)
		end)
	end)

	describe("headless detection", function()
		it("treats a no-UI session as headless unless opts.headless overrides", function()
			assert.equals(0, #vim.api.nvim_list_uis(), "test runner is a no-UI session")
			local calls = {}
			stub_capability({ level = "full" }, calls)
			local cfg = presentation._read_config({})
			assert.is_true(cfg.headless)
			assert.same({ configured = "inline", resolved = "none", reason = "headless" }, cfg.resolution)
			assert.equals(0, #calls, "headless short-circuits capability probing")
			local skipped, call, cleared = render_with({})
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.equals("headless", skipped.reason)

			local non_headless = presentation._read_config({ headless = false })
			assert.is_false(non_headless.headless)
			assert.equals("inline", non_headless.resolution.resolved)
			local _, rendered = render_with({ headless = false })
			assert.is_not_nil(rendered)
		end)

		it("honors explicit opts.headless=true override", function()
			stub_capability({ level = "full" })
			local cfg = presentation._read_config({ headless = true })
			assert.equals("none", cfg.resolution.resolved)
			assert.equals("headless", cfg.resolution.reason)
			local skipped, call, cleared = render_with({ headless = true })
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.equals("headless", skipped.reason)
		end)
	end)

	describe("surface and inline mode routing", function()
		it(
			"routes image surface placeholder and forces degraded behavior even with a full capability override",
			function()
				set_config({ output = { surfaces = { image = "placeholder" } } })
				stub_capability({ level = "full" })
				local cfg = presentation._read_config({ headless = false })
				assert.same(
					{ configured = "placeholder", resolved = "placeholder", reason = "configured" },
					cfg.resolution
				)
				assert.equals("placeholder", cfg.surface)
				local _, call, cleared = render_with({ headless = false, capability = { level = "full" } })
				assert.is_false(cleared)
				assert.is_not_nil(call)
				assert.equals("degraded", call.opts.capability.level)
				assert.equals("placeholder surface", call.opts.capability.reason)
			end
		)

		it("routes image surface none with the resolver reason", function()
			set_config({ output = { surfaces = { image = "none" } } })
			stub_capability({ level = "full" })
			local skipped, call, cleared = render_with({ headless = false })
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.is_true(skipped.skipped)
			assert.equals("configured", skipped.reason)
		end)

		it("routes image surface float to non-inline clear", function()
			set_config({ output = { surfaces = { image = "float" }, float = { enabled = true } } })
			stub_capability({ level = "full" })
			local cfg = presentation._read_config({ headless = false })
			assert.same({ configured = "float", resolved = "float", reason = "configured" }, cfg.resolution)
			local skipped, call, cleared = render_with({ headless = false })
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.equals("non-inline surface", skipped.reason)
		end)

		it("routes image surface split via resolver panel-unavailable fallback", function()
			set_config({ output = { surfaces = { image = "split" }, panel = { enabled = true } } })
			stub_capability({ level = "full" })
			local cfg = presentation._read_config({ headless = false })
			assert.same(
				{ configured = "split", resolved = "inline", reason = "panel renderer unavailable" },
				cfg.resolution
			)
			assert.equals("inline", cfg.surface)
			local _, call = render_with({ headless = false })
			assert.is_not_nil(call)
		end)

		it("routes inline.mode=none to figures-none and inline.mode=placeholder to forced degraded", function()
			set_config({ output = { inline = { mode = "none" } } })
			stub_capability({ level = "full" })
			local skipped, call, cleared = render_with({ headless = false })
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.equals("figures-none", skipped.reason)

			set_config({ output = { inline = { mode = "placeholder" } } })
			local _, placeholder_call, placeholder_cleared = render_with({
				headless = false,
				capability = { level = "full" },
			})
			assert.is_false(placeholder_cleared)
			assert.is_not_nil(placeholder_call)
			assert.equals("degraded", placeholder_call.opts.capability.level)
			assert.equals("placeholder mode", placeholder_call.opts.capability.reason)
		end)
	end)

	describe("visibility refresh notification", function()
		it("calls visibility.refresh after rendering and after clearing", function()
			local refresh_calls = 0
			package.loaded["pyworks.image.visibility"] = {
				refresh = function()
					refresh_calls = refresh_calls + 1
				end,
			}
			local ok, err = pcall(function()
				local _, call = render_with({ headless = false })
				assert.is_not_nil(call)
				assert.is_true(refresh_calls >= 1, "render must notify visibility.refresh")

				local before_clear = refresh_calls
				set_config({ output = { surfaces = { image = "none" } } })
				local skipped = render_with({ headless = false })
				assert.is_true(skipped.skipped)
				assert.is_true(refresh_calls > before_clear, "clear must notify visibility.refresh too")
			end)
			package.loaded["pyworks.image.visibility"] = saved_visibility
			assert.is_true(ok, tostring(err))
		end)
	end)

	describe("config-image gates and lazy-load safety", function()
		it("honors image.enabled=false and image.backend=none without consulting capability", function()
			local calls = {}
			stub_capability({ level = "full" }, calls)
			set_config({ image = { enabled = false } })
			local cfg = presentation._read_config({ headless = false })
			assert.equals(0, #calls)
			assert.same({ level = "none", reason = "image.enabled = false" }, cfg.capabilities)
			assert.same({ configured = "inline", resolved = "none", reason = "capability none" }, cfg.resolution)
			local skipped, call, cleared = render_with({ headless = false })
			assert.is_nil(call)
			assert.is_true(cleared)
			assert.equals("capability none", skipped.reason)

			set_config({ image = { backend = "none" } })
			local cfg_backend = presentation._read_config({ headless = false })
			assert.equals(0, #calls)
			assert.same({ level = "none", reason = "image.backend = none" }, cfg_backend.capabilities)
			assert.same(
				{ configured = "inline", resolved = "none", reason = "capability none" },
				cfg_backend.resolution
			)
		end)

		it("does not force a lazy image.nvim require when probing capability", function()
			package.loaded["image"] = nil
			local calls = {}
			stub_capability({ level = "full" }, calls)
			presentation._reset_capability_cache()
			local cfg = presentation._read_config({ headless = false })
			assert.is_false(calls[1].image_available, "unloaded image module reported without requiring it")
			assert.is_nil(package.loaded["image"], "presentation must not require image.nvim during routing")
			local cfg2 = presentation._read_config({ headless = false })
			assert.equals(1, #calls, "second read uses cached report")
			assert.equals(cfg.capabilities.level, cfg2.capabilities.level)

			-- Once image.nvim is loaded the cache key changes and probes true.
			package.loaded["image"] = { state = { enabled = true, images = {} } }
			local cfg3 = presentation._read_config({ headless = false })
			assert.equals(2, #calls)
			assert.is_true(calls[2].image_available)
			assert.equals("inline", cfg3.resolution.resolved)
		end)
	end)
end)
