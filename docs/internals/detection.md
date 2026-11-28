# File detection & routing

Everything that happens when a file enters the editor flows through five
autocmds in `plugin/pyworks.lua` plus the detector.

## Autocmd routing table

| Event | Pattern | Location | What it does |
|---|---|---|---|
| BufReadPost, BufNewFile | `*.py` | plugin/pyworks.lua:19 | defer 100ms → `detector.on_file_open(full_path)` (the `*.py` pattern is the only gate — every Python file IS a project, no `is_pyworks_project` check exists since v0.4.0) |
| BufWritePost | `*.py`, `*.ipynb` | plugin/pyworks.lua:44 | defer 100ms → `detector.rescan_imports` (detector.lua:481) |
| FileType | `python` | plugin/pyworks.lua:57 | per-buffer one-shot (`b:pyworks_filetype_setup_done`): keymaps + UI setup; for `.ipynb` names → `detector.handle_python_notebook` on a short defer |
| LspAttach | — | plugin/pyworks.lua:131 | notebook detach-mode hook (notebooks.md) |
| SessionLoadPost | — | plugin/pyworks.lua:255 | MoltenDeinit all notebooks, then sequential deferred reloads |
| BufWinEnter | `*.ipynb` | plugin/pyworks.lua:339 | notebook fallback: if buffer empty/raw-JSON → guarded reload (notebooks.md) |

Note `*.ipynb` is deliberately NOT in the BufReadPost pattern: jupytext's
BufReadCmd owns notebook *reading*; the FileType handler owns notebook
*post-processing*.

## detector.on_file_open — the chokepoint (detector.lua:16)

```
on_file_open(path)
 ├─ absolutize path
 ├─ processing lock: state KEY "processing_<path>"  (detector.lua:29)
 │    └─ cleared by clear_processing_flag() (detector.lua:37), invoked even
 │       when the routed handler throws
 ├─ pcall route:  ext == ipynb → handle_notebook (detector.lua:77)
 │                ext == py or ft == python → handle_python (detector.lua:453)
 └─ errors → notification, flag still cleared (detector.lua:65)
```

`handle_python` (detector.lua:453): `python.setup_python_host()` → compute
project paths → if no venv: WARN + hint + stash `b:pyworks_filepath`,
**return** (never auto-creates on open) → else `python.handle_file()` +
`auto_init_molten()` (detector.lua:356).

`handle_notebook` (detector.lua:77) first checks
`jupytext.ensure_jupytext(filepath)` (jupytext.lua:151 → `is_jupytext_installed`
line 22, cached 1h **per project**) then delegates to `handle_python_notebook`
(detector.lua:468), which mirrors handle_python with notebook wording.

## Project root resolution (utils.lua)

- `get_project_paths(filepath)` utils.lua:25 — memoized cache, then: project
  `.venv` → `$VIRTUAL_ENV` → `$CONDA_PREFIX` → `<dir>/.venv`. **Never export
  VIRTUAL_ENV into pyworks' env in tests** — the fallback leaks the venv
  (documented in test/ENVIRONMENT_PLAN.md).
- `find_project_root(start_dir)` utils.lua:130 — walk up checking an *ordered
  marker list* (.venv first, `.git` near-last); fallback: cwd if the dir is
  under cwd, else the dir itself.
- `detect_project_type` utils.lua:87 — heuristic chain manage.py→Django,
  app.py→(grep Flask/streamlit), main.py→(grep fastapi), dvc.yaml, mlflow.yaml,
  pyproject.toml, setup.py, requirements.txt, environment.yml/conda.yaml.
- `get_venv_name()` utils.lua:17 — the configured venv dir name
  (`python.preferred_venv_name`, default `.venv`); never hardcode `.venv` in
  messages/probes.
- **Doctrine (v0.4.0):** `find_project_root` always resolves (fallback: cwd if
  the dir is under cwd, else the dir itself) — every Python file IS a project
  (zero-config). The old "project-only" gates in the plugin loader were dead
  code and were removed.

## Invariants

- The `processing_<path>` flag must always be cleared (finally pattern,
  detector.lua:37/65) or that path is blackholed for the session.
- Detection must never block the UI: all probes are async
  (`utils.async_system_call`) since v0.4.0 — kernel listing/matching and
  kernel creation are callback-based; user-invoked diagnostics
  (`:PyworksDiagnostics`/`:checkhealth`) may still block briefly but are
  bounded by explicit timeouts.
- The FileType handler is once-per-buffer; anything re-run per enter goes in
  BufWinEnter handlers with the recursion guard (notebooks.md).

## Covered by

- `./test/container.sh scenarios` — 17 fixtures asserting root/type/
  notification per project style (test/env/run_scenarios.lua).
- `tests/detector_spec.lua`, `tests/utils_spec.lua`.
