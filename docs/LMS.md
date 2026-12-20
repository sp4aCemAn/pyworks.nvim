# pyworks.nvim — Language-Model Session Memory (LMS)

> **Purpose**: context bootstrap for a fresh AI chat with zero history.
> **Protocol**: read this file FIRST; update the STATE and ACTIVE THREADS
> sections BEFORE ending any session that changed something meaningful.
> Keep it lean — prune stale entries, date everything, link don't inline.

Last updated: 2026-12-19

## Current state (2026-12-19)

- **Graph/image output redesign Slices 1a/1b/1c + 2 committed on `staging`**
  (model deepseek-v4.1-flash; `d78590d` was Slice 2 + remediation; nothing
  pushed): config schema/validation, capability report
  (`:PyworksCapabilities`), surface resolver, header colors, visibility
  policy, reserved inline figure blocks, inspector/health.
- **Intermittent figure persistence fix merged into `staging@020001d`**
  (`ws/vis-fix-core` + `ws/vis-fix-render` + docs): poll timer keeps alive for
  any live/pending image object, compares tmux window **and pane**, non-shallow
  `image:clear(false)` (stops overlap-scheduler resurrection), retries failed
  clears/renders, window/tab/buffer visibility events, hidden/detached buffers
  park offscreen instead of rendering screen-absolute over dashboards;
  `MoltenDeinitPost` cleanup targets `ev.buf` consistently. Docs:
  `docs/internals/execution.md`; tests pass (host), human tmux/Ghostty eyeball
  checklist still pending (switching tmux windows/panes + snacks dashboard).
- **Container e2e verified 2026-12-19**: build + warm + `./test/container.sh e2e`
  run clean on staging@d78590d, `e2e.status = 2` (7/9; two known-upstream Molten
  failures). Re-run after `020001d` blocked because Docker daemon was stopped;
  image/sandbox state preserved.

## What this project is

Neovim plugin (Lua) for zero-config Python notebook work: venv management
(uv/pip), import-based package detection + installation, `.ipynb` editing via
jupytext CLI, cell execution through Molten + image.nvim. POSIX-only,
Neovim ≥ 0.10. Entry points: `plugin/pyworks.lua` (autocmds) and
`lua/pyworks/init.lua` (setup/commands). Full module map: `AGENTS.md`.

## Current state (2026-12-08)

- **2026-12-08 — eval F2 FIXED (HIGH) on `lspcleanup`**: 4 slices, each
  its own commit (`1787618..5beaa62`, local-only on top of pushed
  `origin/lspcleanup@528d16c`) — (1) run-all base case now revalidates
  buffer identity + live cell model before the post-last-cell park (a
  switch/stale-edit during the final wait skips the park instead of
  hijacking the foreign cursor or throwing "Invalid cursor line"); (2) 3
  red→green regressions in keymaps_spec (spy on `ui.enter_cell` — headless
  message capture has no API here); (3) `ui.enter_cell` clamps
  `marker_line` to the live buffer BEFORE use — the key subtlety:
  `vim.fn.append(lnum)` maps `lnum > line_count` to the CURRENT line (gN),
  so the old code could drop the append blank line at the cursor; trailing
  next_line clamp is defense-in-depth (2 new ui_spec tests, incl. an
  intermediate-version red proving the marker_line clamp is required);
  (4) docs/ledger. Remaining on `lspcleanup` alone: 1 HIGH (F1 create.lua
  unguarded `:edit`) / 18 MED / 17 LOW — F1 is already fixed on
  `linux-fixes` (guard + create_spec coverage) and on the reconciled branch.
- **2026-12-08 — full-code eval COMPLETED (no code changed)**: graded
  report + findings ledger at
  `docs/internals/evals/2026-12-08-code-eval.md`. Verdict ≈7.3/10,
  architecture 7/10 (consistent with the 2026-11-14 B). 37 findings
  open — 2 HIGH (`commands/create.lua` unguarded notebook `:edit`
  bypassing recursion_guard; `keymaps.lua` run-all base case missing
  buffer revalidation), 18 MED, 17 LOW. Triage queue = the ledger.
- **v0.4.0 full-review remediation sweep COMPLETE** on branch `lspcleanup`
  (commits `f592b02..eb44800`, stacked on the F1-F6 work; pushed as
  `origin/lspcleanup@528d16c`).
  17 slices: atomic .ipynb save; reload safety (`!`-forced); run-all guard +
  per-iteration revalidation; installed-packages cache fix (pattern
  invalidation + per-project keys); dead-code deletion (check_compatibility,
  wrap, PERSISTENT_JUPYTEXT, dead gates); package-name validation on every
  exec path (+ pip option guard); typosquat lexicographic tie-break;
  uv-aware jupytext install; md_view window lifecycle + no fold churn;
  cell-model memoization (818ms→30ms fold pass); kernels + packages chain
  fully async (UI never blocks on probes); stderr surfacing + bounded
  `:wait()` everywhere; `packages.sync_scope` config (Colab-style
  per-project missing packages); `<leader>jm` format key (jfm alias);
  support-module polish; commands into `setup()`; version 0.4.0 + upstream
  dep refs; docs refreshed.
- Gates: container `unit` ALL green (~380 tests), `scenarios` 17/17,
  `e2e` 7/9 — the 2 red steps remain the KNOWN-UPSTREAM Molten bug
  (thread #2). stylua clean; selene left to CI on `lspcleanup` (0/0
  locally on `linux-fixes`, below).
- Two NEW gotchas added to AGENTS.md from this sweep: LuaJIT `(...)?`
  pattern quirk; locals-must-precede-callers (the latter was CAUGHT BY THE
  E2E SMOKE as a real nil-call on the file-open path — keep that run honest).
- Everything about running/testing: `test/README.md` +
  `test/ENVIRONMENT_PLAN.md` (design, findings, security posture).

### 2026-11-28 — branch `linux-fixes` (pushed as `origin/linux-fixes@070ad08`)

- **Repo cleanup pass (2026-11-28, branch `linux-fixes`)** on top of the
  remediation work. ~45 commits in P0–P4 slices, each fix+test, full suite
  green, stylua+selene 0/0 (selene now installed locally). Highlights:
  **9 real-bug fixes** (`:PyworksReloadNotebook!` bang, `:Lazy sync` shadowed
  flag, create.lua notebook `:edit` guard, run-all Out[N] baseline sampled
  after dispatch, `[markdown]`-in-title toggle mangling, per-project
  jupytext cache key, md_view disable-path opt leak, state atomic-write
  hardening, install_essentials validator bypass + `use_uv` honored);
  **conservative dead-code sweep** (deleted `detect_notebook_language`,
  4 unused `M._*` hooks, 10 dead `utils` helpers, `jupytext.configure_jupytext_nvim`,
  4 no-writer cache TTLs + orphan `invalidate("venv_check")`; kept-and-annotated
  the plausibly-useful unwired APIs with `UNWIRED` notes); **`vim.validate`
  sweep** across notifications/detector/cell_engine/init/lsp/jupytext/ui/
  packages/error_handler; **config-driven keymap schema** (`setup{ keymaps =
  { <action_id> = lhs|false } }`, prefix-free defaults, jfm alias dropped,
  insert-md → `jA`/`jB`); unified debug switch via `notifications.is_debug()`
  (honors config OR `vim.g.pyworks_debug`) + `notifications.debug()`; corrected
  the false `tbl_deep_extend` doctrine + AGENTS ns-cache claim; rebaselined
  detection.md anchors; **hygiene**: owner `jeryldev→sp4aCemAn` in live install
  snippets, untracked `notes_archive*.tar.gz`, deleted `lua51.yml`, CI runs on
  the active branch + format-checks `plugin/`, XDG-isolated `minimal_init` +
  honest hermeticity canary. New regression tests throughout (state_spec,
  create_spec validate_filename, keymaps schema, etc.).

- **Deferred (open threads below)**: version-label drift (0.4.0 vs ~30 "v0.4.1"
  comments) awaits a release decision; detector current-buffer contamination on
  path-driven flows; integration_spec de-dup vs dedicated specs; python.lua
  async install/venv chain coverage; PR `linux-fixes → main` (branch pushed to
  `origin/linux-fixes`; PR not opened pending the user).

## Prior state (2026-11-22)

- **`linux-fixes` branch COMPLETE** (local, on top of lspcleanup@4403642,
  25 commits): full remediation of the 2026-11-22 re-review findings
  (F1–F17) + the 2026-11-22 Molten-registration debug session. Highlights:
  pip option-lookalike denylist layer in
  `validate_package_names` (charset-valid names like `extra-index-url`
  now rejected); `get_project_paths` anchors at the GIVEN path (never
  cwd-fallback for bad paths — that bug spawned a real `.venv` in the
  repo root during test runs); `python_security_spec` is hermetic with a
  repo-root canary; `tests/zzz_hermeticity_spec.lua` guards the whole
  suite; jupytext import probe bounded 30s→5s and the create-notebook
  poll no longer re-probes per tick; dead code removed (molten ns-cache
  machinery, 3 utils helpers, plugin/ comment rot, b:python3_host_prog);
  venv messages show the REAL resolved venv_path
  (`utils.get_venv_name` plumbs `preferred_venv_name`, previously config
  theater); detector display logic deduped into
  `report_project_and_venv`; `PyworksResetReloadGuard` registers in
  setup(); `utils.atomic_file_write` + notebook creation adopts it;
  stdlib list + tkinter/turtle/wsgiref; iTerm2 no longer claims kitty
  protocol; cache stats/get honor per-entry TTL (`~=` not `or`) and
  eviction honestly named FIFO; run_tests.sh summary reachable; detector
  kernel chain + auto_init_molten unit tests replace pendings;
  keymaps_spec assertion-free tests now assert.
- **Molten registration debug (2026-11-22, user-live)**: root cause was
  the 3-step chain documented in execution.md ("The registration chain")
  + the AGENTS.md gotcha — user's host python had no pynvim, rplugin.vim
  was empty (build ran without pynvim), ft-gated molten was off rtp.
  Fixed on BOTH sides: user's `options.lua` now points
  `python3_host_prog` at `~/.virtualenvs/neovim/bin/python3` (3.12 venv
  with pynvim 0.6 + jupyter_client; created via plain venv — host has NO
  uv), moltin.lua ft gate widened to `{"scala","python"}`, manifest
  regenerated after a `lazy.load` force-load; and pyworks'
  `register_molten` now reports the pynvim blocker honestly, latches its
  attempt flag only on success, and returns in-flight success on repeat
  checks. `:MoltenInit` verified present in a fresh headless session.
- **Images in tmux+toolbox fixed (2026-11-27, user-live)**: chain was
  Ghostty (kitty-graphics OK) → tmux (allow-passthrough already ON) →
  toolbox container → nvim. The toolbox strips the TMUX env var, so
  image.nvim (`utils/tmux.lua: is_tmux = vim.env.TMUX ~= nil`) sent RAW
  kitty sequences that tmux ate. Fix in user's options.lua: when
  TERM=tmux-256color and TMUX missing, inject a SOCKET-SHAPED marker
  ("/tmp/tmux-<uid>/default,0,main,0") — socket-shaped because
  image.nvim shells out to the tmux CLI (passthrough check + pane
  geometry) and the CLI parses the first field as the socket path; the
  host socket is reachable from the container. A bare marker string
  ("toolbox-passthrough") BREAKS has_passthrough — first attempt
  failed exactly that way. Verified headlessly: is_tmux + has_passthrough
  + pane_position all green under TERM=tmux-256color.
- **MoltenInit ENOENT fixed (2026-11-27 23:16, user-live)**: every
  :MoltenInit failed with `[Errno 2] .../jupyter/runtime/kernel-<id>.json`
  — the runtime DIR never existed (jupyter_client 8.x doesn't mkdir it;
  only jupyter CLI apps do) and the kernel was orphaned while running.
  Fixed in pyworks (runtime dir ensured in setup() + kernel creation,
  detector.ensure_jupyter_runtime_dir) and on the host (mkdir 0700).
  Verified: headless MoltenInit writes the connection file cleanly.
  Also fixed this session: kernelspec pointed at a since-deleted
  project .venv — recreated at the exact path (3.12 + ipykernel 7.4).
- **Blank-notebook bug fixed (2026-11-27, user-live)**: notebooks whose
  conversion had failed once reopened BLANK + json + locked — the JSON
  fallback's `modifiable=false` survived `:edit`'s wipe and blocked the
  refired BufReadCmd's writes. Fix: read_notebook unlocks before any
  write (invariant + tests in notebooks.md / jupytext_spec). USER ENV:
  jupytext 1.19.7 installed via `~/.local/share/pyworks-tools` venv,
  entry point symlinked to `~/.local/bin/jupytext`; notebook verified
  opening converted (percent, ft=python) on BOTH open and re-open paths.
- **USER'S INSTALLED COPY IS A SEPARATE LAZY CLONE**:
  `~/.local/share/nvim/lazy/pyworks.nvim` = clone of
  github.com/sp4aceman/pyworks.nvim, detached at 329958e — it does NOT
  track the dev repo and only gets fixes when the branch is PUSHED and
  lazy updates it (or the user points the spec at the dev path). Any
  "fixed but user still sees it" mismatch: check this first.
- Gates on the branch: full local suite ALL GREEN (exit 0, ~340 checks),
  repo-root stays clean (hermeticity canary green; XDG now isolated in
  minimal_init). stylua 2.6.0 CLEAN via mason incl. `plugin/`. **selene now
  installed locally — 0 errors / 0 warnings** (deps:208 shadow + keymaps mixed-
  table both fixed). e2e 7/9 known-upstream baseline untouched.

## Decisions (dated, with rationale pointers)

- **2026-11-16** — **v0.4.0 remediation sweep adopted**: every HIGH/MEDIUM/
  LOW finding from the fresh full review got its own slice+commit+tests
  (17 commits); no backlog left. Key calls: version canonicalized DOWN to
  0.4.0 (next-minor scheme, not pyproject's stray 1.0.0); deps point at
  upstream molten/image (2026-11-15 decision finally applied to
  lazy.lua/README/doc); `packages.sync_scope = "project"` default for
  Colab-like per-project missing packages; `:PyworksAdd`-style option
  smuggling (`--index-url`) is a charset-validation concern, not shell
  injection (array argv).
- **2026-11-16** — **Model A "Folded Notebook" adopted** after S5/S9
  investigation proved jupytext percent CANONICALLY comments markdown cells
  and `pythonComment` makes syntax-region md highlighting dead on real
  buffers. Doctrine: percent script IS the buffer; notebook feel from
  presentation chrome (folds, matchadd concealment, virt text); **single
  buffer** (no scratch/split editors); md UX = inline concealment. The S10–
  S12 patches restructured into the **F1–F6 foundation refactor** — brief,
  verified facts, acceptance criteria, slice checklist:
  **`docs/UX_MODEL_A_REFACTOR.md`**. markdown_hl.lua (S5) is superseded;
  F5 removes it. Next session executes F1.
- **2026-11-16** — `notebooks.lsp` default = `"silence"`: filter
  publishDiagnostics inside markdown regions rather than detach; keeps
  completion, kills the cascade. Region = content lines only (markers stay
  python). Detach implemented via LspAttach + `client:detach_buffer`
  (0.11) / `vim.lsp.buf_detach_client` (0.10). Flow doc:
  `docs/internals/notebooks.md` ("LSP & markdown ergonomics"). DONE in
  F4: the region source is now `core/cell_model.lua` (`markdown_regions`).

- **2026-11-14** — Full code review graded the repo B; findings drove the
  subsequent work. Report was chat-only; key items are in AGENTS.md's
  "Known open bugs" list.
- **2026-11-14** — Test env = Docker (host is macOS; podman-compatible via
  `CONTAINER_RT`), repo-local sandbox at `test/.sandbox/` (gitignored).
  Never mount host `$HOME`. Rationale: `test/ENVIRONMENT_PLAN.md`.
- **2026-11-15** — Deps move from `jeryldev/*` forks to upstream
  (`benlubas/molten-nvim`, `3rd/image.nvim`). The test env already uses
  upstream. **DONE 2026-11-28**: lazy.lua, README/doc/examples install
  snippets corrected to upstream + owner `sp4aCemAn` (CHANGELOG history left).
- **2026-11-15** — Typosquat guard: content-derived package names are
  hard-blocked on auto-install paths (`is_typosquat`, normalized
  Levenshtein ≤2 vs curated `popular_packages`); `:PyworksAdd` warns but
  proceeds. `popular_packages` is SECURITY-CRITICAL — see AGENTS.md.
- **2026-11-15** — recursion_guard no longer touches `vim.g.molten_tick_rate`
  (Molten caches it once; the mechanism was a no-op-or-poison). Guard +
  debounce + `is_reloading()` checks are the real E132 protection.
- **2026-11-15** — Security posture for test runs: containers run as host
  uid, `--cap-drop ALL`, `no-new-privileges`, repo READ-ONLY mount, tests on
  an `--internal` network (no egress; loopback intact for kernel zmq).
  **`warm` is the only network-privileged step and MUST run before
  unit/scenarios/e2e on a cold sandbox** (they install nothing; e2e's uv
  fixture install runs `--offline` off the warm-seeded cache).

## Active threads / open issues

1. **Graph persistence fix on `staging@020001d` — human tmux/Ghostty
   verification pending**: overlap fixed by reserved inline blocks (Slice
   1c); intermittent tmux window/pane/dashboard persistence fixed by the
   visibility poll/clear/guard work (see current state). Verify in the live
   Ghostty → tmux → toolbox chain: switch tmux windows/panes with
   `focus-events` off/on, open snacks dashboard over a figure buffer, scroll/
   close nvim; `:PyworksOutputDebug [json]` shows `active_pane`,
   `pane_matches`, `effective_poll_ms`, `fallback_timer`. Background:
   `docs/HANDOFF_IMAGE_BUGS.md`.
2. **KNOWN-UPSTREAM (red e2e steps)**: vanilla Molten receives only the
   first 2–3 iopub messages inside a headless pynvim host; `stream` output
   never arrives. Repro + elimination matrix (ipykernel 6/7, pyzmq 26/27,
   kernel venv contents all exonerated; standalone jupyter_client works) in
   `test/ENVIRONMENT_PLAN.md` findings §4. Next action: upstream issue with
   `test/env/e2e_smoke.lua` as repro. Also verify once in an interactive
   `shell` session (headless may be the differentiator). **7/9 is the
   baseline — any run-all/polling change must keep exactly that.**
3. **`linux-fixes` PUSHED 2026-11-27** (`329958e..9137175`, fast-forward
   onto the branch the user's lazy clone was pinned at). User runs
   `:Lazy update pyworks.nvim` to pick up the lock fix + registration
   fix in their runtime. lspcleanup commits are included in the branch
   history; no PRs until the user asks.
4. **Interactive eyeball of F6 concealment** on the user's real config:
   cursor motion through the hidden prefix & insert-boundary UX cannot be
   asserted automatically (spike finding #1c); tweak `concealcursor`/scope
   or flip `md_conceal` default based on that report. NOTE: 2026-11-28 cleanup
   made all `<leader>j*` bindings remappable via `setup{ keymaps = {...} }`.
5. **Warm cache before container runs on a cold sandbox** (`warm` is the
   only network-privileged step). Never mount host `$HOME`.
6. **Container re-run + CI exercise recommended** after the 2026-11-28 cleanup:
   suite is green locally (host nvim + local selene/stylua), but the 4-way
   matrix (push/PR) is the final gate. `linux-fixes` added to CI push triggers.
7. **OPEN (cleanup deferred)**: version-label drift — `pyproject/init/doc/README`
   say **0.4.0** while ~30 code/doc comments say **v0.4.1** with no `[0.4.1]`
   CHANGELOG cut; decide cut-vs-strip before release. Also: detector path-driven
   flows still read `vim.bo`/current buffer (should thread `bufnr`); integration
   spec duplicates 4 dedicated specs; python.lua async install chain lacks
   coverage.
8. **Triage eval findings ledger** (2026-12-08,
   `docs/internals/evals/2026-12-08-code-eval.md`): ~~2 HIGH~~ → 1 HIGH
   (F1 create.lua) / 18 MED / 17 LOW open (F2 fixed 2026-12-08; F1 fixed on
   `linux-fixes` — the ledger on `lspcleanup` still lists F1 open).
   Doctrine: each fix gets its own commit + tests, an AGENTS.md "Known
   open bugs" history entry, and its ledger row struck — no drive-by
   fixes.

## Where things live

| Need                                   | Look at                                                         |
| -------------------------------------- | --------------------------------------------------------------- |
| Commands/style/architecture for agents | `AGENTS.md`                                                     |
| Run the tests                          | `./test/container.sh --help`, `test/README.md`                  |
| Why the env looks like this + findings | `test/ENVIRONMENT_PLAN.md`                                      |
| Model A refactor brief + F1–F6 checklist | `docs/UX_MODEL_A_REFACTOR.md`                                 |
| Vim help (user-facing)                 | `doc/pyworks.txt` (`:help pyworks`)                             |
| User-visible change notes              | `CHANGELOG.md` under `[Unreleased]`                             |
| Scenario fixtures                      | `test/create_test_scenarios.sh` (auto-regenerated in-container) |

## Etiquette for updating this file

- Date every state change; delete bullets once their topic ships or dies.
- Never record secrets/tokens here.
- If a bullet needs more than ~4 lines, move it to its topical doc and link.
- Behavior/flow changes: update the matching `docs/internals/<flow>.md` in
  the same session (anchors + invariants must not rot).
