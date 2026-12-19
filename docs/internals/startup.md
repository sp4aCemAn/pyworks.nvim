# Startup & load order

## Two independent entry points

1. **`plugin/pyworks.lua`** — loaded by Neovim the moment the plugin dir is
   on `rtp`, *before* `setup()`. Registers every autocmd unconditionally,
   guarded by `vim.g.loaded_pyworks` (plugin/pyworks.lua:4). Also honors
   `PYWORKS_NO_MOLTEN` emergency env var (plugin/pyworks.lua:10) and defines
   notebook-reload commands/autocmds (see notebooks.md).
2. **`require("pyworks").setup()`** — init.lua:199. Idempotent via
   `vim.g.pyworks_setup_complete` (init.lua:203-206): a second call is a
   silent no-op, and config changes require a restart.

## setup() sequence (order matters)

```
setup(opts)                                init.lua setup()
 ├─ prepare_config(opts)                   validate + merge + shape normalize +
 │                                          legacy migrate (F10: invalid values
 │                                          warn+fallback BEFORE any consumer;
 │                                          only the merged config is passed on)
 ├─ set molten globals EARLY               (before MoltenInit reads them; defaults-only;
 │                                          max_lines from output.inline.max_text_lines)
 ├─ visibility.setup(config)               image/visibility.lua — toolbox tmux repair +
 │                                          async startup capture + hide/show autocmds
 │                                          (before image.nvim can be required)
 ├─ dependencies.setup(config)              → defer 100ms → ensure_dependencies()
 ├─ vim.defer_fn(configure_dependencies)   ← THE DEFERRED-INIT TRAP
 ├─ global <leader>pi / <ps> keymaps       (merged config passed; skip_keymaps honored)
 ├─ cache/notifications/python/packages/cell_engine.configure
 ├─ ui.setup_cell_highlights()             single owner of configured header groups
 ├─ notebook.lsp.install / runtime dir / md_view.setup
 ├─ state.init+start_session
 ├─ python.setup_python_host() if unset
 ├─ vim.g.pyworks_setup_complete = true
 ├─ commands.create / format_cell
 ├─ PyworksOutputDebug / PyworksCapabilities (json arg) + cell commands
 └─ register_manual_commands()
```

`configure_dependencies(opts)` accepts the merged config from `setup()`
(direct callers passing partial/legacy tables are normalized first) and does:
- calls `visibility.setup(cfg)` (idempotent; normally already done in setup)
- sets ~12 `vim.g.molten_*` globals defaults-only (only if `:MoltenInit` exists
  and `execution.transport ~= "none"`); `molten_auto_open_output` stays `true`
  until the error float ships (Slice 4)
- registers a `MoltenKernelReady` autocmd that runs a pandas width snippet
  via `MoltenEvaluateArgument` +500ms (gated by `execution.ready_hook`) —
  **races user evaluations**; see execution.md §ready-hook (own augroup,
  re-invocation-safe)
- calls `jupytext.configure_notebook_handler()` unless `skip_jupytext` — installs
  `BufReadCmd`/`BufWriteCmd` for .ipynb — then `dependencies.configure_image(cfg)`
  (thin wrapper over `image/backend.lua`: single-owner `image.setup()` with
  merged `image.*`; `window_overlap_clear_enabled`/`tmux_show_only_in_active_window`
  default true, `image.enabled=false`/`image.backend="none"` skip, a user
  lazy spec with `config`/`opts` still wins, tmux toolbox repair wait preserved)
  and `visibility.refresh()`.

## Config schema validation + legacy migration (Slice 2)

`prepare_config` (init.lua) runs shape/enum/type validation and cross-field
fallbacks (`output.surfaces.text` non-inline under Molten, `split` without
`output.panel.enabled`, text/image `float` without `output.float.enabled`)
with warnings naming the dotted key; invalid values reset to defaults before
the merged config reaches `dependencies.setup`, `configure_dependencies`,
`configure_image`, `visibility.setup`, keymap setup or Molten defaults (F10).
Legacy aliases (`image_backend` → `image.backend`, `skip_image` →
`image.enabled`, `skip_molten` → `execution.transport`,
`molten.virt_text_max_lines` → `output.inline.max_text_lines`) migrate with a
notice; new keys win. `auto_detect` is removed. Availability fallbacks
(headless/transport/panel renderer/capability) are computed by the pure
resolver in `core/output_surface.lua` without mutating requested config.

## The deferred-init trap (bit us in the container e2e)

`configure_dependencies` runs **100ms after startup** (PLUGIN_LOAD_DELAY_MS,
init.lua:13), not synchronously inside setup(). Anything that opens an
`.ipynb` in that window (a `-c "edit ..."` command, a session-restore race)
sees raw JSON because `BufReadCmd` isn't installed yet. The test harness
works around this by calling `require("pyworks").configure_dependencies({})`
synchronously first (test/env/run_scenarios.lua) — that call is idempotent
(re-registers its own autocmds each time).

## Commands register inside setup() (fixed v0.4.0)

All user commands (`PyworksSetup/Sync/Status/Add/Remove/List/Diagnostics/
Help`, the cell-op commands, `PyworksDebugExtmarks`, `PyworksOutputDebug`,
`PyworksCapabilities`, create/format commands) register inside `setup()` —
requiring the modules no longer registers user commands. Requiring some
modules still creates their own augroups/autocmds at load: `ui.lua` creates
the `PyworksCellHighlights` augroup plus `ColorScheme`/`OptionSet background`
autocmds that re-apply `setup_cell_highlights()` (and `keymaps.lua` creates
its run-all cleanup augroup). `PyworksReloadNotebook` is the exception: it
lives in `plugin/pyworks.lua` next to the notebook reload implementation.
`tests/integration_spec.lua` asserts the full expected command list (sourcing
the plugin loader for that one command) — update it with any command
addition.

## Invariants

- `setup()` must remain safe to call before/after Molten is loadable; the
  molten globals are set both early and in `configure_dependencies` — keep
  both in sync (single source: normalized `output.inline.max_text_lines`;
  the legacy `molten.virt_text_max_lines` alias is synced to it).
- Only the merged/normalized config reaches consumers (F10); raw `opts` never
  leak into `dependencies.setup`/`configure_dependencies`/`configure_image`/
  `visibility.setup`/keymap setup.
- `vim.g.pyworks_setup_complete` short-circuit must stay the first check.
- Dependency checks (dependencies.lua) only *report/fix what lazy.nvim
  has*; they never install plugins themselves. Unsupported terminals are
  capability warnings with exact fixes, never "Missing dependencies"
  `:Lazy sync` errors.

## Covered by

- `tests/init_spec.lua` (schema defaults/validation/fallbacks, legacy
  migration, F10 merged-config spy regression, command registry),
  `tests/integration_spec.lua` (command registry incl. `PyworksCapabilities`,
  double-setup, config merge), `tests/capabilities_spec.lua`,
  `tests/output_surface_spec.lua`, `./test/container.sh scenarios` (autocmds
  live under real file opens).
