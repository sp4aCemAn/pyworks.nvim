# AGENTS.md

Guidance for AI agents (and humans) working on pyworks.nvim.

## What this is

Neovim plugin (Lua) providing zero-config Python notebook support: venv
management, package detection/installation, `.ipynb` editing via jupytext,
and cell execution through Molten + image.nvim. Requires **Neovim >= 0.10**
(`vim.system()`, `vim.uv`) and targets **POSIX only** (hardcoded
`venv/bin/...` paths; no Windows support).

## Commands

```bash
./run_tests.sh                 # all plenary specs in tests/
./run_tests.sh -f utils_spec.lua   # single spec (needs the .lua suffix)
./run_tests.sh -v              # verbose
./run_lint.sh                  # custom AST linter (lint/), advisory; writes docs/notes/lint.txt
./run_lint.sh --gate           # same, but non-zero on any finding (promote once tree is clean)
stylua --check lua/ tests/ plugin/ lint/  # format check (CI enforces)
stylua lua/ tests/ plugin/ lint/       # format
selene lua/ lint/              # lint (CI enforces)
```

CI (`.github/workflows/tests.yml`): test job on ubuntu+macOS × nvim
stable+nightly, plus a lint job (stylua + selene + the custom linter run in
advisory mode). Keep all four green; see `docs/internals/linter.md`.

## Code style (enforced)

- **Tabs**, 120 columns, double quotes, `call_parentheses = "Always"`,
  sorted requires — all per `.stylua.toml`. Run `stylua` before committing.
- Selene uses `lua51+vim` std; `unused_variable = "allow"` is set, which
  means dead locals will NOT be caught by tooling — remove them manually.
- `vim.validate({...})` on the first line of every public module API
  (mandated since 0.3.0; see CHANGELOG). Optional params get the `true`
  flag, e.g. `vim.validate({ opts = { opts, "table", true } })`.
- Every autocmd and user command gets `desc = ...`.
- Notifications go through `pyworks.core.notifications` (dedup/suppression
  logic) in library code; direct `vim.notify` only in commands/UI surfaces.

## Architecture map

```
plugin/pyworks.lua        loader: autocmds (file detection, keymaps,
                          session restore, notebook reload fallbacks)
lua/pyworks/init.lua      setup(), config validation/merge, user commands
  core/detector.lua       routing entry point: on_file_open → python |
                          notebook; kernel discovery/creation for Molten
  languages/python.lua    venv create (uv or pip), essentials, install/
                          uninstall/list, package manager detection
  core/packages.lua       import extraction, stdlib/custom filtering,
                          import→PyPI name mappings, name validation
  core/cache.lua          TTL cache with oldest-insertion (FIFO) eviction (MAX 1000)
  core/state.lua          in-memory + persisted JSON state (atomic write,
                          debounced save); persistent keys: ^persistent_,
                          ^initialized_
  core/notifications.lua  dedup + context-aware notify, fidget progress
  core/error_handler.lua  protected_call, validators, consistent prefix
  core/recursion_guard.lua  guards notebook :edit cascades (E132);
                          begin/end + force_reset + user command
  core/cell_engine.lua    cell boundaries/nav/insert/split/merge/run
  core/cell_model.lua     canonical percent-buffer cell model (Model A F1):
                          cells + cell_at/markers/markdown_regions/for_buffer
  notebook/jupytext.lua   BufReadCmd/BufWriteCmd for .ipynb ⇄ percent format
  notebook/lsp.lua        Notebook LSP modes: silence (publishDiagnostics
                          filter over markdown regions) / detach (LspAttach)
  notebook/md_view.lua    inline md concealment (window-local matchadd
                          ranges over cell-model regions; F6)
  notebook/percent_md.lua jupytext percent markdown comment/uncomment codec
  keymaps.lua             <leader>j* / <leader>m* maps; run-all via
                          cell-model ranges + Molten extmark polling
  ui.lua                  cell numbering virt-text, folding, float windows
  dependencies.lua        lazy-nvim dep checks, image backend detection
  diagnostics.lua / health.lua   :PyworksDiagnostics / :checkhealth pyworks
  commands/create.lua     :PyworksNewPython, :PyworksNewPythonNotebook
  commands/format_cell.lua :PyworksFormatMarkdownCell (notebooks.md_formatter)
  utils.lua               project root/paths, system wrappers, safe IO
```

Deep per-flow documentation with `file:line` anchors, invariants, and test
mapping: **`docs/internals/`** (start at `docs/internals/README.md`). Update
the matching flow doc when you change a flow.

Dependency flow: `plugin/ → core/detector → languages/python → core/*`.
`languages/python.lua` ↔ `core/packages.lua` is a cycle, deliberately broken
by the lazy `get_packages()` require inside functions — preserve that
pattern if you touch either module.

## Gotchas (each one has burned us before)

- **Never hardcode `# %%`.** Prefer `core/cell_model.lua` for cell
  structure (ranges/types) over hand-rolled marker scans (F1-F3). When you
  must scan, use `cell_engine.get_cell_pattern()` (Lua pattern, e.g. for
  `line:match`) or `cell_engine.vim_search_pattern()` (vim regex, e.g. for
  `vim.fn.search`). They differ — `vim.pesc` applies only to the Lua one.
  Custom markers (e.g. `# COMMAND ----------`) are a supported config.
- **Markdown concealment regex (`notebook/md_view.lua`):** in a
  multi-region vim regex, `^` is only a line anchor when it LEADS each
  `\|` branch — `\%>1l\%<4l^#\s\?\|\%>5l...` silently matches nothing past
  the first branch (and `\%(...\)` wrapping has the same trap). Use
  `^#\s\?\%>Nl\%<Ml` per branch. Inclusive `\%>=`/`\%<=` do NOT exist
  (E867). Concealment is invisible to headless `virtcol`/`screenpos`
  without a real UI — assert the pattern string + `getmatches()`, or drive
  an `ext_linegrid` UI. Spike detail: `docs/UX_MODEL_A_REFACTOR.md`.
- **Molten namespace must match `"molten-extmarks"` exactly.** Never use a
  `^molten` prefix match: Lua table iteration order is nondeterministic and
  `molten-highlights` will sometimes win, causing 30s cell timeouts
  (pre-91adb5c bug). The scalar cache was removed (v0.4.1): `keymaps.lua`
  now indexes `nvim_get_namespaces()["molten-extmarks"]` directly each poll —
  one cheap API call, staleness handled by re-resolving per call (no
  invalidation autocmd).
- **Any `:edit` of a notebook buffer must go through
  `core/recursion_guard`.** The reload chain
  (`BufWinEnter → :edit → BufReadCmd → MoltenTick`) deadlocks with E132
  otherwise. Get the release function from `begin_reload()` and always call
  it, even on error (see `reload_notebook_buffer` in `plugin/pyworks.lua`).
- **Cell completion is detected by scraping Molten's virtual text** for
  `Out[N]: ✓ Done`. This is fragile by design; the live tripwire is
  `./test/container.sh e2e` (`test/env/e2e_smoke.lua`). Don't "optimize"
  the polling while that run is red — and note its two currently-red steps
  are a KNOWN-UPSTREAM Molten bug, documented in `test/ENVIRONMENT_PLAN.md`.
- **Shell-injection surface:** package names pass
  `packages.validate_package_names` (two layers: charset patterns +
  pip option-lookalike denylist — charset-valid names like
  `extra-index-url` are rejected; keep new pip options out of real
  package names when curating) and kernel names pass
  `^[%w%-_%.]+` validation before reaching `vim.cmd`/`vim.system`. Keep
  every new exec path behind a validator.
- **Typosquat/supply-chain surface:** import names derived from file content
  flow into install suggestions. `packages.is_typosquat`
  (`packages.filter_typosquats`) blocks near-miss names (normalized
  Levenshtein ≤2 vs `popular_packages` + the mapping table) on all
  programmatic install paths; only `:PyworksAdd` (explicit user intent)
  warns-and-proceeds. The `popular_packages` list is SECURITY-CRITICAL —
  curate deliberately via review, never let a PR silently shrink it, and
  add any legitimately popular neighbor that false-positives (precedent:
  `httpie` sits 2 edits from `httpx`).
- Prefer `utils.system_with_timeout` / `utils.async_system_call` over raw
  `vim.system` in library code; always pass `text = true`. Environment
  probes are async since v0.4.0 — keep new probes callback-based.
- **Molten registration chain (burned us 2026-11-22)**: pynvim must be
  importable by the python HOST (`python3_host_prog`) — pyworks only
  ever installs pynvim into project venvs, so a bare host silently
  can't register remote plugins; `UpdateRemotePlugins` scans rtp and
  lazy keeps ft-gated plugins OFF rtp until first load (force-load
  before regenerating); `build = ":UpdateRemotePlugins"` that ran while
  pynvim was missing left an EMPTY manifest that nothing re-runs. Full
  chain + failure reporting: `docs/internals/execution.md`.
- User commands belong in `setup()` or `plugin/pyworks.lua` (the v0.4.0
  hygiene sweep moved the module-load registrations into `setup()`;
  `integration_spec.lua` asserts the full expected command list).
- **LuaJIT pattern quirk**: `?` applied to a CAPTURE group never matches
  (`^a(b)?$` is nil!). Use alternation-free anchored patterns or put `?`
  inside the group. Verified in the container while hardening
  `validate_package_names`.
- **Lua locals must be defined BEFORE their first call site**: a local
  function defined below its caller resolves as a global nil at that call
  site. This bit `missing_packages_key` (caught by the e2e smoke) and
  `register_manual_commands` (caught at test time). Keep helper functions
  above their users.

## Known open bugs — flag, don't silently "fix"

**Open findings live in the eval ledger** — see
`docs/internals/evals/2026-12-08-code-eval.md` (2026-12-08 full-code
eval; **1 HIGH / 18 MED / 17 LOW open** on the `lspcleanup` ledger after
F2 was fixed 2026-12-08 — see the resolved list below). Headlines:
`commands/create.lua` performs an unguarded notebook `:edit`/`:edit!`
(bypasses `core/recursion_guard`; already fixed on `linux-fixes` and in
the reconciled tree, but still listed open in the `lspcleanup` ledger);
jupytext's BufWriteCmd persists to the stale path after `:saveas`. Fixed
from that ledger (own commit + tests, row struck):

- ~~`keymaps.lua` run-all base case skipped current-buffer revalidation~~ →
  the post-last-cell park now revalidates buffer identity + the live cell
  model and skips a stale park (F2, 2026-12-08); `ui.enter_cell` also
  clamps its line to the live buffer so neither the navigation nor the
  `append` path can misbehave on a stale marker (F2, defense-in-depth).

The five 2026-11-14 review bugs were fixed in the
v0.4.0 remediation sweep (each with its own tests):

1. ~~Version drift~~ → all surfaces now 0.4.0 (pyproject/init/README/doc,
   CHANGELOG cut to [0.4.0]).
2. ~~`is_pyworks_project` always true~~ → the dead gates were removed;
   doctrine documented in `docs/internals/detection.md` (every Python file
   IS a project).
3. ~~`check_compatibility` version math~~ → the function had ZERO callers;
   deleted rather than fixed.
4. ~~Blocking kernelspec/pip on the UI thread~~ → kernels path and the
   installed-package/essentials chain are fully async (see
   `docs/internals/execution.md` / `environment.md`); remaining sync sites
   are user-invoked and timeout-bounded.
5. ~~`jupytext.install_jupytext` uses `venv/bin/pip`~~ → uv-aware install
   chain (`uv pip --python` / venv pip / `-m pip`).

New findings from the 2026-11-16 review were also all fixed in v0.4.0
(see CHANGELOG [0.4.0]). When re-reviewing, anything new gets its own
entry here again — with tests — instead of drive-by edits.

## Tests

- Specs live in `tests/*_spec.lua` (plenary/busted style: `describe`/`it`,
  `assert.*`). Harness: `tests/minimal_init.lua`, `./run_tests.sh`.
- Custom AST linter lives in `lint/` (dev tool, NOT shipped in `lua/pyworks`).
  Run `./run_lint.sh`; golden tests are `tests/lint_spec.lua`. Add a rule by
  dropping a file in `lint/rules/`, registering it in `lint/rules/init.lua`,
  and adding fixtures to the spec. See `docs/internals/linter.md`.
- `tests/integration_spec.lua` resets globals between tests — follow the
  existing `package.loaded[...] = nil` reset block pattern when adding to
  it, and update its `expected_commands` list when adding any user command.
- Private functions are exposed for tests as `M._name` (see
  `keymaps.lua`); follow that convention instead of re-exporting publicly.
- Containerized test env (built): `./test/container.sh
  unit|scenarios|e2e|shell` — Docker on macOS, podman via `CONTAINER_RT`.
  Security posture: non-root, repo mounted READ-ONLY, internal-only network
  for test runs (see `test/ENVIRONMENT_PLAN.md`); run `warm` before tests
  on a cold sandbox since bootstrap needs egress.
  Scenario fixtures: `test/create_test_scenarios.sh` (auto-run inside the
  container; `PYWORKS_SCENARIOS_DIR` overrides location — keep scenarios
  OUTSIDE the repo so the plugin's own markers don't leak into detection).

## Repo hygiene

- `test/scenarios/`, `notes/`, `.claude/` are gitignored; don't add build
  artifacts or generated `doc/tags` churn to commits.
- `docs/` is tracked and holds human/AI-facing docs: `docs/LMS.md` is the
  session-memory file — READ IT FIRST when starting a fresh context chat,
  and UPDATE ITS STATE SECTION before ending one that changed anything.
- `doc/` (singular) is the Vim help tree loaded by `:help pyworks`; keep it
  tracked and regenerate tags with `:helptags doc/` when topics change.
- Changelog is Keep-a-Changelog format with a migration note per breaking
  change; add an entry under `[Unreleased]` for every user-visible change.
- This repo previously referenced a `CLAUDE.md` in commit messages — it was
  never tracked. `AGENTS.md` (this file) is the single source of truth;
  don't create a competing instruction file.
