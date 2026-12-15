-- Rule registry. Each rule is a table { id, severity, desc, check(ctx) }.
-- Add a file under lint/rules/ and require it here.

local M = {}

local rules = {}

-- Populated as rules land. Order matters only for stable output.
rules[#rules + 1] = require("lint.rules.health_extra_arg")
rules[#rules + 1] = require("lint.rules.no_hardcoded_cell_marker")
rules[#rules + 1] = require("lint.rules.autocmd_missing_desc")

function M.all()
	return rules
end

return M
