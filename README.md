# pyworks.nvim

**Zero-configuration Python notebook development for Neovim**

A Neovim plugin that provides automatic environment setup, package detection, and code execution for Python projects and Jupyter notebooks.

> ⚠️ **Active Development**: This plugin is under active development and may introduce breaking changes between versions. Check the [CHANGELOG](CHANGELOG.md) for migration guides when updating.

## Features

- **Zero Configuration** - Just open files and start coding
- **Auto Environment Setup** - Creates and manages virtual environments automatically
- **Smart Package Detection** - Detects and installs missing packages from imports
- **Jupyter Notebook Support** - Edit .ipynb files as naturally as .py files
- **Molten Integration** - Execute code cells with Jupyter-like experience
- **Inline Plots** - Display matplotlib output directly in Neovim
- **Cell Folding & Numbering** - Collapse/expand cells and see cell numbers inline
- **Execution Status Tracking** - Cell numbers turn green when executed, red when unrun
- **Project-Based Activation** - Only runs in actual project directories

## Requirements

- Neovim ≥ 0.10.0 (uses `vim.system()` and `vim.uv` APIs)
- Python 3.8+
- `jupytext` CLI (automatically installed by pyworks)
- Optional: [`uv`](https://github.com/astral-sh/uv) for faster package management (10-100x faster than pip)

## Installation

### With [lazy.nvim](https://github.com/folke/lazy.nvim)

Create `~/.config/nvim/lua/plugins/pyworks.lua`:

```lua
return {
  {
    "sp4aCemAn/pyworks.nvim",
    config = function()
      require("pyworks").setup()  -- See Configuration section for options
    end,
    lazy = false,
  },
}
```

Dependencies (`benlubas/molten-nvim`, `3rd/image.nvim`) are declared in pyworks' `lazy.lua` and installed automatically.

Pyworks automatically:
- **Handles .ipynb files directly** - Uses jupytext CLI to convert notebooks to percent-style Python (`# %%`)
- **Detects jupytext CLI** - Checks PATH and common venv locations
- **Provides graceful fallback** - If jupytext CLI isn't installed, notebooks open as read-only JSON with helpful messages guiding you to run `:PyworksSetup`

### Terminal Requirements for Images

For inline plot/image display:
- **Kitty terminal** (recommended) - `brew install --cask kitty`
- **Ghostty** or **WezTerm** (alternative) - Support the Kitty graphics protocol
- **tmux** requires `set -g allow-passthrough on` (and `set -g focus-events on`
  for event-driven hiding). Pyworks repairs a container-stripped `TMUX`/`TMUX_PANE`
  automatically and reports the exact tmux fixes.
- **ImageMagick** (`magick`) is required by image.nvim's default processor.
- Unsupported terminals (e.g. iTerm2) are reported honestly by
  `:PyworksCapabilities` / `:checkhealth pyworks` with exact fixes; figures
  fall back to placeholders while artifact actions still work.

## Quick Start

### Creating Notebooks

```vim
" Create Python file with cells
:PyworksNewPython analysis
" → Creates analysis.py with cell markers

" Create Jupyter notebook
:PyworksNewPythonNotebook report
" → Creates report.ipynb
```

### Typical Workflow

1. **Create a notebook**:
   ```vim
   :PyworksNewPython ml_model
   ```

2. **Write code** (cells marked with `# %%`):
   ```python
   # %%
   import numpy as np
   import pandas as pd

   # %%
   data = pd.read_csv('data.csv')
   print(data.head())
   ```

3. **Execute code**:
   - `<leader>jl` - Run current line (auto-initializes kernel on first use)
   - `<leader>jj` - Run cell and move to next (Shift+Enter in Jupyter)

4. **Create new cells**: `<leader>ja` / `jb` / `jA` / `jB` (above/below, code/markdown)

5. **Package management**:
   - Missing packages detected automatically
   - Press `<leader>pi` to install missing packages
   - Or use `:PyworksAdd numpy pandas matplotlib`

## Key Bindings

### Cell Execution

| Keymap       | Mode   | Description                      |
| ------------ | ------ | -------------------------------- |
| `<leader>jl` | Normal | Run current line (auto-inits kernel) |
| `<leader>jr` | Visual | Run selection                    |
| `<leader>jj` | Normal | Run cell and move to next        |
| `<leader>jk` | Normal | Run cell without moving cursor (stay in place) |
| `<leader>jR` | Normal | Run all cells sequentially (waits for each) |

### Cell Selection & Navigation

| Keymap       | Mode   | Description              |
| ------------ | ------ | ------------------------ |
| `<leader>jv` | Normal | Visual select current cell |
| `<leader>j]` | Normal | Next cell                |
| `<leader>j[` | Normal | Previous cell            |
| `<leader>jg` | Normal | Go to cell N (works without running cells) |

### Output Management

| Keymap       | Description              |
| ------------ | ------------------------ |
| `<leader>jd` | Clear cell output        |

### Cell Creation

| Keymap        | Description                   |
| ------------- | ----------------------------- |
| `<leader>ja`  | Insert code cell above        |
| `<leader>jb`  | Insert code cell below        |
| `<leader>jA`  | Insert markdown cell above    |
| `<leader>jB`  | Insert markdown cell below    |

### Cell Operations

| Keymap       | Description                |
| ------------ | -------------------------- |
| `<leader>jt` | Toggle cell type (code ↔ markdown) |
| `<leader>jJ` | Merge with cell below      |
| `<leader>js` | Split cell at cursor       |
| `<leader>jm` | Format markdown cell (via `notebooks.md_formatter`) |

### Cell Folding & UI

| Keymap        | Description                    |
| ------------- | ------------------------------ |
| `<leader>jf`  | Toggle cell folding on/off     |
| `<leader>jc`  | Collapse current cell          |
| `<leader>jC`  | Collapse all cells             |
| `<leader>je`  | Expand current cell            |
| `<leader>jE`  | Expand all cells               |
| `<leader>jn`  | Refresh cell numbers           |

### Kernel Management

| Keymap       | Description         |
| ------------ | ------------------- |
| `<leader>mi` | Initialize kernel   |
| `<leader>mr` | Restart kernel      |
| `<leader>mx` | Interrupt execution |
| `<leader>mI` | Show kernel info    |

### Package Management

| Keymap       | Description                   |
| ------------ | ----------------------------- |
| `<leader>pi` | Install missing packages      |
| `<leader>ps` | Show package status           |

### Cell Operation Commands

For `skip_keymaps` users who prefer command-based workflows:

| Command                    | Description                          |
| -------------------------- | ------------------------------------ |
| `:PyworksNextCell`         | Move to next cell                    |
| `:PyworksPrevCell`         | Move to previous cell                |
| `:PyworksInsertCellAbove`  | Insert code cell above               |
| `:PyworksInsertCellBelow`  | Insert code cell below               |
| `:PyworksToggleCellType`   | Toggle cell type (code/markdown)     |
| `:PyworksMergeCellBelow`   | Merge with cell below                |
| `:PyworksSplitCell`        | Split cell at cursor                 |
| `:PyworksRunCell`          | Run the current cell                 |
| `:PyworksRunCellAdvance`   | Run the current cell and advance     |

## Commands

### Notebook Creation

| Command                            | Description                        |
| ---------------------------------- | ---------------------------------- |
| `:PyworksNewPython [name]`         | Create Python file with cells      |
| `:PyworksNewPythonNotebook [name]` | Create Python Jupyter notebook     |
| `:PyworksFormatMarkdownCell`       | Format md cell under cursor (async) |

### Environment Management

| Command                  | Description                                     |
| ------------------------ | ----------------------------------------------- |
| `:PyworksSetup`          | Create venv and install essential packages      |
| `:PyworksStatus`         | Show package status (imports/installed/missing) |
| `:PyworksDiagnostics`    | Run diagnostics (environment, plugins, capability, cache) |
| `:PyworksCapabilities [json]` | Report graph/image capability verdict + exact fixes |
| `:PyworksOutputDebug [json]` | Dump output placement/tmux visibility diagnostics |
| `:PyworksHelp`           | Show all commands and keymaps                   |
| `:PyworksReloadNotebook` | Reload notebook (useful after session restore)  |

### Package Management

| Command                     | Description                              |
| --------------------------- | ---------------------------------------- |
| `:PyworksSync`              | Install missing packages from imports    |
| `:PyworksAdd <packages>`    | Add packages to venv                     |
| `:PyworksRemove <packages>` | Remove packages from venv                |
| `:PyworksList`              | List all installed packages              |

## Configuration

All settings are optional. Here are the available options with their defaults:

```lua
require("pyworks").setup({
  -- Python environment settings
  python = {
    use_uv = true,                -- Use uv for faster package management (10-100x faster than pip)
    preferred_venv_name = ".venv",
    auto_install_essentials = true,
    essentials = { "pynvim", "ipykernel", "jupyter_client", "jupytext", "numpy", "pandas", "matplotlib" },
  },

  -- Package detection settings
  packages = {
    -- Patterns for detecting custom/local packages (won't suggest installing these)
    custom_package_prefixes = {
      "^my_", "^custom_", "^local_", "^internal_", "^private_",
      "^app_", "^lib_", "^src$", "^utils$", "^helpers$",
    },
  },

  -- Cache TTL in seconds
  cache = {
    kernel_list = 60,
    installed_packages = 300,
  },

  -- Notification settings
  notifications = {
    verbose_first_time = true,
    silent_when_ready = true,
    show_progress = true,
    debug_mode = false,
  },

  -- Cell delimiter pattern (e.g. "# COMMAND ----------" for Databricks)
  cell_marker = "# %%",

  -- Notebook editing behavior (percent-format .ipynb buffers)
  notebooks = {
    lsp = "silence",            -- "silence": drop LSP diagnostics that point
                                -- inside markdown cells (keeps completion);
                                -- "detach": detach all LSP clients from
                                -- notebook buffers; "attach": status quo
    md_formatter = { "pandoc", "-f", "gfm", "-t", "markdown" },
                                -- argv used by :PyworksFormatMarkdownCell /
                                -- <leader>jm; any stdin->stdout formatter works
    md_conceal = true,          -- hide the markdown "# " comment prefix inline
                                -- (the cursor line always shows it, so editing
                                -- stays honest)
    md_fold_default = false,    -- open notebooks with markdown cells folded
                                -- (code cells stay expanded)
  },

  -- Image rendering (for inline plots)
  image = {
    enabled = true,
    backend = "auto",                  -- "auto"|"kitty"|"sixel"|"ueberzug"|"none"
    overlap_clear = true,              -- window_overlap_clear_enabled
    tmux_active_window_only = true,    -- tmux_show_only_in_active_window
    tmux_poll_ms = 500,                -- tmux window/pane poll (slow safety poll when focus-events on)
    tmux_toolbox_repair = "auto",      -- derive stripped TMUX/TMUX_PANE in containers
    max_width = 150,
    max_height = 40,
  },

  -- Output surfaces (per-kind; inline is a first-class option)
  output = {
    surfaces = {
      text = "inline",                 -- "inline"|"float"|"split"|"none" (Molten era: inline)
      error = "float",                 -- "inline"|"float"|"split"|"notify"|"none"
      image = "inline",                -- "inline"|"placeholder"|"float"|"split"|"none"
    },
    inline = { mode = "reserve", max_text_lines = 500, max_height = 30,
               max_height_pct = 60, max_width = 0, min_height = 4,
               max_figures = 3, caption = true },
    float = { enabled = true, focus = "manual", auto_close = true, wrap = true,
              border = "rounded", width = 80, max_width_pct = 90,
              max_height = 20, max_height_pct = 50,
              error = { mode = "on-error", history = true },
              text = { auto_open = "off" }, image = { auto_open = "off" } },
    panel = { enabled = false, kind = "split", position = "right", size = 60,
              auto_open = "never", focus = false, figures = "thumbnails",
              wrap = true, border = "rounded", width = 80, max_width_pct = 90,
              max_height = 20, max_height_pct = 50 },
    artifacts = { enabled = true, dir = nil, keep_history = false },
    stale_on_edit = true,
  },

  execution = {
    transport = "auto",                -- "auto"|"molten"|"none"
    cell_timeout_ms = 30000,
    on_timeout = "continue",           -- "continue"|"interrupt"
    abort_run_all_on_repeat = true,
    auto_init = true,
    ready_hook = "pandas_width",
    poll_interval_ms = 100,
  },

  ui = {
    cell_header = {
      bold = true,
      -- colors.<state> = nil | "#RRGGBB" | { fg, bg, bold, italic, underline }
      --                   | { link = "HighlightGroup" }
      colors = {},
    },
  },

  -- Skip auto-configuration of specific features
  skip_jupytext = false,  -- Skip jupytext setup (set true if using jupytext.nvim)
  skip_keymaps = false,   -- Skip keymap setup (define your own)
})
```

Legacy config aliases migrate with a one-release notice (new keys win):
`image_backend` → `image.backend`, `skip_image` → `image.enabled`,
`skip_molten` → `execution.transport`, and `molten.virt_text_max_lines` →
`output.inline.max_text_lines`; `auto_detect` was removed. Invalid values warn
with the dotted key and fall back to defaults.

Some Slice 2 keys are validated and reported now but take effect in later
renderer/execution slices: the opt-in float/panel renderers (`output.float.*`,
`output.panel.*`, and `output.surfaces.* = "float"|"split"` beyond the current
Molten inline output), `output.artifacts.*`, `output.stale_on_edit`, and
execution timeout/abort/auto-init/polling options (`execution.cell_timeout_ms`,
`on_timeout`, `abort_run_all_on_repeat`, `auto_init`, `poll_interval_ms`). Under
the Molten transport, non-inline `output.surfaces.text` values warn and fall
back to `"inline"`.

Cell header highlights use `ui.cell_header.colors` to configure the canonical
global groups `PyworksCellHeader<State>` (states: idle, queued, running,
success, error, timeout, interrupted, stale, partial); legacy
`PyworksCellNumberUnrun`/`PyworksCellNumberExecuted` and `PyworksCellHeaderOk`
remain aliases of idle/success.

## How It Works

### Zero-Configuration Experience

1. **Open any Python file** - pyworks detects file type
2. **Automatic setup** - Creates environment, installs essentials
3. **Package detection** - Scans imports, shows missing packages
4. **Kernel initialization** - Auto-starts Python kernel
5. **Ready to code** - Use keymaps to execute code immediately

### Molten

Pyworks uses upstream [molten-nvim](https://github.com/benlubas/molten-nvim). The dict-iteration-safety namespace lookup ("molten-extmarks" exact match) and reload reentrancy handling live on the pyworks side, so no fork or runtime patching is needed.

### Project Detection

Pyworks finds your project root by looking for these markers (in priority order):
- `.venv` - Virtual environment (highest priority)
- `pyproject.toml`, `setup.py`, `requirements.txt` - Python project files
- `manage.py`, `app.py`, `main.py` - Framework entry points (Django, Flask, FastAPI)
- `Pipfile`, `poetry.lock`, `uv.lock` - Package manager lock files
- `conda.yaml`, `environment.yml` - Conda environments
- `dvc.yaml`, `mlflow.yaml` - ML pipeline configs
- `.git` - Git repository (lowest priority fallback)

For virtual environment detection, pyworks also respects environment variables:
- Local `.venv` directory (highest priority)
- `$VIRTUAL_ENV` environment variable
- `$CONDA_PREFIX` environment variable
- Fallback to creating a new `.venv`

### Smart Package Management

- **Auto-detects package manager** - Uses `uv` if available (10-100x faster), falls back to `pip`
- **Handles compatibility** - Skips packages incompatible with your Python version
- **Filters intelligently**:
  - Excludes standard library modules (os, sys, base64, etc.)
  - Ignores custom/local packages
  - Only suggests real PyPI packages

## Architecture

```
plugin/pyworks.lua          Entry point: autocmds (FileType, BufWinEnter, SessionLoadPost)
  └── lua/pyworks/
      ├── init.lua           Setup, user commands, configuration
      ├── dependencies.lua   Dependency checks
      ├── keymaps.lua        Cell execution, navigation, kernel management
      ├── ui.lua             Cell numbering, folding, floating windows
      ├── utils.lua          Project root detection, venv paths, system calls
      ├── core/
      │   ├── cache.lua          TTL-based in-memory cache
      │   ├── cell_engine.lua    Cell navigation, manipulation, folding
      │   ├── cell_model.lua     Canonical percent-buffer cell model
      │   ├── detector.lua       File routing, kernel auto-init
      │   ├── error_handler.lua  Protected calls, filepath validation
      │   ├── notifications.lua  Deduped user notifications
      │   ├── output_model.lua   Per-cell status/output/figure model
      │   ├── output_surface.lua Pure per-kind surface resolver
      │   ├── packages.lua       Import scanning, missing package detection
      │   ├── recursion_guard.lua  Prevents reload loops
      │   └── state.lua          Persistent state (JSON on disk)
      ├── image/
      │   ├── capability.lua     Capability verdict + fixes, matplotlib probe
      │   ├── backend.lua        Single-owner image.nvim setup wrapper
      │   └── visibility.lua     Hide/show policy, tmux capture/repair
      ├── languages/
      │   └── python.lua     Venv management, pip/uv commands, package ops
      ├── notebook/
      │   ├── inline_figure.lua  Reserved inline figure blocks
      │   ├── presentation.lua   Presentation composition root/resolver wiring
      │   ├── output_debug.lua   :PyworksOutputDebug inspector
      │   ├── jupytext.lua       .ipynb read/write via jupytext CLI
      │   ├── lsp.lua            Notebook-aware LSP diagnostics (silence/detach)
      │   ├── md_view.lua        Inline markdown concealment (matchadd ranges)
      │   └── percent_md.lua     jupytext percent markdown comment codec
      └── commands/
          ├── create.lua         :PyworksNewPython, :PyworksNewPythonNotebook
          └── format_cell.lua    :PyworksFormatMarkdownCell
```

### Startup Flow

1. `plugin/pyworks.lua` registers `FileType python` autocmd
2. On first Python file open: `require("pyworks").setup()` runs
3. Config is validated, normalized and legacy-migrated once; only the merged
   config reaches dependencies, visibility, keymaps and Molten defaults
4. `dependencies.setup()` defers (100ms) to check molten-nvim, image.nvim
5. `detector.on_file_open()` routes to Python handler
6. Python handler: setup venv, detect packages, auto-init Molten kernel

## Troubleshooting

### Common Issues

**Q: `:PyworksDiagnostics` command not found**
A: Fixed in v0.4.0. The command is now registered during setup().

**Q: "No kernel initialized" warning when using `<leader>jj`**
A: Press `<leader>jl` first to auto-initialize the kernel for the current file type.

**Q: Jupytext command not found**
A: Pyworks adds .venv/bin to PATH automatically. Run `:PyworksSetup` to install jupytext.

**Q: Images open in external viewer / don't render inline**
A: Run `:PyworksCapabilities` (or `:checkhealth pyworks`, "Graph & image output")
for the exact verdict and fix. Kitty, Ghostty and WezTerm are supported; tmux
needs `set -g allow-passthrough on`; ImageMagick (`magick`) must be installed.

**Q: Matplotlib opens external window**
A: Don't use `plt.show()`. Just create the plot and let Molten capture it.

**Q: Notebook appears blank after session restore**
A: Run `:PyworksReloadNotebook` to reload with jupytext conversion.

**Q: My Python LSP (pylsp/pyright) reports syntax errors and bogus import/undefined warnings inside notebooks**
A: jupytext percent scripts store markdown cell bodies as *raw text*, which is not valid Python — servers choke on those lines and the failed parse cascades into the rest of the file. By default pyworks silences it: `notebooks.lsp = "silence"` drops diagnostics pointing inside markdown cells while keeping completion and hover in code cells. What may remain is cell-order lint (redefinitions/imports-not-at-top — inherent to one sequential file); for pylsp tune the rules in your project config:

```toml
# .pyls.toml (or pyproject.toml [tool.pylsp])
[pylsp.plugins.pycodestyle]
ignore = ["E402", "E501"]
```

Escape hatches: `notebooks.lsp = "detach"` (no LSP clients at all on notebook buffers) or `"attach"` (raw status quo).

**Q: Markdown cells don't look like markdown**
A: By default (`notebooks.md_conceal = true`) pyworks hides the jupytext `# ` comment prefix on markdown cell lines, so they read as plain markdown; the line your cursor sits on always shows the real prefix, and `md_conceal = false` restores raw editing. For richer styling (headings, bold, inline images) use [markview.nvim](https://github.com/OXY2CREATIONS/markview.nvim) — it renders jupytext percent cells natively and composes cleanly with pyworks.

**Q: `<leader>jm` warns that the markdown formatter is missing**
A: The default formatter is `pandoc`. Install it, or point `notebooks.md_formatter` at any stdin→stdout markdown formatter, e.g. `{ "prettier", "--parser", "markdown" }`.

**Q: E132 "Function call depth" error or notebook won't reload**
A: Run `:PyworksResetReloadGuard` to reset the reload guard, then retry.

### Debug Mode

Enable debug mode to see what's happening:

```lua
require("pyworks").setup({
  notifications = { debug_mode = true }
})
```

Or temporarily:
```vim
:lua vim.g.pyworks_debug = true
```

## Integration with Other Plugins

### Dependencies

| Plugin          | Purpose                        | Required           |
| --------------- | ------------------------------ | ------------------ |
| `molten-nvim`   | Code execution                 | Yes (for notebooks)|
| `image.nvim`    | Display plots inline           | Yes (for plots)    |

Note: pyworks.nvim handles .ipynb files directly using the jupytext CLI (automatically installed as a Python package). No separate jupytext.nvim plugin is required.

### Migrating from jupytext.nvim

If you previously used jupytext.nvim, pyworks now handles notebooks directly:

1. **Remove jupytext.nvim** from your plugin dependencies
2. Pyworks will auto-detect and warn if jupytext.nvim is still installed
3. If you prefer jupytext.nvim, set `skip_jupytext = true` in your pyworks config

## License

MIT License - see [LICENSE](LICENSE) for details

## Acknowledgments

- [molten-nvim](https://github.com/benlubas/molten-nvim) - Jupyter integration for Neovim
- [image.nvim](https://github.com/3rd/image.nvim) - Inline image rendering
- [jupytext](https://github.com/mwouts/jupytext) - Jupyter notebook conversion CLI
- [uv](https://github.com/astral-sh/uv) - Lightning-fast Python package management
