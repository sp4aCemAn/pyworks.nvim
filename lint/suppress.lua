-- Inline suppression for the linter.
--
-- Supported directives (must appear inside a Lua comment):
--   -- pyworks-lint: disable-next-line <rule> [<rule> ...]
--   -- pyworks-lint: disable <rule> [<rule> ...]        (until matching enable / EOF)
--   -- pyworks-lint: enable <rule> [<rule> ...]
--
-- M.for_source(source) returns fn(line, rule_id) -> boolean.

local M = {}

-- Extract whitespace-separated rule tokens from a captured directive tail.
local function tokens(tail)
	local out = {}
	for tok in tail:gmatch("[%w_%-%.]+") do
		out[#out + 1] = tok
	end
	return out
end

function M.for_source(source)
	local lines = vim.split(source, "\n", { plain = true })

	-- per_line[line] = { rule = true }
	local per_line = {}
	-- ranges = list of { rule, from, to }  (to == nil => EOF)
	local ranges = {}
	-- open[rule] = index into ranges for the most recent open disable block
	local open = {}

	for i, line in ipairs(lines) do
		local tail = line:match("%-%-%s*pyworks%-lint:%s*disable%-next%-line%s+(.-)%s*$")
		if tail then
			local target = i + 1
			per_line[target] = per_line[target] or {}
			for _, id in ipairs(tokens(tail)) do
				per_line[target][id] = true
			end
		else
			tail = line:match("%-%-%s*pyworks%-lint:%s*disable%s+(.-)%s*$")
			if tail then
				for _, id in ipairs(tokens(tail)) do
					local idx = #ranges + 1
					ranges[idx] = { rule = id, from = i, to = nil }
					open[id] = idx
				end
			else
				tail = line:match("%-%-%s*pyworks%-lint:%s*enable%s+(.-)%s*$")
				if tail then
					for _, id in ipairs(tokens(tail)) do
						local idx = open[id]
						if idx then
							ranges[idx].to = i - 1
							open[id] = nil
						end
					end
				end
			end
		end
	end

	return function(line, rule_id)
		local pl = per_line[line]
		if pl and pl[rule_id] then
			return true
		end
		for _, rg in ipairs(ranges) do
			if rg.rule == rule_id and line >= rg.from and (rg.to == nil or line <= rg.to) then
				return true
			end
		end
		return false
	end
end

return M
