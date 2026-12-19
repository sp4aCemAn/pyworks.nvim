-- image.nvim backend wrapper and single-owner setup (Slice 2).
--
-- Setup moved out of dependencies.configure_image: dependencies keeps a thin
-- delegating wrapper (and owns the configured-state token so a module reload
-- resets it), while this module owns backend detection (via
-- image/capability.lua), the single image.setup() call, lazy-spec deferral,
-- tmux toolbox repair waiting, and visibility attachment.

local M = {}

local capability = require("pyworks.image.capability")
local visibility = require("pyworks.image.visibility")

local default_state = { configured = false }

local function option(opts, image_key, legacy_key, default)
	local image = type(opts.image) == "table" and opts.image or {}
	local value = image[image_key]
	if value == nil then
		value = opts[legacy_key]
	end
	if value == nil then
		return default
	end
	return value
end

local function lazy_defers_image_setup()
	local ok, lazy = pcall(require, "lazy.core.config")
	if not ok or type(lazy) ~= "table" or type(lazy.plugins) ~= "table" then
		return false
	end
	for _, spec in pairs(lazy.plugins) do
		if type(spec) == "table" then
			local name = spec.name or (spec[1] ~= nil and tostring(spec[1]) or "")
			if name == "image.nvim" or name:match("image%.nvim$") then
				if spec.config ~= nil or spec.opts ~= nil then
					return true
				end
			end
		end
	end
	return false
end

--- Configure image.nvim with the merged pyworks image config.
---
--- `state` is an optional `{ configured = boolean }` token owned by the
--- caller (dependencies.lua passes its module-local token); direct callers
--- use a module-level default.
--- @param opts table|nil merged config (legacy skip_image/image_backend accepted)
--- @return boolean ok
--- @return string status
--- @return table meta { did_setup, backend?, is_supported?, pending?, level?, reason? }
function M.configure(opts, state)
	vim.validate({
		opts = { opts, "table", true },
		state = { state, "table", true },
	})
	opts = opts or {}
	state = state or default_state

	local image_cfg = type(opts.image) == "table" and opts.image or {}
	local enabled = image_cfg.enabled
	if enabled == nil then
		enabled = not (opts.skip_image == true)
	end
	if enabled == false then
		return false, "skipped (image.enabled = false)", { did_setup = false }
	end
	if state.configured then
		return true, "already configured", { did_setup = false }
	end

	-- Toolbox repair (TERM=tmux* with a stripped TMUX) alongside the async
	-- TMUX_PANE resolution. If the pane lookup is still in flight, defer image
	-- setup until it lands so image.nvim's module-load pane-origin lookup sees
	-- TMUX_PANE (otherwise it targets the session's active pane).
	visibility.repair_tmux_env(opts)
	if visibility.needs_tmux_env_wait() then
		visibility.when_tmux_ready(function()
			M.configure(opts, state)
		end)
		return true, "waiting for tmux environment", { did_setup = false, pending = true }
	end

	if lazy_defers_image_setup() then
		return true, "deferred to lazy config", { did_setup = false }
	end

	local load_ok, img = pcall(require, "image")
	if not load_ok or type(img) ~= "table" then
		local reason = load_ok and "image.nvim module unavailable" or tostring(img)
		return false, "image.nvim not loaded: " .. reason, { did_setup = false }
	end
	if img.state and img.state.backend then
		state.configured = true
		visibility.attach_image_module(img)
		return true, "already initialized", { did_setup = false, backend = img.state.backend }
	end
	if type(img.setup) ~= "function" then
		return false, "image.setup unavailable", { did_setup = false }
	end

	local configured_backend = option(opts, "backend", "image_backend", nil)
	if configured_backend == "none" then
		return false, "skipped (image.backend = none)", { did_setup = false }
	end

	local backend, is_supported, detection_info, verdict
	if configured_backend ~= nil and configured_backend ~= "auto" then
		backend = configured_backend
		is_supported = true
		detection_info = "Configured backend"
	else
		verdict = capability.detect_backend(nil)
		backend = verdict.backend
		is_supported = verdict.supported
		detection_info = verdict.info
	end

	local max_width = image_cfg.max_width
	if type(max_width) ~= "number" then
		max_width = 150
	end
	local max_height = image_cfg.max_height
	if type(max_height) ~= "number" then
		max_height = 40
	end
	local overlap_clear = image_cfg.overlap_clear
	if overlap_clear == nil then
		overlap_clear = true
	end
	local tmux_active = image_cfg.tmux_active_window_only
	if tmux_active == nil then
		tmux_active = true
	end

	local setup_ok, setup_err = pcall(img.setup, {
		backend = backend,
		integrations = {
			markdown = {
				enabled = true,
				clear_in_insert_mode = false,
				download_remote_images = true,
				only_render_image_at_cursor = false,
				filetypes = { "markdown", "vimwiki" },
			},
			html = { enabled = false },
			css = { enabled = false },
		},
		max_width = max_width,
		max_height = max_height,
		max_height_window_percentage = math.huge,
		max_width_window_percentage = math.huge,
		window_overlap_clear_enabled = overlap_clear,
		window_overlap_clear_ft_ignore = { "cmp_menu", "cmp_docs", "" },
		editor_only_render_when_focused = false,
		tmux_show_only_in_active_window = tmux_active,
	})
	if not setup_ok then
		local err_msg = setup_err and tostring(setup_err) or "unknown error"
		return false, "setup failed: " .. err_msg, { did_setup = false, backend = backend }
	end

	state.configured = true
	visibility.attach_image_module(img)
	local status_msg
	if configured_backend ~= nil and configured_backend ~= "auto" then
		status_msg = string.format("Image.nvim: Configured (%s backend)", backend)
	else
		status_msg = string.format("Image.nvim: %s (%s backend)", detection_info, backend)
	end
	local meta = { did_setup = true, backend = backend, is_supported = is_supported }
	if verdict then
		meta.terminal = verdict.terminal
	end
	return true, status_msg, meta
end

return M
