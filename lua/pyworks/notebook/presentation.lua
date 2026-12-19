-- Presentation composition root (Slice 1c).
--
-- Owns the inline-figure refresh triggers and delegates rendering to
-- notebook/inline_figure.lua. The full per-kind surface resolver arrives in
-- Slice 2; for now the inline/placeholder/none image cases are honored with
-- proposal defaults.

local M = {}

local inline_figure = require("pyworks.notebook.inline_figure")
local output_model = require("pyworks.core.output_model")

local DEFAULTS = inline_figure._DEFAULTS

local active = {}
local scheduled = false

local function resolve_bufnr(bufnr)
	if not bufnr or bufnr == 0 then
		return vim.api.nvim_get_current_buf()
	end
	return bufnr
end

local function read_config()
	local surface = "inline"
	local mode = "reserve"
	local inline_config = vim.deepcopy(DEFAULTS)
	local ok, pyworks = pcall(require, "pyworks")
	if ok and type(pyworks) == "table" and type(pyworks.get_config) == "function" then
		local cfg_ok, cfg = pcall(pyworks.get_config)
		if cfg_ok and type(cfg) == "table" and type(cfg.output) == "table" then
			local output = cfg.output
			if type(output.surfaces) == "table" and output.surfaces.image ~= nil then
				surface = output.surfaces.image
			end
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
		end
	end
	return {
		surface = surface,
		mode = mode,
		inline = inline_config,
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

	local config = read_config()
	local surface = config.surface
	local mode = config.mode

	local records = nil
	if opts.model == nil and opts.records == nil then
		records = output_model.observe(bufnr)
	else
		records = opts.records
	end

	if surface == "none" or mode == "none" then
		inline_figure.clear(bufnr)
		return { skipped = true, reason = "figures-none" }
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
			-- float/split are Slice 2+/4 surfaces; no inline reserved block.
			inline_figure.clear(bufnr)
			return { skipped = true, reason = "non-inline surface" }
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
