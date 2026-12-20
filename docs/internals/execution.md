# Execution: kernels, Molten, cell running, completion polling

pyworks is an *orchestration layer over Molten* (benlubas/molten-nvim): it
finds/creates the right Jupyter kernel per project, wires keymaps, and adds
cell UX. The fragile bridge is completion detection — see the contract
below before touching keymaps.lua.

## Kernel acquisition (core/detector.lua) — ALL ASYNC

`get_kernel_for_language(lang, filepath, callback)` (callback-based since
v0.4.0: kernelspec probes and kernel creation never block the UI thread;
exported at the detector tail):

```
python + filepath?
  ├─ no → generic path: fetch_kernelspecs (cached "kernel_list" 60s TTL;
  │        async `jupyter kernelspec list --json`, 10s timeout)
  └─ yes → venv path:
       find_python_in_venv (POSIX bin/python{,3}; nil => broken venv —
       reported, NOT a phantom path) → match_kernel_in_specs (kernelspec
       argv[1] equal or inside venv with "/" boundary — .venv2 does NOT
       match .venv) → else create_kernel_for_project (name = parent_project
       sanitized to ^[%w_], skipping home-dir/username components; requires
       ipykernel IN the venv; async python -m ipykernel install --user)
```

Kernel names are re-validated `^[%w%-_%.]+$` before ever reaching
`vim.cmd("MoltenInit ...")` (auto_init_molten); the deferred MoltenInit
also re-checks the buffer (a switch during the async lookup aborts).

## auto_init_molten

Guarded by `b:molten_init_attempted` (reset on failure so retries work);
sets `b:molten_initialized = true` **when the MoltenInit command returns**
— NOT when the kernel is ready (kernel boot is async; Molten fires User
`MoltenKernelReady`). The flag is CLEARED on every MoltenDeinit
(reload/session-restore paths) — a stale flag made run-all/`<leader>jl`
silently fail post-reload. Consumers: `<leader>jl` auto-init (async
callback; the deferred evaluate re-checks its buffer), `cell_engine.run_cell`
refuses without the flag.

## The ready-hook race (init.lua:144-156)

On `MoltenKernelReady`, pyworks defers 500ms then evaluates a pandas
width snippet through Molten. Cold `import pandas` takes seconds; a user
cell evaluating in that overlap gets its output buffer deleted by Molten's
overlapping-cell cleanup (`run_code → try_delete_overlapping_cells`),
stranded as `* On Hold`. The e2e test waits for the hook's cell to complete
before running the user cell (test/env/e2e_smoke.lua) and documents the
upstream interaction; a plugin-side fix (serialize ready-hook evals) is an
open thread (docs/LMS.md).

## Cell ops (core/cell_engine.lua + core/cell_model.lua)

Structure comes from the canonical cell model (F1/F3): `cell_model.for_buffer`
(core/cell_model.lua:54) builds `{index, marker_line, type, start_line,
end_line, marker_text}` cells (preamble = implicit cell 0);
`cell_model.markers` (:99) / `cell_at` (:114) / `is_marker_line` (:132) /
`markdown_regions` (:148). cell_engine keeps its API as call-throughs:
find_cell_boundaries (cell_engine.lua:39) = `cell_at(cursor).start/end`
(nil,nil when empty), count_cells (:47), get_cell_positions (:52),
is_markdown_cell (:73) by TYPE. insert/split/merge/toggle = pure buffer edits
around the configured marker (lines 14-27: `get_cell_pattern` is the
Lua-pattern form, `vim_search_pattern` the Vim-regex form — never hardcode
`# %%`). run_cell (line 194): flag → boundaries →
`vim.fn.MoltenEvaluateRange(s, e)` with visual-mark fallback.

## Run-all + completion polling (keymaps.lua) — THE FRAGILE PART

`<leader>jR` executes cells sequentially from the cell model:
snapshot `cell_model.markers(bufnr)` → **in-progress guard** (a second
press mid-run is refused — two loops would double-execute against the
shared Out[N] counter) → per cell: revalidate buffer identity + the
cell's live model position (marker line + text; aborts with a notice on
mid-run edits/switches — each cell can wait 30s so staleness is likely),
skip by TYPE (markdown) or empty range, else
`MoltenEvaluateRange(cell.start_line, cell.end_line)` (the model's exact
content range) → `wait_for_cell_completion` polls every 150ms up to 30s,
detecting completion by **scraping Molten's virtual text for
`Out[N]: ✓ Done`** (`extract_completed_output_num`) — the highest
completed `Out[N]` must strictly increase (`get_highest_completed_output`).
The BASE case (post-last-cell cursor park) now applies the SAME
buffer-identity + live-cell-model revalidation before `ui.enter_cell`, and
skips the park (still notifying success) if the buffer was switched away or
the cell layout drifted mid-wait (F2, 2026-12-08). `ui.enter_cell` also
clamps its line argument to the live buffer, so the `append=true` path can
no longer hit `vim.fn.append`'s gN rule (`lnum > line_count` → appends after
the CURRENT line) and drop the blank line at the cursor.
Pre-F3 this navigated with cursor-relative searches (`"bnW"` without `c`):
cursor on a marker found the PREVIOUS marker, double-executing adjacent
cells — the model ranges made that class impossible (regression tests:
keymaps_spec "run-all via cell model", incl. the in-progress guard and
mid-run-edit abort; base-case switch/stale regressions; ui_spec enter_cell
clamps). Cursor moves run under `with_suppressed_events`.

Namespace lookup (`get_molten_namespace`) must match
**`"molten-extmarks"` exactly** — the block comment near the top of
keymaps.lua is law: `^molten` prefix matching nondeterministically hits
`molten-highlights` and causes 30s timeouts (pre-91adb5c). It is re-resolved
from `nvim_get_namespaces()` on each use (the earlier scalar cache was
removed); never replace the exact-name lookup with a pattern.

## Output model + reserved inline figures (Slice 1c)

First cut of the redesign (`docs/GRAPH_OUTPUT_UI_REDESIGN.md` §2.1/§3.1–3.4):

- **`core/output_model.lua`** — per-buffer state keyed by bufnr, updated from
  `core/cell_model` (read-only cells; never `# %%` scans). Zero-width identity
  extmarks in namespace `pyworks_output` sit on each cell's marker line (line
  1 for the preamble) when a cell is dispatched or observed; `cell_id =
  "c"..extmark_id` survives line shifts and merge drops the vanished record.
  Records copy live layout, parse Molten status rows (`Out[N]: ✓ Done` /
  `✗ Failed` / `Running` / `* On Hold` / `Never Run` / `[OLD]`), and hold
  `outputs` (seeded `kind = "text"` / error seed `located=false`,
  `truncated=false`), `output_kind`, `figures` (`kind = "image"`), and an
  `error_history` ring (20) ready for Slice 3. No UI, no dispatch decisions.
  Cleanup fires on `BufDelete`, `BufWipeout`, `BufReadPost` (reload) and User
  `MoltenDeinitPost`; `M.plant_cell` / `M.set_figures` / `M.observe` are the
  dispatch/observation entry points.
- **`notebook/inline_figure.lua`** — reserved block, one extmark in
  `pyworks_output`. Mid-buffer cell (end line E < line_count): anchor on line
  E+1 (`anchor.row = E`) with `virt_lines_above = true`. End-of-buffer cell:
  anchor on the last line (row E-1) with plain `virt_lines`; when Molten's
  extmark-id set on that row changes, the reservation is re-created after it
  so creation order (the same-row virt_lines stacking rule) keeps pyworks rows
  below Molten's status/output rows. Filler rows = `H + 1` per rendered figure
  (`H` image rows + caption row), one placeholder row per degraded/too-small
  figure, and one surplus row for `max_figures` overflow
  (`… N more figures — <leader>ji zoom · <leader>jw save`). Placement is
  recomputed every render from live state: `m` = Molten `virt_lines` rows on
  the cell end line, `screen_row = screenpos(win, E, 1).row`, and
  `image top row = screen_row + 1 + m + Σ preceding (H + 1)`. The image.nvim
  object (id `virt-<path>`, public mutable `geometry`,
  `with_virtual_padding`, `render_offset_top`, `overlap`) is re-parented, not
  duplicated: `geometry.y = E - 1`, `geometry.width/height` from
  `compute_sizing` (window width − 2, native, `max_width`; aspect capped by
  `min(max_height, max_height_pct × window height)`, never upscaled; below
  `min_height` placeholder), `render_offset_top = 1 + m + preceding`,
  `with_virtual_padding = false`, `overlap = nil`, then `render()`. Filler
  height reconciles to `rendered_geometry.height` after first render.
  Surplus/placeholder images are cleared and parked offscreen. Missing
  expected fields/ids fall back to stock Molten rendering with one warning via
  `core.notifications`; degraded capability renders one-line placeholders;
  `none` leaves Molten's status row only. `M.clear(bufnr)` removes reservations
  on delete/wipeout/reload/deinit.
- **`notebook/presentation.lua`** — composition root; since Slice 2 routes the
  image kind through the pure resolver `core/output_surface.lua`
  (`{configured, resolved, reason}`) instead of reading config ad hoc. Owns
  triggers: `VimResized`/`WinScrolled` via scheduled refresh of active
  buffers, cleanup on `BufDelete`/`BufWipeout`/`User MoltenDeinitPost`, and
  renders from the existing 150 ms `TextChanged` debounce in `ui.setup_buffer`.
  Float/panel renderers arrive in Slices 4/4b; resolved non-inline surfaces
  clear the inline block for now. The existing completion callback in
  `keymaps.lua` (`wait_for_cell_completion` success and timeout) calls
  `presentation.render(bufnr)` until Slice 3 events replace it; run-all
  dispatch/cell_engine.plant_cell plant identities. The
  `Out[N]: ✓ Done`/`"molten-extmarks"` completion contract is unchanged.

Guarded by `tests/output_model_spec.lua` (identity/follow/merge, parser shapes,
error history seed, cleanup incl. F16 `BufWipeout`, read-only cells) and
`tests/inline_figure_spec.lua` (stub image.nvim recording renders;
with_virtual_padding red→green, H+1 fillers, mid/end/two-figure formulas,
end-of-buffer re-create, edit follow, reconciliation, max_figures, placeholder/
fallback/none, cleanup/triggers).

## UI (ui.lua)

`number_cells`: virt-text `[Cell N: code|markdown|raw]` in
`pyworks_cell_numbers` ns from `cell_model.markers` (F3), using O(1) state →
group lookups into the canonical `PyworksCellHeader<State>` groups
(`success` when `M.executed_cells[buf][N]` is set, else `idle`;
mark_cell_executed / mark_cell_cleared), debounced 150ms renumber on
TextChanged (setup_buffer). The full status-text state machine lands in
Slice 3. Header highlights are owned solely by `ui.setup_cell_highlights()`
(configured via `ui.cell_header` in merged config): applied from `setup()`
and re-applied on `ColorScheme`/`OptionSet background`; default colors
resolve colorscheme `DiagnosticOk/Error/Warn/Info`/`Comment` with legacy
background-dependent hex fallback; `PyworksCellNumberUnrun/Executed` remain
attribute aliases. `number_cells` never calls `nvim_set_hl`/`nvim_get_hl`.
Folding: `cell_fold_expr` starts a fold at each marker via
`cell_model.is_marker_line`, `cell_fold_text` labels folds from the model.
Float windows: `create_floating_window` — `q`/`<Esc>`/WinLeave close it.

## Output surfaces + capability (Slice 2)

- **`core/output_surface.lua`** — pure per-kind resolver
  `resolve(kind, normalized_config, ctx)` → `{configured, resolved, reason}`
  for `text`/`error`/`image` (and `resolve_all`). Precedence: transport
  limitation (text non-inline under Molten → `inline`), opt-in gates (`split`
  needs `output.panel.enabled` + renderer availability; text/image `float`
  need `output.float.enabled`), headless suppression (float/split/inline
  image → `none`, reason `headless`), image capability `none` (inline/
  placeholder → `none`, reason `capability none`; float/split routing and
  text/error unaffected). No config mutation; renderers consume `resolved`.
- **`image/capability.lua`** — pure `evaluate(input)` decision table and
  `detect_backend(env, opts)`; `get(opts)` gathers live env, tmux visibility
  snapshot, image.nvim availability, ImageMagick probe and resolved surfaces.
  Terminal detection: kitty/Ghostty/WezTerm (kitty protocol), iTerm2 honestly
  degraded (no kitty protocol), X11/Wayland ueberzug, unknown; tmux requires
  `allow-passthrough on|all` + kitty-capable client for `full` (exact
  `set -g allow-passthrough on` fix; `focus-events off` is an advisory
  `set -g focus-events on` fix), zellij degraded; headless/image disabled/
  backend none/image.nvim missing → `none`; missing ImageMagick degrades with
  `install ImageMagick (\`magick\`)`. Async project-venv matplotlib probe
  (`probe_matplotlib`/`ensure_matplotlib_probe` via
  `utils.async_system_call`, cached) reports installed/missing/no_venv/pending.
  `:PyworksCapabilities [json]`, `:checkhealth pyworks` ("Graph & image
  output") and `:PyworksDiagnostics` all format the same verdict/fixes.
- **`image/backend.lua`** — image.nvim single-owner setup moved out of
  `dependencies.configure_image`: idempotency token owned by dependencies,
  lazy-spec deferral, tmux toolbox repair wait, merged `image.*` options
  (`max_width`/`max_height`, `overlap_clear`, `tmux_active_window_only`),
  `image.enabled=false` / `image.backend="none"` skip, explicit backend
  override. `dependencies.configure_image` is a thin delegating wrapper;
  `dependencies._detect_image_backend` preserves the legacy three-value shape.
  `ensure_dependencies` reports unsupported terminals via capability fixes
  instead of the old "Missing dependencies … :Lazy sync" message and never
  recommends iTerm2.

## Molten dependency surface

`dependencies.lua` drives Molten's remote-plugin registration
(`register_molten` → `UpdateRemotePlugins` once per session, requires pynvim in
`g:python3_host_prog`); image backend detection/setup now lives in
`image/capability.lua` + `image/backend.lua` (see above). Molten is a *remote*
plugin: its `exists(":MoltenInit")` check (not a Lua require) is the
availability test everywhere.

**The registration chain (debugged live 2026-11-22 — every step failed
independently once):**

0. **jupyter runtime dir exists** (`~/.local/share/jupyter/runtime`,
   mode 0700): Molten's kernel startup writes its CLIENT connection
   file there and jupyter_client (8.x) does not mkdir it first — on
   machines that never ran a jupyter CLI app every `:MoltenInit` died
   with `[Errno 2] .../kernel-<id>.json` while the kernel process was
   actually RUNNING (orphaned). pyworks creates it in `setup()` and
   before kernel creation (`detector.ensure_jupyter_runtime_dir`,
   live bug 2026-11-27).
1. pynvim importable by the python **host** interpreter. pyworks installs
   pynvim only into PROJECT venvs — never into `python3_host_prog` — so a
   host without pynvim cannot register anything, and the gap is invisible
   until a `:MoltenInit` fails.
2. `:UpdateRemotePlugins` scans **runtimepath** and writes the manifest
   (`~/.local/share/nvim/rplugin.vim`). lazy.nvim keeps ft-gated plugins
   OFF rtp until first load, so an ft-gated molten is invisible to the
   scan; force-load it first (`lazy.load({plugins={"molten-nvim"}})`).
   A build step (`build = ":UpdateRemotePlugins"`) that ran while pynvim
   was missing silently produces an EMPTY manifest and nothing re-runs it.
3. RESTART — manifest commands exist only after startup loads it.

`register_molten` reports step-1 failures with the actual fix (install
pynvim into the host, then `:UpdateRemotePlugins`, restart) — never
"run :Lazy sync", which cannot install a pip package. The attempt flag
latches only on success, so installing pynvim mid-session is picked up
on the next check; a repeat call in-session returns success (in-flight),
not a spurious failure.

## Image visibility policy (image/visibility.lua)

Pyworks owns figure hide/show independently of who called `image.setup`
(pyworks' defaults or a user lazy.nvim spec): the policy only uses
image.nvim's public image objects (`image.get_images()`, `image:clear(false)`,
`image:render()`), so a user-owned setup gets the same persistence fix.

- **Hidden images are cleared non-shallow** (`image:clear(false)`) so
  image.nvim removes them from its shared state table; a shallow clear leaves
  the object in state, where `window_overlap_clear_enabled`'s redraw scheduler
  can re-render it behind our back. Visibility retains its own object
  reference in `state.hidden` (and cancels `pending_transform_key`), retries
  failed clears, and only drops hidden state after an actual successful
  clear/render.
- **Autocmds** (single `PyworksImageVisibility` augroup, all with `desc`):
  hide on `FocusLost`/`VimSuspend`/`BufLeave`/`BufWinLeave`/`BufHidden`/
  `WinLeave`/`TabLeave`/`QuitPre`; restore on `FocusGained`/`VimResume`/
  `BufEnter`/`BufWinEnter`/`WinEnter`/`TabEnter` when not blurred/suspended
  and the tmux target matches, only for images whose window/buffer is visible
  in the current tab page; clean up on `BufDelete`/`BufWipeout`/`BufUnload`,
  `WinClosed`, `User MoltenDeinitPost` (reload/deinit) and stop the timer on
  `VimLeavePre`. Cleanup of failed clears is retained as a retryable tombstone;
  no per-buffer augroups. `BufLeave` keeps figures visible when the same
  buffer is still shown in another split of the current tab.
- **tmux startup capture (async, no UI-thread probes)**: at `setup()` time
  visibility captures our pane/window/session/pane-position (targeted
  display-message) plus `allow-passthrough` (`show -Apv`) and `focus-events`
  (`show -gv`) through `utils.async_system_call` (1s query timeout). Capture
  callbacks and polls are guarded by tokens + generation so stale async
  responses after teardown cannot mutate state; a failed startup capture is
  re-probed by the poll instead of becoming a permanent no-op. Values are
  exposed by `get_tmux_info()` (`active_pane_id`, `pane_matches`,
  `effective_poll_interval_ms` included) for `:PyworksOutputDebug` and health.
- **Toolbox repair**: when `TERM` starts with `tmux` and `TMUX` is unset,
  derive the socket-shaped marker
  `<TMUX_TMPDIR or /tmp>/tmux-<uid>/default,0,main,0` (tmux parses the first
  field as the socket path; a bare string breaks image.nvim's passthrough
  check). Resolve `TMUX_PANE` from tmux if unset and set it in the env.
  `dependencies.configure_image` defers image setup only while that pane
  resolution is in flight (`needs_tmux_env_wait`/`when_tmux_ready`) so
  image.nvim's module-load pane-origin lookup targets our pane; when
  `TMUX_PANE` already exists no wait is needed. `opts.image.tmux_toolbox_repair
  = false` (or top-level `tmux_toolbox_repair = false`) disables the repair.
- **Visibility poll timer**: a `vim.uv` timer runs while **any** live image
  object exists — including pending async transforms (`is_rendered=false`)
  and held-hidden images — and stops when no images/hidden entries remain,
  outside tmux, suspended, cleaned up, or when `opts.image.tmux_poll_ms = 0`.
  It polls `tmux display-message -p '#{window_id}|#{pane_id}'` (client-active
  context) and compares both against the startup window and pane: either
  mismatch hides figures (held hidden so the timer detects the return), a
  match restores them. With tmux `focus-events` off/unknown it runs at
  `tmux_poll_ms` (500 ms default); with `focus-events on` it keeps a slower
  safety poll (`max(4×, 2000 ms)`) so a missed focus event cannot strand
  figures, and a missed-FocusGained blur latch clears after an observed
  tmux mismatch → match transition. An `image.from_file` wrapper (installed
  when the module is available or after pyworks-owned setup), event-driven
  `refresh()`, and `presentation`/`inline_figure` render/clear paths call
  `visibility.refresh()` so the timer arms promptly after a figure appears or
  clears. Hidden/detached buffers are parked offscreen by `inline_figure`
  (`window=nil`, geometry `-10000`) rather than rendered — image.nvim treats
  `window=nil` as screen-absolute and would otherwise paint over a dashboard or
  another buffer.
- **image.nvim defaults** (`dependencies.configure_image`):
  `window_overlap_clear_enabled = true`, `tmux_show_only_in_active_window =
  true` (user lazy specs/opts still win via single-owner no-stomp).
- **Inspector/news**: `notebook/output_debug.lua` (`:PyworksOutputDebug
  [json]`) reads visibility's captured tmux state (including active pane,
  pane match, effective poll interval), both extmark namespaces on the current
  cell's anchor rows, image.nvim objects (`geometry`, `rendered_geometry`,
  flags) and computes the expected top row from the
  `screenpos(win, L, 1).row + 1 + m + Σ(H + 1)` formula. `health.lua` reports
  the tmux verdict with exact `set -g …` fixes.

Tests: `tests/visibility_spec.lua` (stub `image` modeling shared state,
non-shallow clear/restore, failed clears, pending transforms + stubbed tmux
commands: toolbox repair, focus/suspend/buffer/window/tab events, timer
liveness for pending/present images, window+pane poll, capture retry,
focus-events-on safety poll, overlap resurrection guard, cleanup/teardown),
`tests/inline_figure_spec.lua`/`tests/presentation_spec.lua` (hidden-buffer
parking, current-tab guards, visibility refresh hooks, MoltenDeinitPost
targeting), `tests/output_debug_spec.lua` (pure formatter/JSON/expected-row
math + collector smoke), `tests/dependencies_spec.lua` (flipped defaults),
`tests/health_spec.lua`.

## Invariants

- The `Out[N]: ✓ Done` string + `molten-extmarks` name are an **unwritten
  API contract with Molten**. Any Molten rendering change breaks run-all and
  cell-status colors. The e2e smoke test is the tripwire — keep it honest.
- Never `vim.g.molten_*` mutation after Molten's host initialized its
  options (cached at first `:MoltenInit`); use `MoltenUpdateOption`.
- `b:molten_initialized` means "command accepted", not "kernel up", and is
  cleared on every MoltenDeinit.
- `cell_model.for_buffer` results are memoized per (bufnr, changedtick):
  treat returned cells as READ-ONLY (mutation leaks into the memo).

## Covered by

- `tests/keymaps_spec.lua` (pure helpers via `M._*` exports),
  `tests/cell_engine_spec.lua`, `tests/ui_spec.lua` (cell header colors),
  `tests/output_surface_spec.lua` (resolver matrix),
  `tests/capabilities_spec.lua` (decision table + async matplotlib probe +
  honest messages), `tests/health_spec.lua`, `tests/diagnostics_spec.lua`;
  live: `./test/container.sh e2e` (kernel provisioning → run → polling;
  currently partially red due to the known-upstream stream bug — see
  test/ENVIRONMENT_PLAN.md findings §4).
