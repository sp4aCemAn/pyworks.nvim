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

local function resolve_bufnr(bufnr)
	if not bufnr or bufnr == 0 then
		return vim.api.nvim_get_current_buf()
	end
	return bufnr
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
	local capabilities = opts.capability
	if capabilities == nil then
		capabilities = { level = "full" }
	end
	if type(cfg.image) == "table" and cfg.image.enabled == false then
		capabilities = { level = "none", reason = "image.enabled = false" }
	end
	local resolution = output_surface.resolve("image", cfg, {
		transport = execution.transport or "auto",
		capabilities = capabilities,
		headless = opts.headless == true,
		panel_available = false,
	})
	return {
		surface = resolution.resolved or "inline",
		mode = mode,
		inline = inline_config,
		resolution = resolution,
		config = cfg,
	}
end

local function refresh_all()
	if scheduled then
		return
	end
	scheduled = true
	vim.schedule(function()
		scheduled = false
		for bufnr in pairs(active) do
			if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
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

	if surface == "none" or (surface == "inline" and mode == "none") then
		inline_figure.clear(bufnr)
		return {
			skipped = true,
			reason = "figures-none",
			resolution = config.resolution,
		}
	end

	local capability = opts.capability
	local inline_opts = {}
	for key, value in pairs(opts) do
		inline_opts[key] = value
	end
	inline_opts.config = config.inline
	inline_opts.model = opts.model or output_model
	inline_opts.records = records
	if surface == "placeholder" then
		if capability == nil then
			capability = { level = "degraded", reason = "placeholder surface" }
		end
	elseif not (surface == "inline" and mode == "reserve") then
		if surface == "inline" and mode == "placeholder" then
			if capability == nil then
				capability = { level = "degraded", reason = "placeholder mode" }
			end
		else
			-- float/split renderers arrive in Slices 4/4b; no inline block now.
			inline_figure.clear(bufnr)
			return {
				skipped = true,
				reason = "non-inline surface",
				resolution = config.resolution,
			}
		end
	end
	inline_opts.capability = capability
	return inline_figure.render(bufnr, inline_opts)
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
	return true
end

M._active = active
M._read_config = read_config

local trigger_group = vim.api.nvim_create_augroup("PyworksPresentation", { clear = true })
vim.api.nvim_create_autocmd({ "VimResized", "WinScrolled" }, {
	group = trigger_group,
	callback = function()
		refresh_all()
	end,
	desc = "Pyworks: re-render inline figure geometry on resize/scroll",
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
	callback = function()
		M.cleanup(vim.api.nvim_get_current_buf())
	end,
	desc = "Pyworks: clean up presentation state on Molten deinit",
})

return M
