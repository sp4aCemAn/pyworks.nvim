-- Presentation composition root (Slice 1c + Slice 2 resolver wiring).
--
-- Owns the inline-figure refresh triggers and delegates rendering to
-- notebook/inline_figure.lua. Per-kind surfaces come from the single pure
-- resolver (core/output_surface.lua), never ad-hoc config reads; float/panel
-- renderers arrive in Slices 4/4b, so non-inline resolved surfaces clear the
-- inline block here.

local M = {}

local inline_figure = require("pyworks.notebook.inline_figure")
local output_model = require("pyworks.core.output_model")
local output_surface = require("pyworks.core.output_surface")

local DEFAULTS = inline_figure._DEFAULTS

local active = {}
local scheduled = false

local capability_cache = { key = nil, value = nil }

local function resolve_bufnr(bufnr)
	if not bufnr or bufnr == 0 then
		return vim.api.nvim_get_current_buf()
	end
	return bufnr
end

local function normalize_capability(cap)
	if type(cap) == "string" then
		return { level = cap }
	end
	if type(cap) == "table" and type(cap.level) == "string" then
		return { level = cap.level, reason = cap.reason }
	end
	return nil
end

local function resolve_headless(opts)
	if type(opts.headless) == "boolean" then
		return opts.headless
	end
	local ok, uis = pcall(vim.api.nvim_list_uis)
	if ok and type(uis) == "table" then
		return #uis == 0
	end
	return false
end

local function image_module_loaded()
	return type(package.loaded["image"]) == "table"
end

local function live_capabilities(cfg, headless)
	local image = type(cfg.image) == "table" and cfg.image or {}
	local loaded = image_module_loaded()
	local ok_mod, mod = pcall(require, "pyworks.image.capability")
	local getter = ok_mod and type(mod) == "table" and type(mod.get) == "function" and mod.get or nil
	local key = table.concat(
		{ tostring(image.enabled), tostring(image.backend), tostring(headless), tostring(loaded), tostring(getter) },
		"|"
	)
	if capability_cache.key == key and capability_cache.value ~= nil then
		return vim.deepcopy(capability_cache.value)
	end
	local result = nil
	if getter then
		-- Pass image_available explicitly so capability.get never lazy-loads
		-- image.nvim just to answer routing. The report is cached per config
		-- shape/headless/image-module state.
		local ok_get, report = pcall(getter, {
			config = cfg,
			headless = headless,
			image_available = loaded,
		})
		if ok_get and type(report) == "table" and type(report.level) == "string" then
			result = { level = report.level, reason = report.reason }
		end
	end
	if result == nil then
		result = { level = "full" }
	end
	capability_cache.key = key
	capability_cache.value = vim.deepcopy(result)
	return result
end

local function read_config(opts)
	opts = opts or {}
	local mode = "reserve"
	local inline_config = vim.deepcopy(DEFAULTS)
	local cfg = {}
	local ok, pyworks = pcall(require, "pyworks")
	if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
		local cfg_ok, loaded = pcall(pyworks.get_config)
		if cfg_ok and type(loaded) == "table" then
			cfg = loaded
		end
	end
	local output = type(cfg.output) == "table" and cfg.output or {}
	if type(output.inline) == "table" then
		if output.inline.mode ~= nil then
			mode = output.inline.mode
		end
		for key, value in pairs(output.inline) do
			if key ~= "mode" then
				inline_config[key] = value
			end
		end
	end
	local execution = type(cfg.execution) == "table" and cfg.execution or {}
	local image = type(cfg.image) == "table" and cfg.image or {}
	local headless = resolve_headless(opts)
	local capabilities = normalize_capability(opts.capability)
	if capabilities == nil then
		if image.enabled == false then
			capabilities = { level = "none", reason = "image.enabled = false" }
		elseif image.backend == "none" then
			capabilities = { level = "none", reason = "image.backend = none" }
		elseif headless then
			capabilities = { level = "none", reason = "headless (no UI)" }
		else
			capabilities = live_capabilities(cfg, headless)
		end
	end
	local resolution = output_surface.resolve("image", cfg, {
		transport = execution.transport or "auto",
		capabilities = capabilities,
		headless = headless,
		panel_available = false,
	})
	return {
		surface = resolution.resolved or "inline",
		mode = mode,
		inline = inline_config,
		resolution = resolution,
		config = cfg,
		capabilities = capabilities,
		headless = headless,
	}
end

local function capability_level(capability)
	if type(capability) == "string" then
		return capability
	end
	if type(capability) == "table" then
		return capability.level
	end
	return nil
end

local function degraded_placeholder_capability(capability, reason)
	if capability_level(capability) == "degraded" then
		return capability
	end
	return { level = "degraded", reason = reason }
end

local function notify_visibility_refresh()
	local ok, visibility = pcall(require, "pyworks.image.visibility")
	if ok and type(visibility) == "table" and type(visibility.refresh) == "function" then
		pcall(visibility.refresh)
	end
end

local function is_displayed_in_current_tab(bufnr)
	local ok_wins, wins = pcall(vim.api.nvim_tabpage_list_wins, 0)
	if not ok_wins or type(wins) ~= "table" then
		return false
	end
	for _, win in ipairs(wins) do
		local ok_valid, valid = pcall(vim.api.nvim_win_is_valid, win)
		if ok_valid and valid then
			local ok_buf, buf = pcall(vim.api.nvim_win_get_buf, win)
			if ok_buf and buf == bufnr then
				return true
			end
		end
	end
	return false
end

local function refresh_all()
	if scheduled then
		return
	end
	scheduled = true
	vim.schedule(function()
		scheduled = false
		for bufnr in pairs(active) do
			if
				vim.api.nvim_buf_is_valid(bufnr)
				and vim.api.nvim_buf_is_loaded(bufnr)
				and is_displayed_in_current_tab(bufnr)
			then
				pcall(M.render, bufnr)
			end
		end
	end)
end

--- Render/refresh all presentation-owned surfaces for a buffer.
function M.render(bufnr, opts)
	vim.validate({
		bufnr = { bufnr, "number", true },
		opts = { opts, "table", true },
	})
	opts = opts or {}
	bufnr = resolve_bufnr(bufnr)
	if not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
		return { skipped = true, reason = "invalid buffer" }
	end
	active[bufnr] = true

	local config = read_config(opts)
	local surface = config.surface
	local mode = config.mode

	local records = nil
	if opts.model == nil and opts.records == nil then
		records = output_model.observe(bufnr)
	else
		records = opts.records
	end

	if surface == "none" then
		inline_figure.clear(bufnr)
		notify_visibility_refresh()
		return {
			skipped = true,
			reason = config.resolution.reason or "figures-none",
			surface = surface,
			resolution = config.resolution,
		}
	end
	if surface == "inline" and mode == "none" then
		inline_figure.clear(bufnr)
		notify_visibility_refresh()
		return {
			skipped = true,
			reason = "figures-none",
			surface = surface,
			resolution = config.resolution,
		}
	end

	local capability = config.capabilities
	local inline_opts = {}
	for key, value in pairs(opts) do
		inline_opts[key] = value
	end
	inline_opts.config = config.inline
	inline_opts.model = opts.model or output_model
	inline_opts.records = records
	if surface == "placeholder" then
		capability = degraded_placeholder_capability(capability, "placeholder surface")
	elseif not (surface == "inline" and mode == "reserve") then
		if surface == "inline" and mode == "placeholder" then
			capability = degraded_placeholder_capability(capability, "placeholder mode")
		else
			-- float/split renderers arrive in Slices 4/4b; no inline block now.
			inline_figure.clear(bufnr)
			notify_visibility_refresh()
			return {
				skipped = true,
				reason = "non-inline surface",
				surface = surface,
				resolution = config.resolution,
			}
		end
	end
	inline_opts.capability = capability
	local result = inline_figure.render(bufnr, inline_opts)
	notify_visibility_refresh()
	return result
end

--- Register a buffer for VimResized/WinScrolled refresh. Idempotent.
function M.setup_buffer(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	bufnr = resolve_bufnr(bufnr)
	active[bufnr] = true
	return true
end

--- Clean up all presentation state for a buffer (delete/wipeout/reload/deinit).
function M.cleanup(bufnr)
	vim.validate({ bufnr = { bufnr, "number", true } })
	bufnr = resolve_bufnr(bufnr)
	active[bufnr] = nil
	pcall(inline_figure.clear, bufnr)
	pcall(output_model.reset, bufnr)
	notify_visibility_refresh()
	return true
end

M._active = active
M._read_config = read_config
M._reset_capability_cache = function()
	capability_cache.key = nil
	capability_cache.value = nil
end

local trigger_group = vim.api.nvim_create_augroup("PyworksPresentation", { clear = true })
vim.api.nvim_create_autocmd({ "VimResized", "WinScrolled" }, {
	group = trigger_group,
	callback = function()
		refresh_all()
	end,
	desc = "Pyworks: re-render inline figure geometry on resize/scroll",
})
vim.api.nvim_create_autocmd("BufEnter", {
	group = trigger_group,
	callback = function()
		refresh_all()
	end,
	desc = "Pyworks: re-render inline figures when a buffer becomes visible again",
})
vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
	group = trigger_group,
	callback = function(ev)
		M.cleanup(ev.buf)
	end,
	desc = "Pyworks: clean up presentation state on buffer delete/wipeout",
})
vim.api.nvim_create_autocmd("User", {
	group = trigger_group,
	pattern = "MoltenDeinitPost",
	callback = function(ev)
		-- Molten deinit is per-buffer; clean the buffer the event fired in.
		local bufnr = ev and type(ev.buf) == "number" and ev.buf > 0 and ev.buf or vim.api.nvim_get_current_buf()
		M.cleanup(bufnr)
	end,
	desc = "Pyworks: clean up presentation state on Molten deinit",
})

return M
