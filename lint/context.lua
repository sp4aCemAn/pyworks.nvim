-- AST helpers for the pyworks.nvim linter (dev tool, not shipped with plugin).
--
-- Exposes:
--   M.walk, M.count_nodes, M.args, M.pos ...   structural helpers (no source needed)
--   M.Ctx                                       per-file context bound to a source string
--
-- NOTE: this Neovim build's `node:field(name)` returns a non-node table, so we
-- use positional `named_child()` / `iter_children()` everywhere instead.

local M = {}

-- ---------------------------------------------------------------------------
-- Structural helpers (operate on tree-sitter nodes only)
-- ---------------------------------------------------------------------------

-- Pre-order walk of every node under `node` (inclusive). cb receives the node.
function M.walk(node, cb)
	cb(node)
	for child in node:iter_children() do
		M.walk(child, cb)
	end
end

-- Count every node in the subtree rooted at `node` (used by the skeleton dump).
function M.count_nodes(node)
	local n = 0
	M.walk(node, function()
		n = n + 1
	end)
	return n
end

-- The `arguments` node of a call (function_call).
function M.arguments_node(call_node)
	for child in call_node:iter_children() do
		if child:type() == "arguments" then
			return child
		end
	end
	return nil
end

-- List of actual argument expression nodes (skips punctuation: ( , )).
function M.args(call_node)
	local out = {}
	local args = M.arguments_node(call_node)
	if not args then
		return out
	end
	for child in args:iter_children() do
		if child:named() then
			out[#out + 1] = child
		end
	end
	return out
end

-- The callee expression node of a call (first named child of function_call).
function M.callee_node(call_node)
	return call_node:named_child(0)
end

-- 1-based line, 0-based column of a node's start.
function M.pos(node)
	local row, col = node:start()
	return row + 1, col
end

-- First table_constructor among a call's arguments, or nil.
function M.first_table_arg(call_node)
	for _, arg in ipairs(M.args(call_node)) do
		if arg:type() == "table_constructor" then
			return arg
		end
	end
	return nil
end

-- Field nodes (type "field") of a table_constructor.
function M.table_field_nodes(table_node)
	local out = {}
	for child in table_node:iter_children() do
		if child:named() and child:type() == "field" then
			out[#out + 1] = child
		end
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Ctx: per-file context bound to the file's source string
-- ---------------------------------------------------------------------------

local Ctx = {}
Ctx.__index = Ctx

-- opts = { path, source, root, rule, findings }
function Ctx.new(opts)
	return setmetatable({
		path = opts.path,
		source = opts.source,
		root = opts.root,
		rule = opts.rule,
		findings = opts.findings,
	}, Ctx)
end

-- Raw source text for a node.
function Ctx:text(node)
	return vim.treesitter.get_node_text(node, self.source)
end

-- Resolve an expression node to a dotted path string, e.g. "vim.health.info".
-- Returns nil for anything that is not a plain identifier/dot chain
-- (parenthesized exprs, index brackets, method `:` calls, etc.).
function Ctx:dotted_path(node)
	if not node then
		return nil
	end
	local kind = node:type()
	if kind == "identifier" then
		return self:text(node)
	end
	if kind == "dot_index_expression" then
		local receiver = node:named_child(0)
		local index = node:named_child(node:named_child_count() - 1)
		local base = self:dotted_path(receiver)
		if base and index and index:type() == "identifier" then
			return base .. "." .. self:text(index)
		end
		return nil
	end
	return nil
end

-- Dotted callee path for a call node, or nil.
function Ctx:callee_path(call_node)
	return self:dotted_path(M.callee_node(call_node))
end

-- Key identifier name of a `key = value` table field, or nil for array
-- entries / non-identifier keys. A pair field has >=2 named children.
function Ctx:field_key_name(field_node)
	if field_node:named_child_count() < 2 then
		return nil
	end
	local key = field_node:named_child(0)
	if key and key:type() == "identifier" then
		return self:text(key)
	end
	return nil
end

-- Append a finding for the current rule at node's position.
function Ctx:report(node, message)
	local line, col = M.pos(node)
	self.findings[#self.findings + 1] = {
		file = self.path,
		line = line,
		col = col,
		rule = self.rule.id,
		severity = self.rule.severity,
		message = message,
	}
end

M.Ctx = Ctx

return M
