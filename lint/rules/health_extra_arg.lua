-- Rule: vim.health.info()/ok()/start() only accept the message argument.
-- Passing extra arguments (an "advice" table, mirroring warn()/error()) is
-- silently ignored by the runtime and never rendered in :checkhealth.
-- See doc/health.txt: info({msg}) has no advice parameter; only warn/error do.

local context = require("lint.context")

local NO_ADVICE = { info = true, ok = true, start = true }

return {
	id = "health-extra-arg",
	severity = "warn",
	desc = "vim.health.{info,ok,start} accept only a message; extra args are ignored",
	---@param ctx table lint context (see lint/context.lua Ctx)
	check = function(ctx)
		context.walk(ctx.root, function(node)
			if node:type() ~= "function_call" then
				return
			end
			local path = ctx:callee_path(node)
			if not path then
				return
			end
			local parts = vim.split(path, ".", { plain = true })
			local n = #parts
			-- match `<something>.health.info` (e.g. vim.health.info) or `health.info`
			if n >= 2 and parts[n - 1] == "health" and NO_ADVICE[parts[n]] then
				local args = context.args(node)
				if #args > 1 then
					ctx:report(
						node,
						(
							"vim.health.%s() takes only the message; the %d extra argument(s) are ignored. "
							.. "Use warn()/error() to attach advice, or inline it into the message."
						):format(parts[n], #args - 1)
					)
				end
			end
		end)
	end,
}
