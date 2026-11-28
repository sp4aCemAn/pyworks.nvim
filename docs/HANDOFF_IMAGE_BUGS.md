# HANDOFF — pyworks.nvim: inline graph bugs (tmux/Ghostty/toolbox)

Paste this into a fresh AI session. It contains everything needed to
continue debugging two OPEN image-rendering bugs without prior context.

---

## Your mission

Two bugs remain open after a long, otherwise-successful remediation
session. The infrastructure WORKS — plots render — but:

- **Bug 1 — overlap**: an inline matplotlib plot renders ON TOP of
  buffer text instead of pushing text down. The plot cell is the LAST
  cell (buffer ~39 lines); the image anchors around the cell end
  (top of image ≈ line 36) and covers the `df.plot(...)` / `plt.show()`
  lines.
- **Bug 2 — persistence**: the rendered graph STAYS ON SCREEN when the
  user switches to another tmux window — it paints over the shell and
  other apps' content in those windows. Kitty graphics persist on the
  terminal until explicitly deleted; something isn't deleting them on
  window switch.

Read `AGENTS.md` and `docs/LMS.md` first (repo protocol). Do not redo
the fixes listed at the bottom — they are landed and pushed.

## Environment topology (critical — gotchas everywhere)

Chain: **Ghostty → tmux (host) → toolbox container (fedora-toolbox-44)
→ nvim**.

- Host: Fedora 44, Wayland/GNOME, shared PID namespace with the
  container (host processes visible via `ps`/`/proc` — useful for
  forensics).
- Outer terminal: **Ghostty** (kitty graphics protocol, native support).
- Host tmux: session `main`, 3 windows. `allow-passthrough` is **ON**.
  Socket `/tmp/tmux-1000/default` is **reachable from inside the
  container** (`tmux display-message -p '#S'` works).
- The toolbox container **strips env vars**: `TMUX`,
  `GHOSTTY_RESOURCES_DIR`, `TERM_PROGRAM` do not reach nvim.
  Mitigation lives in `~/.config/nvim/lua/user/options.lua`: when
  `TERM == "tmux-256color"` and `TMUX` is nil, inject a SOCKET-SHAPED
  marker: `("/tmp/tmux-%d/default,0,main,0"):format(vim.uv.getuid())`.
  The value must be socket-shaped because image.nvim shells out to the
  tmux CLI (passthrough check + pane geometry) and the CLI parses the
  first field as the socket path. A bare marker string breaks
  `has_passthrough` (first attempt failed exactly that way).
- nvim python host: `~/.virtualenvs/neovim/bin/python3` (3.12,
  pynvim 0.6.0, jupyter_client 8.10.0) — set in options.lua.
- jupytext 1.19.7: `~/.local/share/pyworks-tools` venv, entry point
  symlinked to `~/.local/bin/jupytext`.
- Test notebook: `~/vsc/test/pythonnotebooks/test_notebook.ipynb`.
  Project venv at `~/vsc/test/pythonnotebooks/.venv` (3.12, ipykernel
  7.4.0, pandas 3.1.1, numpy 2.5.5, matplotlib 3.11.2 +
  matplotlib-inline 0.2.2 — kernel emits image/png fine).
- Kernelspec `test_pythonnotebooks` → that venv's python.
- User's molten config: `~/.config/nvim/lua/user/plugins/moltin.lua`
  (`molten_virt_lines_off_by_1 = true`, `molten_auto_open_output =
  false`, ft = scala+python).
- User's image config: `~/.config/nvim/lua/user/plugins/image.lua`
  (`tmux_show_only_in_active_window = true` — set during this session,
  `window_overlap_clear_enabled = true`, `editor_only_render_when_focused
  = false`, `processor = "magick_cli"`, `scale_factor = 2.0`).
- pyworks molten/image globals: **NO-STOMP as of 7b50314** — molten
  globals apply as defaults-only (set when nil), image.nvim setup is
  skipped when the user's lazy spec has config/opts.

## Runtime vs dev repo (do not confuse)

- Dev repo: `~/vsc/pyworks.nvim`, branch `linux-fixes` (pushed to
  origin). Remote: `git@github:sp4aCemAn/pyworks.nvim.git`.
- The user's RUNTIME nvim loads a separate lazy clone:
  `~/.local/share/nvim/lazy/pyworks.nvim` (detached HEAD — normal for
  lazy). It is currently at `7b50314` — **all this session's fixes are
  live in their runtime**. If a fix "isn't working", FIRST verify this
  clone's commit vs the dev branch tip.

## Bug 1 leads (overlap)

- Mechanism: molten's `ImageNvimCanvas.add_image` (images.py:159-176,
  runtime copy under `~/.local/share/nvim/lazy/molten-nvim/rplugin/
  python3/molten/`) passes `with_virtual_padding: True` → image.nvim
  `lua/image/image.lua:124-151` adds `virt_lines` filler extmarks
  (`reserved_lines` of `{ { " ", "" } }`) at the anchor row.
- Padding evidently is not landing or is mis-sized in the live session.
  Inspect at render time: `vim.api.nvim_buf_get_extmarks(buf, ns, ...,
  { details = true })` on the notebook buffer — look for image.nvim's
  namespace extmarks with `virt_lines`, check their row vs the image
  row, and whether `reserved_lines` matches the image height.
- Check molten's anchor-row choice (`moltenbuffer.py` →
  `show_virtual_output` / images.py position plumbing) — the image top
  appearing ABOVE the cell end suggests the anchor or the tmux pane
  offset (`image/backends/kitty/helpers.lua:147-148`,
  `utils/tmux.lua:get_pane_position`) is off.
- `molten_virt_lines_off_by_1 = true` is set and surviving (verify with
  `:lua print(vim.g.molten_virt_lines_off_by_1)` in their session).
- Fallback knob (already offered to user): `vim.g.molten_image_location
  = "float"` — images only in the output popup, zero inline overlap.
  User prefers inline if fixable.
- Rendering cannot be verified headless (kitty graphics + real UI
  required — same constraint as the F6 concealment spike in
  `docs/UX_MODEL_A_REFACTOR.md`). Verify via user screenshots +
  extmark/state inspection through nvimcp or driven nvim.

## Bug 2 leads (persistence across tmux windows)

- image.nvim `lua/image/utils/tmux.lua`: `is_tmux` (needs the injected
  TMUX marker — verified true), `has_passthrough` (verified true).
- `tmux_show_only_in_active_window = true` is set in the user's
  image.lua and survives (no-stomp). Find WHERE image.nvim consumes it
  (grep `tmux_show_only_in_active_window` in image.nvim lua) and WHICH
  EVENT triggers the hide — likely FocusGained/FocusLost or a draw
  hook. If it depends on nvim focus events, the host tmux needs
  `set -g focus-events on` (NOT yet verified/set).
- The user config comment says the option "(needs visual-activity
  off)" — check image.nvim's README/source for the exact tmux-side
  requirements (`monitor-activity` / `visual-activity`).
- Kitty graphics are placed with persistent placement IDs on the
  Ghostty screen; clearing requires image.nvim to send delete codes
  (kitty `d=1`-style) — verify image.nvim sends them on window switch
  and that tmux relays them (passthrough wrap applies to clears too).
- Reproduction for testing: render a plot (run the pandas cell), switch
  tmux window, screenshot; check `ss -tlnp` kernel ports stay bound;
  check image.nvim state via `require("image").state` if exposed.

## Verification toolkit

- Full test suite: `./run_tests.sh` (baseline: 438 assertions green).
  Single spec: `./run_tests.sh -f name_spec.lua` (needs the `.lua`
  suffix).
- stylua: `~/.local/share/nvim/mason/bin/stylua --check lua/ tests/
  plugin/` (installed via mason). selene is NOT installed locally —
  CI-only.
- Headless `MoltenInit test_pythonnotebooks` works (writes the client
  connection file into `~/.local/share/jupyter/runtime` — that dir must
  exist; pyworks creates it since b334fb2).
- Forensics pattern that worked this session: shared PID namespace —
  `pgrep -af ipykernel`, `/proc/<pid>/environ`, `/proc/<pid>/cwd`,
  molten host process children (`pgrep -P <host_pid>`).
- User's live nvim is reachable via the nvimcp tools (buffer list/read,
  terminal send) — but note WHICH session nvimcp is attached to
  (a fresh embedded instance may have a single unnamed buffer); the
  user's editor runs inside tmux window 1.

## Session history — fixes already landed on linux-fixes (do NOT redo)

- F1–F17 remediation: pip option-lookalike denylist
  (validate_package_names), get_project_paths path anchoring (never cwd
  fallback for bad paths), hermetic python_security_spec + suite-wide
  hermeticity guard (tests/zzz_hermeticity_spec.lua), jupytext probe
  bound 30s→5s, dead code removal (molten ns-cache, utils helpers),
  venv-name plumbing (utils.get_venv_name), detector display dedup,
  PyworksResetReloadGuard in setup(), utils.atomic_file_write, stdlib
  + tkinter/turtle/wsgiref, honest iTerm2 detection, cache TTL override
  honoring, run_tests.sh summary fix, detector kernel-chain +
  auto_init_molten real tests, keymaps assertion fixes.
- Live-debug fixes: molten host venv (`~/.virtualenvs/neovim`) +
  rplugin manifest regeneration; register_molten honest failure
  reporting + retryable attempt flag; read_notebook buffer-unlock fix
  (blank-notebook reopen bug); jupyter runtime dir ensured in setup()
  (ENOENT on kernel-<id>.json); molten/image no-stomp contract
  (7b50314).
- All pushed. CHANGELOG [Unreleased] carries the user-visible entries;
  docs/internals/{packages,environment,notebooks,execution}.md updated.

## Conventions (from AGENTS.md — read it)

Tabs/120 cols (stylua), `vim.validate` on public APIs, commands in
setup(), plenary specs in `tests/*_spec.lua`, `M._name` test hooks,
CHANGELOG `[Unreleased]` per user-visible change, matching
`docs/internals/<flow>.md` update per flow change, update
`docs/LMS.md` STATE before ending the session, no pushes/PRs unless the
user asks (the user has been approving pushes this session).

## Open questions for the user (ask, don't assume)

- For bug 1: inline-with-padding vs float-only rendering preference
  (float knob already offered).
- For bug 2: are they OK adding `set -g focus-events on` + possibly
  `monitor-activity off` to host tmux config if the fix requires it?
