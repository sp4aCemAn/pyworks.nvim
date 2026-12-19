-- Pure output surface resolver matrix tests (Slice 2).
-- Covers (kind, requested, transport, capability, headless, panel_enabled,
-- panel_available) plus float opt-in gating and reason strings.

local output_surface = require("pyworks.core.output_surface")

describe("core.output_surface", function()
	local function cfg(overrides)
		local base = {
			output = {
				surfaces = { text = "inline", error = "float", image = "inline" },
				inline = { mode = "reserve" },
				float = {
					enabled = true,
					error = { mode = "on-error", history = true },
					text = { auto_open = "off" },
					image = { auto_open = "off" },
				},
				panel = { enabled = false },
			},
			execution = { transport = "molten" },
			image = { enabled = true, backend = "auto" },
		}
		return vim.tbl_deep_extend("force", base, overrides or {})
	end

	local function resolve(kind, overrides, ctx)
		return output_surface.resolve(kind, cfg(overrides), ctx or {})
	end

	describe("defaults and configured values", function()
		it("resolves all kind defaults with reason default", function()
			local all = output_surface.resolve_all(cfg(), { transport = "molten", capabilities = { level = "full" } })
			assert.same({ configured = "inline", resolved = "inline", reason = "default" }, all.text)
			assert.same({ configured = "float", resolved = "float", reason = "default" }, all.error)
			assert.same({ configured = "inline", resolved = "inline", reason = "default" }, all.image)
		end)

		it("accepts schema-valid configured alternatives", function()
			local config = cfg({
				output = {
					surfaces = { text = "inline", error = "notify", image = "placeholder" },
				},
			})
			assert.same(
				{ configured = "notify", resolved = "notify", reason = "configured" },
				output_surface.resolve("error", config, { transport = "molten" })
			)
			assert.same(
				{ configured = "placeholder", resolved = "placeholder", reason = "configured" },
				output_surface.resolve("image", config, { transport = "molten" })
			)
		end)

		it("returns unknown kind for unsupported kind names", function()
			local result = output_surface.resolve("figure", cfg(), {})
			assert.is_nil(result.resolved)
			assert.equals("unknown kind", result.reason)
		end)
	end)

	describe("transport limitation (text under Molten)", function()
		for _, surface in ipairs({ "float", "split", "none" }) do
			it("falls back to inline for text=" .. surface .. " under Molten/auto", function()
				for _, transport in ipairs({ "molten", "auto" }) do
					local config = cfg({
						output = { surfaces = { text = surface } },
						execution = { transport = transport },
					})
					local result = output_surface.resolve("text", config, { transport = transport })
					assert.equals(surface, result.configured)
					assert.equals("inline", result.resolved)
					assert.equals("transport limitation", result.reason)
				end
			end)
		end

		it("allows non-inline text for a future non-Molten transport", function()
			local config = cfg({
				output = { surfaces = { text = "float" } },
				execution = { transport = "pyworks-kernel" },
			})
			local result = output_surface.resolve("text", config, { transport = "pyworks-kernel" })
			assert.equals("float", result.resolved)
			assert.equals("configured", result.reason)
		end)
	end)

	describe("opt-in gates", function()
		it("split while panel disabled warns-fallback via resolver for every kind", function()
			local config = cfg({
				output = { surfaces = { text = "split", error = "split", image = "split" } },
				execution = { transport = "pyworks-kernel" },
			})
			local text = output_surface.resolve("text", config, { transport = "pyworks-kernel" })
			assert.same({ configured = "split", resolved = "inline", reason = "opt-in disabled" }, text)
			local err = output_surface.resolve("error", config, { transport = "molten" })
			assert.same({ configured = "split", resolved = "float", reason = "opt-in disabled" }, err)
			local image = output_surface.resolve("image", config, { transport = "molten" })
			assert.same({ configured = "split", resolved = "inline", reason = "opt-in disabled" }, image)
		end)

		it("split with panel enabled resolves split only when renderer available", function()
			local config = cfg({
				output = { surfaces = { error = "split", image = "split" }, panel = { enabled = true } },
			})
			local unavailable = output_surface.resolve("image", config, { panel_available = false })
			assert.same(
				{ configured = "split", resolved = "inline", reason = "panel renderer unavailable" },
				unavailable
			)
			local available = output_surface.resolve("image", config, { panel_available = true })
			assert.same({ configured = "split", resolved = "split", reason = "configured" }, available)
			local err_available = output_surface.resolve("error", config, { panel_available = true })
			assert.equals("split", err_available.resolved)
		end)

		it("text/image float requires output.float.enabled; error float default is not gated", function()
			local config = cfg({
				output = {
					surfaces = { text = "inline", image = "float", error = "float" },
					float = { enabled = false },
				},
			})
			local image = output_surface.resolve("image", config, { transport = "molten" })
			assert.same({ configured = "float", resolved = "inline", reason = "opt-in disabled" }, image)
			local err = output_surface.resolve("error", config, { transport = "molten" })
			assert.same({ configured = "float", resolved = "float", reason = "default" }, err)
			-- Future transport text float is still gated by float.enabled.
			local text_cfg = cfg({
				output = { surfaces = { text = "float" }, float = { enabled = false } },
				execution = { transport = "pyworks-kernel" },
			})
			local text = output_surface.resolve("text", text_cfg, { transport = "pyworks-kernel" })
			assert.same({ configured = "float", resolved = "inline", reason = "opt-in disabled" }, text)
		end)
	end)

	describe("headless and capability", function()
		it("headless suppresses float/panel and inline image surfaces with reason headless", function()
			local err = resolve("error", {}, { transport = "molten", headless = true })
			assert.same({ configured = "float", resolved = "none", reason = "headless" }, err)
			local panel_cfg = cfg({
				output = { surfaces = { image = "split" }, panel = { enabled = true } },
			})
			local split_img = output_surface.resolve("image", panel_cfg, {
				transport = "molten",
				headless = true,
				panel_available = true,
			})
			assert.same({ configured = "split", resolved = "none", reason = "headless" }, split_img)
			local inline_img = resolve("image", {}, { transport = "molten", headless = true })
			assert.same({ configured = "inline", resolved = "none", reason = "headless" }, inline_img)
			local text = resolve("text", {}, { transport = "molten", headless = true })
			assert.equals("inline", text.resolved)
		end)

		it(
			"image capability none removes inline/placeholder/float figure surfaces but not text/error/panel routing",
			function()
				local ctx = { transport = "molten", capabilities = { level = "none" } }
				local inline = resolve("image", {}, ctx)
				assert.same({ configured = "inline", resolved = "none", reason = "capability none" }, inline)
				local placeholder = resolve("image", { output = { surfaces = { image = "placeholder" } } }, ctx)
				assert.same({ configured = "placeholder", resolved = "none", reason = "capability none" }, placeholder)
				local float = resolve("image", { output = { surfaces = { image = "float" } } }, ctx)
				assert.same({ configured = "float", resolved = "none", reason = "capability none" }, float)
				local err = resolve("error", {}, ctx)
				assert.equals("float", err.resolved)
				local text = resolve("text", {}, ctx)
				assert.equals("inline", text.resolved)
				-- Text/error float and split-panel routing are unaffected by image capability none.
				local err_float = resolve("error", { output = { surfaces = { error = "float" } } }, ctx)
				assert.same({ configured = "float", resolved = "float", reason = "default" }, err_float)
				local text_float_cfg = cfg({
					output = { surfaces = { text = "float" } },
					execution = { transport = "pyworks-kernel" },
				})
				local text_float = output_surface.resolve("text", text_float_cfg, {
					transport = "pyworks-kernel",
					capabilities = { level = "none" },
				})
				assert.same({ configured = "float", resolved = "float", reason = "configured" }, text_float)
				local panel_cfg = cfg({
					output = {
						surfaces = { text = "split", error = "split", image = "split" },
						panel = { enabled = true },
					},
					execution = { transport = "pyworks-kernel" },
				})
				local split = output_surface.resolve("image", panel_cfg, {
					transport = "molten",
					capabilities = { level = "none" },
					panel_available = true,
				})
				assert.same({ configured = "split", resolved = "split", reason = "configured" }, split)
				local err_split = output_surface.resolve("error", panel_cfg, {
					transport = "molten",
					capabilities = { level = "none" },
					panel_available = true,
				})
				assert.same({ configured = "split", resolved = "split", reason = "configured" }, err_split)
			end
		)

		it("headless takes precedence over panel renderer unavailable fallback", function()
			local panel_cfg = cfg({
				output = { surfaces = { image = "split", error = "split" }, panel = { enabled = true } },
			})
			local image = output_surface.resolve("image", panel_cfg, {
				transport = "molten",
				headless = true,
				panel_available = false,
			})
			assert.same({ configured = "split", resolved = "none", reason = "headless" }, image)
			local err = output_surface.resolve("error", panel_cfg, {
				transport = "molten",
				headless = true,
				panel_available = false,
			})
			assert.same({ configured = "split", resolved = "none", reason = "headless" }, err)
		end)

		it("keeps error notify under headless (not a window surface)", function()
			local notify_cfg = cfg({ output = { surfaces = { error = "notify" } } })
			local notify = output_surface.resolve("error", notify_cfg, { transport = "molten", headless = true })
			assert.same({ configured = "notify", resolved = "notify", reason = "configured" }, notify)
		end)

		it("degraded capability keeps inline/placeholder surfaces (renderer shows placeholder)", function()
			local ctx =
				{ transport = "molten", capabilities = { level = "degraded", reason = "tmux: allow-passthrough off" } }
			local inline = resolve("image", {}, ctx)
			assert.equals("inline", inline.resolved)
			assert.equals("default", inline.reason)
		end)
	end)

	describe("explicit none, invalid requested, and ctx overrides", function()
		it("resolves explicit none surfaces as configured (and headless leaves none unchanged)", function()
			local none_cfg = cfg({
				output = { surfaces = { text = "none", error = "none", image = "none" } },
				execution = { transport = "pyworks-kernel" },
			})
			assert.same(
				{ configured = "none", resolved = "none", reason = "configured" },
				output_surface.resolve("text", none_cfg, { transport = "pyworks-kernel" })
			)
			assert.same(
				{ configured = "none", resolved = "none", reason = "configured" },
				output_surface.resolve("error", none_cfg, { transport = "molten" })
			)
			assert.same(
				{ configured = "none", resolved = "none", reason = "configured" },
				output_surface.resolve("image", none_cfg, { transport = "molten" })
			)
			assert.same(
				{ configured = "none", resolved = "none", reason = "configured" },
				output_surface.resolve("image", none_cfg, { transport = "molten", headless = true })
			)
		end)

		it("normalizes invalid requested surface strings to the kind default", function()
			local config = cfg({
				output = { surfaces = { text = "bogus", error = "bogus", image = "bogus" } },
				execution = { transport = "pyworks-kernel" },
			})
			assert.same(
				{ configured = "bogus", resolved = "inline", reason = "invalid requested" },
				output_surface.resolve("text", config, { transport = "pyworks-kernel" })
			)
			assert.same(
				{ configured = "bogus", resolved = "float", reason = "invalid requested" },
				output_surface.resolve("error", config, { transport = "molten" })
			)
			assert.same(
				{ configured = "bogus", resolved = "inline", reason = "invalid requested" },
				output_surface.resolve("image", config, { transport = "molten" })
			)
			-- Availability rules still apply after normalization.
			assert.same(
				{ configured = "bogus", resolved = "none", reason = "capability none" },
				output_surface.resolve("image", config, {
					transport = "molten",
					capabilities = { level = "none" },
				})
			)
		end)

		it("honors ctx overrides over config and accepts single capability aliases", function()
			local split_disabled_cfg = cfg({
				output = { surfaces = { image = "split" }, panel = { enabled = false } },
			})
			local split = output_surface.resolve("image", split_disabled_cfg, {
				transport = "molten",
				panel_enabled = true,
				panel_available = true,
			})
			assert.same({ configured = "split", resolved = "split", reason = "configured" }, split)

			local split_enabled_cfg = cfg({
				output = { surfaces = { image = "split" }, panel = { enabled = true } },
			})
			local unavailable = output_surface.resolve("image", split_enabled_cfg, {
				transport = "molten",
				panel_enabled = true,
				panel_available = false,
			})
			assert.same(
				{ configured = "split", resolved = "inline", reason = "panel renderer unavailable" },
				unavailable
			)

			local float_disabled_cfg = cfg({
				output = { surfaces = { image = "float" }, float = { enabled = false } },
			})
			local float = output_surface.resolve("image", float_disabled_cfg, {
				transport = "molten",
				float_enabled = true,
			})
			assert.same({ configured = "float", resolved = "float", reason = "configured" }, float)

			local molten_text_cfg = cfg({
				output = { surfaces = { text = "float" } },
				execution = { transport = "molten" },
			})
			local text = output_surface.resolve("text", molten_text_cfg, {
				transport = "pyworks-kernel",
				capabilities = "none",
			})
			assert.same({ configured = "float", resolved = "float", reason = "configured" }, text)

			local alias_none = output_surface.resolve("image", cfg(), {
				transport = "molten",
				capability = "none",
			})
			assert.same({ configured = "inline", resolved = "none", reason = "capability none" }, alias_none)
		end)
	end)

	it("validates public API arguments", function()
		assert.has_error(function()
			output_surface.resolve(123, cfg(), {})
		end)
	end)
end)
