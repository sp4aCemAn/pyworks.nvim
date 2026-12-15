-- Rule: every nvim_create_autocmd / nvim_create_user_command should carry a
-- `desc` in its options table (AGENTS.md: "Every autocmd and user command gets
-- desc = ..."). Only inline options tables are inspected; a table passed as a
-- variable is skipped to avoid false positives.

local context = require("lint.context")

local WATCHED = {
	nvim_create_autocmd = true,
	nvim_create_user_command = true,
}

local function last_segment(path)
	return (path:match("([%w_]+)$"))
end

-- The options table argument: autocmd(event, opts) -> arg 2;
-- user_command(name, command, opts) -> arg 3. Returns nil when that slot is
-- not an inline table (e.g. passed as a variable) so we skip introspection.
local function options_arg(call_node, fn)
	local args = context.args(call_node)
	local idx = (fn == "nvim_create_user_command") and 3 or 2
	local arg = args[idx]
	if arg and arg:type() == "table_constructor" then
		return arg
	end
	return nil
end

return {
	id = "autocmd-missing-desc",
	severity = "warn",
	desc = "autocmd/user_command options table is missing a desc field",
	---@param ctx table
	check = function(ctx)
		context.walk(ctx.root, function(node)
			if node:type() ~= "function_call" then
				return
			end
			local path = ctx:callee_path(node)
			if not path then
				return
			end
			local fn = last_segment(path)
			if not (fn and WATCHED[fn]) then
				return
			end
			local opts = options_arg(node, fn)
			if not opts then
				-- options passed as a variable or omitted; nothing to introspect.
				return
			end
			for _, field in ipairs(context.table_field_nodes(opts)) do
				if ctx:field_key_name(field) == "desc" then
					return
				end
			end
			ctx:report(
				node,
				(fn or "call")
					.. "() options table has no `desc` field; every autocmd/user command should set a description"
			)
		end)
	end,
}
