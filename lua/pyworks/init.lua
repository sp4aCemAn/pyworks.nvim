-- pyworks.nvim - Zero-config Python notebook support
-- Version: 0.4.0
--
-- Features:
-- - Automatic environment setup for Python
-- - Smart package detection and installation
-- - Jupyter notebook support with automatic kernel management
-- - Zero configuration required - just open files and start working

local M = {}

-- Constants
local PLUGIN_LOAD_DELAY_MS = 100 -- Delay to ensure plugins are loaded before configuration
local POST_SETUP_DELAY_MS = 500 -- Delay after environment setup before detection

-- Dependencies
local dependencies = require("pyworks.dependencies")
local error_handler = require("pyworks.core.error_handler")
local visibility = require("pyworks.image.visibility")

-- Forward declaration: defined below, called from setup() (the manual
-- commands used to register at module load — a known wart)
local register_manual_commands

-- Default configuration
local default_config = {
	python = {
		use_uv = true, -- Use uv for faster package management (10-100x faster than pip)
		preferred_venv_name = ".venv",
		auto_install_essentials = true,
		essentials = { "pynvim", "ipykernel", "jupyter_client", "jupytext", "numpy", "pandas", "matplotlib" },
	},
	packages = {
		custom_package_prefixes = {
			"^my_",
			"^custom_",
			"^local_",
			"^internal_",
			"^private_",
			"^app_",
			"^lib_",
			"^src$",
			"^utils$",
			"^helpers$",
		},
		-- Missing-package tracking scope for <leader>pi / :PyworksSync:
		-- "project" (Colab-like: each project tracks its own detected
		-- missing packages) or "global" (one shared list).
		sync_scope = "project",
	},
	cache = {
		kernel_list = 60, -- Cache TTL in seconds
		installed_packages = 300,
	},
	notifications = {
		verbose_first_time = true,
		silent_when_ready = true,
		show_progress = true,
		debug_mode = false,
	},
	molten = {
		-- Cap on virtual-text output lines per cell. 500 covers a normal printed
		-- DataFrame head, tracebacks, and model summaries without freezing
		-- Neovim on tqdm-heavy output (e.g. HuggingFace datasets shard
		-- extraction). Increase if you regularly need more inline; the
		-- floating output window (:MoltenEnterOutput) is unbounded regardless.
		virt_text_max_lines = 500,
	},
	cell_marker = "# %%", -- Cell delimiter pattern (e.g. "# COMMAND ----------" for Databricks)
	auto_detect = true, -- Automatically detect and setup on file open
	skip_keymaps = false, -- Skip all keymap setup (define your own)
	notebooks = {
		lsp = "silence", -- "silence": drop diagnostics inside markdown cells;
		-- "detach": fully detach LSP clients from notebook buffers;
		-- "attach": status quo (server sees raw markdown as broken Python)
		md_formatter = { "pandoc", "-f", "gfm", "-t", "markdown" }, -- argv for formatting markdown cell content
		md_conceal = true, -- hide the markdown "# " comment prefix inline (matchadd concealment)
		md_fold_default = false, -- collapse markdown cells when a notebook opens (needs folding)
	},
	-- Keymap schema: action id -> lhs (prefix-free defaults). Remap any id in
	-- setup{ keymaps = { ... } } or disable one with `false`. See keymaps.lua.
	keymaps = {
		install_missing = "<leader>pi",
		status = "<leader>ps",
		run_line = "<leader>jl",
		run_selection = "<leader>jr",
		run_cell_advance = "<leader>jj",
		run_cell = "<leader>jk",
		run_all = "<leader>jR",
		select_cell = "<leader>jv",
		goto_cell = "<leader>jg",
		clear_output = "<leader>jd",
		insert_cell_above = "<leader>ja",
		insert_cell_below = "<leader>jb",
		insert_md_above = "<leader>jA",
		insert_md_below = "<leader>jB",
		toggle_cell_type = "<leader>jt",
		merge_cell_below = "<leader>jJ",
		split_cell = "<leader>js",
		fold_toggle = "<leader>jf",
		collapse_cell = "<leader>jc",
		collapse_all = "<leader>jC",
		expand_cell = "<leader>je",
		expand_all = "<leader>jE",
		number_cells = "<leader>jn",
		format_markdown = "<leader>jm",
		next_cell = "<leader>j]",
		prev_cell = "<leader>j[",
		kernel_init = "<leader>mi",
		kernel_restart = "<leader>mr",
		kernel_interrupt = "<leader>mx",
		kernel_info = "<leader>mI",
	},
}

-- Plugin configuration
local config = {}

local function is_valid_venv_name(value)
	return type(value) == "string"
		and value ~= ""
		and value ~= "."
		and value ~= ".."
		and value:match("^%s*$") == nil
		and not value:find("/", 1, true)
		and not value:find("\\", 1, true)
end

local function is_valid_cell_marker(value)
	return type(value) == "string"
		and value ~= ""
		and value:match("%S") ~= nil
		and not value:find("\n", 1, true)
		and not value:find("\r", 1, true)
end

local function is_valid_cache_ttl(value)
	return type(value) == "number" and value == value and value > 0 and value < math.huge
end

-- Validate user config types (warns but doesn't crash)
local function validate_config(user_opts)
	if not user_opts or type(user_opts) ~= "table" then
		return
	end

	local warnings = {}

	-- Check python config
	if user_opts.python then
		if user_opts.python.use_uv ~= nil and type(user_opts.python.use_uv) ~= "boolean" then
			table.insert(warnings, "python.use_uv should be boolean")
		end
		if
			user_opts.python.auto_install_essentials ~= nil
			and type(user_opts.python.auto_install_essentials) ~= "boolean"
		then
			table.insert(warnings, "python.auto_install_essentials should be boolean")
		end
		if user_opts.python.essentials ~= nil and type(user_opts.python.essentials) ~= "table" then
			table.insert(warnings, "python.essentials should be a table/array")
		end
		if
			user_opts.python.preferred_venv_name ~= nil
			and not is_valid_venv_name(user_opts.python.preferred_venv_name)
		then
			table.insert(
				warnings,
				"python.preferred_venv_name should be a non-empty single path segment (not '.' or '..')"
			)
		end
	end

	-- Check cell_marker config
	if user_opts.cell_marker ~= nil and not is_valid_cell_marker(user_opts.cell_marker) then
		table.insert(warnings, "cell_marker should be a non-empty single-line string (not whitespace-only)")
	end

	-- Check notifications config
	if user_opts.notifications then
		if user_opts.notifications.debug_mode ~= nil and type(user_opts.notifications.debug_mode) ~= "boolean" then
			table.insert(warnings, "notifications.debug_mode should be boolean")
		end
	end

	-- Check cache config
	if user_opts.cache then
		for key, value in pairs(user_opts.cache) do
			if type(value) ~= "number" then
				table.insert(warnings, string.format("cache.%s should be number (seconds)", key))
			elseif not is_valid_cache_ttl(value) then
				table.insert(warnings, string.format("cache.%s should be a positive finite number (seconds)", key))
			end
		end
	end

	-- Check packages config
	if user_opts.packages then
		local valid_sync_scopes = { project = true, global = true }
		if user_opts.packages.sync_scope ~= nil then
			if
				type(user_opts.packages.sync_scope) ~= "string" or not valid_sync_scopes[user_opts.packages.sync_scope]
			then
				table.insert(warnings, "packages.sync_scope should be one of 'project', 'global'")
			end
		end
	end

	-- Check molten config
	if user_opts.molten then
		if user_opts.molten.virt_text_max_lines ~= nil and type(user_opts.molten.virt_text_max_lines) ~= "number" then
			table.insert(warnings, "molten.virt_text_max_lines should be a number")
		end
	end

	-- Check notebooks config
	if user_opts.notebooks then
		local valid_lsp_modes = { silence = true, detach = true, attach = true }
		if user_opts.notebooks.lsp ~= nil then
			if type(user_opts.notebooks.lsp) ~= "string" or not valid_lsp_modes[user_opts.notebooks.lsp] then
				table.insert(warnings, "notebooks.lsp should be one of 'silence', 'detach', 'attach'")
			end
		end
		if user_opts.notebooks.md_conceal ~= nil and type(user_opts.notebooks.md_conceal) ~= "boolean" then
			table.insert(warnings, "notebooks.md_conceal should be boolean")
		end
		if user_opts.notebooks.md_fold_default ~= nil and type(user_opts.notebooks.md_fold_default) ~= "boolean" then
			table.insert(warnings, "notebooks.md_fold_default should be boolean")
		end
		if user_opts.notebooks.md_formatter ~= nil then
			local formatter = user_opts.notebooks.md_formatter
			local is_string_array = type(formatter) == "table" and #formatter > 0
			if is_string_array then
				for _, arg in ipairs(formatter) do
					if type(arg) ~= "string" then
						is_string_array = false
						break
					end
				end
			end
			if not is_string_array then
				table.insert(warnings, "notebooks.md_formatter should be a non-empty array of strings (argv)")
			end
		end
	end

	-- Report warnings
	if #warnings > 0 then
		vim.notify("[Pyworks] Config warnings:\n- " .. table.concat(warnings, "\n- "), vim.log.levels.WARN)
	end
end

-- Set a molten global ONLY when the user hasn't set their own value.
-- configure_dependencies runs at setup()+100ms; blanket-assigning here
-- STOMPED the user's tuned moltin.lua values (molten_virt_lines_off_by_1,
-- molten_auto_open_output, output sizes...) — the v0.4.1 image-overlap and
-- image-persistence reports both traced back to this (live bugs
-- 2026-11-27).
local function set_default_molten_opt(name, value)
	if vim.g[name] == nil then
		vim.g[name] = value
	end
end

-- Auto-configure external dependencies with proven settings
function M.configure_dependencies(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}

	-- Visibility policy is independent of who owns image.setup (pyworks or
	-- the user's lazy spec). Idempotent; normally already set up in setup().
	visibility.setup(opts)

	-- Configure Molten with optimal settings (only if molten is available)
	if not opts.skip_molten and vim.fn.exists(":MoltenInit") == 2 then
		set_default_molten_opt("molten_image_provider", "image.nvim")
		set_default_molten_opt("molten_auto_open_output", true)
		set_default_molten_opt("molten_virt_text_output", true)
		set_default_molten_opt("molten_virt_lines_off_by_1", false)
		set_default_molten_opt("molten_output_win_max_height", 40)
		set_default_molten_opt(
			"molten_virt_text_max_lines",
			(opts.molten and opts.molten.virt_text_max_lines) or default_config.molten.virt_text_max_lines
		)
		set_default_molten_opt("molten_output_win_max_width", 999999)
		set_default_molten_opt("molten_output_crop_border", true)
		set_default_molten_opt("molten_wrap_output", true)
		set_default_molten_opt("molten_output_show_more", true)
		set_default_molten_opt("molten_output_win_border", "rounded")
		set_default_molten_opt("molten_auto_open_html_in_browser", false)
		set_default_molten_opt("molten_auto_image_popup", false)
		set_default_molten_opt("molten_tick_rate", 100)

		-- After kernel is ready, configure pandas to use full terminal width.
		-- Own augroup with clear=true: configure_dependencies is a public
		-- function and re-invocation must not stack duplicate handlers.
		local kernel_ready_group = vim.api.nvim_create_augroup("PyworksMoltenKernelReady", { clear = true })
		vim.api.nvim_create_autocmd("User", {
			group = kernel_ready_group,
			pattern = "MoltenKernelReady",
			desc = "Pyworks: set pandas display width on kernel ready",
			callback = function()
				local cols = vim.o.columns
				local code = string.format(
					"import pandas as pd; pd.set_option('display.width', %d); pd.set_option('display.max_colwidth', 50)",
					cols
				)
				vim.defer_fn(function()
					pcall(vim.cmd, "MoltenEvaluateArgument " .. code)
				end, 500)
			end,
		})
	end

	-- Configure notebook handling (pyworks handles .ipynb files directly)
	-- If jupytext CLI is not available, notebooks open as read-only JSON
	-- with helpful messages guiding users to run :PyworksSetup
	if not opts.skip_jupytext then
		local jupytext_module = require("pyworks.notebook.jupytext")
		jupytext_module.configure_notebook_handler()
	end

	-- Configure image.nvim through dependencies (single owner for image setup:
	-- idempotent and respects skip_image, lazy.nvim user config, and the
	-- backend override — never stomps a user-provided setup).
	dependencies.configure_image(opts)
	visibility.refresh()
end

-- Setup function
function M.setup(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {} -- Default to empty table if called without arguments

	-- Prevent multiple setup calls
	if vim.g.pyworks_setup_complete then
		return
	end

	-- Validate user config before merging (warns on type mismatches)
	validate_config(opts)

	-- Merge user configuration with defaults
	config = vim.tbl_deep_extend("force", default_config, opts or {})

	-- Normalize invalid values after warning: validate_config only warns, so
	-- fall back to defaults here before any consumer sees the merged config.
	if not is_valid_venv_name(config.python and config.python.preferred_venv_name) then
		config.python.preferred_venv_name = default_config.python.preferred_venv_name
	end
	if not is_valid_cell_marker(config.cell_marker) then
		config.cell_marker = default_config.cell_marker
	end

	-- Lists replace wholesale: vim.tbl_deep_extend replaces arrays on Neovim
	-- >= 0.10 (no element-wise merge); keep the user's md_formatter argv verbatim.
	if opts.notebooks and opts.notebooks.md_formatter then
		config.notebooks.md_formatter = opts.notebooks.md_formatter
	end

	-- Scope utils path helpers (venv naming, project-root markers) to the
	-- normalized config before any deferred dependency timer can run.
	local utils = require("pyworks.utils")
	utils.configure(config.python)

	-- Set molten globals early so they are available before kernel init.
	-- These must be set before MoltenInit reads them. Defaults only: the
	-- user's own moltin init must win (see configure_dependencies).
	set_default_molten_opt(
		"molten_virt_text_max_lines",
		(opts.molten and opts.molten.virt_text_max_lines) or default_config.molten.virt_text_max_lines
	)
	set_default_molten_opt("molten_output_win_max_width", 999999)

	-- Image visibility policy + tmux toolbox repair/capture start early, before
	-- image.nvim can be required, so a stripped TMUX/TMUX_PANE is repaired in
	-- time for image.nvim's module-load tmux detection and pane-origin lookup.
	visibility.setup(opts)

	-- Ensure all dependencies are installed and configured
	-- This handles molten-nvim, image.nvim, and jupytext CLI automatically
	dependencies.setup(opts)

	-- Auto-configure dependencies with proven settings
	-- Use defer_fn to ensure plugins are loaded
	vim.defer_fn(function()
		M.configure_dependencies(opts)
	end, PLUGIN_LOAD_DELAY_MS)

	-- Add helpful keymaps (config-driven: see default_config.keymaps + keymaps.lua)
	if not opts.skip_keymaps then
		require("pyworks.keymaps").setup_global_keymaps()
	end

	-- Configure core modules
	local cache = require("pyworks.core.cache")
	cache.configure(config.cache)

	local notifications = require("pyworks.core.notifications")
	notifications.configure(config.notifications)

	-- Configure language modules
	local python = require("pyworks.languages.python")
	python.configure(config.python)

	-- Configure packages module
	local packages = require("pyworks.core.packages")
	packages.configure(config.packages)

	-- Configure cell engine
	local cell_engine = require("pyworks.core.cell_engine")
	cell_engine.configure({ cell_marker = config.cell_marker })

	-- Notebook-aware LSP diagnostics handling ("silence"/"attach")
	require("pyworks.notebook.lsp").install()

	-- jupyter runtime dir: Molten's kernel startup writes its client
	-- connection file there and jupyter_client does not create the
	-- directory — every MoltenInit would fail with ENOENT on a fresh
	-- machine (live bug 2026-11-27).
	require("pyworks.core.detector").ensure_jupyter_runtime_dir()

	-- Inline markdown concealment chrome for notebook windows (Model A F6)
	require("pyworks.notebook.md_view").setup()

	-- Initialize state (load persistent data, then start session)
	local state = require("pyworks.core.state")
	state.init()
	state.start_session()

	-- Set Python host if not already set
	if not vim.g.python3_host_prog then
		python.setup_python_host()
	end

	-- Mark setup as complete
	vim.g.pyworks_setup_complete = true

	-- Load notebook creation commands
	require("pyworks.commands.create")
	-- Load markdown cell formatting command
	require("pyworks.commands.format_cell")

	-- Cell operation commands (for skip_keymaps users — Issue #4)
	vim.api.nvim_create_user_command("PyworksNextCell", function()
		local ce = require("pyworks.core.cell_engine")
		if not ce.next_cell() then
			vim.notify("No more cells", vim.log.levels.INFO)
		end
	end, { desc = "Move to next cell" })

	vim.api.nvim_create_user_command("PyworksPrevCell", function()
		require("pyworks.core.cell_engine").prev_cell()
	end, { desc = "Move to previous cell" })

	vim.api.nvim_create_user_command("PyworksInsertCellAbove", function()
		require("pyworks.core.cell_engine").insert_cell_above()
	end, { desc = "Insert code cell above" })

	vim.api.nvim_create_user_command("PyworksInsertCellBelow", function()
		require("pyworks.core.cell_engine").insert_cell_below()
	end, { desc = "Insert code cell below" })

	vim.api.nvim_create_user_command("PyworksToggleCellType", function()
		if not require("pyworks.core.cell_engine").toggle_cell_type() then
			vim.notify("Not in a cell", vim.log.levels.WARN)
		end
	end, { desc = "Toggle cell type (code/markdown)" })

	vim.api.nvim_create_user_command("PyworksMergeCellBelow", function()
		if not require("pyworks.core.cell_engine").merge_cell_below() then
			vim.notify("No cell below to merge", vim.log.levels.WARN)
		else
			vim.notify("Merged with cell below", vim.log.levels.INFO)
		end
	end, { desc = "Merge with cell below" })

	vim.api.nvim_create_user_command("PyworksSplitCell", function()
		require("pyworks.core.cell_engine").split_cell()
		vim.notify("Cell split", vim.log.levels.INFO)
	end, { desc = "Split cell at cursor" })

	vim.api.nvim_create_user_command("PyworksRunCell", function()
		require("pyworks.core.cell_engine").run_cell()
	end, { desc = "Run current cell" })

	vim.api.nvim_create_user_command("PyworksRunCellAdvance", function()
		require("pyworks.core.cell_engine").run_cell({ advance = true })
	end, { desc = "Run current cell and move to next" })

	-- Debug: Molten extmark dump (single registration; was per-FileType in keymaps)
	require("pyworks.keymaps").register_debug_commands()

	vim.api.nvim_create_user_command("PyworksOutputDebug", function(cmd_opts)
		local mode = vim.trim(cmd_opts.args or "")
		if mode ~= "" and mode ~= "json" then
			vim.notify("Usage: :PyworksOutputDebug [json]", vim.log.levels.WARN)
			return
		end
		local ok, text = pcall(require("pyworks.notebook.output_debug").run, { json = mode == "json" })
		if not ok then
			vim.notify("PyworksOutputDebug failed: " .. tostring(text), vim.log.levels.ERROR)
			return
		end
		vim.notify(text, vim.log.levels.INFO)
	end, {
		nargs = "?",
		complete = function()
			return { "json" }
		end,
		desc = "Dump output placement and tmux visibility diagnostics (json for agents)",
	})

	register_manual_commands()
end

-- Manual commands (for power users)
-- These are optional - the plugin works without them.
-- Registered inside setup() (previously at module load: requiring the
-- module side-effected command registration).
register_manual_commands = function()
	-- Command to manually trigger environment setup
	vim.api.nvim_create_user_command("PyworksSetup", function()
		local filepath = vim.api.nvim_buf_get_name(0)

		-- If no file is open, use cwd as the project directory
		if filepath == "" then
			local cwd = vim.fn.getcwd()
			vim.notify("Setting up Python environment in: " .. cwd, vim.log.levels.INFO)

			-- Create venv in cwd
			local python = require("pyworks.languages.python")
			local utils = require("pyworks.utils")

			-- Use a dummy filepath in cwd to get project paths
			local dummy_filepath = cwd .. "/setup.py"
			local ok = error_handler.protected_call(python.ensure_environment, "Setup failed", dummy_filepath)
			if ok then
				vim.notify("Python environment ready", vim.log.levels.INFO)
				-- Re-configure notebook handler after packages are installed (async)
				vim.defer_fn(function()
					local jupytext = require("pyworks.notebook.jupytext")
					local cache = require("pyworks.core.cache")
					cache.invalidate_pattern("^jupytext_installed_")
					jupytext.configure_notebook_handler()
				end, 2000) -- Wait for async package installation
			end
			return
		end

		-- Validate filepath
		filepath = error_handler.validate_filepath(filepath, "setup environment")
		if not filepath then
			return
		end

		-- Determine file type and run appropriate setup
		local ext = vim.fn.fnamemodify(filepath, ":e")
		local ft = vim.bo.filetype

		if ext == "py" or ft == "python" or ext == "ipynb" then
			local python = require("pyworks.languages.python")
			local ok = error_handler.protected_call(python.ensure_environment, "Setup failed", filepath)
			if ok then
				vim.notify("Python environment ready", vim.log.levels.INFO)
				-- Re-configure notebook handler after packages are installed (async)
				vim.defer_fn(function()
					local jupytext = require("pyworks.notebook.jupytext")
					local cache = require("pyworks.core.cache")
					cache.invalidate_pattern("^jupytext_installed_")
					jupytext.configure_notebook_handler()
					-- Then trigger file detection
					local detector = require("pyworks.core.detector")
					detector.on_file_open(filepath)
				end, POST_SETUP_DELAY_MS)
			end
		else
			vim.notify("Pyworks only supports Python files", vim.log.levels.INFO)
		end
	end, {
		desc = "Manually trigger Pyworks environment setup for current file or cwd",
	})

	-- Command to sync (install missing) packages
	vim.api.nvim_create_user_command("PyworksSync", function()
		local ft = vim.bo.filetype
		if ft == "python" then
			local python = require("pyworks.languages.python")
			error_handler.protected_call(python.install_missing_packages, "Package sync failed")
		else
			vim.notify("Pyworks only supports Python files", vim.log.levels.INFO)
		end
	end, {
		desc = "Sync packages - install missing packages detected from imports",
	})

	-- Command to show package status
	vim.api.nvim_create_user_command("PyworksStatus", function()
		local packages = require("pyworks.core.packages")
		local ft = vim.bo.filetype

		if ft == "python" then
			packages.analyze_buffer("python", function(result)
				vim.notify(
					string.format(
						"[Python] Imports: %d | Installed: %d | Missing: %d",
						#result.imports,
						#result.installed,
						#result.missing
					),
					vim.log.levels.INFO
				)

				if #result.missing > 0 then
					vim.notify("Missing packages: " .. table.concat(result.missing, ", "), vim.log.levels.WARN)
				end
			end)
		else
			vim.notify("Pyworks: Not a Python file", vim.log.levels.INFO)
		end
	end, {
		desc = "Show package status for current file",
	})

	-- Package management commands
	vim.api.nvim_create_user_command("PyworksAdd", function(opts)
		local python = require("pyworks.languages.python")
		if opts.args and opts.args ~= "" then
			python.install_python_packages(opts.args)
		else
			vim.ui.input({ prompt = "Packages to add (space/comma separated): " }, function(input)
				if input and input ~= "" then
					python.install_python_packages(input)
				end
			end)
		end
	end, {
		nargs = "*",
		desc = "Add packages to project virtual environment",
		complete = function()
			return { "numpy", "pandas", "matplotlib", "requests", "pytest", "black", "flake8", "mypy" }
		end,
	})

	vim.api.nvim_create_user_command("PyworksRemove", function(opts)
		local python = require("pyworks.languages.python")
		if opts.args and opts.args ~= "" then
			python.uninstall_python_packages(opts.args)
		else
			vim.ui.input({ prompt = "Packages to remove (space/comma separated): " }, function(input)
				if input and input ~= "" then
					python.uninstall_python_packages(input)
				end
			end)
		end
	end, {
		nargs = "*",
		desc = "Remove packages from project virtual environment",
	})

	vim.api.nvim_create_user_command("PyworksList", function()
		local python = require("pyworks.languages.python")
		python.list_python_packages()
	end, {
		desc = "List installed packages in project virtual environment",
	})

	vim.api.nvim_create_user_command("PyworksDiagnostics", function()
		require("pyworks.diagnostics").run_diagnostics()
	end, {
		desc = "Run Pyworks diagnostics to check environment setup",
	})

	-- Reset the notebook reload guard if a reload ever wedges (the guard
	-- module itself registers nothing at require time — moved here from
	-- recursion_guard.lua so no command side-effects on module load).
	vim.api.nvim_create_user_command("PyworksResetReloadGuard", function()
		require("pyworks.core.recursion_guard").force_reset()
		vim.notify("[pyworks] Reload guard reset", vim.log.levels.INFO)
	end, { desc = "Reset pyworks notebook reload guard (use if notebooks won't reload)" })

	vim.api.nvim_create_user_command("PyworksHelp", function()
		local ui = require("pyworks.ui")
		local help = {
			"",
			"  COMMANDS",
			"    :PyworksNewPython [name]      Create Python file     :PyworksSetup        Create venv",
			"    :PyworksNewPythonNotebook     Create .ipynb file     :PyworksStatus       Package status",
			"    :PyworksAdd/Remove [pkg]      Add/remove packages    :PyworksList         List packages",
			"    :PyworksSync                  Install missing        :PyworksDiagnostics  Run diagnostics",
			"    :PyworksReloadNotebook        Reload notebook        :PyworksResetReloadGuard  Fix stuck reload",
			"",
			"  CELL EXECUTION                                  CELL NAVIGATION",
			"    <leader>jl   Run line (auto-init kernel)        <leader>j]   Next cell",
			"    <leader>jr   Run selection (visual)             <leader>j[   Previous cell",
			"    <leader>jj   Run cell + move to next            <leader>jv   Visual select cell",
			"    <leader>jk   Run cell (stay in place)           <leader>jg   Go to cell N",
			"    <leader>jR   Run all cells (waits for each)",
			"",
			"  CELL CREATION                                   CELL OPERATIONS",
			"    :PyworksFormatMarkdownCell    Format md cell       <leader>jt   Toggle code/markdown",
			"    <leader>ja   Insert code cell above             <leader>jJ   Merge with cell below",
			"    <leader>jb   Insert code cell below             <leader>js   Split cell at cursor",
			"    <leader>jA   Insert markdown above              <leader>jm   Format markdown cell",
			"    <leader>jB   Insert markdown below",
			"",
			"  OUTPUT MANAGEMENT                               CELL FOLDING",
			"    <leader>jd   Clear cell output                  <leader>jf   Toggle folding on/off",
			"                                                    <leader>jc   Collapse current cell",
			"                                                    <leader>jC   Collapse all cells",
			"                                                    <leader>je   Expand current cell",
			"  KERNEL MANAGEMENT                               <leader>jE   Expand all cells",
			"    <leader>mi   Initialize kernel                  <leader>jn   Refresh cell numbers",
			"    <leader>mr   Restart kernel",
			"    <leader>mx   Interrupt execution              PACKAGE MANAGEMENT",
			"    <leader>mI   Show kernel info                   <leader>pi   Install missing packages",
			"                                                    <leader>ps   Show package status",
			"",
			"  Press q or <Esc> to close",
			"",
		}

		ui.create_floating_window(" Pyworks ", help)
	end, {
		desc = "Show Pyworks commands and keymaps",
	})
end

-- Export configuration for other modules
function M.get_config()
	vim.validate({})
	return config
end

return M
