# Linter — `lint/`

A zero-dependency, AST-based static analyzer for this repo. It is a **dev
tool** (not part of the shipped plugin): it lives under `lint/`, is never
`require`d by `lua/pyworks/**`, and runs headless through the same Neovim the
tests use.

## Why this exists

`lua/pyworks/**` has bug classes that the existing tools (lua_ls, selene,
stylua) do not catch, because they are project-specific conventions rather
than language errors. Two concrete findings that motivated it:

1. **`vim.health.info(msg, advice)`** — `vim.health.info/ok/start` accept only
   a message (`doc/health.txt`, `runtime:lua/vim/health.lua:280`). Passing an
   "advice" table is silently dropped (never rendered in `:checkhealth`).
   lua_ls flagged `redundant-parameter`; rule `health-extra-arg` enforces it
   for the whole tree.
2. **Possibly-nil into `vim.fn.*`** — e.g. `vim.fn.isdirectory(venv_path)` in
   `notebook/jupytext.lua:38`. Verified **not** a live crash today
   (`isdirectory(nil) == 0`, and `utils.get_project_paths` always returns a
   string), but a latent fragility. A nullability rule is planned as a
   follow-up milestone; see [Backlog](#backlog).

## Commands

```bash
./run_lint.sh                 # advisory: print findings + write docs/notes/lint.txt
./run_lint.sh -d              # also dump AST node counts per file (skeleton debug)
./run_lint.sh --gate          # exit non-zero if any finding (used once tree is clean)
./run_lint.sh -f lua/pyworks/health.lua   # lint one path
./run_lint.sh --json -o -    # machine-readable to stdout
```

The runner is invoked by CI in the `lint` job as **advisory**
(`continue-on-error: true`) — see `.github/workflows/tests.yml` ("Run pyworks
linter (advisory)").

## Architecture

```
run_lint.sh  ── nvim --headless -u NONE ──►  require("lint").run(opts)
                                              lint/init.lua  (M.run:95)
   ┌────────────────────────────────────────────────────────────────┐
   │ collect_files (init.lua:30)  glob "<dir>/**/*.lua"  (skip dots) │
   │ parse        (init.lua:67)   vim.treesitter lua parser          │
   │ for each rule (lint/rules/init.lua):                            │
   │   Ctx = context.Ctx.new({path,source,root,rule,findings})        │
   │   rule.check(Ctx)  ──► findings                                   │
   │ suppress.for_source (lint/suppress.lua:21)  ──► drop suppressed  │
   │ baseline (lint/baseline.txt "file:rule")     ──► drop baselined   │
   │ sort + format (init.lua:89) ──► stdout + docs/notes/lint.txt     │
   └────────────────────────────────────────────────────────────────┘
```

### Rule contract

Every rule is `{ id, severity, desc, check(ctx) }`. `check` walks the AST via
`context.walk` and calls `ctx:report(node, message)` for each hit. The `Ctx`
(`lint/context.lua:98`) carries the file path/source/root and the current
rule, and knows how to append findings.

Key AST helpers (`lint/context.lua`):

| Helper                                      | Purpose                                          |
| ------------------------------------------- | ------------------------------------------------ |
| `M.walk` / `M.count_nodes`                  | pre-order traversal (:17 / :25)                  |
| `M.args(call)`                              | named argument nodes (:44)                       |
| `M.callee_node(call)`                       | the `function` child of a call (:59)             |
| `M.first_table_arg` / `M.table_field_nodes` | opts-table introspection (:70 / :80)             |
| `Ctx:dotted_path` / `Ctx:callee_path`       | resolve `vim.health.info` → string (:116 / :137) |
| `Ctx:field_key_name`                        | `desc`-key detection in a table (:143)           |
| `M.pos`                                     | 1-based line, 0-based col (:64)                  |

**Invariant (gotcha):** this Neovim build's `node:field(name)` returns a
non-node table, so **all** field access goes through positional
`named_child()` / `iter_children()` — see the NOTE at the top of
`lint/context.lua`. Do not "clean this up" back to `:field()`.

**Invariant:** the report path is `docs/notes/lint.txt`; the `docs/notes/`
output is intentionally covered by the root `.gitignore` (`notes/`) so the
generated report never churns commits. The runner creates the dir if missing.

### Rules (registry order — `lint/rules/init.lua`)

| Rule id                    | Flags                                                           | Anchor                                       |
| -------------------------- | --------------------------------------------------------------- | -------------------------------------------- |
| `health-extra-arg`         | `vim.health.{info,ok,start}` called with >1 arg                 | `lint/rules/health_extra_arg.lua:10`         |
| `no-hardcoded-cell-marker` | string literal containing `# %%` / `#%%`                        | `lint/rules/no_hardcoded_cell_marker.lua:21` |
| `autocmd-missing-desc`     | `nvim_create_autocmd`/`_user_command` opts table without `desc` | `lint/rules/autocmd_missing_desc.lua:30`     |

### Suppression & baseline

- **Inline** (`lint/suppress.lua:21`), inside a comment:
  `-- pyworks-lint: disable-next-line <id>...`, or block
  `-- pyworks-lint: disable <id>` … `-- pyworks-lint: enable <id>`.
- **Baseline** (`lint/baseline.txt`): one `file:rule_id` per line, for
  findings triaged as acceptable. Current baseline entries are the two
  _legitimate_ default-marker definitions
  (`lua/pyworks/core/cell_engine.lua`, `lua/pyworks/init.lua`); `--`-comments
  and blank lines are ignored. Prefer baseline over editing source; delete an
  entry to start enforcing it.

## Adding a rule (worked example)

1. Create `lint/rules/<my_rule>.lua` returning `{ id, severity, desc, check }`:

   ```lua
   local context = require("lint.context")
   return {
       id = "my-rule",
       severity = "warn",
       desc = "...",
       check = function(ctx)
           context.walk(ctx.root, function(node)
               if node:type() == "function_call" and ctx:callee_path(node) == "vim.fn.stride" then
                   ctx:report(node, "use utils.system_with_timeout instead")
               end
           end)
       end,
   }
   ```

2. Register it in `lint/rules/init.lua` (`rules[#rules + 1] = require("lint.rules.my_rule")`).
3. Add golden pass/fail fixtures to `tests/lint_spec.lua` (parse a fixture
   string with `run_rule(<rule>, src)` and assert `#findings`).
4. `./run_lint.sh` to see real-tree hits; baseline or fix them.

## Tests

`tests/lint_spec.lua` — golden tests per rule (positive + negative fixtures),
the `suppress` module (line/block), and an end-to-end runner pass over a temp
dir proving baseline + inline-suppression filtering. Run with
`./run_tests.sh -f lint_spec.lua`.

## Backlog

- **`possibly-nil-into-fn`** (milestone 5+): locals captured from a
  `may_return_nil` source used in `vim.fn.*`/`..` with no preceding guard.
  Needs a small explicit nil-source allowlist and guard-sensitivity — deferred
  deliberately so the first linter stays simple.
- `--fix` for mechanical rules (autocmd desc scaffolding, health advice inlining).
- Optional Neovim surface (`:PyworksLint`) that pushes findings to the quickfix list.
