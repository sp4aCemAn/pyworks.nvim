# Notebooks: .ipynb round-trip and the recursion problem

pyworks edits Jupyter notebooks as jupytext **percent-format Python** by
intercepting reads/writes — no jupytext.nvim, just the CLI. The tricky part
is that reloading a notebook buffer re-fires autocmds, which historically
recursed into E132 stack overflows.

## Conversion core (notebook/jupytext.lua)

- CLI discovery: `find_jupytext_cli` (line 132) — PATH, then project venv,
  cwd `.venv`, `~/.local/bin`, parent-dir venv; **prepends the found dir to
  `vim.env.PATH`** (line 158-164) so bare `jupytext`/`jupyter` resolve to
  the sandbox/project later (mutating process env — tests rely on this).
- `is_jupytext_installed` (cached, TTL 1h): PATH check → venv binary →
  `python -c "import jupytext"` fallback (**5s bound since v0.4.1** —
  this is the one KNOWN SYNC SITE on the auto file-open path; result is
  cached, so the cost is paid at most once per module reload).
  `install_jupytext` picks the install command by what is actually present:
  venv `bin/pip` → `uv pip --python <interpreter>` → `python -m pip`
  (v0.4.0: uv venvs have no pip and the old chain always failed on them).
- Converters are blocking but BOUNDED (`utils.system_with_timeout`,
  30s): read `--to py:percent --output -`; write stdin `--to ipynb`.

## Handlers (setup_notebook_handler)

| autocmd               | behavior                                                                                                                                                                                                                                                 |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| BufReadCmd `*.ipynb`  | skip if `processing_buffers[buf]`; missing file → error buffer; else `read_notebook`                                                                                                                                                                     |
| BufWriteCmd `*.ipynb` | `write_notebook` → converts back, **atomic save** (v0.4.0: validated as nbformat JSON, written to `<target>.tmp` in the same dir, then renamed over the target — a failed/truncated conversion leaves the on-disk notebook untouched), clears `modified` |

`read_notebook`: disables swapfile, converts, `nvim_buf_set_lines` +
`filetype=python` + `modified=false`, stashes `b:pyworks_notebook_path`
(used by BufWriteCmd) and `b:pyworks_notebook_loaded`. On conversion failure
→ falls back to a locked JSON view (`filetype=json`) whose notifications
explain the retry path (`:PyworksSetup` then `:PyworksReloadNotebook`).
The whole body is pcall'd so `processing_buffers[bufnr]` never sticks.

**INVARIANT (blank-notebook bug, 2026-11-27): `read_notebook` MUST set
`modifiable=true` before ANY content write.** The JSON fallback locks the
buffer after showing content; `:edit` wipes the buffer and re-fires
BufReadCmd on the SAME buffer — buffer options survive the wipe, so a
locked buffer made every subsequent `set_lines` fail and rendered every
reopen BLANK (ft=json, `[-]`). Regression tests:
`jupytext_spec :: read_notebook re-open safety`.

## The reload problem & recursion_guard (core/recursion_guard.lua)

The cascade: `BufWinEnter → reload_notebook_buffer → :edit → BufReadCmd →
(filetype/Molten churn) → MoltenTick → ... → E132`.

Guard state machine (module-level `state`, line 18):

- `can_reload(bufnr)` (line 43): global lock? per-buffer lock? debounce 500ms
  (line 14)? depth ≥ 3 (line 15)?
- `begin_reload(bufnr)` (line 99) returns a **release function**; you must
  call it even on error. (Historically it also inflated
  `vim.g.molten_tick_rate` — removed 2026-11; Molten caches that value once
  at init, so the trick was a no-op for live Molten and permanently poisoned
  a not-yet-initialized one. Do not reintroduce.)
- `force_reset` (line 166) + `:PyworksResetReloadGuard` (line 191) =
  emergency recovery; `BufDelete` autocmd (line 32) prevents map leaks.

Entry point: `reload_notebook_buffer` in plugin/pyworks.lua — checks the
guard, **refuses modified buffers unless forced** (v0.4.0:
`:PyworksReloadNotebook!` discards; without bang the user gets an
actionable warning), MoltenDeinit (stale extmarks) + clears
`b:molten_initialized`, ensures the handler is configured,
`:edit fnameescape(path)`, verifies first line isn't `{`, retries once
with `edit!`. Callers:

- `:PyworksReloadNotebook` (bang-aware)
- BufWinEnter fallback: buffer empty-or-JSON after 500ms defer,
  double-checked inside the deferred callback with
  `b:pyworks_notebook_processing` (a busy recursion guard now re-queues a
  hint instead of silently abandoning the notebook)
- SessionLoadPost: MoltenDeinit all notebooks synchronously (+ flag
  reset), then reload them **sequentially** at 600ms spacing (> debounce
  500ms, intentional)

## Notebook creation (commands/create.lua)

`:PyworksNewPythonNotebook` (line 322): filename validation
(traversal/invalid chars, line 31) → `generate_notebook_json` (nbformat 4.5,
8-char random ids, line 171 — `math.randomseed` at line 4) → write file →
`open_and_verify_notebook` (line 226) which does the same "first line is `{`?"
check → `configure_notebook_handler()` + `edit!`. If jupytext is missing it
creates the file but tells the user to `:PyworksSetup`. If jupytext will be
installed later in-session, poll every 1s × 30 (VENV_CHECK_*, line 14).
**v0.4.1:** the poll's readiness check is cache-free executable probes
only (`jupytext` on PATH / project-venv binary) — the old per-tick
`cache.invalidate("jupytext_installed")` + full recheck re-ran the
synchronous `import jupytext` probe every second (a UI stutter per tick);
the fresh full probe runs once after the poll observes readiness.

## LSP & markdown ergonomics in notebook buffers (2026-11)

Canonical jupytext percent COMMENTS markdown bodies (valid Python), but raw
lines typed mid-session — or non-canonical percent files — break both the
python LSP and markdown rendering. Modules: LSP silencing + the formatter
(F4 wires them to the canonical cell model / percent_md codec), and inline
concealment chrome (F6). Richer markdown _styling_ (bold/headings as
graphics) stays markview.nvim territory.
The S5 `notebook/markdown_hl.lua` syntax-region approach was removed in F5:
`pythonComment` outranks any same-position region, so it could never render
on real (filetype=python) buffers — see docs/UX_MODEL_A_REFACTOR.md.

- **`notebook/lsp.lua`** — `install()` (from `setup()`, init.lua:300) wraps
  `vim.lsp.handlers["textDocument/publishDiagnostics"]`; for notebook
  buffers (identified by `b:pyworks_notebook_path`, fallback `%.ipynb$`
  buffer name) in mode `"silence"` it drops diagnostics whose start line
  falls in a markdown region (`core/cell_model.lua` `markdown_regions` —
  the canonical model since F4; `cell_engine.get_markdown_regions` remains
  as a delegating shim) and forwards everything
  else to the saved original handler. Payloads are shallow-copied only when
  something is dropped.
  Handler wrapping is idempotent via a weak-key registry (`wrapped_handlers`
  — functions can't carry flags in Lua 5.1). **Client-snapshot gotcha**:
  nvim snapshots `vim.lsp.handlers` at client start, so `install()` also
  sweeps running clients and `attach_client()` re-wraps per client from the
  `LspAttach` autocmd — covers the common case of pylsp already running for
  `.py` files when a notebook lazy-load first fires `setup()`.
  **ctx.bufnr gotcha (S9)**: nvim >= 0.12 delivers publishDiagnostics with
  `ctx.bufnr = nil`; `resolve_bufnr()` falls back to
  `vim.uri_to_bufnr(result.uri)` — without it the notebook check silently
  fails and every diagnostic leaks (the exact real-world bug users hit).
  `"detach"` mode is handled by the `LspAttach` autocmd
  (plugin/pyworks.lua:169) → `maybe_detach()` (client:detach_buffer on
  0.11+, vim.lsp.buf_detach_client fallback on 0.10). `"attach"` installs
  nothing.
- **`commands/format_cell.lua`** — `:PyworksFormatMarkdownCell` /
  `<leader>jm` (keymaps.lua tail): region via
  `cell_model.cell_at` (the inline predicate at the format call site; the
  `find_enclosing_md_region` helper is currently UNWIRED and only exercised by
  tests — marker line counts as inside; code/preamble/empty → refuse). Canonical
  md content is **uncommented** (`notebook/percent_md.lua`) before being
  piped async through `notebooks.md_formatter` and **re-commented** before
  the content range is rewritten (`utils.async_system_call` gained `stdin`
  passthrough, utils.lua:269; buffer touched only on exit 0). Skipping the
  comment/uncomment step would feed pandoc `# text` as an H1 and drop raw
  Python lines back into the buffer ("h1 soup").
- **`notebook/md_view.lua`** (F6) — inline markdown concealment chrome.
  `setup()` (from `setup()`, init.lua after `lsp.install()`) registers the
  `PyworksMdView` autocmds; `refresh(bufnr)` rebuilds, for every window on
  the buffer, ONE window-local `matchadd` whose pattern alternates
  `^#\s\?\%>{start-1}l\%<{end+1}l` per markdown region (ranges from
  `cell_model.markdown_regions`; matches keyed per window id in
  `win_matches`, rebuilt debounced 150ms on `TextChanged*`/`BufWritePost`,
  immediate on `BufWinEnter`/`WinEnter`). Sets `conceallevel=2`
  `concealcursor=nvi` so the cursor line always shows the real prefix.
  `md_fold_default` additionally sets `foldlevel=1` with `ui.cell_fold_expr`
  returning `>2` for markdown markers / `>1` for code (collapses md cells
  only). Gated by `notebooks.md_conceal` (default true); no-op on
  non-notebook buffers. **Spike-verified regex facts** (see
  UX_MODEL_A_REFACTOR.md "F6 SPIKE findings"): `^` must LEAD each `\|`
  branch (atoms-first breaks every branch after the first), inclusive
  `\%>=`/`\%<=` don't exist (use `\%>{n-1}l`), and concealment is
  unobservable headless without a real UI.

Config: `notebooks = { lsp, md_formatter, md_conceal, md_fold_default }`
(init.lua:71); `md_formatter` is pinned explicitly (init.lua `setup()`) to
guarantee a full argv replace — belt-and-suspenders for the swap-sensitive
formatter, not a workaround: `vim.tbl_deep_extend` already REPLACES non-empty
list values on all supported Neovim (0.10+); it never index-merged them.

## Invariants

- **Any** code that `:edit`s a notebook buffer goes through
  `recursion_guard` (begin/end, release even on error).
- Never trust buffer name for notebook path: `b:pyworks_notebook_path` is
  the save target set at read.
- Session-restore reloads stay sequential with ≥600ms spacing; parallelizing
  them re-opens the E132 class of bugs.
- Conversion commands are argv lists via `vim.system` — no shell strings.

## Covered by

- `tests/jupytext_spec.lua`, `tests/create_spec.lua`, integration recursion
  guard block, container scenarios (notebook fixtures 21/24/25 open real
  .ipynb through the pipeline), e2e step "converted to percent format" +
  round-trip JSON assertion.
