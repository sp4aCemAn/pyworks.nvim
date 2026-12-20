# Graph & image output UI — redesign proposal (Option 1: "Tame and own")

> **STATUS: APPROVED FOR IMPLEMENTATION — 2026-12-18.** Baseline on `graph-output-ui`
> (based on `main` @ `59dde67`); recommended defaults adopted for all unanswered decision
> rows. Implementation proceeds in Slice order with per-slice tests/gates. Repo anchors were
> verified against this tree; third-party anchors point at the copies installed on the dev
> host (appendix). User decisions taken as given: (1) base is `main`, and
> the two open bugs in `docs/HANDOFF_IMAGE_BUGS.md` are Slice 1; (2) Option 1 "Tame and
> own" — Molten stays the execution transport for now behind an adapter, so Option 2 (a
> pyworks-owned kernel bridge) can replace it without rewriting presentation; (3) inline
> reserved blocks with a redesigned terminal + AI workflow UX; (4) the AI/agent surface
> ships in the first pass; (5) **target Neovim 0.12** — the 0.12.6 probes are authoritative
> (no 0.10 re-verification); (6) **inline figures stay** (reserved blocks) while **Python /
> output text stays inline** and **error text opens in a floating window**, all configurable;
> (7) **inline is an explicit per-kind surface option**, and **split side panel / side pane and
> floating surfaces are configurable surfaces with split and floating opt-in** (panel
> `output.panel.enabled = false` default; generic text/figure float opt-in via
> `output.surfaces.* = "float"`, error float remains the default); (8) **cell header colors
> (red, green, and planned states) are configurable**; (9) "first pass" means Slices 1–6 below
> (including the agent surface; opt-in panel in Slice 4b).

## 1. Summary, goals, non-goals

pyworks owns **no rendering** today. It hands Molten 14 `vim.g.molten_*` defaults
(`lua/pyworks/init.lua:271-287`), configures image.nvim once
(`lua/pyworks/dependencies.lua:165-186`) and detects completion by scanning every extmark Molten
wrote for `Out[N]: ✓ Done` (`lua/pyworks/keymaps.lua:199-235`). Where a figure lands is decided by
Molten's anchor arithmetic plus image.nvim's implicit padding, and pyworks can correct neither.

The redesign makes pyworks own what it currently delegates:

| Owned by pyworks (new)                               | Delegated today                                          |
| ---------------------------------------------------- | -------------------------------------------------------- |
| **Output model** — per-cell status, outputs, figures | `ui.executed_cells[buf][index]` boolean                  |
| **Surfaces** — inline option, opt-in float / split panel, zoom | Molten anchor + image.nvim padding           |
| **Visibility policy** — hide/show on tmux and focus  | image.nvim focus handlers (off by pyworks' own defaults) |

Molten remains the transport behind `core/transport/`; image.nvim becomes a draw/clear
backend behind `image/backend.lua`.

**Goals**

- **G1 — Fix the handoff bugs.** A figure never covers code (including in the last cell and in
  multi-figure cells); figures vanish when their tmux window is left and return when re-entered.
- **G2 — Readable, copyable errors; configurable surfaces.** Tracebacks/error text become
  scrollable and yankable in a focusable floating window (Molten's float is not focusable, and
  inline `virt_lines` cannot be entered). Python/stdout text stays inline under its cell by
  default (capped at `output.inline.max_text_lines = 500`, mapped to
  `molten_virt_text_max_lines`). Every kind's surface is configurable (`inline` is an option;
  float and opt-in split panel are available); a split side panel/side pane gives a scrollable
  copyable view when opted into, and the JSON model serves agents either way.
- **G3 — Honest capabilities.** `:checkhealth`, `:PyworksDiagnostics` and a JSON report give the
  same terminal/multiplexer/backend verdict, each with its exact fix.
- **G4 — Transport-independent presentation.** Presentation and the agent surface see only the
  output model; all Molten-specific code sits in one adapter module.
- **G5 — Agent-ready.** Structured `User` events, a versioned Lua API, JSON output and stable
  figure artifacts that exist with or without an image backend.
- **G6 — Cheap when idle.** No pyworks timer runs while nothing is executing.

**Non-goals (first pass):** replacing Molten (Option 2 — only the seam is prepared); a
**default-on / always-open** split panel (split panel and floating surfaces are read-only
opt-in config, not default layout); `![](img.png)` images inside markdown cells; rich markdown
styling (markview.nvim); persisting outputs across `:edit`/session restore (Molten's
`:MoltenSave`/`:MoltenLoad` stay available); changing matplotlib figure size or DPI.

## 2. Target UX

### 2.1 Inline reserved figure blocks

When figures select the `inline` surface (the default, `output.surfaces.image = "inline"`), a
cell with figure output gets a **reserved block**: `virt_lines` inserted below the cell so
following text is pushed down by exactly the rows the figures occupy. The block is chrome — the
buffer is never modified (no appended blank lines). Its anatomy is the wireframe in §2.7: Molten's
status row, then pyworks' filler and caption rows, then the next cell pushed down.

**Geometry and reservation**

- **Reservation = one pyworks extmark** (namespace `pyworks_output`) carrying `H + 1` filler rows
  per figure (H image rows + 1 caption row). It is anchored so it is always the _last_ thing after
  the cell, whatever Molten adds:
  - a line exists after the cell → anchor on that line with `virt_lines_above = true`, an
    independent slot directly above the line (§3.1);
  - the cell ends at end-of-buffer (the handoff's "last cell") → anchor on the last line with plain
    `virt_lines`, re-created whenever Molten re-creates its status extmark so pyworks' rows stay
    below it (same-row `virt_lines` stack in creation order, §3.1).
- **Placement is recomputed from live state on every render**:
  `image top row = screenpos(win, L, 1).row + 1 + m + Σ over preceding figures of (H + 1)`, where
  `m` is Molten's status-row count, read from Molten's own extmark. No cached screen coordinates,
  so edits above the cell, inserted cells, reloads and resizes cannot leave a figure at a stale
  position.
- **Reconciliation**: after the first render pyworks reads the image's rendered height and resizes
  the filler to match (a user's own image.nvim limits may shrink a figure).

**Sizing rules** (in terminal cells; never up-scaled): width = min(window text width − 2, native
width, `max_width`); height follows the aspect ratio, capped by `max_height` and `max_height_pct`
of the window height; below `min_height` rows a one-line placeholder is shown instead; at most
`max_figures` figures inline, the rest become `… 9 more figures — <leader>ji zoom · <leader>jw save`.

**Interaction.** The cursor cannot enter `virt_lines`, so figure actions apply to the _current
cell_ (`cell_model.cell_at`), with `[count]` selecting a figure. A folded cell hides its block with
its code (image.nvim already refuses to draw inside a fold) and the fold text gains `· N figs`.

**Defaults**: `output.surfaces.image = "inline"` (reserved block; `output.inline.mode = "reserve"`
selects the inline sub-mode `reserve`/`placeholder`/`none`), `max_height = 30`,
`max_height_pct = 60`, `max_width = 0` (window width), `min_height = 4`, `max_figures = 3`,
`caption = true`. When `output.surfaces.image = "float"` (opt-in), `"split"` (opt-in panel), or
`"none"` / `"placeholder"`, no reserved block or filler extmark is created; a split side panel
changes the notebook text width and triggers geometry re-render (`WinResized`/`WinClosed`).

### 2.2 Output surfaces: inline option, opt-in float and split panel/side pane

**Decision: every output kind selects one configurable surface; inline is an explicit option.
Defaults remain Python/output text `inline`, error/traceback text `float` (auto-open on error),
and figures `inline` reserved blocks (§2.1).** `output.surfaces = { text = "inline",
error = "float", image = "inline" }` accepts:
- `text`, `error`: `"inline" | "float" | "split" | "none"` (error also `"notify"`),
- `image`: `"inline" | "placeholder" | "float" | "split" | "none"`.

**Split and floating are opt-in.** Selecting `"split"` for any kind requires
`output.panel.enabled = true` (default **false**) and the panel renderer; selecting `"float"`
for text/images is an explicit opt-in value (the error float is the one default-on float, per the
earlier decision; `output.float` options live under one shared block). If a kind selects a gated
surface while its gate is off, validation warns once and normalizes to the kind default. One
primary surface per kind (`notebook/presentation.lua` is the single routing owner), so inline,
float, and panel never auto-double-render; manual `<leader>jo`/zoom/panel toggles are explicit
secondary views.

**Per-kind surface model.** `output.surfaces.text = "inline"` keeps Molten's inline Python/stdout
text under its cell (capped by `output.inline.max_text_lines = 500` → `molten_virt_text_max_lines`;
default stays 500 because that value was tuned for DataFrame heads/tracebacks). Under the Molten
transport only `"inline"` is implementable: Molten has no option to show the status row while
hiding body text (`molten_virt_text_output` is all-or-nothing, and disabling it removes the status
row the completion contract and error detection depend on). Non-`inline` text surfaces are
accepted by the schema for Option 2, but validate with a warning and fall back to `"inline"` in
the Molten era (Q14/Q16). Likewise, Molten renders error tracebacks inline as the last output
chunk, so `"float"`/`"split"` error surfaces duplicate inline output during the Molten era;
`output.surfaces.error = "inline"` simply disables the pyworks auto-float.

**Error float (default error surface).** When `output.surfaces.error = "float"` and
`output.float.error.mode = "on-error"`, on a new error completion the model emits an error
record; `notebook/output_float.lua` opens one transient read-only float (shared implementation
for error/text/figure floats; error content shown here):

- Buffer: `buftype=nofile`, `bufhidden=wipe`, `swapfile=false`, `modifiable=false`,
  `filetype=pyworks_output` (buffer-local `b:pyworks_output_kind = "float"` plus output kind
  metadata; the split panel uses `"panel"` with `b:pyworks_output_owner`); no notebook
  keymaps/autocmds attach to it.
- Window: `relative="editor"`, `style="minimal"`, rounded border, `title = " Pyworks Error —
<notebook> · Cell N "` (centered), width `min(80, 90% of &columns, columns-4)`, height
  `min(20, 50% of &lines, body_lines + 3)`, clamped to `lines-4`; window-local `wrap = true`,
  `linebreak = true`, `number=false`, `signcolumn="no"`, `conceallevel=0`.
- Content: line 1 = summary (`✗ Cell 2 · exec 8 · 0.8s · lines 18-20 · ZeroDivisionError:
division by zero`, `PyworksOutputError`), line 2 = hint (`q:close · y:copy traceback · w:wrap ·
<C-d>/<C-u>:scroll · <CR>:jump to cell`), line 3 = `─` rule, then the extracted error text
  verbatim (Molten `[Error] …` / `Traceback:` chunk through the retained lines). If the error
  chunk could not be located, show `(showing captured output; error chunk not located)` then the
  body. If inline truncation cut the body, append a footer naming the missing-line count and the
  fix (raise `output.inline.max_text_lines`, post-init via `MoltenUpdateOption`, or wait for
  Option 2 structured tracebacks) — never present partial text as complete.
- Focus/close: **auto-open never steals the current window/buffer** (`focus = "manual"`:
  `nvim_open_win(buf, false, { focusable = true, ... })`). Pyworks infers "the notebook" from the
  current buffer (`lua/pyworks/keymaps.lua:587-590`, `lua/pyworks/ui.lua:75-78, :83`); an
  auto-focused scratch buffer during run-all would abort the run and break every current-buffer
  API. Manual open (`<leader>jo` / `:PyworksOutput`) enters the float and focuses it; `q`/`<Esc>`
  closes and returns to the captured origin window/cursor. `focus = "never"` opens a
  non-focusable glance window. `auto_close` closes the float when the owner window/buffer is left,
  wiped (`BufWipeout`/`BufDelete`), reloaded/deinitialized, or on `WinLeave` after it was focused.
  Capture `owner_bufnr`, `owner_win` and cursor at open time; every action takes the explicit
  notebook `bufnr` and never calls a current-buffer helper.
- Keys (buffer-local, all `desc`): `q`/`<Esc>` close, `y` copy body (normal mode; visual `y`
  untouched), `w` toggle wrap, `n`/`p` previous/next recorded error, `<CR>` jump to the error cell,
  `<C-d>`/`<C-u>`/`<j>`/`<k>`/`gg`/`G` scroll natively. No insert/edit path (`nomodifiable`).
- History/dedupe: one record per cell (latest `exec_id` wins) plus a bounded history ring
  (`output.float.error.history = true`, 20 entries). A run-all with errors in several cells
  updates the same float in place (no second window, no focus change). Dedupe key
  `cell_id:exec_id:hash(text)`: re-polling the same error never re-opens, re-notifies, or resets
  scroll; closing dismisses that key until a new `exec_id`/changed text arrives. `[OLD]` loaded
  outputs and errors observed before the adapter attaches never auto-open.
- Alternative error surfaces: `output.surfaces.error = "notify"` posts one WARN notification per
  new error through `core.notifications` (summary + `:PyworksOutput` hint; traceback echoed to
  `:messages` so `<leader>jY`/`:PyworksOutput copy` still work) and opens nothing automatically;
  `"none"` is inert (no autocmds/timers; manual open still works). In headless (`nvim --headless`
  / no UI) floats are suppressed automatically and the notify/JSON path is used. Shared float
  options (`output.float.*`: `focus`, `auto_close`, `wrap`, `border`, geometry, per-kind
  `error`/`text`/`image` overrides) apply to every floating surface; text/image float defaults
  are manual / `auto_open = "off"` (opt-in via the surface value).
- Molten's own float: `molten_auto_open_output` defaults to `false` once this float ships
  (Q7) so Molten's non-focusable float cannot compete; user `vim.g.molten_*` still wins via the
  defaults-only no-stomp rule.

**Inline text.** Stdout/result text remains inline as Molten renders it today: `virt_lines` under
the cell, cap 500 lines, `molten_wrap_output = true`, header row + at most 499 body lines
(`outputbuffer.py:240-244`). `output.surfaces.text = "inline"` is the default, but inline is an
option: `"float"`/`"split"`/`"none"` are accepted for Option 2 and warn+fallback to `inline` in
the Molten era. The output model still captures a best-effort snapshot for JSON/events (see
§2.6). On demand, `<leader>jo` can show the current cell's captured inline text in the output
float using the same layout as the error float (title `Pyworks Output — <notebook> · Cell N`).

**Opt-in split side panel / side pane.** `output.panel = { enabled = false, kind = "split",
position = "right", size = 60, auto_open = "never", figures = "thumbnails", focus = false,
wrap = true }` is a first-class opt-in surface (also accepts `kind = "float"` for a floating
panel). It is a read-only chrome split (`filetype = pyworks_output`, `buftype = nofile`,
`bufhidden = wipe`, `swapfile = false`, `modifiable = false`, `b:pyworks_output_kind = "panel"`,
`b:pyworks_output_owner = owner_bufnr`), one per notebook buffer, showing routed kinds (per-cell
sections ordered by stable cell id: header/status, text body, error traceback, figure rows as
`thumbnails`/`paths`/`none` from artifacts — never re-parenting Molten's inline image objects).
Kinds routed elsewhere show at most a one-line pointer stub, never duplicate bodies. Auto-open
(`on-error`/`on-run`) is non-entering (`nvim_open_win(buf, false, { split = ..., win = owner_win
})` or saved/restored window): the notebook stays the current buffer/window; manual
`:PyworksPanel`/`<leader>jP` focuses it and `q`/`<Esc>` closes returning to `owner_win`/cursor.
Buffer-local keys (`desc`): `q`/`<Esc>` close, `<CR>` jump to the source cell, `y` copy
text/path, `w` save figure, `I` open external, `i` zoom; native scroll. Lifecycle cleanup on
`BufDelete`/`BufWipeout` (owner), `WinClosed` (owner or panel), reload/deinit, with per-owner
augroups deleted; no idle timers; `auto_close`/focus switching from the panel to the notebook
does not auto-close a persistent pane (contrast float's `WinLeave`). Split width clamps leave
≥20 columns / ≥5 rows for the notebook and re-clamp on `VimResized`; opening/closing a side
panel reflows notebook width and re-renders inline figure geometry (`WinResized`/`WinClosed`).
Panel rebuilds are event-driven, debounced (~100 ms), deduped by `cell_id:exec_id:hash(text)`,
and preserve scroll/cursor section.

### 2.3 Figure actions, keymaps, commands

New keymaps stay in the `<leader>j*` cell namespace and remain prefix-free.

| Action id          | Default      | Behaviour                                                                                     |
| ------------------ | ------------ | --------------------------------------------------------------------------------------------- |
| `output_show`      | `<leader>jo` | Show/focus the error or output float (toggle close if already focused); manual open enters it |
| `error_history`    | `<leader>jO` | Pick an error from the buffer's history (`vim.ui.select`); opens that error's float           |
| `error_copy`       | `<leader>jY` | Copy current/last error traceback to `+` (notify line count)                                  |
| `figure_zoom`      | `<leader>ji` | Zoom figure `[count]` of the current cell in a focusable float                                |
| `figure_external`  | `<leader>jI` | Open the artifact with `vim.ui.open()`                                                        |
| `figure_yank`      | `<leader>jy` | Yank the artifact path                                                                        |
| `figure_save`      | `<leader>jw` | Save as `<notebook>-cell-03-fig-1.png` (path prompt, cwd default)                             |
| `clear_all_output` | `<leader>jD` | Clear every cell (`<leader>jd` keeps clearing the current cell)                               |
| `stop`             | `<leader>jx` | Interrupt the running cell / abort a run-all                                                  |
| `panel_toggle`     | opt-in `<leader>jP` (`keymaps.output_panel_toggle = false` default; bound only when `output.panel.enabled = true`) | Toggle/focus the opt-in split side panel/side pane (manual focus; never auto-focus) |

`error_history`/`error_copy` are new defaults; `jo`/`jO` were panel controls only in the previous
unapproved draft (never shipped), so they are retargeted to the error/output float. Panel controls
are opt-in: `panel_toggle` is not bound in default config (when bound, `<leader>jP` is
prefix-free). Surface switching itself is **config-only** (`setup({ output = { surfaces = ... } })`,
Model A precedent: `docs/UX_MODEL_A_REFACTOR.md:139-140`); no runtime switching command/keymap.
All new keys stay prefix-free against the shipped defaults (`init.lua:79-112`;
`tests/keymaps_spec.lua` tails list must be extended). A split panel uses its own split-window
creation/lifecycle (not `create_floating_window`, which is centered and closes on `WinLeave`).

`<leader>jd` gains the preamble: it refuses cell 0 today (`lua/pyworks/keymaps.lua:717-721`)
although cell 0 can hold output. The **Figure zoom** float is focusable, unlike Molten's: `+`/`-`
scale, `n`/`p` next/previous figure, the `y`/`w`/`I` actions above, `q`/`<Esc>` close and restore
the cursor. It reuses the close-on-leave behaviour of `ui.create_floating_window`
(`lua/pyworks/ui.lua:393-450`) with options added for `enter`/`focusable`/`wrap` so existing
callers (`:PyworksHelp`, installed-packages) keep their exact defaults; the error float must not
reuse the helper's unconditional `enter=true` for auto-open.

New Ex commands (all with `desc`, registered in `setup()`):

| Command                                                                               | Purpose                                                                                                        |
| ------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `:PyworksRunAll[!] [--wait[=sec]]`                                                    | Run all cells; `!` restarts the kernel first; `--wait` blocks until done and sets the exit status              |
| `:PyworksStop`                                                                        | Interrupt / abort                                                                                              |
| `:PyworksOutput [show\|toggle\|close\|history\|copy\|next\|prev]`                     | Control the transient error/output float (default `show`); `:PyworksError` is not needed as a separate command |
| `:PyworksClearOutput[!]`                                                              | Current cell (incl. cell 0), or every cell with `!`                                                            |
| `:PyworksFigure [zoom\|next\|prev\|save\|yank\|external]`                             | Figure actions without keymaps                                                                                 |
| `:PyworksPanel [open\|toggle\|close\|focus]`                                          | Control the opt-in split side panel/side pane (default `open`); inert + hint when `output.panel.enabled = false` |
| `:PyworksOutputs [json[ path]]`, `:PyworksCapabilities [json]`, `:PyworksOutputDebug` | Dump the output model / the capability report / the placement-and-visibility inspector (JSON for agents)       |

`:PyworksPanel` is registered unconditionally in `setup()` with `desc` (deterministic command
surface), but is a safe hint/no-op while `output.panel.enabled = false`; `jo`/`jO` are never panel
controls. Update `tests/integration_spec.lua:34-57` (currently 22 entries, missing
`PyworksReloadNotebook` at `plugin/pyworks.lua:243`) for new commands and test both panel-disabled
and panel-enabled configs. `:PyworksRunCell` keeps its name and gains kernel auto-init; today it
refuses without an initialized kernel (`lua/pyworks/core/cell_engine.lua:274-281`).

### 2.4 Fallback modes and honest capability

**Principle: artifacts are the source of truth; terminal rendering is a view.** Every figure is
saved as a file on completion, so yank, save, open-external and the agent JSON work with no image
backend at all.

| Level      | Inline figure block (when surface = inline) | Float / panel / zoom / external | Typical cause                                                                          |
| ---------- | ------------------------------------------- | ------------------------------- | -------------------------------------------------------------------------------------- |
| `full`     | Figure + caption                            | yes                             | kitty, Ghostty, WezTerm; tmux with passthrough on a kitty-capable client               |
| `degraded` | One-line placeholder with the reason        | yes (panel thumbnails degrade)  | tmux without `allow-passthrough`; unverified multiplexer (zellij); ImageMagick missing |
| `none`     | Status row only                             | external / artifacts only       | headless, image.nvim unavailable, `image.enabled = false`                              |

Image capability `none` does not gate text/error float or split-panel content, or inline Python
text: those keep working (panel figure thumbnails degrade to paths/placeholder; headless
suppresses float/panel windows and falls back to notify/JSON). Placeholder:
`🖼 Fig 1/2 — inline images unavailable (tmux: allow-passthrough off). <leader>jy yank ·
<leader>jw save · <leader>jI open`. One module (`image/capability.lua`) produces the verdict,
shown identically by
`:checkhealth pyworks` ("Graph & image output"), `:PyworksDiagnostics` and
`:PyworksCapabilities json`, naming the exact fix: `set -g allow-passthrough on`,
`set -g focus-events on`, or "install ImageMagick (`magick`)".

This corrects two current messages: an unsupported terminal is reported as "Missing dependencies …
Run :Lazy sync" (`lua/pyworks/dependencies.lua:333-337`), and the "image may not work" hint
recommends iTerm2 (`:304`) although iTerm2 is reported unsupported (`:36-38`).

**tmux behaviour**

- pyworks' image.nvim defaults flip to `tmux_show_only_in_active_window = true` and
  `window_overlap_clear_enabled = true` (both `false` today, `:182-185`). The first is the switch
  that enables image.nvim's only tmux hide path.
- pyworks adds its own visibility policy, independent of who called `image.setup`: clear on
  `FocusLost`/`VimSuspend`/buffer/window/tab leave, re-render on return. A poll runs **only while
  figures exist under tmux** (including pending async transforms and held-hidden images), comparing
  the client-active tmux **window and pane** with the target captured at startup (`tmux_poll_ms`,
  slower safety poll when `focus-events` is on); hidden images are cleared non-shallow so
  image.nvim's overlap scheduler cannot re-render them, and hidden/detached buffers park images
  offscreen instead of rendering screen-absolute coordinates over another buffer/dashboard.
- **Toolbox repair**: when `TERM` starts with `tmux` and `TMUX` is unset (a container stripped
  it), pyworks derives the socket-shaped `TMUX` marker and resolves `TMUX_PANE` itself, moving the
  user's private `options.lua` workaround into the plugin. `TMUX_PANE` also fixes image.nvim's
  pane-origin lookup, which otherwise targets the session's _active_ pane.

### 2.5 Execution feedback

Cell status becomes a small state machine instead of a green/red boolean. Marker text on the
cell's marker line: `idle` `[Cell 3: code]` (never run or cleared) · `queued` `◌ [3]` · `running`
`◐ [3] 2.1s` (elapsed, at most 4 updates/s) · `success` `✓ [7] 1.2s` (the number is the kernel's
execution count) · `error` `✗ [7] 0.8s` · `timeout` `⏱ [3] 30s` (no completion within the budget;
the kernel may still be running) · `interrupted` `⏸ [3]` · `stale` `✓* [7] 1.2s` (source edited
since the last completion). Header colors for these states are configurable — see §2.8.

Opinionated changes:

- **Green only on completion (default; configurable colors).** A cell is marked executed _before_ dispatch today and the mark is
  never rolled back (`lua/pyworks/core/cell_engine.lua:289-290`, `lua/pyworks/keymaps.lua:609`);
  `run_cell` reports success even when dispatch fails (ledger F4). A failed dispatch leaves the
  cell `idle` and raises an error event.
- **Edits mark cells stale**, not still-green (debounced on the existing 150 ms numbering timer).
  The figure stays visible with a dimmed caption until re-run or cleared.
- **Status follows the cell, not its ordinal.** `ui.executed_cells[buf][index]` shifts on
  insert/split/merge; the model keys on a stable cell id (§3.4). `<leader>jl` and `<leader>jr` mark
  the containing cell as a partial run (`✓~`).
- **Timeout is not success.** Run-all ends with `Run all: 7 done · 1 error · 1 timed out (cell 5
may still be running — <leader>jx to stop)` instead of today's unconditional "All cells
  executed" (`lua/pyworks/keymaps.lua:574`).
- **A second `<leader>jR` press aborts** the run (stop dispatching, interrupt the kernel); today it
  is refused as "already in progress".
- **Counter-free completion.** Completion is read from the cell's own status row. The current rule
  ("the highest `Out[N]` must increase") makes every cell time out after a kernel restart resets
  the count to 1.
- **The ready hook cannot eat a first cell.** The pandas-width snippet is dispatched through the
  transport queue and user dispatches wait for it (bounded, 10 s).

### 2.6 AI / agent workflow

**Events** — `User` autocmds with pattern `Pyworks*`, payload in `ev.data`; every payload includes
`bufnr` and `path`.

| Event                                        | Payload                                                                                                      |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `PyworksKernelReady`                         | `kernel`, `transport` (buffer-scoped; Molten's own event only has `kernel_id`)                               |
| `PyworksCellQueued`, `PyworksCellStarted`    | `cell_id`, `index`, `exec_id`, `run_id?`, `source = cell\|line\|selection\|run_all\|hook`                    |
| `PyworksCellOutput`                          | `cell_id`, `exec_id`, `outputs[]` (see JSON); on each observed change, debounced 100 ms                      |
| `PyworksCellDone`                            | `cell_id`, `exec_id`, `status`, `duration_ms`, `exec_count`, `outputs[]` (incl. `kind="error"`), `figures[]` |
| `PyworksOutputStale`, `PyworksOutputCleared` | `cell_id`; for cleared also `reason = user\|edit\|rerun\|reload\|deinit` (`cell_id` nil = all)               |
| `PyworksRunAllStarted`, `PyworksRunAllDone`  | `run_id`, `cells[]`; on done `status`, `done`, `failed`, `duration_ms`                                       |
| `PyworksFigureSaved`                         | `cell_id`, `path`                                                                                            |

`PyworksCellDone.status` is one of `success`, `error`, `timeout`, `interrupted`, `aborted`,
`dispatch_failed`. Error outputs are records `{ kind = "error", name?, message?, text, located,
truncated, missing_lines? }`; under the Molten adapter the source is Molten's rendered
`[Error] …`/`Traceback:` chunk (last chunk, capped at `max_text_lines - 1` body lines; see §3.1),
so `located=false`/`truncated=true` are honest states rather than failures. Stdout/result text is
`kind = "text"` in the Molten era (name/source unknown because Molten flattens stream name) and
`kind = "stream"` with `name` under Option 2.

**Lua API** — `require("pyworks.api")` with `api.VERSION = 1`: `run_cell`, `run_all`, `stop`,
`clear_output`, `get_outputs(bufnr)`, `get_cell_status(bufnr)`, `capabilities()`, `on(event,
handler)`, `off(event, handler)`. `run_all({ wait = true, timeout_ms = 600000 })` blocks only when
explicitly asked to and returns a result table.

**JSON** — `:PyworksOutputs json [path]`; also written atomically after each run to
`<artifacts.dir>/<project>/<notebook>/manifest.json`:

```json
{
  "schema": "pyworks.outputs/1",
  "buffer": { "bufnr": 3, "path": "/x/nb.ipynb", "changedtick": 412 },
  "kernel": {
    "state": "ready",
    "name": "test_pythonnotebooks",
    "transport": "molten"
  },
  "capabilities": {
    "level": "full",
    "backend": "kitty",
    "multiplexer": "tmux"
  },
  "presentation": {
    "surfaces": {
      "text": { "configured": "inline", "resolved": "inline", "reason": "default" },
      "error": { "configured": "float", "resolved": "float", "reason": "default" },
      "image": { "configured": "inline", "resolved": "inline", "reason": "default" }
    },
    "inline": { "figures_mode": "reserve", "max_text_lines": 500 },
    "float": { "focus": "manual", "auto_close": true, "error_mode": "on-error", "error_history": true },
    "panel": { "enabled": false, "kind": "split", "position": "right", "auto_open": "never",
               "figures": "thumbnails", "focus": false, "wrap": true },
    "headless": false,
    "fallbacks": [],
    "cell_header": {
      "bold": true,
      "colors": {
        "idle": "#FF0000", "queued": "#2222DD", "running": "#2222DD",
        "success": "#00AA00", "error": "#FF0000", "timeout": "#2222DD",
        "interrupted": "#2222DD", "stale": "#FF0000", "partial": "#2222DD"
      }
    }
  },
  "cells": [
    {
      "cell_id": "c12",
      "index": 3,
      "type": "code",
      "start_line": 14,
      "end_line": 21,
      "status": "success",
      "exec_count": 7,
      "duration_ms": 1230,
      "stale": false,
      "outputs": [
        { "kind": "stream", "name": "stdout", "text": "…", "truncated": false },
        {
          "kind": "error",
          "name": "ZeroDivisionError",
          "message": "division by zero",
          "text": "Traceback (most recent call last):\n…",
          "located": true,
          "truncated": false
        },
        {
          "kind": "image",
          "mime": "image/png",
          "index": 1,
          "width": 640,
          "height": 480,
          "path": "…/cell-03-fig-1.png",
          "bytes": 41230
        }
      ]
    }
  ],
  "run": { "run_id": "r-8f2…", "state": "idle", "done": 9, "failed": 1 }
}
```

`presentation` records the configured/resolved per-kind surface (`inline|float|split|none`;
`placeholder`/`notify` where applicable), `requested`/`resolved`/`reason` (reason such as
`opt-in disabled`, `panel renderer unavailable`, `transport limitation`, `headless`,
`capability none`), opt-in float/panel state and resolved options, and resolved cell-header colors
(`ui.cell_header.colors` resolved for the active `background`); `stream` shape is the Option 2 /
structured shape, while the Molten adapter emits `kind="text"` for stdout/result. Error entries
are present whenever errors are recorded; `located`/`truncated` tell agents whether the text is
complete. Additive `pyworks.outputs/1` fields are intended (decide bump vs additive in Q15).
Events stay surface-agnostic: `PyworksCellOutput`/`PyworksCellDone` carry model outputs, never
renderer/surface fields; `api.get_outputs` returns the model regardless of selected surfaces.

**Artifacts** — stable and overwritten per run:
`stdpath("data")/pyworks/figures/<project-key>/<notebook-stem>/cell-NN-fig-K.png` (`NN` = cell
ordinal, `K` = figure index). The manifest records `cell_id`, `exec_count` and a source hash for
exact matching. In the Molten era the JSON's text and error output is best-effort (read back from
Molten's virtual text, capped at the inline cap; `located`/`truncated` flags); figures are exact.

**Scriptable and headless.** `nvim --headless nb.ipynb -c 'PyworksRunAll --wait' -c 'qa!'` exits
non-zero when a cell fails; `nvim --remote-expr` / `nvim_exec_lua` reach the same `api` functions.
Headless resolves to image capability `none`: figures still become artifacts and appear in the
manifest, nothing tries to draw, auto-opened floats **and** opt-in split panel windows are
suppressed (notify/JSON path only), and `presentation.headless = true` records effective `none`
surfaces plus fallback reasons. `PyworksRunAll --wait` keeps its exit status.

**Performance targets.** Idle: zero pyworks timers. While a cell runs: one **row-bounded** extmark
query per poll (today, every 150 ms: the whole namespace with `details=true`), target < 0.5 ms per
poll on a buffer carrying 10 000 lines of virtual output. Status text updates at most 4×/s,
`PyworksCellOutput` at most 10×/s, error/output-float updates at most 10×/s only while that float
is open (never when closed). Opt-in split panel updates at most 10×/s only while its window is
open and visible (never when disabled or closed; no background rebuilds or idle timers), and
rebuilds preserve cursor section/scroll. Presentation re-render rides the
**existing 150 ms `TextChanged` debounce** (`lua/pyworks/ui.lua:257-282`): one shared timer, no
per-keystroke image renders. The layers above the adapter are event-driven; only the Molten adapter
polls, and only while a cell is running. No `string.format` on poll ticks when debug logging is off
(ledger F35).

### 2.7 Wireframe

```
┌ notebook buffer · nb.ipynb ────────────────────────────────────────────────────┐
│ 14 # %%  [✓ 6 1.2s]      ← header: green (ui.cell_header.colors.success)       │
│ 15 df = pd.read_csv("data.csv")                                                │
│ 16 print(df.head())                                                            │
│    │ month  sales        ┐ Python text output stays inline (virt_lines, cap 500)│
│    │ Jan     12           │ 4 rows                                            │
│ 17 # %%  [✗ 8 0.8s]      ← header: red   (ui.cell_header.colors.error)         │
│ 18 ratio = 10 / 0                                                              │
│ 19 print(ratio)          (error/traceback text is in the float, not inline)    │
│ 20 # %%  [✓ 9 1.4s]      ← header: green                                       │
│ 21 df.plot(kind="bar")                                                         │
│ 22 plt.show()                                                                  │
│ 23 Out[9]: ✓ Done 1.4s            ← Molten status row (completion contract)    │
│ 24 ▓▓▓▓▓▓ figure 1 (18 rows) ▓▓▓   ← reserved block: H + 1 = 19 rows (18 + caption)
│ 25 ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓  │
│ 26 └ Fig 1/1 · 640×480 · ji zoom · jy yank · jw save · jI open                 │
│ 27 # %% [markdown]        ← pushed down by text (4) + status m (1) + block (19)│
└─────────────────────────────────────────────────────────────────────────────────┘

        ╭ Pyworks Error — nb.ipynb · Cell 2 ╮   ← transient overlay (0 buffer rows;
        │ ✗ Cell 2 · exec 8 · 0.8s · lines 17-19 · ZeroDivisionError: division by zero │
        │ q:close · y:copy traceback · w:wrap · <C-d>/<C-u>:scroll · <CR>:jump to cell  │
        │ ────────────────────────────────────────────────────────────────────────────  │
        │ Traceback (most recent call last):                                             │
        │   Cell In[8], line 2  →  ratio = 10 / 0                                        │
        │ ZeroDivisionError: division by zero                                            │
        ╰────────────────────────────────────────────────────────────────────────────────╯
```

Line accounting: code rows are real buffer rows; inline Python text = T `virt_lines`
(`output.inline.max_text_lines = 500`); Molten status row = `m` rows (1 while the `Out[N]` row
is visible); reserved figure block = `H + 1` rows per figure; the error float occupies 0 buffer
rows and does not reflow or push code. The global header colors shown above are configurable
(§2.8); the optional split panel is opt-in (`output.panel.enabled = false` default) and omitted
from the default layout. With opt-in config (`output.panel.enabled = true`, `kind = "split"` or
`"float"`, `output.surfaces = { text = "inline", error = "float", image = "split" }`), the notebook
window narrows beside a read-only side pane showing per-cell text/error sections + figure
thumbnails/paths, opened non-entering (`:PyworksPanel` / `<leader>jP`, manual focus), with no
inline reserved block for kinds routed to the panel.

### 2.8 Cell header colors (configurable)

Cell header status text (§2.5) is currently colored by two **hardcoded** highlight groups in
`lua/pyworks/ui.lua:15-28`: `PyworksCellNumberUnrun` (`#2222DD` light / `#FF0000` dark) and
`PyworksCellNumberExecuted` (`#121704` light / `#00AA00` dark), both `bold = true`; they are
re-applied unconditionally on every `FileType python` (`ui.lua:241-246`), overwriting any user
definition, and there is no `ColorScheme` autocmd. Make the colors configurable under
`ui.cell_header` (§4.1):

- `ui.cell_header = { bold = true, colors = { <state> = ... } }` with states `idle`, `queued`,
  `running`, `success`, `error`, `timeout`, `interrupted`, `stale`, `partial`. Each state value is
  `nil` (use default), a `"#RRGGBB"` hex string, an attribute table (`fg`, `bg`, `bold`, `italic`,
  `underline`), or `{ link = "HighlightGroup" }`.
- Defaults follow the colorscheme when unset: resolve `DiagnosticOk` (success),
  `DiagnosticError` (error), `DiagnosticWarn` (timeout/interrupted/partial), `DiagnosticInfo`
  (queued/running), `Comment` (idle/stale) into the canonical groups `PyworksCellHeader<State>`
  via `nvim_get_hl`/`nvim_set_hl`; if a target group is undefined, fall back to the legacy
  background-dependent hex values above. Legacy groups `PyworksCellNumberUnrun` and
  `PyworksCellNumberExecuted` remain defined as attribute copies of `Idle`/`Ok` so existing
  configs and tests keep working.
- `ui.setup_cell_highlights()` is the single owner of these groups, applied from `setup()` after
  config merge and re-applied on `ColorScheme` (and `OptionSet background` for the legacy
  fallback). `number_cells()` must only do O(1) state→group lookups — never call
  `nvim_set_hl`/`nvim_get_hl` per cell or per poll tick. `:PyworksSetup` is environment setup and
  does not reload colors; a live re-apply is `:lua require("pyworks.ui").setup_cell_highlights()`.
- `pyworks_cell_numbers` emits `PyworksCellHeader<State>` (with the status text from §2.5); raw
  cells are labeled `[Cell N: raw]` (fix the existing raw→code mislabel at `ui.lua:97`).
- Config colors are global (highlight groups are global), validated with warning + fallback to
  defaults on invalid values, and read from merged config only (F10).

## 3. Architecture

### 3.1 Mechanics this design relies on

From the installed Molten (a286aa9, v1.9.2) and image.nvim (365e2ac), plus two Neovim 0.12.6
probes run for this document (**pyworks targets Neovim 0.12**; the probe results are authoritative
— no 0.10 re-verification is required):

1. **Molten emits no per-cell events.** Only `MoltenInitPre/Post`, `MoltenDeinitPre/Post` and
   `MoltenKernelReady` exist. Cell state is observable only through the status row Molten writes as
   `virt_lines` in namespace `molten-extmarks` (line 1 of the `virt_lines` block, always retained
   by the cap): `Out[_]: Never Run`, `Out[...]: * On Hold`, `Out[N]: ... Running <time>`,
   `Out[N]: ✓ Done <time>`, `Out[N]: ✗ Failed <time>`, and `[OLD] Out[N]: …`. `✗ Failed` is a
   terminal DONE state — today `extract_completed_output_num` ignores it, so a failed cell waits
   the full 30 s and run-all reports "All cells executed" (`lua/pyworks/keymaps.lua:187-193`,
   `:574`). The adapter must classify it as terminal `status = "error"`. Error text is not in the
   status row: Molten renders iopub `error` as the **last** output chunk with the literal format
   `[Error] {ename}: {evalue}\nTraceback:\n` + traceback (`outputchunks.py:123-134`,
   `runtime.py:174-181`); it is retained only up to the inline cap (`virt_text_max_lines - 1`
   body lines, with `󰁅 N More Lines ` / `truncated to N chars` sentinels, `outputbuffer.py:240-244`
   and `:188-191`). Molten flattens stream name/execute_result and hard-wraps lines when
   `molten_wrap_output = true` (`outputchunks.py:79-105`); treat extraction as best-effort with
   `located`/`truncated` flags. Molten 1.9.2 writes only `virt_lines` (no `virt_text`).
2. **Molten anchors output on the cell's last line** and re-creates that extmark on every output
   change; its optional off-by-one shift never applies to a cell ending at the buffer's last line.
   Figure data goes to anonymous `NamedTemporaryFile`s, and each figure is registered with
   image.nvim as an image object with id `virt-<path>` and `with_virtual_padding = true`.
3. **image.nvim draws an inline image relative to its anchor line** and adds its own filler extmark
   only when `with_virtual_padding` is set. Image objects are public and mutable (`geometry`,
   `with_virtual_padding`, `render_offset_top`, `overlap`). By source reading the image starts one
   row below the anchor line, shifted by `render_offset_top`; the Slice 1 inspector confirms the
   exact row before the block code is written.
4. **image.nvim's focus handling is opt-in.** Its `FocusLost`/`FocusGained` handlers exist only
   when `editor_only_render_when_focused` or (`tmux_show_only_in_active_window` and running under
   tmux). Kitty graphics live on the terminal screen, outside tmux's per-window buffers, so
   switching tmux windows erases nothing by itself.
5. **Neovim facts (probed on 0.12.6, real pty UI; authoritative — pyworks targets Neovim 0.12).**
   `screenpos()` rows are 1-based and count `virt_lines`. `virt_lines` on the same line stack in
   **extmark creation order**; neither `priority` nor the namespace changes that.
   `virt_lines_above` is a separate slot directly above its line, after any plain `virt_lines`
   of the line before. Floats (error/text/figure) are editor-relative windows and the split
   panel is a separate split window, not `virt_lines`, so they do not enter this stacking stack
   (`surfaces.error = "inline"` merely disables the pyworks auto-float; Molten already renders
   errors inline). A split side panel changes the notebook text width, so reserved-block geometry
   must re-render on `WinResized`/`WinClosed` from live `screenpos` state.

**The handoff bugs.** The persistence bug has a clear chain: pyworks' default disables image.nvim's
tmux hide path; that path needs focus events, which tmux forwards only with `focus-events on`; and
the terminal keeps the pixels until something deletes them. The overlap has no single proven cause
yet — `:PyworksOutputDebug` decides which candidate applies:

| #   | Candidate                                                                        | Fits when / how to confirm                                                                                                                  |
| --- | -------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| D1  | tmux pane origin: image.nvim uses `$TMUX_PANE`, else the session's _active_ pane | A render fired while another pane is active shifts the image up by the pane offset (toolbox strips `TMUX_PANE`). Confirm via the pane query |
| D2  | Two fillers on one row (Molten's status rows, image.nvim's), order undefined     | The figure covers the status row. Confirm via extmark order in both namespaces                                                              |
| D3  | Size computed twice (Molten's `image_size` vs image.nvim's renderer)             | Reserved rows ≠ rendered rows, so the figure spills onto the next cell. Confirm via `rendered_geometry` vs filler count                     |
| D4  | Stale image object (a repeated id returns the old object with old coordinates)   | Unlikely (unique temp ids). Confirm via `geometry.y` vs the live cell end                                                                   |

The reserved block removes D2–D4 by construction (one sizing pass, reservation reconciled to the
rendered height, position derived from live buffer state) and detects D1; the `TMUX_PANE` repair
in §2.4 addresses D1 directly.

### 3.2 Modules

New files:

| Module                                                        | Responsibility                                                                                                                               |
| ------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| `core/output_model.lua`                                       | State machine: cell identity, status, outputs, figures; emits `Pyworks*` events. No UI, no Molten                                            |
| `core/transport.lua`, `core/transport/molten.lua`             | Transport interface and selection; the only Molten-aware code (dispatch, status-row parsing, artifact discovery)                             |
| `core/artifacts.lua`, `core/events.lua`                       | Figure artifact directory and manifest (atomic writes); `User` autocmd emission and Lua subscribers                                          |
| `image/capability.lua`, `image/backend.lua`                   | Async terminal / multiplexer / backend probes and the single verdict; image.nvim wrapper (setup moves out of `dependencies.configure_image`) |
| `notebook/presentation.lua`, `notebook/inline_figure.lua`     | Composition root: pure per-kind surface resolver (`{configured, resolved, reason}`) + re-render triggers; reserved block (filler extmark, caption, re-parented images) active only for `surfaces.image = "inline"` |
| `notebook/output_float.lua`, `notebook/figure_zoom.lua`       | Shared transient floating surface for error/text/figure kinds (§2.2: open/dedupe/history/copy/close/focus/restore, per-kind `output.float` options); zoom float and figure actions |
| `notebook/output_panel.lua`                                   | Opt-in split side panel / side pane (or `kind="float"` panel): read-only `pyworks_output` buffer/window, per-cell sections, stubs for non-routed kinds, owner capture, non-entering auto-open, toggle/focus/close/restore, cleanup; `output.panel.enabled = false` default; ships in Slice 4b |
| `notebook/output_debug.lua`, `api.lua`, `commands/output.lua` | `:PyworksOutputDebug` inspector; programmatic surface; new Ex commands incl. `:PyworksPanel` (disabled hint unless panel enabled)                                       |

Changed files: `keymaps.lua` (the ~300-line polling engine moves to the transport; new keymaps
incl. optional `panel_toggle` bound only when panel enabled), `core/cell_engine.lua` (`run_cell`
dispatches via the transport), `ui.lua` (status text from the model; configurable header
highlights `setup_cell_highlights`/`number_cells`; `BufWipeout` cleanup), `init.lua`
(config/validation, merged-config plumbing, wiring), `dependencies.lua` (image setup and backend
detection move out; honest messages), `health.lua` / `diagnostics.lua` (capability section),
`plugin/pyworks.lua` (buffer/window lifecycle cleanup for floats and split panel, cleanup on
reload/deinit).

### 3.3 Interfaces and data flow

```lua
---@class pyworks.Transport
M.name                          -- "molten" now; "pyworks-kernel" under Option 2
M.is_available(bufnr): boolean
M.ensure_kernel(bufnr, { kernel? }, cb(ok, err?))   -- async; cb once the kernel is ready
M.kernel_state(bufnr): "none"|"starting"|"ready"|"busy"|"dead"
M.execute(req, cb(err?))        -- dispatch only; completion arrives through the model
M.interrupt(bufnr): boolean     -- also M.restart(bufnr, { delete_outputs }): boolean
M.clear_output(bufnr, { cell_id?, all? }): boolean
M.observe(bufnr)                -- refresh the model's snapshot from the transport
-- req = { bufnr, cell_id?, range = { start_line, end_line }, source, exec_id, run_id? }
-- observe snapshot includes per-cell { status, exec_count, duration_ms, header,
--   outputs = { {kind="text"|"error"|"image", text, located?, truncated?, ...} },
--   body_text, truncated, char_truncated }; the model owns transitions/dedupe.
```

The Molten adapter **observes, it does not decide**: it parses the status row and extracts
text/error output in a window bounded to the cell's anchor rows and reports observations to the
model, which owns every state transition and event. `observe()` must report error/text outputs,
not only the status row, so the error float and JSON are model-driven. An Option 2 adapter
implements the same methods and reports the same observations from iopub messages (structured
`error`/`stream` outputs, no truncation) — nothing above `core/transport/` changes. Inline Python
text remains Molten-rendered in the first pass (`molten_virt_text_output = true`); an Option 2
renderer can render inline text from the model without changing surfaces.

Renderers (`R.id` = `"inline"` | `"float"` | `"zoom"` | `"panel"` (opt-in split/floating panel);
`float` serves error/text/figure kinds per `output.float`) subscribe to the **model, never to a
transport**: `R.supports(capabilities, config)`, `R.render({ bufnr, winid?, model, capabilities,
config, kind })`, `R.clear(bufnr, cell_id?)`. `presentation.lua` routes each kind to exactly one
primary auto surface from the resolved `output.surfaces`; manual viewers (`<leader>jo` float,
zoom, opt-in panel/`jP`) never auto-duplicate a primary surface unless explicitly configured.
Panel figure thumbnails read artifact files, never re-parent Molten's inline image objects.

```
 cell_engine / keymaps / api ─▶ transport.execute ─▶ Molten (dispatch)
                                     │ observe (poll while running; native events under Option 2)
                                     ▼
                              output_model ──▶ Pyworks* events ──▶ api · agents · JSON manifest
                                     │                              artifacts.lua (figure files)
      TextChanged (150 ms) ──────────┼───────┐
      WinScrolled / WinResized / WinClosed ─┤       │
                                     ▼       ▼
                      presentation ─▶ inline_figure · output_float (error/text/figure)
                                     │            · figure_zoom · output_panel (opt-in split/floating)
                                     ▼
                          image/backend ─▶ image.nvim      (capability: full / degraded / none)
```

### 3.4 Stable cell identity

`cell.index` shifts on insert/split/merge, so the model plants a zero-width **identity extmark**
(namespace `pyworks_output`) on the cell's marker line (line 1 for the preamble) the first time a
cell is dispatched; `cell_id` is derived from that extmark id. Extmarks follow their text through
edits: lines inserted above shift ids with their cells; `split_cell` inserts a _new_ marker, so the
original id stays with the first half, which becomes `stale` at the next fingerprint check;
`merge_cell_below` deletes the next marker, so that id disappears and its output is cleared
(`reason = "edit"`); `:edit` / reload wipes all extmarks — acceptable, because Molten is
deinitialized on that path anyway.

On the debounced text-change signal the model re-indexes only its own namespace (a handful of
marks), maps ids to live cells through `cell_model.cell_at`, and re-anchors blocks whose cell
moved.

### 3.5 Reserved `virt_lines` versus anchored float

A reserved `virt_lines` block scrolls with the code and never covers it, but cannot be selected
(manual figure zoom/artifacts and the opt-in split panel handle figure interaction) — it is the
default inline behavior (`surfaces.image = "inline"`, `inline.mode = "reserve"`). A float
**anchored under the cell** neither scrolls nor guarantees non-overlap and is rejected. Inline
sub-modes: `mode = "none"` leaves figures to zoom/artifact actions; `mode = "placeholder"` is the
one-line fallback. Surfaces are separate: `surfaces.image = "split"` routes figures to the opt-in
split panel (no reserved block; notebook width reflows), `"float"` renders a transient
editor-relative figure float (opt-in), text/error floats are separate windows, and
`surfaces.error = "inline"` relies on Molten inline rendering.

### 3.6 Ownership of windows and options

pyworks sets **no window options** for inline blocks (unlike `notebook/md_view.lua`, which manages
`conceallevel`/`concealcursor`); error/output-float and zoom-float options live on those float
windows only; the opt-in split panel owns its own split/float window and read-only
`pyworks_output` buffer options (`buftype=nofile`, `bufhidden=wipe`, `swapfile=false`,
`modifiable=false`, wrap/linebreak/no number/signcolumn, `filetype=pyworks_output`,
`b:pyworks_output_kind="panel"`, `b:pyworks_output_owner`; no notebook keymaps/autocmds).
Auto-opened floats **and** auto-opened panel never enter or change the current window/buffer by
default (split created non-entering via `nvim_open_win(buf, false, { split = ..., win =
owner_win })` or saved/restored window); they store `owner_bufnr`/`owner_win` and every action
takes the explicit notebook `bufnr`. Manual open/toggle focuses per config and restores origin;
`q`/`<Esc>`/`WinLeave` after focus close the float; the split panel closes on owner
buffer/window switch/close/reload/deinit/`WinClosed` (`BufDelete`/`BufWipeout`), deletes
per-owner augroups, and has no idle timers; opening/closing it reflows notebook width and
re-renders inline figure geometry from live state. Presentation never mutates the notebook
window, and the model never infers state from the current window: every API takes `bufnr`. Header
colors are global highlight groups applied by `ui.setup_cell_highlights()` (`ui.lua:15-28`), not
window-local options. Figures Molten registered are **re-parented, not duplicated in the inline
surface**; panel thumbnails/paths and float surfaces read artifact files/model instead and never
re-parent or double-draw Molten's inline image objects (`with_virtual_padding = false`,
`render_offset_top` + geometry + re-render for inline only; Molten keeps owning file allocation).

### 3.7 Model A amendment required

Model A doctrine #2 reads "Single-buffer: no scratch/split editors" (`docs/UX_MODEL_A_REFACTOR.md:15-20`).
Read-only output chrome needs one explicit amendment:

> **A1 — Read-only output chrome (floats and opt-in split panel).** A transient read-only
> error/output float, a transient Figure zoom float, and an **opt-in, config-gated read-only split
> side panel / side pane** (`output.panel.enabled = false` default; `kind = "split"` or `"float"`)
> may exist as read-only output chrome. They render outputs from the model (and artifacts for
> figure thumbnails/paths), never edit cell source, are not per-cell editing buffers, and contain
> no cell-structure logic (that stays in `core/cell_model`). The split panel gets an explicit
> Model A **chrome-split exemption** (separate `pyworks_output` scratch buffer, never the notebook
> source buffer, `modifiable = false`, no editing path); it is not S12's cancelled scratch editor.
> Auto-opened floats and panel never become the current buffer/window; every action captures the
> notebook `bufnr`/`owner_win`. Focus enters a surface only on explicit user action.

Rationale: the doctrine exists to prevent competing _editors_ for cell content. Error/text inline
output cannot be scrolled into, selected or copied, and Molten's float is not focusable; the
transient floats and opt-in split panel add read/copy paths with no editing path. The split panel
exemption is limited to read-only chrome and requires non-entering auto-open; the single-buffer
doctrine still forbids scratch/split **editors** for cell source (S12 remains cancelled).

## 4. Config and compatibility

### 4.1 Proposed schema (defaults)

```lua
image = {
  enabled = true,                 -- replaces skip_image
  backend = "auto",               -- "auto"|"kitty"|"sixel"|"ueberzug"|"none"; replaces image_backend
  overlap_clear = true,           -- image.nvim window_overlap_clear_enabled (was false)
  tmux_active_window_only = true, -- image.nvim tmux_show_only_in_active_window (was false)
  tmux_poll_ms = 500,             -- tmux window/pane poll (slow safety poll when focus-events on); 0 disables
  tmux_toolbox_repair = "auto",   -- derive TMUX/TMUX_PANE when a container strips them
  max_width = 150, max_height = 40,
},
output = {
  surfaces = {               -- per output kind: inline is a first-class option
    text  = "inline",        -- "inline"|"float"|"split"|"none" (Molten era: only inline
                             -- effective; non-inline warns + falls back; Option 2 later)
    error = "float",         -- "inline"|"float"|"split"|"notify"|"none"; default float
    image = "inline",        -- "inline"|"placeholder"|"float"|"split"|"none"; default inline
  },
  inline = {                 -- inline-surface sub-options (when a kind selects "inline")
    mode = "reserve",        -- figures inline sub-mode: "reserve"|"placeholder"|"none"
    max_text_lines = 500,    -- -> molten_virt_text_max_lines; integer >= 2 (header is line 1)
    max_height = 30, max_height_pct = 60, max_width = 0,
    min_height = 4, max_figures = 3, caption = true,
  },
  float = {                  -- shared floating-surface options; generic float opt-in via
    enabled = true,          -- surfaces.text/image = "float" (error default needs no opt-in)
    focus = "manual",        -- "manual" (auto-open never enters; manual open focuses) | "never"
    auto_close = true,       -- close on owner buffer/window switch/close/reload/deinit
    wrap = true,
    border = "rounded",
    width = 80, max_width_pct = 90,
    max_height = 20, max_height_pct = 50,
    error = { mode = "on-error", history = true }, -- mode: "on-error"|"notify"|"off"; ring 20
    text  = { auto_open = "off" },                 -- opt-in manual output float
    image = { auto_open = "off" },                 -- opt-in manual figure float (zoom stays ji)
  },
  panel = {                  -- OPT-IN split side panel/side pane OR floating panel
    enabled = false,         -- master opt-in gate; selecting "split" requires true
    kind = "split",          -- "split" (docked side pane/split) | "float" (floating panel)
    position = "right",      -- "right"|"left"|"top"|"bottom" (kind = "split")
    size = 60,               -- columns (left/right) or rows (top/bottom); clamped
    auto_open = "never",     -- "never"|"on-error"|"on-run"; auto-open never focuses
    focus = false,           -- explicit open focuses only when true
    figures = "thumbnails",  -- "thumbnails"|"paths"|"none"
    wrap = true,
    border = "rounded",      -- kind = "float" layout
    width = 80, max_width_pct = 90, max_height = 20, max_height_pct = 50,
  },
  artifacts = { enabled = true, dir = nil, keep_history = false },  -- nil = stdpath("data")
  stale_on_edit = true,
},
execution = {
  transport = "auto",             -- "auto"|"molten"|"none"; replaces skip_molten
  cell_timeout_ms = 30000, on_timeout = "continue",  -- "continue"|"interrupt"
  abort_run_all_on_repeat = true, auto_init = true, ready_hook = "pandas_width",
  poll_interval_ms = 100,
},
ui = {
  cell_header = {
    bold = true,
    -- value: nil (colorscheme default) | "#RRGGBB" | { fg, bg, bold, italic, underline }
    --        | { link = "HighlightGroup" }
    colors = {
      idle        = nil,  -- default link Comment, fallback legacy #FF0000/#2222DD
      queued      = nil,  -- default link DiagnosticInfo
      running     = nil,  -- default link DiagnosticInfo
      success     = nil,  -- default link DiagnosticOk, fallback legacy #00AA00/#121704
      error       = nil,  -- default link DiagnosticError, fallback legacy #FF0000/#2222DD
      timeout     = nil,  -- default link DiagnosticWarn
      interrupted = nil,  -- default link DiagnosticWarn
      stale       = nil,  -- default link Comment
      partial     = nil,  -- default link DiagnosticWarn
    },
  },
},
```

`output.surfaces` is the single per-kind selection; defaults stay text `inline`, error `float`,
image `inline` (reserved blocks). `output.float.enabled` gates generic text/image float surfaces
(default true because error float is the decided default surface; selecting `"float"` for
text/image is the opt-in). Split side panel/side pane and floating panel are opt-in config
(`output.panel.enabled = false` default; `kind = "split"|"float"`); any `surfaces.* = "split"`
while disabled warns once and falls back to the kind default. A pure resolver maps `(kind,
normalized config, transport, headless, capability, renderer availability)` to
`{configured, resolved, reason}`; renderers consume only the resolved surface. `output.inline.mode`
accepts `"reserve"` as the figure inline sub-mode alias for the default reserved-block behavior
(`"placeholder"`/`"none"` alternatives). `max_text_lines` maps onto `molten_virt_text_max_lines`
(500 today) and stays 500 because Python/output text remains inline and 500 was tuned for
DataFrame heads/tracebacks; error text in the float is not capped by pyworks (subject to
Molten-era extraction limits; `located`/`truncated` reported). The schema snippet is
additive/partial — existing sections (`python`, `packages`, `cache`, `notifications`, `molten`,
`notebooks`, `keymaps`, `cell_marker`, `skip_keymaps`, `skip_jupytext`) remain; all new keys ride
merged config and validation.

### 4.2 Legacy migration

| Legacy option                                         | Handling                                                                                                                   |
| ----------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `image_backend = "kitty"`                             | Read into `image.backend`, with a one-time deprecation notice                                                              |
| `skip_image`, `skip_molten`                           | Aliases of `image.enabled = false` and `execution.transport = "none"`                                                      |
| `molten.virt_text_max_lines`                          | Alias of `output.inline.max_text_lines` for one release                                                                    |
| `PyworksCellNumberUnrun`, `PyworksCellNumberExecuted` | Kept as attribute copies of `PyworksCellHeaderIdle`/`PyworksCellHeaderOk`; users can set `ui.cell_header.colors.*` instead |
| `auto_detect` (dead, `init.lua:69`)                   | Removed from defaults and docs (decision Q11)                                                                              |
| `vim.g.molten_*` set by the user                      | Still wins: pyworks keeps defaults-only assignment before kernel init                                                      |
| Prior-draft keys (unshipped)                          | `output.inline.text` → `output.surfaces.text`; `output.inline.mode` = `"reserve"` → `output.inline.mode` (inline figure sub-mode); `output.error_float.*` → `output.float.*` / `output.float.error.*`; `output.surfaces.image` (not `figures`). No runtime aliases (draft never shipped); docs/tests use only new names |

### 4.3 Merged-config plumbing (closes F10)

`setup()` passes **raw** `opts` to `dependencies.setup`, `configure_dependencies` and
`configure_image` (`lua/pyworks/init.lua:371`, `:375-377`, `:321`) and reads `opts.skip_keymaps`
directly (`:380`), while every other module gets the merged config. `image_backend` and the
`skip_*` flags are documented (`doc/pyworks.txt:323-330`) but absent from `default_config` and
`validate_config`. The new schema is validated, merged, and the **merged** config is the only thing
any module sees. Validation rules follow the existing warn-and-fallback contract
(`init.lua:141-250`, `:340-347`): enum keys (`output.surfaces.text`, `output.surfaces.error`,
`output.surfaces.image`, `output.inline.mode`, `output.float.focus`, `output.float.error.mode`,
`output.panel.kind`, `output.panel.position`, `output.panel.auto_open`, `output.panel.figures`,
`image.backend`, `execution.on_timeout`) must be in their sets, with invalid values warning and
normalizing to defaults; `output.inline.max_text_lines` integer ≥ 2; figure geometry positive with
percentages 1–100; booleans for `output.float.enabled/auto_close/wrap/history` and
`output.panel.enabled/focus/wrap`; positive sizes for float/panel geometry; cross-field rules:
`surfaces.text` non-`inline` warns and falls back to `inline` under the Molten transport,
`surfaces.* = "split"` requires `output.panel.enabled = true` else warn + kind-default fallback,
`surfaces.* = "float"` for text/image requires `output.float.enabled = true` else warn + fallback,
`panel.enabled=true` while the renderer is unavailable reports effective unavailable via the
resolver; `ui.cell_header.colors.<state>` accepts a 6-digit hex string, an attr table (`fg`/`bg`
hex, booleans `bold`/`italic`/`underline`) or `{ link = "Group" }` (group charset `^[%w_@%.]+$`,
no mixed link+attrs), warns on unknown state keys and falls back to nil/default on invalid values.
Invalid values and aliases are normalized before any consumer sees merged config (F10 regression
test in `init_spec`); shape/enum validation runs pre-merge, availability fallback is computed
post-merge by the resolver without mutating requested config.

### 4.4 Molten option semantics (invariant preserved)

- Before Molten's first initialization: defaults-only assignment (`set_default_molten_opt`,
  `lua/pyworks/init.lua:258-262`), so a user's `vim.g.molten_*` always wins.
- After initialization: never assign `vim.g.molten_*`; call `vim.fn.MoltenUpdateOption(name,
value)` instead (inside `pcall`, and only once Molten is initialized, because the call itself
  initializes Molten).
- Surface selection (`output.surfaces.*`, `output.panel.enabled`, `output.float.enabled`) is
  config-only and never mutates Molten globals; switching surfaces does not require restarting
  Molten, and no runtime surface-switch command/keymap exists (Model A precedent).
- pyworks stops defaulting `molten_virt_lines_off_by_1` (placement no longer depends on it) and,
  once the error/output float ships, defaults `molten_auto_open_output` to `false` (decision Q7)
  so Molten's non-focusable float cannot compete with pyworks' floats or panel; users can still
  override `vim.g.molten_auto_open_output`. Keep `molten_virt_text_output = true` for inline
  Python text (and the completion/error status-row contract); never auto-disable it. Non-inline
  `output.surfaces.text` values fall back with a warning in the Molten era; if a user's own
  `vim.g.molten_virt_text_output = false` is present, no-stomp preserves it and diagnostics/JSON
  report the effective surface unavailable. Error tracebacks are Molten-rendered inline and
  cannot be suppressed separately; `surfaces.error = "inline"` skips only the pyworks auto-float.

### 4.5 Documentation surfaces

Every slice keeps these in parity: the config, keymap and command sections of `doc/pyworks.txt`
(with `:helptags doc/` when topics change), `:PyworksHelp` (`lua/pyworks/init.lua:651`), `README.md`,
`CHANGELOG.md` `[Unreleased]`, and the matching `docs/internals` flow doc. Slice 6 also updates
`docs/internals/output.md` (new), stale anchors in `execution.md` / `startup.md` /
`docs/internals/README.md`, `docs/UX_MODEL_A_REFACTOR.md` (A1), `docs/HANDOFF_IMAGE_BUGS.md`
(D1–D4 result), `AGENTS.md` (module map + gotchas), `tests/integration_spec.lua` command list,
eval-ledger strike notes and `docs/LMS.md`. If the documented minimum (`≥ 0.10` in `AGENTS.md:9`,
`README.md:23`, `doc/pyworks.txt:34`) is raised to 0.12, update those in the same sweep; otherwise
flag the target-vs-minimum distinction explicitly (Q18).

## 5. Ordered slice plan

Every slice ships as its own commit(s) with red→green tests first and passes `stylua`, `selene`
and `./run_tests.sh`; container `unit` and `scenarios` stay green and `e2e` stays exactly 7/9.
Each slice adds a CHANGELOG `[Unreleased]` entry and updates the matching `docs/internals` flow doc.

### Slice 1 — the two handoff bugs (a thin vertical slice)

- **1a — Inspector.** `notebook/output_debug.lua` and `:PyworksOutputDebug`: for the current cell,
  the extmarks of both namespaces on the anchor rows; every image.nvim image object (`id`,
  `geometry`, `rendered_geometry`, flags); the computed expected top row; the tmux environment
  (`TMUX`, `TMUX_PANE`, `allow-passthrough`, `focus-events`, pane and window query). _Tests_: unit
  test of the pure report formatter. _Human_: run it in the Ghostty → tmux → toolbox session to
  classify D1–D4 and record the result in `docs/HANDOFF_IMAGE_BUGS.md`.
- **1b — Persistence across tmux windows.** The visibility policy (clear/render on focus, suspend
  and buffer-leave; polling fallback), the flipped image.nvim defaults, and the tmux pane/window
  capture at startup. _Files_: `dependencies.lua`, `init.lua`, `health.lua`. _Tests_: new
  `tests/visibility_spec.lua` with a stub `image` module and stubbed tmux commands — red: nothing
  is cleared on a window switch; green: cleared when the active window differs, re-rendered when it
  matches again, no timer when idle or not under tmux. `dependencies_spec` asserts the two new
  defaults.
- **1c — Overlap.** First cut of `core/output_model.lua` (identity extmarks, status from the status
  row, per-cell figure records; seed per-cell records with output `kind` and error-history
  fields ready for Slice 3 classification) plus `notebook/inline_figure.lua` and
  `notebook/presentation.lua` (reserved block, re-parented images, caption, end-of-buffer case,
  multi-figure), triggered from the existing completion callback until Slice 3 replaces it with
  events. _Tests_: `tests/output_model_spec.lua` and `tests/inline_figure_spec.lua` with a stub
  image.nvim that records `render` calls — red: images keep `with_virtual_padding` and no filler
  exists; green: filler rows equal H + 1, the image top row matches the §2.1 formula for
  mid-buffer, end-of-buffer and two-figure cells, the block follows edits, and `max_figures` hides
  the surplus. _Verification_: the human checklist below. **Neovim 0.12 is the target; the 0.12.6
  probe facts are authoritative — no 0.10 re-probe.** (Probes were done on 0.12.6.)

### Slice 2 — Config and capability

`image/capability.lua`, `image/backend.lua`, the §4 schema, validation
(`output.surfaces.text/error/image`, `output.inline.mode/max_text_lines`,
`output.float.*` incl. per-kind error/text/image options, `output.panel.enabled=false, kind,
position, size, auto_open, focus, figures`, `ui.cell_header.*`, legacy `PyworksCellNumber*`
aliases), the pure surface resolver + fallback table, merged-config plumbing, legacy migration,
honest messages, `:PyworksCapabilities`, and the health/diagnostics section (including an async
matplotlib-in-project-venv probe). _Tests_: `init_spec` (new keys, invalid values fall back with
warnings mentioning dotted keys, `"split"` while panel disabled and `"float"` for text/image while
float disabled warn+fallback, non-inline text fallback under Molten, F10 regression asserting
that `dependencies.setup`/`configure_dependencies`/`configure_image`/keymap setup receive merged
config, `molten_auto_open_output` no-stomp still holds); new `output_surface_spec` table tests for
the `(kind, requested, transport, capability, headless, panel_enabled, panel_available)` matrix;
`capabilities_spec` (decision table for kitty, Ghostty, WezTerm, iTerm2, tmux, zellij and unknown
terminals, with env stubs); `health_spec` / `diagnostics_spec` (the same verdict on all three
surfaces); `ui_spec` highlight config tests (hex/link/attrs, defaults, legacy groups preserved,
`ColorScheme` re-apply; restore `vim.o.background`).

### Slice 3 — Transport extraction, model, events

`core/transport.lua`, `core/transport/molten.lua`, `core/events.lua`; the polling engine leaves
`keymaps.lua`; run-all is driven by the model; `:PyworksRunAll` and `:PyworksStop`; F4 fixed by
construction with its own regression test; stale-on-edit; timeout, interrupt and abort UX;
`<leader>jd` for cell 0; ready-hook serialization. The `Out[N]: ✓ Done` text and the exact
namespace `"molten-extmarks"` remain the adapter's contract, and the container e2e is the
tripwire. The adapter parses the full status-row grammar, treats `✗ Failed` as a **terminal error**
(so failed cells no longer wait 30 s), extracts error output `{kind="error"}` (last
`[Error]`/`Traceback:` chunk, capped with `located`/`truncated` flags) and text output
`{kind="text"}`, and reports a row-bounded observation snapshot to the model. `ui.number_cells`
maps model status → `PyworksCellHeader<State>` groups with configurable colors (§2.8) and labels
raw cells as `raw`. _Tests_: the polling tests in `keymaps_spec` move to a transport spec with
their intent unchanged, plus: all six status-row shapes incl. `✗ Failed` terminal completion,
error extraction (located / unlocated / truncated / char-truncated / stdout literal `[Error]`
uses last boundary), completion after a kernel restart (`Out[1]` following `Out[12]`), a
row-bounded query (spy on `nvim_buf_get_extmarks` arguments), a failed dispatch leaves `idle` and
emits `dispatch_failed`, a second run-all press aborts, event payload snapshots, and
status→highlight-group mapping.

### Slice 4 — Error/output float, figure actions

`notebook/output_float.lua` (new shared float for error/text/figure kinds with per-kind
`output.float` options), `notebook/figure_zoom.lua`, `ui.create_floating_window` options
extension (`enter`/`focusable`/`wrap`/pct/border; defaults preserve `:PyworksHelp`/installed
packages), `core/artifacts.lua`, `commands/output.lua`, `:PyworksOutput` command controls, the new
keymaps (`jo`/`jO`/`jY`; `ji`/`jI`/`jy`/`jw`/`jD`/`jx`), float lifecycle and keys. Surface
routing: `presentation.lua` resolves `output.surfaces.*`; `surfaces.error = "float"` default
auto-opens non-focused; `"inline"`/`"none"`/`"notify"` skip auto-float while manual `<leader>jo`
still opens captured content; text/image `"float"` options are schema-accepted but under Molten
text warns+falls back to inline (manual output float still works); figures float opt-in manual.
_Tests_: float buffer options (`nofile`/`wipe`/`swapfile=false`/`modifiable=false`/
`filetype=pyworks_output`), auto-open on error with `enter=false` (current window/buffer unchanged;
`focus="manual"` never auto-enters; explicit open focuses), content from model error record,
`q`/`<Esc>`/owner-switch/`BufDelete`+`BufWipeout` close + cursor restore, `y` register copy, `w`
wrap toggle, `n`/`p` history, `<CR>` jump to cell, dedupe on same error, `notify`/`none` modes,
truncated/unlocated footer, headless suppression, zoom close restores cursor, artifact naming,
manifest written atomically, routing matrix (no double render; non-inline text fallback).

### Slice 4b — Opt-in split panel / side pane (and floating panel)

Implement `notebook/output_panel.lua` as the opt-in panel surface
(`output.panel.enabled = false` default; `kind = "split"` side pane/split with
`position = "right"|"left"|"top"|"bottom"` + clamped `size`, or `kind = "float"` floating panel):
read-only `pyworks_output` scratch buffer/window (`buftype=nofile`, `bufhidden=wipe`,
`swapfile=false`, `modifiable=false`, `b:pyworks_output_kind="panel"`,
`b:pyworks_output_owner=owner_bufnr`), one per notebook buffer, non-entering auto-open (`auto_open`
`never` default), owner capture, manual toggle/focus/close/restore, per-cell sections in stable
cell-id order with text/errors and artifact figure thumbnails/paths (stubs for kinds routed
elsewhere, no body duplication, no Molten image re-parenting), local keys (`q`/`<Esc>`, `<CR>`,
`y`, `w`, `I`, `i`), debounced deduped rebuilds preserving scroll/cursor, cleanup on owner
`BufDelete`/`BufWipeout`/`WinClosed`/reload/deinit, `VimResized` re-clamp and split
open/close/reflow re-render of inline geometry, `:PyworksPanel [open|toggle|close|focus]`
(disabled hint when off), config-gated `keymaps.output_panel_toggle` bound as `<leader>jP` only
when enabled, A1 split exemption. _Tests_: default-disabled creates no window/buffer/augroup/
timers and no `jP` binding; enabled registers command/keymap and opens split or floating panel
with expected options; auto-open leaves `nvim_get_current_buf()`/window unchanged and run-all
unaffected; buffer/window options and no notebook keymaps attach; content order/sections/stubs/
figure modes/degraded placeholder; `<CR>` jump uses captured owner bufnr/win + live cell model;
`y`/`w`/`I`/`i` actions; close/cursor restore/reload/wipe/owner-window cleanup; split reflow
updates inline geometry; `:PyworksPanel` disabled hint; `tests/keymaps_spec.lua:1183-1227` tails
list extended; `tests/integration_spec.lua:34-57` updated for new commands incl. existing
`PyworksReloadNotebook` omission; performance (coalescing, no timer when closed).

### Slice 5 — Agent surface and performance

`api.lua`, `:PyworksOutputs json`, `--wait`, the manifest after each run (including
`presentation` resolved surfaces/opt-in flags/fallbacks + error outputs), the performance budget
test, F35. _Tests_: an API round trip against a stub transport (the same tests later qualify the
Option 2 adapter), a JSON schema snapshot with `presentation` (default and panel-enabled/fallback
variants) + error output example, error event payload snapshots, headless run-all that exits
non-zero on a failing cell (container) and opens no float/panel.

### Slice 6 — Docs reconciliation

`doc/pyworks.txt` (config, keymaps, commands, tmux troubleshooting), `README.md` (including the
ImageMagick prerequisite), `:PyworksHelp`, a new `docs/internals/output.md`, corrected anchors in
`execution.md` / `startup.md` / `README.md` / `docs/internals/README.md`, `docs/UX_MODEL_A_REFACTOR.md`
(A1 chrome-split exemption), `docs/HANDOFF_IMAGE_BUGS.md` (D1–D4 result), `AGENTS.md` (module map
and gotchas: status-row grammar incl. `✗ Failed`, `virt_lines` stacking order, image
re-parenting (inline only), float/panel buffer lifecycle, surface opt-in gating), panel/opt-in
config + `:PyworksPanel` + `<leader>jP` docs in `doc/pyworks.txt`/`README.md`/`:PyworksHelp`, the
`tests/integration_spec.lua` command list, eval-ledger strike notes and `docs/LMS.md`. Flag/raise
the `≥ 0.10` version claims per Q18.

### Verification plan

| What                                                          | How                                                                                                        |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| State machine, geometry math, events, JSON, config, surfaces  | Unit specs with stubbed Molten and image.nvim (headless); pure surface-resolver matrix + fallback/reason tests |
| Error/output float, split panel, header colors, extraction    | Unit specs with stubbed transport/events/model (headless; floats/panels are real `nvim_open_win`/split scratch buffers); gating/no-double-draw/non-entering/current-buffer/cleanup tests |
| Polling contract                                              | Container `e2e` stays exactly 7/9                                                                          |
| Filler rows, stacking order, anchoring, split reflow          | Dev-only pty harness on target Neovim 0.12 (`screenpos` / `screenstring` assertions); not a CI gate        |
| Pixel placement, tmux hide/show, real float/panel feel       | **Human checklist** — no automation is possible                                                            |

Human checklist, on the Ghostty → tmux → toolbox chain and once in a direct Ghostty run: a figure
in a mid-buffer cell; a figure in the last cell; two figures in one cell; twelve figures in one
cell; a long DataFrame followed by a figure; a folded cell with a figure; edits above and below a
figure cell; window resize; switching tmux windows and back with `focus-events` on and off;
switching panes inside one tmux window; opening the snacks dashboard (or another buffer) over a
buffer with figures; nvim in a lower pane; `:checkhealth` agreeing with what is on screen; iTerm2 or a no-backend SSH
session showing the placeholder with working yank, save and open-external; an exception cell opens
the error float non-focused, `q`/`<Esc>` returns to the notebook cursor, `y` copies the traceback,
notify/off modes work; a >500-line traceback shows the truncation footer; inline Python text
stays inline; changing `ui.cell_header.colors` updates the header (red/green) and invalid values
fall back; with `window_overlap_clear_enabled` on, a figure behind a transient error float clears
then re-renders on close; default config has no panel/side-pane window and no `<leader>jP`
binding; enabling `output.panel.enabled=true, kind="split"` shows a right side pane opened
non-entering during run-all (no abort, no current-window change), `<CR>` jumps, `y` copies, `w`
saves, `I` opens, `i` zooms, `q`/`<Esc>` restores the notebook cursor, and resize reflows inline
figure geometry; enabling `output.panel.enabled=true, kind="float"` shows a floating panel;
`surfaces.image="split"` removes the inline reserved block, `surfaces.error="split"` removes
auto error float but manual `<leader>jo` still works, `surfaces.text="float"` warns/falls back
under Molten, `surfaces.error="inline"` opens no auto float, and `surfaces.image="none"` still
yields working yank/save/open.

## 6. Risks, invariants, open questions

### Risks

| Risk                                                                                                                                                                                       | Mitigation                                                                                                                                                                                                                                                                           |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Re-parenting couples to image.nvim's `Image` fields and Molten's `virt-<path>` ids                                                                                                         | Isolated in `inline_figure.lua` and the adapter; capability check with fallback to stock Molten rendering plus a warning                                                                                                                                                             |
| Placement cannot be asserted headless                                                                                                                                                      | The geometry function is pure and unit-tested; pty harness; human checklist                                                                                                                                                                                                          |
| Artifact discovery depends on image.nvim in the Molten era                                                                                                                                 | Stated in the JSON (`path = nil` plus a reason); removed by Option 2                                                                                                                                                                                                                 |
| ImageMagick is an undocumented requirement of image.nvim's default processor                                                                                                               | Capability reports it with the fix; README gains a prerequisite line                                                                                                                                                                                                                 |
| Error float auto-open/focus steals the current window and breaks current-buffer inference (run-all abort, `get_current_cell_number`, `number_cells`)                                       | Auto-open opens non-entering (`focus = "manual"`, `nvim_open_win(buf, false, ...)`); manual open focuses; every action uses the captured notebook `bufnr`/`winid`; regression test that auto-open leaves `nvim_get_current_buf() == bufnr`                                           |
| Error text extraction in the Molten era is capped/best-effort; ambiguous `[Error]` boundaries; Molten also renders tracebacks inline so error text may appear both inline and in the float | Explicit `located`/`truncated`/`missing_lines` in model/JSON + truncation footer; locate last `[Error]`+`Traceback:` boundary; do not promise untruncated error text before the transport swap; document duplicate inline rendering (cannot suppress only the error chunk in Molten) |
| Molten's own output float competes with the pyworks error float                                                                                                                            | Default `molten_auto_open_output = false` once the error float ships (Q7); keep user `vim.g.molten_*` override                                                                                                                                                                       |
| Inline text-mode configurability is limited under the Molten transport                                                                                                                     | Accept schema values for Option 2, but warn and fall back to `"inline"` in the Molten era (Q14/Q16); keep `molten_virt_text_output = true` for the completion contract                                                                                                               |
| Flipping `window_overlap_clear_enabled = true` makes the error float mask image pixels under it                                                                                            | Expected transient behavior (figure re-renders on close/move); do not add float filetype to `window_overlap_clear_ft_ignore`; document and verify in a real UI                                                                                                                       |
| Colorscheme/background change leaves configurable header groups stale                                                                                                                      | `ColorScheme` (and `OptionSet background`) re-applies resolved groups; legacy hex fallback; no per-cell highlight resolution                                                                                                                                                         |
| Auto-opened split panel/focus steals the current window and breaks current-buffer inference (run-all abort `keymaps.lua:587-590`, `ui.lua:75-78,:83`, `cell_engine.lua:269-316`)          | Non-entering split creation (`nvim_open_win(buf, false, { split = ..., win = owner_win })` or saved/restored window) for auto-open; manual `:PyworksPanel`/`<leader>jP` focuses; owner `bufnr`/`winid` captured; explicit notebook `bufnr` on every action; regression test current buf/win unchanged |
| Double-display across inline/float/panel (panel thumbnails + inline figures, error inline + float/panel, manual `jo` + inline text)                                                      | One primary auto surface per kind from resolved `output.surfaces`; panel `auto_open="never"` default manual mirror; manual viewers explicit; panel figure thumbnails read artifacts (never re-parent Molten objects); routing tests; document unavoidable Molten inline error duplicate |
| Split panel/side pane violates Model A single-buffer or leaks stale buffers/windows/augroups/timers                                                                                         | Read-only `pyworks_output` scratch buffer (`modifiable=false`), no cell-structure logic, explicit A1 chrome-split exemption, off by default, owner `bufnr`/`winid` capture, cleanup on `BufDelete`/`BufWipeout`/`WinClosed`/reload/deinit, no idle timers, tests |
| Split open/close/resize reflows notebook width leaving stale inline figure geometry                                                                                                        | Recompute placement from live `screenpos` on `WinResized`/`WinClosed`/layout triggers (no cached coordinates); clamp split size leaving room for notebook; pty/human checklist                                                                                          |
| Surface config contradictions (`output.surfaces` vs `output.inline.mode` vs `panel.enabled` vs `float.enabled`) and opt-in gate footguns (`split` while disabled)                          | Single pure resolver with documented precedence + warn/fallback normalization before merged config; `configured`/`resolved`/`reason` in JSON/capabilities; matrix tests; defaults preserve text inline/error float/image inline |
| Conditional `:PyworksPanel`/`<leader>jP` and command-list drift (`PyworksReloadNotebook` omission)                                                                                        | Register `:PyworksPanel` unconditionally with disabled hint; bind `panel_toggle` only when panel enabled; tests for both configs; update `tests/integration_spec.lua` and fix existing omission in the same slice                                                |
| Polling changes could disturb the e2e baseline                                                                                                                                             | The adapter keeps the contract; container `e2e` is a gate on every slice                                                                                                                                                                                                             |

### Invariants carried forward

The `Out[N]: ✓ Done` / `✗ Failed` status text and the exact namespace `"molten-extmarks"` remain the
Molten adapter's contract (AGENTS.md; the e2e tripwire); `✗ Failed` is terminal error completion,
not a timeout. Never mutate `vim.g.molten_*` after Molten initialized its options. Never hardcode
`# %%`; cell structure comes from `core/cell_model.lua`. Any `:edit` of a notebook goes through
`core/recursion_guard`. Public APIs start with `vim.validate`; every autocmd and command has
`desc`; library notifications go through `core.notifications`; new probes are async. Presentation
and renders subscribe to the model, never to a transport. One primary auto surface per kind from
the resolved `output.surfaces`; renderers consume only resolved surfaces and never inspect raw
config; auto-opened floats and split panels never change the current buffer/window (captured
`owner_bufnr`/`owner_win`, explicit notebook `bufnr` on actions); model/state cleanup handles
`BufDelete`, `BufWipeout`, owner window close (`WinClosed`), reload/deinit and deletes per-owner
augroups; no timers idle or when closed; panel/split are off by default (`output.panel.enabled =
false`) and never auto-open by default; surface switching is config-only. Header colors are global
highlights resolved only in `ui.setup_cell_highlights()` (never per cell in `number_cells`),
validated/merged config only. The Model A doctrine in `docs/UX_MODEL_A_REFACTOR.md` holds, except
amendment A1 (including the read-only chrome-split exemption).

### Decisions (recommended defaults adopted where unanswered)

| #   | Question / disposition                                                                                                         | Recommended / decided                                                                                                                                                                                                                                          |
| --- | ------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Q1  | First-pass surface defaults per output kind?                                                                                   | **Decided (user):** defaults unchanged — images `inline` reserved blocks (placeholder fallback), Python/output text `inline`, errors `float`; inline is an explicit configurable option (`output.surfaces.{text,error,image} = inline|float|split|none`, with `placeholder`/`notify` as applicable). Split side panel/side pane and generic floating surfaces are opt-in config; error float default preserved. |
| Q2  | Error-float behavior: auto-open, focus, close, history?                                                                        | Closed surfaces use shared `output.float`; default error: `auto_open="on-error"`; auto-open **never enters** (`focus = "manual"`, visible non-focused); manual open focuses; `q`/`<Esc>`/owner-switch/`WinLeave` close + restore origin; `y`/`w`/`n`/`p`/`<CR>` keys; history ring 20; dedupe per `cell_id:exec_id:hash`; `mode="notify"`/`"off"`; `surfaces.error="inline"` skips pyworks auto-float; text/image floats opt-in/manual (`auto_open="off"` default) |
| Q3  | Keymap defaults in §2.3 (`jo` output/error float, `jO` error history, `jY` copy traceback, `ji`, `jI`, `jy`, `jw`, `jD`, `jx`, optional panel `jP`) | As proposed; `jo`/`jO` retargeted from old draft's panel controls; `panel_toggle` config-gated default false bound as `<leader>jP` only when `output.panel.enabled = true`; surface switching config-only; prefix-free tails test extended (`tests/keymaps_spec.lua:1183-1227`, also note missing existing `j]`/`j[`/`pi`/`ps`) |
| Q4  | A second `<leader>jR` press aborts the run instead of being refused?                                                           | Yes                                                                                                                                                                                                                                                            |
| Q5  | Artifact location: XDG data dir or inside the project?                                                                         | XDG data dir; project-local as an option                                                                                                                                                                                                                       |
| Q6  | Lower the inline text cap (500) now that text stays inline?                                                                    | Keep 500 as inline default; non-inline text falls back in Molten era; opt-in panel/float can show captured/best-effort snapshot; review cap when Option 2 structured outputs land                                                                              |
| Q7  | Default `molten_auto_open_output` to `false` once the error float ships?                                                       | Yes — default false once pyworks output surfaces ship; avoids competing non-focusable Molten float regardless of configured surface; user override still wins (no-stomp)                                                                                          |
| Q8  | Transport interface in §3.3 — approve the shape?                                                                               | As proposed **plus** `observe()` reporting error/text outputs (Q14); surface-independent (no surface fields in transport)                                                                                                                                      |
| Q9  | Model A amendment A1 (read-only output surfaces)?                                                                              | Adopt revised A1: read-only error/output/zoom floats **plus explicit opt-in config-gated read-only split side panel/side pane** (default off; separate `pyworks_output` scratch buffer, never edits source, no cell-structure logic); auto-open never current buffer/window; captures notebook `bufnr`; A1 chrome-split exemption; S12 remains cancelled |
| Q10 | Offer image.nvim's `sixel` backend for iTerm2 and similar terminals?                                                           | Probe first; then `image.backend = "sixel"`                                                                                                                                                                                                                    |
| Q11 | Remove the dead `auto_detect`; rename `image_backend` to `image.backend`?                                                      | Yes                                                                                                                                                                                                                                                            |
| Q12 | Keep the pandas-width ready hook (serialized) or drop it?                                                                      | Keep, serialized                                                                                                                                                                                                                                               |
| Q13 | Panel fate: defer/drop from first pass vs opt-in config?                                                                       | **Decided (user):** split panel/side pane is supported as an **opt-in config surface** (`output.panel = { enabled=false, kind="split"|"float", position="right", size=60, auto_open="never", focus=false, figures="thumbnails", wrap=true }`), implemented in Slice 4b; `:PyworksPanel` registered with disabled hint; `<leader>jP` bound only when enabled; selecting `"split"` while disabled warns+falls back; default layout unchanged |
| Q14 | Error-text data flow: how do transport/model expose error text, cap and avoid duplicate inline errors?                         | Model/JSON/events get `kind="error"` with `located`/`truncated`/`missing_lines`; adapter extracts last `[Error]`/`Traceback:` chunk; accept duplicate inline rendering in Molten era for `"float"`/`"split"` errors (cannot suppress only error chunk; `"inline"` skips pyworks auto-float); separate error cap from inline cap |
| Q15 | Manifest/JSON schema represent surfaces/modes/header colors?                                                                   | Yes: `presentation` includes per-kind `configured`/`resolved`/`reason` surfaces, inline/float/panel options, headless/fallbacks, resolved `cell_header` colors; error output entries; additive `pyworks.outputs/1` fields or bump `/2`; snapshot tests for default and opt-in/fallback variants |
| Q16 | Inline text ownership under Option 2?                                                                                          | First pass keep Molten inline text (`molten_virt_text_output = true`) + best-effort model snapshot; Option 2 adapter renders from model honoring configured surfaces (inline/float/panel) without rewriting surfaces; non-inline text surfaces warn+fallback in Molten era; inline is a configurable option, not hardwired |
| Q17 | Header color config shape and state mapping?                                                                                   | `ui.cell_header = { bold, colors.<state> }` with hex/attr/`{link}` values; default links `Diagnostic*`/`Comment` then legacy hex fallback; legacy `PyworksCellNumber*` aliases; `ColorScheme` refresh; global only; validation warn+fallback                                                                                   |
| Q18 | Does targeting Neovim 0.12 raise the documented plugin minimum?                                                                | Target 0.12; 0.12.6 probes authoritative and no 0.10 re-probe. If raising the documented `≥ 0.10` minimum, update `AGENTS.md:9`, `README.md:23`, `doc/pyworks.txt:34` plus the dead 0.10 LSP fallback branch; otherwise flag the target-vs-minimum distinction |
| Q19 | Surface schema & opt-in semantics: how are inline/float/split selected per kind?                                               | **Recommended (adopted):** `output.surfaces = { text="inline", error="float", image="inline" }`; values `inline|float|split|none` (+`placeholder` image, `notify` error); inline is a first-class option; defaults unchanged; text/image float and all split are opt-in (`surfaces.*="float"` explicit + `float.enabled=true`; `surfaces.*="split"` requires `panel.enabled=true`); error float default preserved per Q1; `"split"` while disabled or renderer absent warns+falls back; headless suppresses float/panel |
| Q20 | Double-display/routing & Model A/current-buffer invariants across surfaces?                                                    | One primary auto surface per kind from resolved `output.surfaces`; panel default `auto_open="never"` is a manual mirror (no automatic double draw); `<leader>jo` float/zoom and panel toggles are explicit manual viewers; panel figure thumbnails read artifacts, never re-parent Molten image objects; Molten inline error duplicate remains documented; split/panel auto-open non-entering with captured owner `bufnr`/`winid`, never changes current buffer/window, reflows inline geometry on resize; A1 chrome-split exemption; cleanup on owner close/reload/deinit/`BufDelete`/`BufWipeout` |
| Q21 | Panel command/keymap gating & docs/test parity?                                                                                | `:PyworksPanel [open|toggle|close|focus]` registered unconditionally with `desc` and disabled hint when `panel.enabled=false`; `keymaps.output_panel_toggle` default false bound as `<leader>jP` only when panel enabled; update `tests/integration_spec.lua:34-57` (fix existing 22→23 omission of `PyworksReloadNotebook`, add all new commands) with disabled/enabled tests; extend `tests/keymaps_spec.lua` tails; update `:PyworksHelp`, `doc/pyworks.txt`, README, CHANGELOG |

### Known limits and stale material

- **Verification limit.** No CI job can see a pixel; placement and tmux visibility end in the human
  checklist.
- **The eval ledger is stale relative to this tree.** `commands/create.lua` is guarded here
  (`lua/pyworks/commands/create.lua:234-252`) although the ledger and AGENTS.md still list F1 as
  open. F16 (`BufDelete`-only cleanup, `lua/pyworks/ui.lua:39`) is still open, and the output model
  must handle `BufWipeout` from day one.
- **Command list drift.** `tests/integration_spec.lua:34-57` asserts 22 commands and omits
  `PyworksReloadNotebook` (23 exist).
- **Stale anchors in the flow docs.** `docs/internals/execution.md` still describes a cached
  namespace scalar (removed in v0.4.1, see `lua/pyworks/keymaps.lua:111-114`) and cites pre-sweep
  line numbers (`init.lua:144-156`); `startup.md` cites `init.lua:199` for `setup()` (now `:325`).
- **Undocumented dependency.** Neither README nor `doc/` mentions ImageMagick, which image.nvim's
  default processor requires.
- **Molten-era error/text limits.** Error output is extracted best-effort from Molten's rendered
  `virt_lines` (`[Error]`/`Traceback:` last chunk) and is capped at `max_text_lines - 1` body
  lines with `󰁅 N More Lines ` sentinels; Molten also renders tracebacks inline so an error may
  appear both inline and in the float in the first pass; stdout vs stderr vs execute_result is
  flattened (`kind="text"`). When in doubt the model keeps the body and sets `located=false` /
  `truncated=true` rather than guessing. Full fidelity arrives with Option 2 iopub outputs.
- **Neovim target vs documented minimum.** Proposal and probes target Neovim 0.12; the repo docs
  still claim `≥ 0.10` (`AGENTS.md:9`, `README.md:23`, `doc/pyworks.txt:34`) and CI has no 0.10
  job (only stable/nightly). Decide Q18 before Slice 6 touches the version statements.
- **Panel opt-in surface.** Long inline stdout remains capped at 500 lines and non-scrollable
  when `surfaces.text = "inline"` (default); the opt-in split side panel/side pane
  (`output.panel.enabled=false` default, `kind="split"|"float"`, `auto_open="never"`,
  `figures="thumbnails"|"paths"|"none"`) renders captured best-effort text/errors and artifact
  figure thumbnails/paths from the model, updating only while open/visible; when disabled,
  `<leader>jo` float remains the captured current-cell viewer and JSON/manifest carry the model
  snapshot. Panel is read-only Model A A1 chrome, not an editing surface. Molten-era non-inline
  `surfaces.text` values warn+fall back to `"inline"`; `surfaces.error="inline"` means Molten
  inline only (no pyworks auto-float; duplicate inline traceback still occurs in `"float"`/`"split"`
  modes).

## 7. Anchor appendix

Verified in `ws/graph-proposal` @ `59dde67`. Trust function names over line numbers if the tree
moves.

### Repo

| Anchor                                                                                                              | What                                                                                                                                                                                                             |
| ------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `lua/pyworks/init.lua:25`, `:60-67`, `:69`, `:141-250`                                                              | `default_config` (no `image`/`output`/`execution`); `virt_text_max_lines = 500`; dead `auto_detect`; `validate_config` (no image or `skip_*` keys)                                                               |
| `lua/pyworks/init.lua:258-262`, `:265-322`                                                                          | `set_default_molten_opt`; `configure_dependencies` — 14 globals `:271-287`, ready hook `:292-307`, `configure_image(opts)` `:321`                                                                                |
| `lua/pyworks/init.lua:325-484`, `:651`, `:699`                                                                      | `setup()` — raw opts to dependencies `:371`, `:375-377`, `skip_keymaps` `:380`, `PyworksRunCell` `:472-474`; `PyworksHelp`; `get_config`                                                                         |
| `lua/pyworks/dependencies.lua:10-53`, `:115-200`                                                                    | `detect_image_backend` — iTerm2 unsupported `:36-38`, tmux `:46-49`; `configure_image`, setup table `:165-186` — `window_overlap_clear_enabled = false` `:182`, `tmux_show_only_in_active_window = false` `:185` |
| `lua/pyworks/dependencies.lua:304`, `:333-337`, `:371`, `:410`                                                      | iTerm2 hint; "Missing dependencies … :Lazy sync"; `register_molten`; `check_health`                                                                                                                              |
| `lua/pyworks/keymaps.lua:24-26`, `:128-138`, `:187-193`, `:199-235`                                                 | poll constants; `get_molten_namespace` (exact `"molten-extmarks"`); `extract_completed_output_num`; `get_highest_completed_output` (whole-namespace scan)                                                        |
| `lua/pyworks/keymaps.lua:241-320`, `:512-648`                                                                       | `wait_for_cell_completion`; run-all — unconditional success `:574`, buffer-switch abort `:587-590`, mark before dispatch `:609`                                                                                  |
| `lua/pyworks/keymaps.lua:717-729`                                                                                   | `<leader>jd` (refuses cell 0)                                                                                                                                                                                    |
| `lua/pyworks/ui.lua:31`, `:38-48`, `:51-78`                                                                         | `executed_cells`; `BufDelete`-only cleanup (F16); `mark_cell_executed` / `mark_cell_cleared` / `get_current_cell_number`                                                                                         |
| `lua/pyworks/ui.lua:82-108`, `:257-282`, `:393-450`                                                                 | `number_cells`; 150 ms debounce; `create_floating_window` (closes on `WinLeave`)                                                                                                                                 |
| `lua/pyworks/ui.lua:15-28`, `:241-246`                                                                              | hardcoded Kanagawa `PyworksCellNumberUnrun`/`Executed` hex colors; re-applied unconditionally on every `FileType python`; no `ColorScheme` autocmd; raw cells mislabeled `code` at `:97`                         |
| `lua/pyworks/init.lua:79-112`, `:141-250`, `:325-347`, `:492-551`, `:651-695`                                       | shipped keymap defaults (prefix-free check); `validate_config` warn/normalize pattern; `setup()` merge/guard; `:PyworksSetup` is env-only; `:PyworksHelp` table (duplicated keymap/command docs)                 |
| `tests/ui_spec.lua:24-48`, `:117-163`; `tests/init_spec.lua:206-262`, `:303-349`                                    | highlight-group color assertions (background not restored, F34); marker extmark tests; config validation patterns; no-stomp molten-default tests (must stay green when `molten_auto_open_output` default flips)  |
| `tests/keymaps_spec.lua:1183-1227`; `plugin/pyworks.lua:243`                                                        | prefix-free keymap tails list to extend; `PyworksReloadNotebook` command omitted from `integration_spec` list                                                                                                    |
| `docs/UX_MODEL_A_REFACTOR.md:15-20`; `docs/internals/execution.md:42`, `:96-112`; `docs/internals/startup.md:10,17` | Model A single-buffer doctrine #2; stale anchors/cached-namespace description/red-green doc; stale `setup()` line                                                                                                |
| `tests/keymaps_spec.lua:188-365`; `tests/dependencies_spec.lua:299-319`                                             | existing status-row/poll tests (currently no `✗ Failed` coverage); `configure_image` option assertions (`window_overlap_clear_enabled`/`tmux_show_only_in_active_window` false — change with Slice 1b)           |
| `lua/pyworks/keymaps.lua:34-56`, `:75-82`, `:386`, `:401`, `:513`, `:587-590`                                        | prefix-free keymap config schema/lhs resolution; `BufDelete`+`BufWipeout` cleanup pattern; current-buffer run-all abort and current-cell helpers — constraints for non-entering float/panel auto-open                              |
| `lua/pyworks/ui.lua:393-450`; `docs/UX_MODEL_A_REFACTOR.md:15-20`, `:206`                                           | `create_floating_window` always enters + closes on `WinLeave` (needs opts, existing callers keep defaults); Model A single-buffer doctrine + cancelled S12 scratch editor (A1 chrome-split exemption)                              |
| `tests/integration_spec.lua:34-57`; `tests/keymaps_spec.lua:1152-1227`; `plugin/pyworks.lua:243`                    | 22-entry expected command list (omits `PyworksReloadNotebook`, 23 exist); opt-in keymap remap/disable + prefix-free tails tests; panel/float command gating tests                                                                  |
| `lua/pyworks/init.lua:79-112`, `:321`, `:363-381`, `:492-551`, `:651-695`                                           | shipped keymap defaults (new tails `jo/jO/jY/ji/jI/jy/jw/jD/jx`, opt-in `jP`); raw-opts leaks (F10); env-only `:PyworksSetup`; `:PyworksHelp` duplicate keymap/command table to update                                                |
| `lua/pyworks/core/cell_engine.lua:64-77`, `:269-316`                                                                | `find_cell_boundaries`; `run_cell` — needs an initialized kernel `:274-281`, marks executed before dispatch `:289-290`                                                                                           |
| `lua/pyworks/core/cell_model.lua:72-130`, `:148-162`                                                                | `for_buffer` (memoized, read-only cells); `cell_at`                                                                                                                                                              |
| `lua/pyworks/core/detector.lua:299`, `:356`                                                                         | `get_kernel_for_language`; `auto_init_molten`                                                                                                                                                                    |
| `lua/pyworks/notebook/lsp.lua:28-37`                                                                                | `is_notebook_buf` (`.ipynb` only)                                                                                                                                                                                |
| `plugin/pyworks.lua:62-128`, `:158-239`                                                                             | `FileType python` setup (`ui.setup_buffer` `:96`); `reload_notebook_buffer`                                                                                                                                      |
| `lua/pyworks/health.lua:78-91`; `lua/pyworks/diagnostics.lua:71-86`                                                 | dependency section of `health.check`; image.nvim check in diagnostics                                                                                                                                            |
| `lua/pyworks/utils.lua:383`, `:392`                                                                                 | `is_plugin_installed` (lazy.nvim only); `check_python_import` (host python)                                                                                                                                      |
| `lua/pyworks/commands/create.lua:234-252`                                                                           | guarded notebook `:edit` (ledger still lists F1 open)                                                                                                                                                            |
| `tests/integration_spec.lua:34-57`                                                                                  | expected command list (22 entries)                                                                                                                                                                               |
| `tests/keymaps_spec.lua:188`, `:368`, `:430`; `tests/dependencies_spec.lua:112`, `:296`                             | polling / run-all specs; backend detection and `configure_image` specs                                                                                                                                           |
| `test/env/e2e_smoke.lua:48-192`                                                                                     | the nine e2e steps (baseline 7/9)                                                                                                                                                                                |
| `doc/pyworks.txt:133`, `:323-330`; `README.md:53-57`, `:278-284`                                                    | `<leader>jd`; `image_backend` and `skip_*` documentation; terminal requirements                                                                                                                                  |
| `lazy.lua:1-4`                                                                                                      | unpinned `molten-nvim` and `image.nvim` dependencies                                                                                                                                                             |

### Third-party copies on the dev host (not in the repo; versions may differ)

| Anchor                                                                                                                                         | Fact                                                                                                                                                                                                                                      |
| ---------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| molten `rplugin/python3/molten/outputbuffer.py:50-105`, `:162-253`, `:350`                                                                     | status-row grammar (`Never Run`/`On Hold`/`Running`/`✓ Done`/`✗ Failed`/`[OLD]`); `build_output_text`, `show_virtual_output` (cap 499 body lines + sentinel, off-by-one rule `:228-232`, extmark `:246-253`); float is `focusable: False` |
| molten `outputchunks.py:46-53`, `:79-105`, `:123-134`, `:137-139`; `runtime.py:117-125`, `:154-181`; `options.py:77`, `:86`, `:91`, `:103-104` | ANSI strip/hard-wrap; error chunk literal `[Error] …/Traceback:` (last chunk, no later appends); DONE/error state mapping; option defaults (`auto_open_output`, `show_exec_time`, char cap 1M, hide/leave)                                |
| image.nvim `lua/image/utils/window.lua:91-136`; `lua/image/init.lua:211-235`; `lua/image/renderer.lua:319-348`                                 | floating windows overlapping a normal window mask/clear images when `window_overlap_clear_enabled` is true (error float interaction)                                                                                                      |
| molten `rplugin/python3/molten/moltenbuffer.py:77-81`, `:240-248`, `:372-376`                                                                  | `_doautocmd`; `MoltenKernelReady`; anchor = `span.end`, `canvas.present()`                                                                                                                                                                |
| molten `rplugin/python3/molten/images.py:159-180`; `outputchunks.py:159-173`                                                                   | `add_image` with `with_virtual_padding: True`; image id `virt-<path>`                                                                                                                                                                     |
| molten `rplugin/python3/molten/runtime.py:109-112`; `options.py:73-106`; `lua/load_image_nvim.lua:60-76`                                       | `NamedTemporaryFile` figure files; option defaults (`image_location = "both"`); Molten's size computation                                                                                                                                 |
| image.nvim `lua/image/init.lua:382-445`, `:296-339`                                                                                            | focus handlers gated on two options; clear on `BufLeave` / `WinClosed` / `TabEnter`                                                                                                                                                       |
| image.nvim `lua/image/utils/tmux.lua:1`, `:25-45`                                                                                              | `is_tmux` fixed at load; pane-origin lookup                                                                                                                                                                                               |
| image.nvim `lua/image/image.lua:100-148`, `:254-257`                                                                                           | implicit filler extmark; a repeated id returns the old object                                                                                                                                                                             |
| image.nvim `lua/image/renderer.lua:396-440`, `:457-581`                                                                                        | window percentages and aspect ratio; `screenpos` placement with `render_offset_top`                                                                                                                                                       |
| image.nvim `lua/image/backends/kitty/helpers.lua:146-160`; `lua/image/utils/virtual_padding.lua:17-27`                                         | tmux pane offset added at draw time; reserved-rows formula                                                                                                                                                                                |
| image.nvim `lua/types.lua:81-91`; `lua/image/processors/magick_cli.lua:11-14`                                                                  | public `ImageOptions` (`render_offset_top`, `overlap`, …); errors without ImageMagick                                                                                                                                                     |
