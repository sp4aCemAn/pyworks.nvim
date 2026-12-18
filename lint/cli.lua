-- CLI bridge for ./run_lint.sh. Reads options from environment variables
-- instead of interpolating shell arguments into Lua source, so quotes,
-- backslashes, semicolons, spaces, and newlines in paths stay inert.
--
-- Environment contract:
--   PYWORKS_LINT_DUMP=0|1
--   PYWORKS_LINT_JSON=0|1
--   PYWORKS_LINT_GATE=0|1
--   PYWORKS_LINT_OUTPUT=<path or "-">
--   PYWORKS_LINT_TARGET_COUNT=<n>
--   PYWORKS_LINT_TARGET_1..n=<target path> (one var per target: no delimiter
--     ambiguity for paths containing any non-NUL byte)

local lint = require("lint")

local M = {}

local function as_bool(value)
	return value == "1" or value == "true" or value == "yes"
end

-- Build the lint.run() opts table from an env table (defaults to vim.env).
-- Returns opts, gate.
function M.opts_from_env(env)
	env = env or vim.env
	local opts = {
		dump = as_bool(env.PYWORKS_LINT_DUMP),
		json = as_bool(env.PYWORKS_LINT_JSON),
	}
	local raw_count = env.PYWORKS_LINT_TARGET_COUNT
	if raw_count and raw_count ~= "" then
		local count = tonumber(raw_count)
		if not count or count < 0 or count ~= math.floor(count) then
			error("invalid PYWORKS_LINT_TARGET_COUNT: " .. tostring(raw_count))
		end
		if count > 0 then
			local targets = {}
			for i = 1, count do
				local key = "PYWORKS_LINT_TARGET_" .. i
				local target = env[key]
				if target == nil then
					error("missing " .. key)
				end
				targets[i] = target
			end
			opts.targets = targets
		end
	end
	if env.PYWORKS_LINT_OUTPUT ~= nil then
		opts.output = env.PYWORKS_LINT_OUTPUT
	end
	return opts, as_bool(env.PYWORKS_LINT_GATE)
end

-- Run the linter and return (exit_code, result). Exit code keys off the
-- in-memory findings count so --gate works with --json, -o -, and never
-- trusts a stale/missing report file.
function M.execute(env)
	env = env or vim.env
	local opts, gate = M.opts_from_env(env)
	local res = lint.run(opts)
	local code = (gate and #res.findings > 0) and 1 or 0
	return code, res
end

function M.main()
	local ok, code, res = pcall(M.execute, vim.env)
	if not ok then
		vim.api.nvim_err_writeln("[lint] " .. tostring(code))
		vim.cmd("cquit 2")
		return
	end
	if code ~= 0 then
		io.write(string.format("\n❌ Lint gate: %d finding(s)\n", #res.findings))
		vim.cmd("cquit " .. code)
	end
end

return M
