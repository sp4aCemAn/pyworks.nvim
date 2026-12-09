-- Rule: never hardcode the jupytext cell marker text.
-- AGENTS.md ("Never hardcode # %%"): use core/cell_model.lua for cell structure
-- or the cell_engine.get_cell_pattern()/vim_search_pattern() helpers, which
-- honor a user-configured cell_marker. String literals are scanned; comments
-- are separate `comment` nodes and are intentionally NOT flagged.

local context = require("lint.context")

-- Literal substrings that indicate a hardcoded default marker.
local NEEDLES = { "# %%", "#%%" }

local function looks_like_marker(text)
	for _, needle in ipairs(NEEDLES) do
		if text:find(needle, 1, true) then
			return true
		end
	end
	return false
end

return {
	id = "no-hardcoded-cell-marker",
	severity = "warn",
	desc = "Hardcoded cell-marker text in a string; use cell_model/cell_engine helpers",
	---@param ctx table
	check = function(ctx)
		context.walk(ctx.root, function(node)
			if node:type() ~= "string" then
				return
			end
			if looks_like_marker(ctx:text(node)) then
				ctx:report(
					node,
					"hardcoded cell-marker text; read the configured marker via cell_engine (get_cell_pattern / "
						.. "vim_search_pattern / get_marker) instead of embedding the literal"
				)
			end
		end)
	end,
}
