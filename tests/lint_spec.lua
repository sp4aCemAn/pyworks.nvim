-- Golden tests for the pyworks.nvim linter rules.
-- Rules are pure AST passes; we parse fixture strings and assert findings.

-- The linter lives outside the shipped lua/ tree, so expose the repo root on
-- package.path to make require("lint.*") resolve lint/init.lua and lint/rules/*.
local repo_root = vim.fn.fnamemodify(vim.fn.getcwd(), ":p")
package.path = package.path .. ";" .. repo_root .. "?.lua;" .. repo_root .. "?/init.lua"

local autocmd_rule = require("lint.rules.autocmd_missing_desc")
local context = require("lint.context")
local health_rule = require("lint.rules.health_extra_arg")
local lint = require("lint")
local lint_cli = require("lint.cli")
local marker_rule = require("lint.rules.no_hardcoded_cell_marker")
local suppress = require("lint.suppress")

-- Run a single rule over a source string, returning collected findings.
local function run_rule(rule, src)
	local parser = vim.treesitter.get_string_parser(src, "lua")
	local root = parser:parse()[1]:root()
	local findings = {}
	local ctx = context.Ctx.new({
		path = "fixture.lua",
		source = src,
		root = root,
		rule = rule,
		findings = findings,
	})
	rule.check(ctx)
	return findings
end

describe("lint: health-extra-arg", function()
	it("flags vim.health.info called with an advice table", function()
		local findings = run_rule(health_rule, [[vim.health.info("No venv found", { "Will be created later" })]])
		assert.equals(1, #findings)
		assert.equals("health-extra-arg", findings[1].rule)
		assert.equals("warn", findings[1].severity)
	end)

	it("flags the local-alias form health.info(a, b)", function()
		local findings = run_rule(
			health_rule,
			[[
			local health = vim.health
			health.info("x", { "y" })
		]]
		)
		assert.equals(1, #findings)
		assert.equals(2, findings[1].line)
	end)

	it("allows vim.health.warn with advice (warn accepts it)", function()
		local findings = run_rule(health_rule, [[vim.health.warn("missing", { "install it", "or pip install" }])]])
		assert.equals(0, #findings)
	end)

	it("allows vim.health.error with advice", function()
		local findings = run_rule(health_rule, [[vim.health.error("bad", { "fix it" }])]])
		assert.equals(0, #findings)
	end)

	it("allows single-arg info/ok/start", function()
		local findings = run_rule(
			health_rule,
			[[
			vim.health.info("just a message")
			vim.health.ok("fine")
			vim.health.start("Section")
		]]
		)
		assert.equals(0, #findings)
	end)

	it("ignores unrelated receivers ending in .info/.ok/.start", function()
		local findings = run_rule(
			health_rule,
			[[
			timer.start(a, b)
			state.ok(x, y)
			report.info(p, q, r)
		]]
		)
		assert.equals(0, #findings)
	end)

	it("ignores method-call form (receiver not a dotted path)", function()
		local findings = run_rule(health_rule, [[obj:info("a", "b")]])
		assert.equals(0, #findings)
	end)
end)

describe("lint: no-hardcoded-cell-marker", function()
	it("flags a bare marker string literal", function()
		local findings = run_rule(marker_rule, [[local m = "# %%"]])
		assert.equals(1, #findings)
		assert.equals("no-hardcoded-cell-marker", findings[1].rule)
	end)

	it("flags a prefixed regex form (^# %%)", function()
		local findings = run_rule(marker_rule, [[local pat = "^# %%"]])
		assert.equals(1, #findings)
	end)

	it("flags marker with a type tag", function()
		local findings = run_rule(marker_rule, [[local s = "# %% [markdown] Title"]])
		assert.equals(1, #findings)
	end)

	it("ignores a different configured marker", function()
		local findings = run_rule(marker_rule, [[local m = "# COMMAND ----------"]])
		assert.equals(0, #findings)
	end)

	it("ignores %% without # (e.g. format strings)", function()
		local findings = run_rule(marker_rule, [[local s = string.format("100%% done")]])
		assert.equals(0, #findings)
	end)

	it("ignores marker text appearing only in a comment", function()
		local src = [[
			-- docs describe # %% here but it is only a comment
			local ok = 1
		]]
		local findings = run_rule(marker_rule, src)
		assert.equals(0, #findings)
	end)
end)

describe("lint: autocmd-missing-desc", function()
	it("flags nvim_create_autocmd whose options table lacks desc", function()
		local findings = run_rule(autocmd_rule, [[vim.api.nvim_create_autocmd({ "BufRead" }, { callback = f })]])
		assert.equals(1, #findings)
		assert.equals("autocmd-missing-desc", findings[1].rule)
	end)

	it("accepts an autocmd options table that has desc", function()
		local findings =
			run_rule(autocmd_rule, [[vim.api.nvim_create_autocmd({ "BufRead" }, { callback = f, desc = "d" })]])
		assert.equals(0, #findings)
	end)

	it("does not mistake the events list for the options table", function()
		local findings =
			run_rule(autocmd_rule, [[vim.api.nvim_create_autocmd({ "A", "B" }, { desc = "d", callback = f })]])
		assert.equals(0, #findings)
	end)

	it("flags nvim_create_user_command whose options table lacks desc", function()
		local findings = run_rule(autocmd_rule, [[vim.api.nvim_create_user_command("Foo", bar, { nargs = 1 })]])
		assert.equals(1, #findings)
	end)

	it("accepts user_command with desc", function()
		local findings =
			run_rule(autocmd_rule, [[vim.api.nvim_create_user_command("Foo", bar, { nargs = 1, desc = "d" })]])
		assert.equals(0, #findings)
	end)

	it("skips when the options table is passed as a variable", function()
		local findings = run_rule(autocmd_rule, [[vim.api.nvim_create_autocmd("BufRead", opts)]])
		assert.equals(0, #findings)
	end)

	it("ignores nvim_create_augroup (no desc concept)", function()
		local findings = run_rule(autocmd_rule, [[vim.api.nvim_create_augroup("G", { clear = true })]])
		assert.equals(0, #findings)
	end)
end)

describe("lint: suppress", function()
	it("disable-next-line suppresses only the following line", function()
		-- NB: Lua drops the newline right after `[[`, so line 1 is the directive.
		local src = [[
			-- pyworks-lint: disable-next-line health-extra-arg
			vim.health.info("a", { "b" })
			vim.health.info("c", { "d" })
		]]
		local is_suppressed = suppress.for_source(src)
		-- directive on line 1 -> targets line 2; line 3 unaffected
		assert.is_true(is_suppressed(2, "health-extra-arg"))
		assert.is_false(is_suppressed(3, "health-extra-arg"))
	end)

	it("block disable runs until enable", function()
		local src = [[
			-- pyworks-lint: disable health-extra-arg
			vim.health.info("a", { "b" })
			-- pyworks-lint: enable health-extra-arg
			vim.health.info("c", { "d" })
		]]
		local is_suppressed = suppress.for_source(src)
		assert.is_true(is_suppressed(2, "health-extra-arg"))
		assert.is_false(is_suppressed(4, "health-extra-arg"))
	end)
end)

describe("lint: runner end-to-end", function()
	local tmp, sample

	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
		sample = tmp .. "/sample.lua"
	end)

	after_each(function()
		os.remove(sample)
		os.remove(tmp .. "/baseline.txt")
		pcall(vim.fn.delete, tmp, "rf")
	end)

	local function write_sample(text)
		local fh = assert(io.open(sample, "w"))
		fh:write(text)
		fh:close()
	end

	it("collects findings from all rules with no baseline", function()
		write_sample('local m = "# %%"\nvim.health.info("a", { "b" })\n')
		local res = lint.run({ targets = { tmp }, baseline = false, output = false, quiet = true })
		assert.equals(0, res.baselined)
		assert.equals(2, #res.findings)
	end)

	it("baseline filters the matching file:rule pair", function()
		write_sample('local m = "# %%"\nvim.health.info("a", { "b" })\n')
		local bpath = tmp .. "/baseline.txt"
		local bf = assert(io.open(bpath, "w"))
		bf:write(sample .. ":no-hardcoded-cell-marker\n")
		bf:close()
		local res = lint.run({ targets = { tmp }, baseline = bpath, output = false, quiet = true })
		assert.equals(1, res.baselined)
		assert.equals(1, #res.findings)
		assert.equals("health-extra-arg", res.findings[1].rule)
	end)

	it("inline disable-next-line suppresses a finding", function()
		write_sample('-- pyworks-lint: disable-next-line health-extra-arg\nvim.health.info("a", { "b" })\n')
		local res = lint.run({ targets = { tmp }, baseline = false, output = false, quiet = true })
		assert.equals(0, #res.findings)
	end)
end)

describe("lint: cli env bridge", function()
	local tmp

	before_each(function()
		tmp = vim.fn.tempname()
		vim.fn.mkdir(tmp, "p")
	end)

	after_each(function()
		pcall(vim.fn.delete, tmp, "rf")
	end)

	it("parses env options without splitting quoted/backslash/semicolon/newline targets", function()
		local opts, gate = lint_cli.opts_from_env({
			PYWORKS_LINT_TARGET_COUNT = "3",
			PYWORKS_LINT_TARGET_1 = [[a"b']],
			PYWORKS_LINT_TARGET_2 = [[c\d;e]],
			PYWORKS_LINT_TARGET_3 = "f\ng",
			PYWORKS_LINT_DUMP = "0",
			PYWORKS_LINT_JSON = "1",
			PYWORKS_LINT_OUTPUT = "-",
			PYWORKS_LINT_GATE = "1",
		})
		assert.same({ [[a"b']], [[c\d;e]], "f\ng" }, opts.targets)
		assert.is_false(opts.dump)
		assert.is_true(opts.json)
		assert.equals("-", opts.output)
		assert.is_true(gate)
	end)

	it("rejects malformed target count and missing target vars", function()
		assert.has_error(function()
			lint_cli.opts_from_env({ PYWORKS_LINT_TARGET_COUNT = "nope" })
		end)
		assert.has_error(function()
			lint_cli.opts_from_env({ PYWORKS_LINT_TARGET_COUNT = "2", PYWORKS_LINT_TARGET_1 = "only-one" })
		end)
	end)

	it("gate keys off actual findings, not report files, with --json and -o -", function()
		local sample = tmp .. "/sample.lua"
		local report = tmp .. "/report.txt"
		local fh = assert(io.open(sample, "w"))
		fh:write('local m = "# %%"\n')
		fh:close()
		-- Stale report claims clean findings; the actual run has a finding.
		local rf = assert(io.open(report, "w"))
		rf:write("Findings: 0\n")
		rf:close()

		local env = {
			PYWORKS_LINT_TARGET_COUNT = "1",
			PYWORKS_LINT_TARGET_1 = sample,
			PYWORKS_LINT_JSON = "1",
			PYWORKS_LINT_OUTPUT = "-",
			PYWORKS_LINT_GATE = "1",
		}
		local code, res = lint_cli.execute(env)
		assert.equals(1, code)
		assert.is_true(#res.findings > 0)

		-- Clean file with a stale report claiming findings must pass.
		fh = assert(io.open(sample, "w"))
		fh:write("local ok = 1\n")
		fh:close()
		local rf2 = assert(io.open(report, "w"))
		rf2:write("Findings: 5\n")
		rf2:close()
		env.PYWORKS_LINT_OUTPUT = report
		code, res = lint_cli.execute(env)
		assert.equals(0, code)
		assert.equals(0, #res.findings)

		-- Advisory mode (gate off) exits 0 even with findings.
		fh = assert(io.open(sample, "w"))
		fh:write('local m = "# %%"\n')
		fh:close()
		env.PYWORKS_LINT_OUTPUT = "-"
		env.PYWORKS_LINT_GATE = "0"
		code = lint_cli.execute(env)
		assert.equals(0, code)
	end)
end)
