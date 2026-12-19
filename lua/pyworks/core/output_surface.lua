-- Pure per-kind output surface resolver (Slice 2).
--
-- The single routing decision for output kinds: given the normalized config
-- and a context describing availability, return `{ configured, resolved,
-- reason }` per kind (`text`, `error`, `image`).
--
-- This module performs NO config mutation and NO rendering. Shape/enum/opt-in
-- validation normalizes the config before consumers see it (init.lua); the
-- resolver maps availability (transport limitation, headless, capability,
-- renderer availability) without mutating requested config. Renderers
-- (Slices 4/4b) consume only `resolved`.

local M = {}

M.KINDS = { "text", "error", "image" }

M.DEFAULTS = {
	text = "inline",
	error = "float",
	image = "inline",
}

local function as_table(value)
	if type(value) == "table" then
		return value
	end
	return {}
end

local function capability_level(ctx)
	local caps = ctx.capabilities
	if caps == nil then
		caps = ctx.capability
	end
	if type(caps) == "string" then
		return caps
	end
	if type(caps) == "table" and type(caps.level) == "string" then
		return caps.level
	end
	return "full"
end

local function is_molten_transport(transport)
	return transport == nil or transport == "auto" or transport == "molten"
end

--- Resolve one output kind to its effective surface.
---
--- @param kind string "text" | "error" | "image"
--- @param normalized_config table merged config (normalized)
--- @param ctx table|nil { transport?, capabilities?, headless?, panel_enabled?,
---   panel_available?, float_enabled? }
--- @return table { configured: string, resolved: string, reason: string }
function M.resolve(kind, normalized_config, ctx)
	vim.validate({
		kind = { kind, "string" },
		normalized_config = { normalized_config, "table", true },
		ctx = { ctx, "table", true },
	})
	local config = as_table(normalized_config)
	ctx = ctx or {}
	local default_surface = M.DEFAULTS[kind]
	if not default_surface then
		return { configured = nil, resolved = nil, reason = "unknown kind" }
	end

	local output = as_table(config.output)
	local surfaces = as_table(output.surfaces)
	local requested = surfaces[kind]
	if type(requested) ~= "string" then
		requested = default_surface
	end
	local configured = requested

	local function finish(resolved, reason)
		local base_reason = reason
		if reason == nil then
			base_reason = configured == default_surface and "default" or "configured"
		end
		return { configured = configured, resolved = resolved, reason = base_reason }
	end

	-- 1. Transport limitation: in the Molten era only inline text is
	-- implementable (Molten has no way to hide body text while keeping the
	-- status row). Accepted by schema for Option 2; fall back to inline.
	local execution = as_table(config.execution)
	local transport = ctx.transport
	if transport == nil then
		transport = execution.transport or "auto"
	end
	if kind == "text" and requested ~= "inline" and is_molten_transport(transport) then
		return finish("inline", "transport limitation")
	end

	-- 2. Opt-in gates: split requires the panel gate; generic text/image float
	-- requires output.float.enabled (the default error float is not gated).
	local panel = as_table(output.panel)
	local float = as_table(output.float)
	local panel_enabled = ctx.panel_enabled
	if panel_enabled == nil then
		panel_enabled = panel.enabled == true
	end
	local float_enabled = ctx.float_enabled
	if float_enabled == nil then
		float_enabled = float.enabled ~= false
	end
	if requested == "split" then
		if not panel_enabled then
			return finish(default_surface, "opt-in disabled")
		end
		if ctx.panel_available ~= true then
			return finish(default_surface, "panel renderer unavailable")
		end
	elseif requested == "float" and (kind == "text" or kind == "image") and not float_enabled then
		return finish(default_surface, "opt-in disabled")
	end

	local resolved = requested

	-- 3. Headless suppresses windows (float/panel) and inline figure drawing;
	-- effective surface is none with reason "headless".
	if ctx.headless == true then
		if resolved == "float" or resolved == "split" then
			return finish("none", "headless")
		end
		if kind == "image" and (resolved == "inline" or resolved == "placeholder") then
			return finish("none", "headless")
		end
	end

	-- 4. Image capability none: inline figures leave only the Molten status
	-- row. It does not gate float/split routing or text/error surfaces.
	if kind == "image" and capability_level(ctx) == "none" then
		if resolved == "inline" or resolved == "placeholder" then
			return finish("none", "capability none")
		end
	end

	return finish(resolved, nil)
end

--- Resolve every output kind; returns `{ text = ..., error = ..., image = ... }`.
function M.resolve_all(normalized_config, ctx)
	vim.validate({
		normalized_config = { normalized_config, "table", true },
		ctx = { ctx, "table", true },
	})
	local result = {}
	for _, kind in ipairs(M.KINDS) do
		result[kind] = M.resolve(kind, normalized_config, ctx)
	end
	return result
end

return M
