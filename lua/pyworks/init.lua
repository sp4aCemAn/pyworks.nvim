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
		-- Legacy alias of output.inline.max_text_lines (one-release notice;
		-- prefer output.inline.max_text_lines). Kept in sync after merge.
		virt_text_max_lines = 500,
	},
	image = {
		enabled = true, -- replaces skip_image
		backend = "auto", -- "auto"|"kitty"|"sixel"|"ueberzug"|"none"; replaces image_backend
		overlap_clear = true, -- image.nvim window_overlap_clear_enabled
		tmux_active_window_only = true, -- image.nvim tmux_show_only_in_active_window
		tmux_poll_ms = 500, -- tmux window/pane poll (slower safety poll when focus-events on); 0 disables
		tmux_toolbox_repair = "auto", -- derive stripped TMUX/TMUX_PANE in containers
		max_width = 150,
		max_height = 40,
	},
	output = {
		surfaces = {
			text = "inline", -- "inline"|"float"|"split"|"none" (Molten era: inline only)
			error = "float", -- "inline"|"float"|"split"|"notify"|"none"
			image = "inline", -- "inline"|"placeholder"|"float"|"split"|"none"
		},
		inline = {
			mode = "reserve", -- figures inline sub-mode: "reserve"|"placeholder"|"none"
			-- Cap on virtual-text output lines per cell (maps to
			-- molten_virt_text_max_lines; header is line 1). 500 covers a normal
			-- DataFrame head, tracebacks and model summaries.
			max_text_lines = 500,
			max_height = 30,
			max_height_pct = 60,
			max_width = 0,
			min_height = 4,
			max_figures = 3,
			caption = true,
		},
		float = {
			enabled = true, -- gates opt-in text/image float surfaces
			focus = "manual", -- "manual"|"never"
			auto_close = true,
			wrap = true,
			border = "rounded",
			width = 80,
			max_width_pct = 90,
			max_height = 20,
			max_height_pct = 50,
			error = { mode = "on-error", history = true }, -- "on-error"|"notify"|"off"
			text = { auto_open = "off" },
			image = { auto_open = "off" },
		},
		panel = {
			enabled = false, -- master opt-in gate; selecting "split" requires true
			kind = "split", -- "split"|"float"
			position = "right", -- "right"|"left"|"top"|"bottom"
			size = 60,
			auto_open = "never", -- "never"|"on-error"|"on-run"
			focus = false,
			figures = "thumbnails", -- "thumbnails"|"paths"|"none"
			wrap = true,
			border = "rounded",
			width = 80,
			max_width_pct = 90,
			max_height = 20,
			max_height_pct = 50,
		},
		artifacts = { enabled = true, dir = nil, keep_history = false },
		stale_on_edit = true,
	},
	execution = {
		transport = "auto", -- "auto"|"molten"|"none"; replaces skip_molten
		cell_timeout_ms = 30000,
		on_timeout = "continue", -- "continue"|"interrupt"
		abort_run_all_on_repeat = true,
		auto_init = true,
		ready_hook = "pandas_width",
		poll_interval_ms = 100,
	},
	ui = {
		cell_header = {
			bold = true,
			-- Values: nil (colorscheme default) | "#RRGGBB" |
			-- { fg?, bg?, bold?, italic?, underline? } | { link = "Group" }
			colors = {},
		},
	},
	cell_marker = "# %%", -- Cell delimiter pattern (e.g. "# COMMAND ----------" for Databricks)
	skip_keymaps = false, -- Skip all keymap setup (define your own)
	skip_jupytext = false, -- Skip jupytext setup (set true if using jupytext.nvim)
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

-- Validate user config types (warns but doesn't crash). Returns the warning
-- list; setup() emits notifications after normalization.
local function validate_config(user_opts)
	local warnings = {}
	if not user_opts or type(user_opts) ~= "table" then
		return warnings
	end

	-- Check python config
	if type(user_opts.python) == "table" then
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
	if type(user_opts.notifications) == "table" then
		if user_opts.notifications.debug_mode ~= nil and type(user_opts.notifications.debug_mode) ~= "boolean" then
			table.insert(warnings, "notifications.debug_mode should be boolean")
		end
	end

	-- Check cache config
	if type(user_opts.cache) == "table" then
		for key, value in pairs(user_opts.cache) do
			if type(value) ~= "number" then
				table.insert(warnings, string.format("cache.%s should be number (seconds)", key))
			elseif not is_valid_cache_ttl(value) then
				table.insert(warnings, string.format("cache.%s should be a positive finite number (seconds)", key))
			end
		end
	end

	-- Check packages config
	if type(user_opts.packages) == "table" then
		local valid_sync_scopes = { project = true, global = true }
		if user_opts.packages.sync_scope ~= nil then
			if
				type(user_opts.packages.sync_scope) ~= "string" or not valid_sync_scopes[user_opts.packages.sync_scope]
			then
				table.insert(warnings, "packages.sync_scope should be one of 'project', 'global'")
			end
		end
	end

	-- Check legacy molten config
	if type(user_opts.molten) == "table" then
		if user_opts.molten.virt_text_max_lines ~= nil and type(user_opts.molten.virt_text_max_lines) ~= "number" then
			table.insert(warnings, "molten.virt_text_max_lines should be a number")
		end
	end

	-- Check notebooks config
	if type(user_opts.notebooks) == "table" then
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

	return warnings
end

-- Schema normalization helpers (Slice 2): invalid values warn with the dotted
-- key name and are normalized to defaults BEFORE any consumer sees merged
-- config (closes F10). Legacy aliases are migrated once with a notice; the
-- new key wins when both are provided.
local function is_finite_number(value)
	return type(value) == "number" and value == value and value < math.huge and value > -math.huge
end

local function is_integer(value)
	return is_finite_number(value) and math.floor(value) == value
end

local function is_hex_color(value)
	return type(value) == "string" and value:match("^#%x%x%x%x%x%x$") ~= nil
end

local function is_highlight_group(value)
	return type(value) == "string" and value:match("^[%w_@%.]+$") ~= nil
end

local function join_set(valid)
	local names = {}
	for name in pairs(valid) do
		names[#names + 1] = name
	end
	table.sort(names)
	return table.concat(names, ", ")
end

local function ensure_table_field(parent, key, default_value, path, warnings)
	if type(parent[key]) ~= "table" then
		table.insert(warnings, path .. " should be a table (using defaults)")
		parent[key] = vim.deepcopy(default_value)
	end
	return parent[key]
end

local function check_enum_field(parent, key, path, valid, default_value, warnings)
	local value = parent[key]
	if value == nil then
		parent[key] = default_value
		return
	end
	if type(value) ~= "string" or not valid[value] then
		table.insert(warnings, path .. " should be one of " .. join_set(valid) .. " (using '" .. default_value .. "')")
		parent[key] = default_value
	end
end

local function check_bool_field(parent, key, path, default_value, warnings)
	local value = parent[key]
	if value == nil then
		parent[key] = default_value
		return
	end
	if type(value) ~= "boolean" then
		table.insert(warnings, path .. " should be boolean (using " .. tostring(default_value) .. ")")
		parent[key] = default_value
	end
end

local function num_valid(value, rule)
	if not is_finite_number(value) then
		return false
	end
	if rule.integer and not is_integer(value) then
		return false
	end
	if rule.min ~= nil and value < rule.min then
		return false
	end
	if rule.gt ~= nil and value <= rule.gt then
		return false
	end
	if rule.max ~= nil and value > rule.max then
		return false
	end
	return true
end

local function check_num_field(parent, key, path, default_value, rule, warnings)
	local value = parent[key]
	if value == nil then
		parent[key] = default_value
		return
	end
	if not num_valid(value, rule) then
		table.insert(warnings, path .. " should be " .. rule.desc .. " (using " .. tostring(default_value) .. ")")
		parent[key] = default_value
	end
end

local CELL_STATES = {
	"idle",
	"queued",
	"running",
	"success",
	"error",
	"timeout",
	"interrupted",
	"stale",
	"partial",
}
local CELL_STATE_SET = {}
for _, state in ipairs(CELL_STATES) do
	CELL_STATE_SET[state] = true
end

local function validate_color_value(value)
	if type(value) == "string" then
		if is_hex_color(value) then
			return true
		end
		return false, "should be a '#RRGGBB' hex string, an attribute table or { link = 'Group' }"
	end
	if type(value) ~= "table" then
		return false, "should be a '#RRGGBB' hex string, an attribute table or { link = 'Group' }"
	end
	if value.link ~= nil then
		for key in pairs(value) do
			if key ~= "link" then
				return false, "cannot mix { link = ... } with attributes"
			end
		end
		if not is_highlight_group(value.link) then
			return false, "link group must match ^[%w_@%.]+$"
		end
		return true
	end
	if next(value) == nil then
		return false, "attribute table must define fg/bg/bold/italic/underline"
	end
	for key, attr in pairs(value) do
		if key == "fg" or key == "bg" then
			if not is_hex_color(attr) then
				return false, key .. " should be a '#RRGGBB' hex string"
			end
		elseif key == "bold" or key == "italic" or key == "underline" then
			if type(attr) ~= "boolean" then
				return false, key .. " should be boolean"
			end
		else
			return false, "unknown color attribute '" .. tostring(key) .. "'"
		end
	end
	return true
end

local function check_cell_header_colors(colors, warnings)
	local to_remove = {}
	for key in pairs(colors) do
		if not CELL_STATE_SET[key] then
			table.insert(warnings, "ui.cell_header.colors." .. tostring(key) .. " is not a known cell header state")
			to_remove[#to_remove + 1] = key
		end
	end
	for _, key in ipairs(to_remove) do
		colors[key] = nil
	end
	for _, state in ipairs(CELL_STATES) do
		local value = colors[state]
		if value ~= nil then
			local ok, reason = validate_color_value(value)
			if not ok then
				table.insert(warnings, "ui.cell_header.colors." .. state .. " " .. reason .. " (using default)")
				colors[state] = nil
			end
		end
	end
end

local function ensure_config_shape(cfg, warnings)
	local output = ensure_table_field(cfg, "output", default_config.output, "output", warnings)
	ensure_table_field(output, "surfaces", default_config.output.surfaces, "output.surfaces", warnings)
	ensure_table_field(output, "inline", default_config.output.inline, "output.inline", warnings)
	local float = ensure_table_field(output, "float", default_config.output.float, "output.float", warnings)
	ensure_table_field(float, "error", default_config.output.float.error, "output.float.error", warnings)
	ensure_table_field(float, "text", default_config.output.float.text, "output.float.text", warnings)
	ensure_table_field(float, "image", default_config.output.float.image, "output.float.image", warnings)
	ensure_table_field(output, "panel", default_config.output.panel, "output.panel", warnings)
	ensure_table_field(output, "artifacts", default_config.output.artifacts, "output.artifacts", warnings)
	ensure_table_field(cfg, "image", default_config.image, "image", warnings)
	ensure_table_field(cfg, "execution", default_config.execution, "execution", warnings)
	ensure_table_field(cfg, "python", default_config.python, "python", warnings)
	ensure_table_field(cfg, "packages", default_config.packages, "packages", warnings)
	ensure_table_field(cfg, "cache", default_config.cache, "cache", warnings)
	ensure_table_field(cfg, "notifications", default_config.notifications, "notifications", warnings)
	ensure_table_field(cfg, "notebooks", default_config.notebooks, "notebooks", warnings)
	ensure_table_field(cfg, "keymaps", default_config.keymaps, "keymaps", warnings)
	local ui = ensure_table_field(cfg, "ui", default_config.ui, "ui", warnings)
	local cell_header = ensure_table_field(ui, "cell_header", default_config.ui.cell_header, "ui.cell_header", warnings)
	ensure_table_field(cell_header, "colors", default_config.ui.cell_header.colors, "ui.cell_header.colors", warnings)
	ensure_table_field(cfg, "molten", default_config.molten, "molten", warnings)
end

local function apply_legacy_aliases(cfg, source, warnings)
	source = type(source) == "table" and source or {}
	local src_image = type(source.image) == "table" and source.image or {}
	local src_output = type(source.output) == "table" and source.output or {}
	local src_inline = type(src_output.inline) == "table" and src_output.inline or {}
	local src_execution = type(source.execution) == "table" and source.execution or {}

	if source.image_backend ~= nil then
		table.insert(warnings, "image_backend is deprecated; use image.backend")
		if src_image.backend == nil then
			cfg.image.backend = source.image_backend
		else
			table.insert(warnings, "image_backend ignored; image.backend takes precedence")
		end
	end
	if source.skip_image ~= nil then
		if type(source.skip_image) == "boolean" then
			table.insert(warnings, "skip_image is deprecated; use image.enabled")
			if src_image.enabled == nil then
				cfg.image.enabled = not source.skip_image
			else
				table.insert(warnings, "skip_image ignored; image.enabled takes precedence")
			end
		else
			table.insert(warnings, "skip_image should be boolean")
		end
	end
	if source.skip_molten ~= nil then
		if type(source.skip_molten) == "boolean" then
			table.insert(warnings, "skip_molten is deprecated; use execution.transport")
			if src_execution.transport == nil then
				cfg.execution.transport = source.skip_molten and "none" or "auto"
			else
				table.insert(warnings, "skip_molten ignored; execution.transport takes precedence")
			end
		else
			table.insert(warnings, "skip_molten should be boolean")
		end
	end
	if type(source.molten) == "table" and source.molten.virt_text_max_lines ~= nil then
		table.insert(warnings, "molten.virt_text_max_lines is deprecated; use output.inline.max_text_lines")
		if src_inline.max_text_lines == nil then
			cfg.output.inline.max_text_lines = source.molten.virt_text_max_lines
		else
			table.insert(warnings, "molten.virt_text_max_lines ignored; output.inline.max_text_lines takes precedence")
		end
	end

	-- Legacy keys are aliases only; consumers see the normalized schema.
	cfg.image_backend = nil
	cfg.skip_image = nil
	cfg.skip_molten = nil
	cfg.auto_detect = nil
end

local function normalize_config_values(cfg, warnings)
	local output = cfg.output
	local surfaces = output.surfaces
	local inline = output.inline
	local float = output.float
	local panel = output.panel
	local artifacts = output.artifacts
	local image = cfg.image
	local execution = cfg.execution
	local ui = cfg.ui

	-- Top-level booleans: normalize so every consumer sees a boolean
	-- (skip_keymaps is consumed truthy, skip_jupytext as `~= true`).
	check_bool_field(cfg, "skip_keymaps", "skip_keymaps", false, warnings)
	check_bool_field(cfg, "skip_jupytext", "skip_jupytext", false, warnings)

	-- Booleans/enums that gate cross-field rules first.
	check_bool_field(float, "enabled", "output.float.enabled", true, warnings)
	check_bool_field(panel, "enabled", "output.panel.enabled", false, warnings)
	check_enum_field(
		execution,
		"transport",
		"execution.transport",
		{ auto = true, molten = true, none = true },
		default_config.execution.transport,
		warnings
	)

	-- Output surface enums.
	check_enum_field(
		surfaces,
		"text",
		"output.surfaces.text",
		{ inline = true, float = true, split = true, none = true },
		default_config.output.surfaces.text,
		warnings
	)
	check_enum_field(
		surfaces,
		"error",
		"output.surfaces.error",
		{ inline = true, float = true, split = true, notify = true, none = true },
		default_config.output.surfaces.error,
		warnings
	)
	check_enum_field(
		surfaces,
		"image",
		"output.surfaces.image",
		{ inline = true, placeholder = true, float = true, split = true, none = true },
		default_config.output.surfaces.image,
		warnings
	)

	-- Cross-field rules (after enum normalization).
	local transport = execution.transport
	if surfaces.text ~= "inline" and (transport == "auto" or transport == "molten") then
		table.insert(
			warnings,
			"output.surfaces.text = '"
				.. tostring(surfaces.text)
				.. "' is not supported under the Molten transport; falling back to 'inline'"
		)
		surfaces.text = default_config.output.surfaces.text
	end
	for _, kind in ipairs({ "text", "error", "image" }) do
		if surfaces[kind] == "split" and panel.enabled ~= true then
			local fallback = default_config.output.surfaces[kind]
			table.insert(
				warnings,
				"output.surfaces."
					.. kind
					.. " = 'split' requires output.panel.enabled = true; falling back to '"
					.. fallback
					.. "'"
			)
			surfaces[kind] = fallback
		end
	end
	for _, kind in ipairs({ "text", "image" }) do
		if surfaces[kind] == "float" and float.enabled ~= true then
			local fallback = default_config.output.surfaces[kind]
			table.insert(
				warnings,
				"output.surfaces."
					.. kind
					.. " = 'float' requires output.float.enabled = true; falling back to '"
					.. fallback
					.. "'"
			)
			surfaces[kind] = fallback
		end
	end

	-- Inline sub-options.
	check_enum_field(
		inline,
		"mode",
		"output.inline.mode",
		{ reserve = true, placeholder = true, none = true },
		default_config.output.inline.mode,
		warnings
	)
	check_num_field(
		inline,
		"max_text_lines",
		"output.inline.max_text_lines",
		default_config.output.inline.max_text_lines,
		{ integer = true, min = 2, desc = "an integer >= 2" },
		warnings
	)
	check_num_field(
		inline,
		"max_height",
		"output.inline.max_height",
		default_config.output.inline.max_height,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		inline,
		"max_height_pct",
		"output.inline.max_height_pct",
		default_config.output.inline.max_height_pct,
		{ min = 1, max = 100, desc = "a number in 1..100" },
		warnings
	)
	check_num_field(
		inline,
		"max_width",
		"output.inline.max_width",
		default_config.output.inline.max_width,
		{ min = 0, desc = "a number >= 0" },
		warnings
	)
	check_num_field(
		inline,
		"min_height",
		"output.inline.min_height",
		default_config.output.inline.min_height,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		inline,
		"max_figures",
		"output.inline.max_figures",
		default_config.output.inline.max_figures,
		{ integer = true, min = 0, desc = "an integer >= 0" },
		warnings
	)
	check_bool_field(inline, "caption", "output.inline.caption", true, warnings)

	-- Shared float options + per-kind subsections.
	check_enum_field(
		float,
		"focus",
		"output.float.focus",
		{ manual = true, never = true },
		default_config.output.float.focus,
		warnings
	)
	check_bool_field(float, "auto_close", "output.float.auto_close", true, warnings)
	check_bool_field(float, "wrap", "output.float.wrap", true, warnings)
	if type(float.border) ~= "string" then
		table.insert(warnings, "output.float.border should be a string (using 'rounded')")
		float.border = default_config.output.float.border
	end
	check_num_field(
		float,
		"width",
		"output.float.width",
		default_config.output.float.width,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		float,
		"max_width_pct",
		"output.float.max_width_pct",
		default_config.output.float.max_width_pct,
		{ min = 1, max = 100, desc = "a number in 1..100" },
		warnings
	)
	check_num_field(
		float,
		"max_height",
		"output.float.max_height",
		default_config.output.float.max_height,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		float,
		"max_height_pct",
		"output.float.max_height_pct",
		default_config.output.float.max_height_pct,
		{ min = 1, max = 100, desc = "a number in 1..100" },
		warnings
	)
	check_enum_field(
		float.error,
		"mode",
		"output.float.error.mode",
		{ ["on-error"] = true, notify = true, off = true },
		default_config.output.float.error.mode,
		warnings
	)
	check_bool_field(float.error, "history", "output.float.error.history", true, warnings)
	for _, kind in ipairs({ "text", "image" }) do
		check_enum_field(
			float[kind],
			"auto_open",
			"output.float." .. kind .. ".auto_open",
			{ off = true, manual = true },
			"off",
			warnings
		)
	end

	-- Opt-in panel options.
	check_enum_field(
		panel,
		"kind",
		"output.panel.kind",
		{ split = true, float = true },
		default_config.output.panel.kind,
		warnings
	)
	check_enum_field(
		panel,
		"position",
		"output.panel.position",
		{ right = true, left = true, top = true, bottom = true },
		default_config.output.panel.position,
		warnings
	)
	check_num_field(
		panel,
		"size",
		"output.panel.size",
		default_config.output.panel.size,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_enum_field(
		panel,
		"auto_open",
		"output.panel.auto_open",
		{ never = true, ["on-error"] = true, ["on-run"] = true },
		default_config.output.panel.auto_open,
		warnings
	)
	check_bool_field(panel, "focus", "output.panel.focus", false, warnings)
	check_enum_field(
		panel,
		"figures",
		"output.panel.figures",
		{ thumbnails = true, paths = true, none = true },
		default_config.output.panel.figures,
		warnings
	)
	check_bool_field(panel, "wrap", "output.panel.wrap", true, warnings)
	if type(panel.border) ~= "string" then
		table.insert(warnings, "output.panel.border should be a string (using 'rounded')")
		panel.border = default_config.output.panel.border
	end
	check_num_field(
		panel,
		"width",
		"output.panel.width",
		default_config.output.panel.width,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		panel,
		"max_width_pct",
		"output.panel.max_width_pct",
		default_config.output.panel.max_width_pct,
		{ min = 1, max = 100, desc = "a number in 1..100" },
		warnings
	)
	check_num_field(
		panel,
		"max_height",
		"output.panel.max_height",
		default_config.output.panel.max_height,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		panel,
		"max_height_pct",
		"output.panel.max_height_pct",
		default_config.output.panel.max_height_pct,
		{ min = 1, max = 100, desc = "a number in 1..100" },
		warnings
	)

	-- Artifacts + stale policy.
	check_bool_field(artifacts, "enabled", "output.artifacts.enabled", true, warnings)
	if artifacts.dir ~= nil and type(artifacts.dir) ~= "string" then
		table.insert(warnings, "output.artifacts.dir should be a string or nil (using nil)")
		artifacts.dir = nil
	end
	check_bool_field(artifacts, "keep_history", "output.artifacts.keep_history", false, warnings)
	check_bool_field(output, "stale_on_edit", "output.stale_on_edit", true, warnings)

	-- Image options.
	check_bool_field(image, "enabled", "image.enabled", true, warnings)
	check_enum_field(
		image,
		"backend",
		"image.backend",
		{ auto = true, kitty = true, sixel = true, ueberzug = true, none = true },
		default_config.image.backend,
		warnings
	)
	check_bool_field(image, "overlap_clear", "image.overlap_clear", true, warnings)
	check_bool_field(image, "tmux_active_window_only", "image.tmux_active_window_only", true, warnings)
	check_num_field(
		image,
		"tmux_poll_ms",
		"image.tmux_poll_ms",
		default_config.image.tmux_poll_ms,
		{ min = 0, desc = "a number >= 0" },
		warnings
	)
	local repair = image.tmux_toolbox_repair
	if repair == nil then
		image.tmux_toolbox_repair = "auto"
	elseif type(repair) ~= "boolean" and repair ~= "auto" and repair ~= "off" then
		table.insert(warnings, "image.tmux_toolbox_repair should be 'auto', 'off', true or false (using 'auto')")
		image.tmux_toolbox_repair = "auto"
	end
	check_num_field(
		image,
		"max_width",
		"image.max_width",
		default_config.image.max_width,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_num_field(
		image,
		"max_height",
		"image.max_height",
		default_config.image.max_height,
		{ gt = 0, desc = "a positive number" },
		warnings
	)

	-- Execution options (transport was normalized above for cross-field rules).
	check_num_field(
		execution,
		"cell_timeout_ms",
		"execution.cell_timeout_ms",
		default_config.execution.cell_timeout_ms,
		{ gt = 0, desc = "a positive number" },
		warnings
	)
	check_enum_field(
		execution,
		"on_timeout",
		"execution.on_timeout",
		{ continue = true, interrupt = true },
		default_config.execution.on_timeout,
		warnings
	)
	check_bool_field(execution, "abort_run_all_on_repeat", "execution.abort_run_all_on_repeat", true, warnings)
	check_bool_field(execution, "auto_init", "execution.auto_init", true, warnings)
	if type(execution.ready_hook) ~= "string" and type(execution.ready_hook) ~= "boolean" then
		table.insert(warnings, "execution.ready_hook should be a string or boolean (using 'pandas_width')")
		execution.ready_hook = default_config.execution.ready_hook
	end
	check_num_field(
		execution,
		"poll_interval_ms",
		"execution.poll_interval_ms",
		default_config.execution.poll_interval_ms,
		{ gt = 0, desc = "a positive number" },
		warnings
	)

	-- Cell header highlight config.
	local cell_header = ui.cell_header
	check_bool_field(cell_header, "bold", "ui.cell_header.bold", true, warnings)
	check_cell_header_colors(cell_header.colors, warnings)

	-- Keep the legacy molten alias in sync with the effective value.
	cfg.molten.virt_text_max_lines = inline.max_text_lines
end

local function prepare_config(source_opts, emit_warnings)
	source_opts = type(source_opts) == "table" and source_opts or {}
	local warnings = validate_config(source_opts)
	-- Deep-copy defaults first: vim.tbl_deep_extend reuses untouched nested
	-- tables from its first argument, so legacy aliases/normalization would
	-- otherwise permanently mutate default_config (and get_config would hand
	-- out aliases of defaults).
	local cfg = vim.tbl_deep_extend("force", vim.deepcopy(default_config), source_opts)
	ensure_config_shape(cfg, warnings)
	apply_legacy_aliases(cfg, source_opts, warnings)
	normalize_config_values(cfg, warnings)

	-- Normalize existing sections after warning.
	if not is_valid_venv_name(cfg.python and cfg.python.preferred_venv_name) then
		cfg.python.preferred_venv_name = default_config.python.preferred_venv_name
	end
	if not is_valid_cell_marker(cfg.cell_marker) then
		cfg.cell_marker = default_config.cell_marker
	end
	-- Lists replace wholesale: vim.tbl_deep_extend replaces arrays on Neovim
	-- >= 0.10 (no element-wise merge); keep the user's md_formatter argv verbatim.
	if type(source_opts.notebooks) == "table" and source_opts.notebooks.md_formatter ~= nil then
		cfg.notebooks.md_formatter = source_opts.notebooks.md_formatter
	end

	if #warnings > 0 and emit_warnings ~= false then
		vim.notify("[Pyworks] Config warnings:\n- " .. table.concat(warnings, "\n- "), vim.log.levels.WARN)
	end
	return cfg
end

-- Recursively verify that a value has every key of the default schema (array
-- defaults only require the value to be a table — lists are replaced
-- wholesale). Used to distinguish setup()'s fully merged config from a
-- partial public caller that merely happens to contain a few section tables.
local function has_complete_config_shape(value, default_value)
	if type(default_value) ~= "table" then
		return value ~= nil
	end
	if type(value) ~= "table" then
		return false
	end
	if #default_value > 0 then
		return true
	end
	for key, default_child in pairs(default_value) do
		if not has_complete_config_shape(value[key], default_child) then
			return false
		end
	end
	return true
end

local function is_merged_config(opts)
	return type(opts) == "table" and has_complete_config_shape(opts, default_config)
end

-- Set a molten global ONLY when the user hasn't set their own value.
-- configure_dependencies runs at setup()+100ms; blanket-assigning here
-- STOMPED the user's tuned molten.lua values (molten_auto_open_output,
-- output sizes...) — the v0.4.1 image-overlap and image-persistence reports
-- both traced back to this (live bugs 2026-11-27).
local function set_default_molten_opt(name, value)
	if vim.g[name] == nil then
		vim.g[name] = value
	end
end

-- Auto-configure external dependencies with proven settings
function M.configure_dependencies(opts)
	vim.validate({ opts = { opts, "table", true } })
	opts = opts or {}
	-- setup() passes the merged/normalized config. Direct callers/tests may
	-- still pass a partial legacy-table; normalize it first so every consumer
	-- below only ever sees the merged schema.
	local cfg = opts
	if not is_merged_config(opts) then
		cfg = prepare_config(opts, false)
	end

	-- Visibility policy is independent of who owns image.setup (pyworks or
	-- the user's lazy spec). Idempotent; normally already set up in setup().
	visibility.setup(cfg)

	local transport = cfg.execution.transport or "auto"
	local ready_hook = cfg.execution.ready_hook
	local hook_enabled = ready_hook ~= false and ready_hook ~= "none"

	-- Configure Molten with optimal settings (only if molten is available)
	if transport ~= "none" and vim.fn.exists(":MoltenInit") == 2 then
		set_default_molten_opt("molten_image_provider", "image.nvim")
		set_default_molten_opt("molten_auto_open_output", true)
		set_default_molten_opt("molten_virt_text_output", true)
		set_default_molten_opt("molten_output_win_max_height", 40)
		set_default_molten_opt(
			"molten_virt_text_max_lines",
			cfg.output.inline.max_text_lines or default_config.output.inline.max_text_lines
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
		if hook_enabled then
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
	end

	-- Configure notebook handling (pyworks handles .ipynb files directly)
	-- If jupytext CLI is not available, notebooks open as read-only JSON
	-- with helpful messages guiding users to run :PyworksSetup
	if cfg.skip_jupytext ~= true then
		local jupytext_module = require("pyworks.notebook.jupytext")
		jupytext_module.configure_notebook_handler()
	end

	-- Configure image.nvim through dependencies (single owner for image setup:
	-- idempotent and respects image.enabled, lazy.nvim user config, and the
	-- backend override — never stomps a user-provided setup).
	dependencies.configure_image(cfg)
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

	-- Validate + merge + normalize + legacy-migrate. Invalid values warn and
	-- fall back to defaults BEFORE any consumer sees merged config (F10).
	config = prepare_config(opts, true)

	-- Scope utils path helpers (venv naming, project-root markers) to the
	-- normalized config before any deferred dependency timer can run.
	local utils = require("pyworks.utils")
	utils.configure(config.python)

	-- Set molten globals early so they are available before kernel init.
	-- These must be set before MoltenInit reads them. Defaults only: the
	-- user's own moltin init must win (see configure_dependencies).
	set_default_molten_opt("molten_virt_text_max_lines", config.output.inline.max_text_lines)
	set_default_molten_opt("molten_output_win_max_width", 999999)

	-- Image visibility policy + tmux toolbox repair/capture start early, before
	-- image.nvim can be required, so a stripped TMUX/TMUX_PANE is repaired in
	-- time for image.nvim's module-load tmux detection and pane-origin lookup.
	visibility.setup(config)

	-- Ensure all dependencies are installed and configured
	-- This handles molten-nvim, image.nvim, and jupytext CLI automatically
	dependencies.setup(config)

	-- Auto-configure dependencies with proven settings
	-- Use defer_fn to ensure plugins are loaded
	vim.defer_fn(function()
		M.configure_dependencies(config)
	end, PLUGIN_LOAD_DELAY_MS)

	-- Add helpful keymaps (config-driven: see default_config.keymaps + keymaps.lua)
	if not config.skip_keymaps then
		require("pyworks.keymaps").setup_global_keymaps(config)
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

	-- Cell header highlights: single owner applied after config merge
	-- (ColorScheme / OptionSet background re-apply is owned by ui.lua).
	require("pyworks.ui").setup_cell_highlights()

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

	vim.api.nvim_create_user_command("PyworksCapabilities", function(cmd_opts)
		local mode = vim.trim(cmd_opts.args or "")
		if mode ~= "" and mode ~= "json" then
			vim.notify("Usage: :PyworksCapabilities [json]", vim.log.levels.WARN)
			return
		end
		local ok, text = pcall(require("pyworks.image.capability").run, { json = mode == "json" })
		if not ok then
			vim.notify("PyworksCapabilities failed: " .. tostring(text), vim.log.levels.ERROR)
			return
		end
		vim.notify(text, vim.log.levels.INFO)
	end, {
		nargs = "?",
		complete = function()
			return { "json" }
		end,
		desc = "Report graph/image output capability verdict, fixes and resolved surfaces (json for agents)",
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
			"    :PyworksCapabilities [json]   Image capability       :PyworksOutputDebug  Output inspector",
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
