-- pyworks.nvim linter (dev tool). Parses each Lua file with the bundled
-- tree-sitter `lua` parser, runs the rule registry, applies inline
-- suppressions, and writes a report to the console + docs/notes/lint.txt.
--
-- Invoked via ./run_lint.sh ->  nvim --headless  require("lint").run(opts)

local context = require("lint.context")
local rules_mod = require("lint.rules")
local suppress = require("lint.suppress")

local M = {}

local DEFAULT_TARGETS = { "lua", "plugin" }
local DEFAULT_OUTPUT = "docs/notes/lint.txt"

-- Read an entire file, or nil on failure.
local function read_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local data = f:read("*a")
	f:close()
	return data
end

-- Collect .lua files under each target (dir recursed; explicit .lua files used
-- as-is). `**/*.lua` recurses subdirs; glob skips dotfiles, so .venv etc. are
-- naturally excluded.
local function collect_files(targets)
	local files = {}
	local seen = {}
	local function add(path)
		if not seen[path] then
			seen[path] = true
			files[#files + 1] = path
		end
	end
	for _, target in ipairs(targets) do
		if vim.fn.isdirectory(target) == 1 then
			for _, path in ipairs(vim.fn.glob(target .. "/**/*.lua", false, true)) do
				add(path)
			end
		elseif target:match("%.lua$") and vim.fn.filereadable(target) == 1 then
			add(target)
		end
	end
	table.sort(files)
	return files
end

-- Read a baseline file of accepted findings, one "file:rule_id" per line.
-- Returns a set { ["file:rule_id"] = true } or nil if the file is absent.
local function load_baseline(path)
	if not path then
		return nil
	end
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local set = {}
	for line in f:lines() do
		local entry = line:match("^%s*([^#%s][^%s]*)%s*$")
		if entry and entry:find(":") then
			set[entry] = true
		end
	end
	f:close()
	return set
end

-- Parse a source string into a tree-sitter root node, or nil.
local function parse(source)
	local ok, parser = pcall(vim.treesitter.get_string_parser, source, "lua")
	if not ok or not parser then
		return nil
	end
	local ok2, trees = pcall(parser.parse, parser)
	if not ok2 or not trees or not trees[1] then
		return nil
	end
	return trees[1]:root()
end

local function severity_tag(sev)
	if sev == "error" then
		return "ERROR"
	elseif sev == "info" then
		return "INFO"
	end
	return "WARN"
end

-- Format one finding as a single report line.
local function format_finding(f)
	return string.format("%s:%d:%d: [%s] %s: %s", f.file, f.line, f.col, severity_tag(f.severity), f.rule, f.message)
end

-- opts: { targets?, output?, dump?, json?, quiet? }
-- Returns { findings, files, parsed, total_nodes, output }.
function M.run(opts)
	opts = opts or {}
	local targets = opts.targets or DEFAULT_TARGETS
	local rules = rules_mod.all()
	local files = collect_files(targets)

	local findings = {}
	local dump_lines = {}
	local parsed = 0
	local total_nodes = 0
	local unparseable = 0

	for _, file in ipairs(files) do
		local source = read_file(file)
		if source then
			local root = parse(source)
			if root then
				parsed = parsed + 1
				local nodes = context.count_nodes(root)
				total_nodes = total_nodes + nodes
				if opts.dump then
					dump_lines[#dump_lines + 1] = string.format("%6d nodes  %s", nodes, file)
				end

				local is_suppressed = suppress.for_source(source)
				for _, rule in ipairs(rules) do
					local rule_findings = {}
					local ctx = context.Ctx.new({
						path = file,
						source = source,
						root = root,
						rule = rule,
						findings = rule_findings,
					})
					local ok, err = pcall(rule.check, ctx)
					if not ok then
						rule_findings[#rule_findings + 1] = {
							file = file,
							line = 0,
							col = 0,
							rule = "linter-internal",
							severity = "error",
							message = ("rule %s crashed: %s"):format(rule.id, tostring(err)),
						}
					end
					for _, f in ipairs(rule_findings) do
						if not is_suppressed(f.line, f.rule) then
							findings[#findings + 1] = f
						end
					end
				end
			else
				unparseable = unparseable + 1
				findings[#findings + 1] = {
					file = file,
					line = 0,
					col = 0,
					rule = "linter-parse",
					severity = "error",
					message = "could not parse file with the lua tree-sitter parser",
				}
			end
		end
	end

	local baseline = (opts.baseline ~= false) and load_baseline(opts.baseline or "lint/baseline.txt") or nil
	local baselined = 0
	if baseline then
		local active = {}
		for _, f in ipairs(findings) do
			if baseline[f.file .. ":" .. f.rule] then
				baselined = baselined + 1
			else
				active[#active + 1] = f
			end
		end
		findings = active
	end

	table.sort(findings, function(a, b)
		if a.file ~= b.file then
			return a.file < b.file
		elseif a.line ~= b.line then
			return a.line < b.line
		elseif a.rule ~= b.rule then
			return a.rule < b.rule
		end
		return a.col < b.col
	end)

	-- Build the console/report text.
	local out = {}
	if opts.dump then
		out[#out + 1] = "AST node counts:"
		for _, l in ipairs(dump_lines) do
			out[#out + 1] = l
		end
		out[#out + 1] = ""
	end
	for _, f in ipairs(findings) do
		out[#out + 1] = format_finding(f)
	end
	out[#out + 1] = ""
	out[#out + 1] =
		string.format("Files: %d  Parsed: %d  Unparseable: %d  Nodes: %d", #files, parsed, unparseable, total_nodes)
	out[#out + 1] = string.format("Findings: %d", #findings)
	if baselined > 0 then
		out[#out + 1] = string.format("Baselined: %d (see lint/baseline.txt)", baselined)
	end

	local report = table.concat(out, "\n") .. "\n"
	if opts.json then
		local okj, encoded = pcall(vim.json.encode, { findings = findings, files = #files, parsed = parsed })
		report = okj and (encoded .. "\n") or report
	end

	if not opts.quiet then
		io.write(report)
	end

	-- opts.output: nil => default path; false => no file; "-" => stdout only.
	local output = (opts.output == nil) and DEFAULT_OUTPUT or opts.output
	-- "-" means "report already went to stdout via io.write"; skip file write.
	if output and output ~= "-" then
		local dir = vim.fn.fnamemodify(output, ":h")
		if dir ~= "" and vim.fn.isdirectory(dir) == 0 then
			vim.fn.mkdir(dir, "p")
		end
		local f = io.open(output, "w")
		if f then
			f:write(report)
			f:close()
		else
			vim.api.nvim_err_writeln(string.format("[lint] could not write report to %s", output))
		end
	end

	return {
		findings = findings,
		files = files,
		parsed = parsed,
		total_nodes = total_nodes,
		baselined = baselined,
		output = output,
	}
end

return M
