# Changelog

All notable changes to pyworks.nvim will be documented in this file.

## [Unreleased]

### Added

- **Config schema + honest capability reporting (Slice 2)**: new normalized
  sections `image` (`enabled`, `backend`, `overlap_clear`,
  `tmux_active_window_only`, `tmux_poll_ms`, `tmux_toolbox_repair`,
  `max_width`/`max_height`), `output` (per-kind `surfaces`
  `text`/`error`/`image`, `inline`, shared `float` + per-kind options,
  opt-in `panel` default-disabled, `artifacts`, `stale_on_edit`), `execution`
  (`transport`, timeout/polling/ready-hook options) and `ui.cell_header`
  (`bold` + per-state colors as hex/attrs/`{link}`). Invalid values warn with
  the dotted key and fall back to defaults before any consumer sees merged
  config; cross-field rules gate Molten-era non-inline text, split on
  `output.panel.enabled`, and text/image float on `output.float.enabled`.
  Legacy aliases migrate with a notice and new keys win: `image_backend` →
  `image.backend`, `skip_image` → `image.enabled`, `skip_molten` →
  `execution.transport`, `molten.virt_text_max_lines` →
  `output.inline.max_text_lines`; dead `auto_detect` removed.
- **`:PyworksCapabilities [json]`** + shared capability verdict
  (`image/capability.lua`/`image/backend.lua`): one `full`/`degraded`/`none`
  decision for terminal, multiplexer, backend, ImageMagick and headless, with
  exact fixes (`set -g allow-passthrough on`, `set -g focus-events on`,
  install ImageMagick, terminal/sixel hints), reported with the same verdict,
  fixes, resolved surfaces and matplotlib status by `:checkhealth pyworks`
  ("Graph & image output"), `:PyworksDiagnostics` and `:PyworksCapabilities`
  (human display details differ slightly between the two views).
  Includes an async matplotlib-in-project-venv probe. Unsupported terminals
  are no longer reported as "Missing dependencies … :Lazy sync" and iTerm2 is
  never recommended. image.nvim setup moved out of `dependencies.configure_image`
  into the single-owner `image/backend.lua` wrapper.
- **Pure per-kind output surface resolver** (`core/output_surface.lua`):
  `{configured, resolved, reason}` per kind (default/configured, transport
  limitation, opt-in disabled, panel renderer unavailable, headless,
  capability none); `notebook/presentation.lua` now routes through it instead
  of reading config fields ad hoc.
- **Configurable cell header highlights** (`ui.cell_header`): canonical
  `PyworksCellHeader<State>` groups for all nine states
  (`idle/queued/running/success/error/timeout/interrupted/stale/partial`) with
  colorscheme defaults (`DiagnosticOk/Error/Warn/Info`, `Comment`) and legacy
  background-dependent hex fallback; `PyworksCellNumberUnrun/Executed` remain
  as attribute aliases. `ui.setup_cell_highlights()` is the single owner
  (applied from `setup()`, re-applied on `ColorScheme`/`OptionSet background`);
  `number_cells` uses O(1) group lookups and labels raw cells `raw`.
- **`:PyworksOutputDebug` placement-and-visibility inspector**: dumps the
  current cell's `molten-extmarks`/`pyworks_output` extmarks on its anchor
  rows, every image.nvim image object (`id`, `geometry`, `rendered_geometry`,
  flags), the computed expected top row from the reserved-block formula, and
  the tmux environment (captured pane/window, `allow-passthrough`,
  `focus-events`, toolbox repair flags, fallback timer state).
  `:PyworksOutputDebug json` emits the machine-readable report for agents.
  All tmux values come from the async startup capture — the inspector runs no
  blocking subprocess on the UI thread. (`notebook/output_debug.lua`; pure
  formatter unit-tested in `tests/output_debug_spec.lua`.)
- **`:checkhealth pyworks` image-visibility section**: reports the tmux
  session/window/pane, honest `focus-events` and `allow-passthrough` state with
  the exact `set -g …` fixes when off, toolbox-repair results, and image.nvim's
  visibility defaults. (The full capability verdict/`:PyworksCapabilities`
  report arrives in the capability slice.)
- **Reserved inline figure blocks fix image overlap (Slice 1c)**: figures now
  reserve their own `virt_lines` block after the cell instead of drawing over
  code. Mid-buffer cells anchor the block above the next line; last-cell
  figures anchor on the final line and are re-created after Molten's status
  extmark so they always stack below it. Molten's image.nvim objects are
  re-parented (`with_virtual_padding = false`, geometry/render offset from live
  state) rather than duplicated; figure geometry is capped by configurable
  width/height/min-height/max-figure rules (defaults: max 3 inline, 30 rows,
  60% window height) with a placeholder/surplus row and reconciliation to the
  rendered height. A first-cut `core/output_model.lua` tracks stable per-cell
  identity extmarks, Molten status rows, figure records, and seeded
  output/error-history fields for later slices; `notebook/presentation.lua`
  owns the resize/scroll/TextChanged refresh triggers and cleanup on
  delete/wipeout/reload/deinit. Caption interaction keys arrive in Slice 4.

- **Configurable keymap schema**: every `<leader>j*`/`<leader>m*` binding is now
  addressed by a stable action id and remappable/disable-able through
  `setup({ keymaps = { <id> = "<lhs>" } })` (set an id to `false` to drop it).
  Defaults were rechosen to be **prefix-free**, ending the old `timeoutlen`
  shadowing: `<leader>jf` (fold) is no longer shadowed by a format alias, and
  insert-markdown moved from `<leader>jma`/`<leader>jmb` to `<leader>jA`/`<leader>jB`
  so `<leader>jm` (format markdown) resolves instantly. See `doc/pyworks.txt`.

- **Pip option-lookalike names rejected** (security): package names that
  are charset-valid but spell a pip option without its leading dashes
  (`extra-index-url`, `find-links`, `trusted-host`, …) are now rejected
  by `validate_package_names` alongside malformed names and real options
  (`--index-url`). Previously a name like `extra-index-url` passed
  validation and would install whatever PyPI package registered under
  that name — a fat-finger/squat vector. The denylist is deliberately
  narrow: single common words that are also real packages (`user`,
  `pre`, `target`) stay installable.

- **Custom AST linter** (`lint/`, dev tool — not shipped in `lua/pyworks`):
  a zero-dependency static analyzer that runs headless on Neovim's bundled
  tree-sitter `lua` parser. Seeded with three project-convention rules:
  `health-extra-arg` (`vim.health.info/ok/start` ignore advice args),
  `no-hardcoded-cell-marker` (enforce "never hardcode `# %%`"), and
  `autocmd-missing-desc`. Inline suppressions (`-- pyworks-lint: disable…`),
  a `lint/baseline.txt` for accepted findings, and `./run_lint.sh`
  (`--gate` / `--dump` / `--json`). Advisory in CI for now. Golden tests in
  `tests/lint_spec.lua`; docs in `docs/internals/linter.md`.

### Fixed

- **Intermittent figure persistence across tmux windows, panes and buffer
  switches**: the visibility poll timer is now armed/kept alive for any live
  image object (including pending async `magick_cli` transforms) instead of
  only after an already-rendered `image.from_file`, and it compares the
  client-active tmux window **and pane** with the startup target (with a
  slower safety poll when `focus-events` is on and re-probe on failed
  capture). Hidden images use non-shallow `image:clear(false)` so
  image.nvim's overlap scheduler cannot re-render them on redraw; failed
  clears/renders are retried and keep hidden state; window/tab/buffer
  visibility events (`WinLeave`/`WinEnter`, `TabLeave`/`TabEnter`,
  `BufWinEnter`/`BufWinLeave`/`BufHidden`/`BufUnload`, `QuitPre`) and
  current-tab visibility checks restore only on-screen figures. Hidden or
  detached buffers now park images offscreen instead of rendering with
  `window=nil` (which image.nvim treats as screen-absolute and could paint
  over a dashboard/other buffer); `presentation`/`inline_figure` render/clear
  paths call `visibility.refresh()`, and `MoltenDeinitPost` cleanup targets
  the event buffer consistently across presentation/inline figure/output
  model modules. Tests: expanded `tests/visibility_spec.lua` plus
  hidden-buffer/dashboard, refresh-hook and cleanup-target regressions in
  `tests/inline_figure_spec.lua`, `tests/presentation_spec.lua` and
  `tests/output_model_spec.lua`.
- **Raw config no longer leaks to dependency/visibility/keymap consumers
  (eval F10)**: `setup()` passes only the merged, validated and normalized
  config to `dependencies.setup`, `configure_dependencies`,
  `configure_image`/`image.backend`, `visibility.setup`, molten-global defaults
  and keymap setup; legacy aliases are resolved before any consumer sees the
  config.
- **Inline figures no longer persist across tmux windows**: pyworks now owns the
  image visibility policy independently of who called `image.setup` (its own
  defaults or a user lazy.nvim spec) — figures are cleared on
  `FocusLost`/`VimSuspend`/buffer leave and re-rendered on return. When the
  tmux server has `focus-events` off or it cannot be determined, a 500 ms
  fallback compares the active tmux window with the window captured at startup;
  it runs only while figures are rendered/held hidden under tmux (no timer when
  idle or outside tmux), and it only clears when the active window actually
  differs. image.nvim's pyworks defaults flip to
  `window_overlap_clear_enabled = true` and
  `tmux_show_only_in_active_window = true` (explicit user lazy specs/opts still
  win).
- **Toolbox tmux repair built in**: when `TERM` starts with `tmux` and `TMUX`
  was stripped (container/toolbox), pyworks derives the socket-shaped `TMUX`
  marker and resolves `TMUX_PANE` itself before image.nvim loads, so image.nvim
  recognizes tmux and its pane-origin lookup targets this pane instead of the
  session's active pane. `TMUX_PANE` resolution is async; image.nvim setup waits
  only when that repair is in flight. State is cleaned up on `BufDelete`/
  `BufWipeout`, `WinClosed`, `MoltenDeinitPost` and exit, with the fallback
  timer stopped whenever no figures are active.
- **Run-all no longer hijacks or errors on a foreign buffer after the last
  cell (`keymaps.lua`)**: the `<leader>jR` completion path parked the cursor
  at the last cell without the per-iteration current-buffer revalidation the
  other iterations do, so switching buffers during the last cell's (up to 30s)
  completion wait moved the cursor in the foreign buffer — or threw an
  uncaught "Invalid cursor line: out of range" when the stale marker line was
  past its end. The base case now revalidates buffer identity + the live cell
  model and skips the park when stale (still reports success — the cells ran).
  Regression tests in `tests/keymaps_spec.lua`. (eval F2)
- **`ui.enter_cell` clamps its line argument to the live buffer**: a stale
  (out-of-range) marker line no longer throws on the navigation path, and —
  because `vim.fn.append(lnum)` maps `lnum > line_count` to the *current*
  line (gN semantics) — the append path now drops the blank line at the buffer
  end instead of at the cursor. Defense-in-depth for every caller. Tests in
  `tests/ui_spec.lua`.

- **`:PyworksReloadNotebook!` actually forces**: the bang was compared to the
  string `"!"` but `ev.bang` is a boolean for Lua command callbacks, so the
  force path never ran and an edited buffer was silently refused.
- **run-all no longer stalls 30s on fast cells**: the `Out[N]: ✓ Done` completion
  baseline was sampled *after* dispatch + the cursor move, so a cell whose output
  landed during the event flush set the baseline to that very output and the
  poll never saw a new one. The counter is now snapshotted before dispatch.
- **Toggle cell type no longer mangles marker titles**: a code cell titled e.g.
  `# %% load [markdown] data` was treated as markdown and had the literal
  `[markdown]` stripped from its title; type is now classified by an anchored
  tag after the marker via `cell_model`.
- **jupytext availability cached per project**: the single global
  `jupytext_installed` key masked one project's answer for another for the whole
  1h TTL; the key is now project-scoped and callers pass the real filepath.
- **Turning `notebooks.md_conceal` off restores window options**: the
  disable path dropped the match but left `conceallevel=2`/`concealcursor`
  applied (and a stale state that skipped re-init on re-enable).
- **`install_essentials` validates package names** before reaching pip (the
  last exec path that bypassed the validator), and **`python.use_uv = false`
  is now honored** for venv creation (previously ignored — uv was used whenever
  installed).
- **`:PyworksNewPythonNotebook` notebook `:edit` runs under the recursion
  guard** (was the un-guarded, un-`pcall`'d `:edit` the E132 doctrine forbids).
- **State persistence hardened**: disk-full/partial writes no longer rename a
  truncated temp over good state (write/flush returns are checked), the temp
  name is unique per instance, a non-table JSON payload no longer crashes
  `init()`, and an undecodable file is quarantined rather than silently wiped.
- **pyworks no longer overwrites user-tuned Molten/image.nvim
  configuration**: `configure_dependencies` blanket-assigned every
  `molten_*` global and re-ran `image.setup()` ~100ms after startup,
  silently replacing values users set in their own config (e.g.
  `molten_virt_lines_off_by_1`, `molten_auto_open_output`, image.nvim's
  `window_overlap_clear_enabled` / `tmux_show_only_in_active_window`).
  Molten globals now apply as defaults-only (set when unset), and
  image.nvim setup is skipped entirely when the user's lazy spec has
  its own `config`/`opts`.
- **`:MoltenInit` no longer fails with `[Errno 2] .../jupyter/runtime/
  kernel-<id>.json` on fresh machines**: Molten's kernel startup writes
  its client connection file into `~/.local/share/jupyter/runtime`, and
  jupyter_client does not create that directory — the kernel actually
  started (process alive, ports bound) and was then orphaned by the
  error. pyworks now ensures the runtime dir exists (mode 0700) during
  `setup()` and before kernel creation.
- **Notebooks no longer reopen as a blank locked buffer**: a notebook
  whose conversion had failed once (JSON fallback view, `modifiable`
  locked) stayed BLANK on every subsequent open — `:edit` wipes the
  buffer, `BufReadCmd` refires, and the fallback's `set_lines` failed on
  the surviving lock. `read_notebook` now unlocks before any content
  write and re-locks only after content is in place; regression tests
  cover both the locked-reopen and the error-fallback paths.
- **Molten registration failures are reported honestly** (v0.4.1
  dependency surface): "Molten registration failed" previously blamed
  `:Lazy sync` for what is usually a missing `pynvim` in the python
  **host** interpreter (`python3_host_prog`) — a pip problem Lazy
  cannot fix. The notice now names the interpreter and the exact fix;
  the once-per-session attempt flag latches only on success (a
  mid-session pynvim install is picked up on the next check), and a
  repeat check in the same session no longer reports a spurious
  failure. `:Lazy sync` is suggested only when an actual plugin is
  missing.
- **Unit tests no longer depend on (or pollute) the host
  environment**: `python_security_spec` pins cwd/`VIRTUAL_ENV`/
  `CONDA_PREFIX` for the venv-nil-safety case, stubs `create_venv` and
  asserts it is never reached by the validation path, and carries a
  repo-root canary after a bare-tempdir test once spawned a real `.venv`
  inside the repo (green in the read-only container, red elsewhere —
  both were "correct").
- **Notebook open no longer runs a 30s-bounded synchronous
  `import jupytext` probe per poll tick**: the
  `:PyworksNewPythonNotebook` wait loop now uses cache-free executable
  probes each tick and re-probes fully once on readiness, and the
  module-import fallback probe in `is_jupytext_installed` is bounded at
  5s (previously 30s) — the one remaining synchronous probe on the
  auto notebook-open path is now short, cached, and documented.

### Changed

- **Image visibility/tmux settings now come from the merged `image` schema**
  (`image.tmux_poll_ms`, `image.tmux_toolbox_repair`, `image.overlap_clear`,
  `image.tmux_active_window_only`), and the dead top-level `auto_detect`
  option is removed from defaults/docs (legacy `image_backend`, `skip_image`,
  `skip_molten` keys are deprecated aliases for one release).
- **Default keymaps reorganized to avoid prefix collisions**: insert-markdown
  moved from `<leader>jma`/`<leader>jmb` to `<leader>jA`/`<leader>jB`, and the
  `<leader>jfm` format alias was removed (it shadowed `<leader>jf` fold toggle).
  All bindings are now remappable via `setup({ keymaps = { ... } })`.
- **Debug output unified**: `notifications.debug_mode` (config) and the legacy
  `vim.g.pyworks_debug` global are now a single switch (`notifications.is_debug()`);
  subsystem debug prints route through `core/notifications` with one consistent
  `[Pyworks]` prefix.
- **Dead code removed**: `detector.detect_notebook_language` (constant stub),
  10 unreferenced `utils` helpers, `jupytext` legacy aliases, 4 cache TTL keys
  with no writer, and several unused `M._*` test hooks. Selene `unused_variable`
  is set to `allow`, so this cleanup is manual by design.

- **Project detection no longer falls back to cwd for bad
  filepaths** (`utils.get_project_paths`): a directory path anchors at
  itself, a file or nonexistent path at its own (would-be) directory;
  cwd is the project only when no path is given. Previously an
  unreadable path silently made cwd the project, so a bad filepath
  could cause a venv to be created in an unrelated directory. The
  bad-path return also now honors `VIRTUAL_ENV`/`CONDA_PREFIX` like
  every other path.

## [0.4.0] - 2026-11-16

Full code-review remediation release: data-integrity fixes (atomic notebook
saves, reload safety), run-all hardening, the async conversion of every
environment probe (no more multi-second UI freezes on file open), cache
correctness, security wiring for package names, and a broad hygiene sweep.
Every slice landed with its own regression tests; the containerized e2e
smoke stayed at its known-upstream baseline throughout.

### Added

- **`packages.sync_scope` config option** (`"project"` default, or
  `"global"`): missing-package detection for `<leader>pi`/`:PyworksSync`
  is tracked per project (Colab-like: each project sees and installs its
  own detected missing packages) instead of one shared list. Invalid
  values warn without crashing.
- **Notebook LSP diagnostics silencing** (`notebooks.lsp`, default
  `"silence"`): jupytext percent scripts store markdown cell bodies as raw
  text, so Python servers (pylsp, pyright) reported syntax errors on those
  lines and cascading bogus scope warnings across code cells. `pyworks` now
  wraps `textDocument/publishDiagnostics` and drops diagnostics pointing
  inside `# %% [markdown]` regions of notebook buffers only. Modes:
  `"silence"` (filter, keep completion), `"detach"` (detach every LSP client
  from notebook buffers via an `LspAttach` autocmd), `"attach"` (status quo).
  Non-notebook buffers and payloads outside
  markdown regions are forwarded untouched. Neovim clients snapshot the
  global handler table at start time, so silence also wraps the handlers of
  clients that were already running when pyworks lazy-loads (via
  `LspAttach` + an install-time sweep of `vim.lsp.get_clients()`).
- **`notebooks` config section**: `notebooks.lsp` (above) and
  `notebooks.md_formatter` (argv array, default pandoc, used to format
  markdown cell content). Invalid values warn without crashing.
  Lists use replace semantics on merge (no `tbl_deep_extend` index-merge
   tail leak).
- **Inline markdown concealment** (`notebooks.md_conceal`, default true):
  notebook buffers now hide the jupytext `# ` comment prefix on markdown
  cell content lines via window-local `matchadd` ranges recomputed from the
  canonical cell model (debounced), so md cells read as plain markdown while
  the buffer stays a valid percent script; the line under the cursor always
  shows the real prefix (`concealcursor=nvi`), and `md_conceal = false`
  restores raw editing. New `notebooks.md_fold_default` (default false)
  opens notebooks with markdown cells folded and code cells expanded.
  Built on a throwaway spike verified against a real `ext_linegrid` render
  (findings incl. the `^`-must-lead-each-`\|`-branch regex trap:
  docs/UX_MODEL_A_REFACTOR.md). Model A refactor F6.
- **`:PyworksFormatMarkdownCell` / `<leader>jfm`**: runs the configured
  `notebooks.md_formatter` (argv, default `pandoc -f gfm -t markdown`) over
  the markdown cell under the cursor and replaces its content with the
  formatter's output — async, buffer untouched on failure, helpful hint
  when the formatter binary is missing. Marker lines are never passed to
  (or rewritten by) the formatter.
- **Typosquat guard for package installs** (security): auto-detected import
  names — derived from (potentially untrusted) file content — are now checked
  against a curated set of known packages using PEP 503 normalization plus
  bounded Levenshtein distance (`packages.is_typosquat`,
  `packages.filter_typosquats`). Near-miss names (`reqeusts`, `numpi`,
  `tdqm`) and prefix squats (`scikit`, `panda`, `matplot` — flagged at any
  edit distance by the prefix rule) are **blocked** from every programmatic install path
  (`<leader>pi`, `:PyworksSync`) with a notification naming the closest known
  package; the manually typed `:PyworksAdd` warns but proceeds (explicit user
  intent is the escape hatch). The curated list is security-critical — see
  `AGENTS.md`.
- **Namespace import fidelity**: `from google.cloud import storage` now maps
  via the multi-segment import table (`google.cloud` → `google-cloud-storage`)
  instead of installing the unrelated root package `google`
  (dependency-confusion vector).
- **`AGENTS.md`**: single source of truth for contributor/agent guidance —
  commands, enforced code style, architecture map, gotchas, and the list of
  known open bugs flagged in the 2026-11 code review.
- **Containerized test environment security posture**: test containers run
  as the host user (never root), with all capabilities dropped,
  `no-new-privileges`, the repository bind-mounted read-only (a compromised
  fixture/package cannot tamper with plugin source or `.git`), and an
  `--internal` Docker network for `unit`/`scenarios`/`e2e` so running
  untrusted code has no egress while kernel loopback still works.
- **Containerized test environment** (`test/`): Docker/podman image
  (`test/docker/Containerfile`), one-shot wrapper (`test/container.sh
  build|warm|unit|scenarios|e2e|shell|clean`), automated scenario suite with
  notification capture (`test/env/run_scenarios.lua`, 17 scenarios), and an
  Molten kernel e2e smoke test (`test/env/e2e_smoke.lua`). Everything runs in
  a repo-local sandbox (`test/.sandbox/`, gitignored); the host's real nvim,
  Python, and Jupyter state are never touched. Design + findings:
  `test/ENVIRONMENT_PLAN.md`.

### Documentation

- **`docs/internals/` — flow-based architecture docs for AI agents**:
  startup, detection, environment, packages, notebooks, execution, and
  infrastructure deep-dives, each with `file:line` anchors into the Lua
  sources, per-flow invariants, and which test suites cover them; plus an
  onboarding map (`docs/internals/README.md`). Update the matching flow doc
  alongside behavior changes (protocol now in AGENTS.md + LMS etiquette).
- **`docs/` restructured as the documentation hub** (now tracked): flat-file
  layout with `docs/LMS.md` — the language-model session memory (state,
  dated decisions, active threads) that new AI context chats should read
  first and update before ending a session — plus `docs/README.md` as the
  index.
- **Vim help synced**: `doc/tags` was stale (10 missing entries); regenerated
  via `:helptags`. `:PyworksDebugExtmarks` is now documented (it existed but
  was missing from `:help pyworks`).
- **Cold-start rule documented** in `test/README.md`, `container.sh --help`,
  and `test/ENVIRONMENT_PLAN.md`: run `warm` before `unit`/`scenarios`/`e2e`
  on a cold sandbox — test runs have no network egress by design.

### Removed

- **`error_handler.wrap`** (dead code: zero callers): use `protected_call`
  directly. Also removed the dead "project-only" gating in the plugin
  loader — `find_project_root()` always resolves (fallback: file dir /
  cwd), so every Python file is a project by doctrine and the old gates
  never fired.
- **`notebooks.markdown_highlight` + `notebook/markdown_hl.lua`** (added
  earlier in this same unreleased cycle, never in a release): the
  `pyworksMdCell` syntax region can never render on real notebook buffers —
  canonical jupytext percent comments markdown cell content, and
  `pythonComment` (`syn match "#.*$"`) wins the same-position highlight
  tie against any later-defined region, so the feature was dead code that
  only appeared to work in specs (their buffers lack `filetype=python`).
  Markdown presentation moves to Model A inline concealment (F6);
  markview.nvim remains the richer treesitter-based option for styled
  markdown. Users setting the option can delete the line — unknown
  `notebooks.*` keys are ignored.

### Changed

- **`<leader>jm` is the markdown-format keymap** (was `<leader>jfm`): it
  shadowed `<leader>jf` (fold toggle), stalling every fold toggle for
  `timeoutlen`. `<leader>jfm` still works as an alias. `<leader>pi` is now
  a single map (the buffer-local duplicate with divergent behavior is
  gone) routed through the ft-gated `:PyworksSync`.
- **Run-all cursor parking no longer edits the buffer**: parking the
  cursor after the last cell appended an empty line to the notebook;
  navigation now lands on the marker instead (`enter_cell` gained an
  `append = false` mode — the interactive `enter_first_cell` path keeps
  the old behavior).
- **`molten_initialized` is cleared on every Molten deinit**: after a
  notebook reload or session restore, the stale buffer flag made run-all
  and `<leader>jl` silently fail until the user re-initialized.
- **User commands register in `setup()`**: the eight "manual" commands
  (`:PyworksSetup`…`:PyworksHelp`) and `:PyworksDebugExtmarks` used to be
  registered as side effects of module loading.

### Fixed

- **`PyworksFormatMarkdownCell` stale-region race**: the formatter's
  (up to 30s async) output was written to line numbers captured before
  dispatch; any mid-flight edit landed output in the wrong place. The
  callback now re-resolves the cell via the model (marker identity) and
  bails with a notice if the layout moved. Multi-line range invocation
  gets a friendly message instead of a bare Vim error.
- **Notebook LSP silencing**: `uninstall()` now unwraps per-client handler
  tables (previously they kept filtering until restart), the filtered
  payload forwards all result fields (LSP 3.15+ `version`), and two
  clients sharing one handler function are both wrapped.
- **Notification dedup no longer poisoned by undisplayed messages**: the
  dedup history only records messages that are actually shown; under
  `silent_when_ready` a suppressed message no longer masks a real
  duplicate 10s later.
- **Kernel names are home-directory aware**: kernels created for projects
  under the user's home no longer embed the username
  (`james_myproj`-style names leaked across machines).
- **Import extraction ignores comments**: comment text inside
  parenthesized multiline imports ("use the fast one") was extracted as
  import names — and "comment" is a real PyPI package, making it a live
  (benign) supply-chain suggestion.
- **image.nvim auto-setup defers to user lazy configs**: if the user's
  lazy spec provides `config`/`opts` for image.nvim, pyworks no longer
  pre-empts it with its own setup 100ms after startup.
- **Misc**: environment-ready notification only fires when the essentials
  probe finds nothing missing; package-install error buffers get unique
  names (second failure no longer raises E95); "pip missing ⇒ uv"
  classification requires uv to actually be available; jupytext PATH
  dedup uses exact entry match (prefix dirs no longer skip prepending);
  state convenience helpers honor the persistence save contract;
  `show_error_details` guards its split against window limits;
  `validate_filepath` accepts directories.

- **Cell operations no longer lose marker titles, misclassify titles
  containing `[markdown]`, or error on nomodifiable buffers**:
  `toggle_cell_type` preserves the text after the marker (`# %% my title`
  → `# %% [markdown] my title` and back), the cell model anchors the type
  tag to the marker itself (a code-cell title containing the literal
  `[markdown]` no longer gets silently skipped by run-all), all mutating
  cell ops warn instead of erroring on nomodifiable buffers, a blank-only
  cell counts as empty (running it evaluated whitespace), unloaded
  buffers no longer produce a phantom preamble cell, and custom markers
  containing regex specials now search literally (`vim_search_pattern`
  escapes vim's unescaped-special set).
- **Failed command diagnostics now show stderr**: `system_with_timeout`
  discarded stderr, so failure messages (venv creation, kernel creation,
  jupytext conversion) showed an empty string while the actual diagnosis
  was on stderr. On failure the stderr is now surfaced when stdout is
  empty.
- **Every subprocess has a time bound**: the last unbounded
  `:wait()` calls — the pynvim registration probe, `:checkhealth`'s Python
  host check, `:PyworksDiagnostics`' python/uv probes, the jupytext
  import check, and both jupytext conversions (notebook open AND save) —
  now run with explicit timeouts (10-30s), so a hung interpreter or
  jupytext process can no longer freeze the editor indefinitely.
- **Environment probes no longer block the editor** (continued): the
  installed-package detection chain (`pip list`/`uv pip list`, the
  essentials import probes, and missing-package analysis) is now
  callback-based and runs entirely off the UI thread — previously opening
  a file could freeze it for 5-20s on fresh projects (4 × 5s import
  probes + a 15s pip list). The unobserved fire-and-forget `pip install
  --upgrade pip` that raced the essentials install on the same venv was
  removed. `is_package_installed` stays synchronous for `:checkhealth`
  only.
- **Environment probes no longer block the editor** (kernels): the
  kernelspec list/match and kernel-creation path is callback-based
  (`get_kernel_for_language(language, filepath, callback)`); opening a
  file in a fresh project no longer freezes the UI for up to ~2 minutes
  (kernel list + ipykernel probe + creation), and `<leader>jl` resolves
  the kernel asynchronously. A broken venv (directory without an
  interpreter) now reports and stops instead of inventing a Python path.
- **Notebook cell model is memoized per `(buffer, changedtick)`**: every
  `cell_at` call re-scanned the whole buffer, so a fold-expression pass on
  a large notebook with `notebooks.md_fold_default` cost O(markers ×
  lines) — ~0.8 s per fold recompute at 1600 markers (and the LSP
  diagnostic silencer paid a full scan per publish message). Structure is
  now computed once per buffer edit; benchmarked 818 ms → 30 ms per fold
  pass at 6401 lines (the residual is per-line marker checks, not model
  scans).
- **Markdown concealment no longer leaks into non-notebook buffers**:
  window-local `matchadd` matches and the `conceallevel=2`/`concealcursor`
  overrides survived a buffer switch in the same window, so a stale
  line-range pattern could conceal unrelated buffers. Entering a
  non-notebook buffer in a window that had notebook chrome now deletes the
  match and restores the user's own conceal options (saved at entry).
  `md_fold_default` also no longer re-sets `foldlevel` on every debounced
  refresh — manually opened folds survive typing.
- **jupytext installation works on uv-created venvs**: the installer
  previously ran `venv/bin/pip install jupytext`, which does not exist in
  a uv venv (and the `python -m pip` fallback has no pip module either) —
  the install always failed with a generic error. The command is now
  chosen by what is actually present: venv `bin/pip` → `uv pip
  --python <interpreter>` → `-m pip`. The "ipykernel not found" hint in
  kernel creation was likewise pip-only and now suggests the right
  package-manager command.
- **Typosquat reporting is now deterministic**: when a suspicious name is
  equidistant from two known packages (`scikit` → `scikit-image`/`scikit-learn`,
  `fast` → `dash`/`dask`), the reported "closest" package was chosen by
  Lua hash-iteration order, so the same input could report a different
  neighbor across runs. Equal-distance ties now resolve lexicographically
  in both the prefix-squat and edit-distance rules.
- **Package-name validation is now on every exec path** (security):
  `validate_package_names` existed but was only reachable through a
  `packages.install_packages` wrapper that had zero callers, so live paths
  (`:PyworksSync`, `:PyworksAdd`, `:PyworksRemove`, essentials) passed
  names straight to pip. The validator is now called first in
  `python.install_packages` (before any venv work) and in the uninstall
  path, rejecting malformed names outright — including pip **option
  smuggling** like `--index-url` (all exec is array-form `vim.system`, so
  shell injection was never possible, but pip would parse a leading `-` as
  an option). The validator's charset also tightened: unbalanced extras
  brackets rejected, specifiers require a version, no stray commas.
  (Found while hardening: LuaJIT's pattern engine does not support `?`
  applied to a capture group — `^a(b)?$` never matches; the validator now
  uses four anchored patterns instead of one optional group.)
- **Stale "missing packages" state after every install/uninstall**: the
  post-install callbacks invalidated the literal cache key
  `installed_packages_python`, which never existed — real keys are
  `installed_packages_<language>_<path>`, so the installed list stayed
  stale for its full 5-minute TTL and `:PyworksSync`/`<leader>pi` kept
  nagging about already-installed packages. Invalidation now uses a
  `^installed_packages_` pattern, and the cache is keyed per project root
  (one entry per venv) instead of per file.
- **Run-all (`<leader>jR`) hardening**: a second press while a run is in
  progress is refused instead of starting an interleaved sequence that
  double-executed cells against the shared Out[N] completion counter, and
  each iteration revalidates the buffer and the cell's live position in the
  cell model before dispatching — mid-run edits or buffer switches (up to
  30s per cell of exposure) abort the run with a notice instead of
  executing stale line ranges. Markdown/empty cells are no longer marked
  green ("executed") before the skip check.
- **Failed notebook saves can no longer corrupt the on-disk `.ipynb`**:
  `:w` on a notebook buffer previously truncated the target file at open
  and wrote jupytext's output directly — a failed/truncated conversion or a
  disk-full mid-write destroyed the notebook with no backup. Saves are now
  atomic: the conversion output is validated as real nbformat JSON *before*
  the target is touched, written to a temp file in the same directory, and
  renamed over the target; any failure leaves the original file untouched.
- **`reload_notebook` / `:PyworksReloadNotebook` no longer silently discard
  unsaved edits**: a modified notebook buffer is refused with an actionable
  warning (save, or `:PyworksReloadNotebook!` to discard deliberately —
  the command now supports `!`). The JSON-fallback view (jupytext missing)
  and error view now tell the user how to retry conversion
  (`:PyworksReloadNotebook`) instead of leaving them in a locked buffer
  with an install-only hint.
- **Markdown cell formatter mangled canonical notebooks (`:PyworksFormatMarkdownCell` /
  `<leader>jfm`)**: jupytext percent stores markdown cell content commented
  (`# text`), but the formatter previously received the buffer lines verbatim
  — pandoc read every `# text` as an H1 heading and the rewritten lines
  landed back in the buffer without their comment prefix ("h1 soup", raw
  Python syntax errors). The content is now uncommented before piping to
  `notebooks.md_formatter` and re-commented before replacement
  (`notebook/percent_md.lua`), and regions/types come from the canonical cell
  model (Model A refactor F4).
- **Run-all (`<leader>jR`) double-executed adjacent cells**: the old
  implementation navigated with cursor-relative marker searches
  (`search(pattern, "bnW")`, missing the `c` flag) — with the cursor ON a
  marker line the search returned the PREVIOUS marker, shifting every
  executed range by one cell and checking the wrong cell for the
  `[markdown]` skip. Run-all now derives its cell list and ranges from the
  canonical cell model (`core/cell_model.lua`): each code cell executes
  exactly once, markdown cells are skipped by type, and numbering, folds,
  and boundary queries call through the same model (Model A refactor F3).
- **Silence mode leaked diagnostics on Neovim >= 0.12** (real-world repro
  with pylsp): for `publishDiagnostics`, newer core passes `ctx.bufnr =
  nil` and lets the handler resolve the buffer from the payload URI. The
  wrapper's notebook check silently returned "not a notebook" and
  forwarded everything — pyflakes' whole-file `invalid syntax` on a raw
  markdown line stayed visible. Buffer is now resolved `ctx.bufnr` first,
  then `vim.uri_to_bufnr(result.uri)`.
- **Stale command name in install-error report**: referenced
  `:PyworksListPython` (does not exist); now `:PyworksList`.
- **`recursion_guard` could permanently stall Molten's update loop**:
  `begin_reload()` raised `vim.g.molten_tick_rate` to the safe value but
  `end_reload()` only restored it when an original had been captured;
  worse, when Molten initialized *during* a reload window the inflated rate
  was cached by Molten for the lifetime of the host, leaving cells stuck at
  `* On Hold` forever. The tick-rate manipulation was a no-op for
  already-initialized Molten and a time bomb otherwise — removed entirely;
  `is_reloading()` guards, debounce, and the depth limit remain the actual
  E132 protection. Regression tests added.
- **Scenario fixtures**: `13_dvc_project` now creates its `src/` directory;
  all `.ipynb` fixtures are valid nbformat-4.5 documents (missing `nbformat`
  fields crashed jupytext with `AttributeError`).

## [0.3.0] - 2026-05-22

### Added

- **`molten.virt_text_max_lines` setup option**: The virtual-text output cap
  (introduced in v0.2.0) is now user-configurable. Default remains `500`.
  Example: `require("pyworks").setup({ molten = { virt_text_max_lines = 1000 } })`
- **`vim.validate` parameter checks** on public `cell_engine` API
  (`run_cell`, `configure`, `count_cells`, `get_cell_positions`) per
  CLAUDE.md mandate. Misuse from external callers now fails fast with a
  clear error
- **`PyworksRunCell` / `PyworksRunCellAdvance` in integration test
  expected-commands list** to prevent future regressions

### Fixed

- **`molten_virt_text_max_lines` set in two places**: De-duplicated the
  cap so both call sites now read from a single config source. Previous
  versions silently overrode `configure_dependencies()`'s value with a
  hardcoded `500` later in `setup()`
- **Empty notify prefix in `:PyworksNewPythonNotebook`**: Removed the
  `"" .. json_err` / `"" .. write_err` concat which produced
  notifications starting with an empty string
- **Filename validation gaps in `:PyworksNewPythonNotebook`**: Directory
  traversal (`..`) check and Windows-reserved backslash (`\`) check are
  now part of `validate_filename` instead of an ad-hoc inline block, so
  every notebook-creation entry point gets the same protection
- **`processing_buffers` stuck on error in jupytext reader**: Wrapped
  `read_notebook` body in `pcall` so the per-buffer "processing" flag is
  always cleared, even if `nvim_buf_set_lines` or jupytext throws. Bug
  could leave buffers unable to reload after a single failure
- **Dead `search_flags` variable in `cell_engine.prev_cell`**: Removed
  redundant branch that assigned the same value in both arms then never
  used the variable

### Changed

- **Hot-path string concat in `concat_virt_text`**: Switched from
  `text = text .. ...` accumulator to `table.concat` for the per-extmark
  virtual-text join. Called every 150 ms during cell-completion polling
  on large output cells; O(n²) → O(n)
- **`<leader>jv` and `<leader>jg` use API calls instead of `normal!`**:
  Visual-select-current-cell and go-to-cell-N now work from terminal
  mode and avoid the `normal! <count>G` quirks. `<leader>jv` also
  delegates boundary detection to `cell_engine.find_cell_boundaries`
  (uses `bcnW` — accepts a marker at cursor position — matching the
  rest of the cell engine)
- **Raw `vim.notify(..., ERROR)` in `commands/create.lua` replaced with
  `notifications.notify_error`**: Single consistent error pathway,
  enables future error-handling work (rate limiting, history tracking)
- **`create_floating_window` width is now adaptive**: Clamped to
  `min(opts.width, columns - 4)` so `:PyworksHelp` and similar popups
  remain visible on narrow terminals (≤100 cols)

### Removed

- **Dead `M.health` in `init.lua`**: `:checkhealth pyworks` was always
  routed through `lua/pyworks/health.lua`. The duplicate definition in
  `init.lua` was unused

## [0.2.0] - 2026-05-21

### Fixed

- **Neovim freeze on tqdm-heavy cells (issue from bart.ipynb)**: Capped
  `molten_virt_text_max_lines` at `500` (was `999999`). Output with thousands
  of carriage-return-overwriting lines (HuggingFace `datasets` shard
  extraction, deep training logs) no longer stalls the UI thread while
  Molten renders every line as an extmark. Use `:MoltenEnterOutput` or
  `disable_progress_bar()` for very long output.

### Added

- **`:PyworksRunCell`** and **`:PyworksRunCellAdvance`** user commands for
  `skip_keymaps` users — run the current cell in place, or run and advance
  to the next cell (closes feedback on issue #4 — no wrapper existed for
  running the current cell from Lua/commands)
- **`require("pyworks.core.cell_engine").run_cell(opts)`** public Lua API.
  Pass `{ advance = true }` to mirror Jupyter Shift+Enter behavior. Returns
  `false` when no kernel is initialized or the cell is empty
- Test coverage for `run_cell` (7 scenarios) and the two new user commands

### Changed

- **`<leader>jj` / `<leader>jk` delegate to `cell_engine.run_cell()`**:
  Both keymaps now call the public API instead of duplicating execution
  logic in `keymaps.lua`. Single source of truth — keymap and command
  behavior cannot drift
- **Switched to maintained forks**: Dependencies (`jeryldev/molten-nvim`,
  `jeryldev/image.nvim`) are now declared in `lazy.lua` and installed automatically.
  Users only need `"jeryldev/pyworks.nvim"` in their config — no separate
  dependency lines required. Both forks track upstream with upstream remotes.
- **Removed runtime molten patching**: `molten_patches.lua` removed. Bug fixes for
  dict iteration safety and MoltenTick reentrancy are baked into the fork
- **Paused MoltenTick during reloads**: Safe tick rate set to effectively disabled
  during notebook reload operations to prevent reentrancy

### Fixed

- **Jupytext cache TTL**: Fixed `cache.set()` calls passing unsupported third argument;
  TTL is now correctly derived from the cache key prefix (`jupytext_check` = 1 hour)
- **Shell injection in kernel creation**: `project_name` in `--display-name` is now
  shell-escaped via `vim.fn.shellescape()`, preventing breakage with special characters
- **Wrong venv in `analyze_buffer`**: `get_installed_packages()` now receives `filepath`
  to check the correct project venv instead of cwd
- **Wrong venv in `install_essentials`**: `get_pip_path()` now receives `filepath` to
  resolve pip from the correct project venv
- **Removed ghost command from help**: `:PyworksDebugExtmarks` listed in `:PyworksHelp`
  but never registered; removed from help text and vimdoc

### Added

- **Run cell without moving cursor (`<leader>jk`)**: Execute current cell and stay in place,
  complementing `<leader>jj` which runs and moves to the next cell
- **Cell operation commands for `skip_keymaps` users**: `:PyworksNextCell`, `:PyworksPrevCell`,
  `:PyworksInsertCellAbove`, `:PyworksInsertCellBelow`, `:PyworksToggleCellType`,
  `:PyworksMergeCellBelow`, `:PyworksSplitCell`
- **Configurable cell delimiter (`cell_marker`)**: Set `cell_marker = "# COMMAND ----------"` for
  Databricks or other non-standard cell delimiters (default: `"# %%"`)
- **Improved venv detection via environment variables**: Now respects `$VIRTUAL_ENV` and
  `$CONDA_PREFIX`. Priority: local `.venv` > `$VIRTUAL_ENV` > `$CONDA_PREFIX` > fallback

### Fixed

- **Terminal mode error in `<leader>jR`**: Fixed "Can't re-enter normal mode from terminal mode"
  error when running all cells. Now uses `vim.api.nvim_win_set_cursor()` API calls instead of
  `normal!` commands, which work from any mode including terminal mode.
- **Faster Molten tick rate during reload**: Reduced safe tick rate from 1000ms to 500ms for
  better responsiveness during notebook reload operations.
- **Timer double-close error**: Use libuv's `is_closing()` API to prevent "handle is already closing"
  errors when Molten crashes during cell execution polling

### Changed

- **`<leader>jR` cursor positioning**: Now moves cursor to next cell immediately after starting
  execution (matching `<leader>jj` behavior), so output appears above the cursor as cells run
- **Documentation accuracy**: Updated `<leader>jl` description from "Auto-initialize kernel" to
  "Run current line (auto-initializes kernel on first use)" across README, help file, and keymaps
- **Removed floating window keymaps (`<leader>jo`, `<leader>jh`, `K`)** - These controlled Molten's
  floating output window which is not Jupyter-like. Output now follows Jupyter behavior:
  - Output appears inline below cells (Molten's default)
  - Use `<leader>jd` to clear output
  - Use `<leader>jj` to re-run cell and see output again
  - Removed `K` override - use your existing LSP hover configuration

- **Breaking: Removed jupytext.nvim dependency** - pyworks.nvim now handles .ipynb files directly
  - Uses jupytext CLI directly for notebook conversion (automatically installed as Python package)
  - No longer requires jupytext.nvim plugin in dependencies
  - Prevents autocmd conflicts and E325 swap file errors
  - Disables swap files for .ipynb buffers to avoid interactive prompt issues
  - Provides graceful fallback to JSON view when jupytext CLI is not installed
  - Auto-detects jupytext.nvim and warns about potential conflicts
  - Set `skip_jupytext = true` if you prefer to use jupytext.nvim instead
  - Update your lazy.nvim config to remove jupytext.nvim from dependencies

### Fixed

- **Cell execution now shows diagrams and tables**: Changed from `nvim_feedkeys` visual mode
  simulation to `MoltenEvaluateRange` function call, making `<leader>jj` and `<leader>jR`
  display output consistently with `<leader>jv` + `<leader>jr`

- **Molten extmark bug workaround**: Event suppression during run-all cell execution
  - Suppresses CursorMoved events during navigation to prevent Molten extmark issues
  - Uses API calls instead of `normal!` commands to work from any mode
  - Calls MoltenDeinit before notebook buffer reloads and on session restore
  - Workaround for upstream Molten bug in position.py

- **Breaking: Reorganized Cell Execution and Folding Keymaps**:
  - `<leader>jj` - Run cell and move to next (was `<leader>jc`)
  - `<leader>jc` - Collapse current cell (NEW)
  - `<leader>jC` - Collapse all cells (was `<leader>jzc`)
  - `<leader>je` - Expand current cell (was "re-evaluate current cell")
  - `<leader>jE` - Expand all cells (was `<leader>jze`)
  - Removed `<leader>je` for re-evaluate (redundant with `<leader>jj`)
- **Improved Cell Folding**: Collapse/expand commands now auto-enable folding if not already active

### Added

- **Configurable Custom Package Prefixes**: Package detection now supports user-defined prefixes
  - Configure via `packages.custom_package_prefixes` in setup()
  - Default prefixes: `^my_`, `^custom_`, `^local_`, `^internal_`, `^private_`, `^app_`, `^lib_`, `^src$`, `^utils$`, `^helpers$`
  - Prevents suggesting installation of company-internal or local packages
- **Test Coverage for UI Module**: Added comprehensive tests for ui.lua
  - Tests for cell highlighting, execution tracking, numbering, and folding
  - 11 new test cases covering all major UI functions
- **Run All Cells (`<leader>jR`)**: Execute all cells sequentially from top to bottom
  - Waits for each cell to complete before running the next (like PyCharm/Jupyter)
  - Detects completion by monitoring Molten's extmarks for output (`Out[N]:`)
  - 30-second timeout per cell prevents hanging on long-running cells
  - Shows progress notification and positions cursor at last cell when complete
- **Cell Folding & UI Enhancements**: New visual features for better cell organization
  - Cell folding: Collapse/expand cells with `<leader>jf`, `<leader>jc/jC`, `<leader>je/jE`
  - Cell numbering: Automatic inline cell numbering with type indicators (code/markdown)
  - Execution status: Cell numbers change from red (unrun) to green (executed) when cells are run
  - Tracks execution state per buffer - visual feedback for which cells have been executed
  - Custom fold text showing cell type, line count, and content preview
  - Configurable via `setup({ show_cell_numbers = true, enable_cell_folding = false })`
- **Jupyter-like Keybindings**: Comprehensive cell manipulation and execution
  - Cell execution: `<leader>jj` (run and move next), `<leader>jR` (run all)
  - Cell creation: `<leader>ja/jb` (insert code cells above/below), `<leader>jma/jmb` (insert markdown cells)
  - Cell operations: `<leader>jt` (toggle type), `<leader>jJ` (merge below), `<leader>js` (split at cursor)
  - Output management: `<leader>jd` (clear output)
  - Navigation: `<leader>jg` (go to cell N), `<leader>j]/j[` (next/prev cell)
  - Kernel management: `<leader>mi` (initialize), `<leader>mI` (show info)

### Fixed

- **Security: Pip Action Whitelist**: Added validation for pip command actions
  - Only allows safe actions: install, uninstall, list, show, freeze
  - Prevents potential command injection via malicious package names
- **Security: File Size Check**: Added size limit before reading files for import scanning
  - Prevents memory issues with very large files
  - Default limit: 1MB (configurable)
- **Cell Toggle (`<leader>jt`)**: Fixed toggle not working from markdown back to code
  - Simplified pattern matching to check for `[markdown]` substring instead of complex regex
  - Now correctly toggles between `# %%` and `# %% [markdown]` in both directions
- **Cell Navigation (`<leader>jg`)**: Reimplemented to work without executing cells
  - Previously used `MoltenGoto` which required cells to be executed first
  - Now searches for `# %%` markers directly, enabling navigation before execution
  - Shows helpful error if requested cell number doesn't exist
  - Restores cursor position on error for better UX
- **Molten Cell Execution for Percent-Format Scripts**: Fixed "not in a cell" errors
  - `<leader>jc` and `<leader>je` now work correctly with `# %%` delimited cells
  - Added `evaluate_percent_cell()` helper that finds code between `# %%` markers
  - Properly excludes `# %%` markers from execution (only executes cell content)
  - Uses visual selection to create Molten cells on-the-fly
  - Keybindings now work whether or not a Molten cell exists
- **Cursor Movement After Cell Execution**: Fixed `<leader>jc` not moving to next cell
  - Removed cursor restoration from `evaluate_percent_cell()` to prevent overwriting navigation
  - Added proper cursor positioning control in `<leader>jc` (move to next) and `<leader>je` (stay in place)
  - Cell execution now properly mimics Jupyter's Shift+Enter behavior

### Changed

- **Code Quality: Extracted filter_pip_stderr Helper**: Reduced complexity in python.lua
  - Filters out pip noise (WARNING, Resolved, Installed, Collecting messages)
  - Cleaner error output for package installation failures
- **Breaking**: `<leader>jj` is now "run cell and move to next" (was `<leader>jc`)
  - `<leader>jc` is now "collapse current cell"
  - Use `<leader>jv` for visual select cell (better vim semantics)
- **Documentation**: Simplified README and help docs by removing verbose sections
  - Removed "Why This Simple Configuration Works" section
  - Removed "What's New in v3.0" marketing language
  - Removed "The Six Core Scenarios" section
  - Consolidated Jupyter Notebook Support into Quick Start
- **Focus**: Simplified to Python-only
  - Removed Julia and R language support
  - Renamed package commands for clarity (Sync/Add/Remove/List)
  - Added `:PyworksHelp` command for quick reference

### Documentation

- **Fixed Neovim Version Requirement**: Updated from ≥0.9.0 to ≥0.10.0 (code uses `vim.system()` and `vim.uv` APIs)
- **Expanded Project Detection Markers**: Documented all 16+ supported markers including uv.lock, poetry.lock, manage.py, etc.
- **Added Missing Keymaps to Help Doc**: Added `<leader>jR`, `<leader>jf`, `<leader>jc/jC`, `<leader>je/jE`, `<leader>jn`
- **Synced Configuration Section**: README now matches actual init.lua defaults
- Added active development warning to README
- Updated all keybinding tables with comprehensive new set (24 total keybindings)
- Reorganized keybindings into logical categories (Execution, Navigation, Output, Creation, Operations, Kernel)
- Updated typical workflow examples with new keybindings

## [3.0.2] - 2025-01-08

### Added

- **Notebook Creation Commands**: Commands for creating notebooks with templates
  - `:PyworksNewPython [name]` - Create Python file with cell markers and common imports
  - `:PyworksNewPythonNotebook [name]` - Create proper .ipynb with Python kernel
- **LazyVim Configuration Example**: Added `examples/lazyvim-setup.lua` with exact working configuration
- **Molten Virtual Text Output**: Enabled `molten_virt_text_output=true` for persistent cell output with images

### Fixed

- **Configuration Order**: Fixed jupytext.nvim to use `config = true` for proper setup
- **Molten Cell Persistence**: Cells now properly show output when cursor returns to them
- **Image Display**: Images now display correctly in Molten output windows alongside text

### Documentation

- Added complete workflow guide in README
- Updated help file with practical examples and quick start guide
- Cleaned up outdated commands and non-existent features
- Added comprehensive command and keymap reference tables

## [3.0.1] - 2025-01-08

### Added

- **Python Package Management Commands**:
  - `:PyworksAdd <packages>` - Add packages to project venv
  - `:PyworksRemove <packages>` - Remove packages from project venv
  - `:PyworksList` - List all installed packages in a buffer
  - `:PyworksSync` - Install missing packages detected from imports
- **Enhanced Error Reporting**: Detailed error buffers for package installation failures with full output and troubleshooting steps
- **Smart Package Filtering**:
  - Automatically ignores standard library modules (base64, os, sys, etc.)
  - Filters out custom/local packages (company-specific prefixes like seell_, my_, internal_)
  - Only suggests real PyPI packages for installation

### Fixed

- **Per-Project Python Configuration**: Each project now correctly uses its own Python environment
- **UV/pip Detection**: Improved detection of UV vs regular pip virtual environments
  - Checks for `uv = ` marker in pyvenv.cfg
  - Verifies uv.lock presence
  - Falls back to pip for non-UV venvs
- **File Path Handling**: Consistent use of absolute paths throughout the codebase
- **Package Installation**: Better handling of missing packages with improved logging

### Changed

- **Package Detection Logic**: More robust filtering to avoid installing non-existent packages
- **Virtual Environment Detection**: Now uses file's directory instead of current working directory
- **Error Messages**: More informative error messages with actionable troubleshooting steps

## [3.0.0] - 2024-08-08

### Major Rewrite - Complete Architecture Overhaul

#### Added

- **Zero-Configuration Workflow**: Automatic environment setup for Python without any manual steps
- **Auto-Initialization**: Molten kernels initialize automatically when compatible kernel exists
- **Dynamic Kernel Detection**: Queries available kernels instead of hardcoded names
- **Project-Based Activation**: Only runs in directories with project markers (.venv, pyproject.toml, etc.)
- **Hover-Based Output**: Molten outputs display on demand, not inline (cleaner workspace)
- **Smart Package Detection**: Improved detection with proper async handling
- **Cell Navigation**: [j and ]j keymaps for navigating between cells (avoiding LazyVim conflicts)
- **Visual Selection Fix**: Proper handling of visual mode for cell execution

#### Changed

- **Complete Restructure**: Modular architecture with separate core, languages, and notebook modules
- **Improved Caching**: Aggressive caching with TTL for better performance
- **Better Notifications**: Only shows notifications when action needed, silent when ready
- **Jupytext Integration**: Automatic jupytext installation and PATH configuration
- **Image Display**: Fixed to show only in Molten popup, not external applications

#### Fixed

- **Kernel Name Mismatch**: Kernels now detected dynamically
- **Visual Selection Error**: "No visual selection found" error with proper `:<C-u>` handling
- **Auto-Initialization**: Now works for all 6 scenarios including notebooks
- **Package Installation**: Notifications only show after actual completion
- **Global Activation**: Pyworks only activates in project directories
- **Image Popup**: Disabled auto_image_popup to prevent external viewer launches

#### Removed

- **Legacy Code**: Removed all v2 code and migrated to clean v3 architecture
- **Test Files**: Moved all tests and documentation to notes/ folder
- **Redundant Features**: Removed duplicate functionality and streamlined workflows

## [2.0.0] - 2024-01-08

### Added

- **Python Kernel Support**: Automatic detection and initialization for Python
- **Smart Package Detection**: Auto-detects missing Python packages with compatibility checks
- **Package Compatibility Handling**: Detects and warns about Python 3.12+ incompatibilities
- **Alternative Package Suggestions**: Recommends compatible alternatives (e.g., PyTorch for TensorFlow)
- **Enhanced Output Windows**: Increased to 40x150 for better data visualization
- **Consistent Workflow**: All file types trigger same detection and initialization flow

### Changed

- **Unified Experience**: Same workflow for .py and .ipynb files
- **Better Package Detection**: Handles complex import patterns and package name mappings
- **Improved Kernel Matching**: Smart detection based on file type and notebook metadata
- **Optimized Autocmds**: Immediate notifications with deferred initialization

### Fixed

- Unicode separator corruption in notifications
- Package installation command format issues
- Silent mode inconsistencies between file types
- Notebook metadata detection for non-Python languages
- Kernel initialization race conditions
- Package name mapping (scikit-learn, PIL → Pillow)

## [1.5.0] - 2024-01-07

### Performance Improvements

### 1. Implemented Caching Layer ✅

- Added `utils.get_cached()` function for expensive operations
- Cache Jupyter availability checks (30 second TTL)
- Cache kernel list fetching (10 second TTL)
- Reduces repeated file system calls

### 2. Extracted Common venv Logic ✅

- New utility functions in `utils.lua`:
  - `has_venv()` - Check if virtual environment exists
  - `get_python_path()` - Get Python executable from venv
  - `is_venv_configured()` - Check if venv is properly set up
  - `ensure_venv_in_path()` - Add venv to PATH
- Eliminated code duplication across modules

### 3. Converted Critical Blocking Calls to Async ✅

- `complete_setup()` now uses async for:
  - Remote plugin updates
  - Jupyter kernel creation
  - Package installation checks
- UI no longer freezes during setup operations

### 4. Documentation Updates ✅

- Removed outdated `docs/` folder
- Updated README configuration section
- Removed misleading Molten configuration options



