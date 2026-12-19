-- Tests for pyworks.diagnostics: repeat runs without E95, stable section
-- headings, and resolved (configured) venv path reporting.

describe("diagnostics", function()
	local diagnostics
	local stubs
	local saved

	local function is_diag_buf(buf)
		return vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf):match("Pyworks Diagnostics") ~= nil
	end

	local function cleanup_diag_buffers()
		pcall(vim.cmd, "silent! only!")
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if is_diag_buf(buf) then
				pcall(vim.api.nvim_buf_delete, buf, { force = true })
			end
		end
	end

	before_each(function()
		saved = {
			diagnostics = package.loaded["pyworks.diagnostics"],
			utils = package.loaded["pyworks.utils"],
			pyworks = package.loaded["pyworks"],
			capability = package.loaded["pyworks.image.capability"],
			notify = vim.notify,
			isdirectory = vim.fn.isdirectory,
			executable = vim.fn.executable,
			exepath = vim.fn.exepath,
		}

		stubs = {
			project_dir = "/proj",
			venv_path = "/proj/.venv",
			preferred = ".customvenv",
			existing_dirs = { ["/proj/.customvenv"] = true },
			executables = {
				["/proj/.customvenv/bin/python"] = true,
				["/proj/.customvenv/bin/pip"] = true,
			},
		}

		package.loaded["pyworks.utils"] = {
			get_project_paths = function()
				return stubs.project_dir, stubs.venv_path
			end,
			is_plugin_installed = function()
				return false
			end,
			check_python_import = function()
				return false
			end,
			system_with_timeout = function()
				return true, "Python 3.12.0\n", ""
			end,
		}
		package.loaded["pyworks"] = {
			get_config = function()
				return { python = { use_uv = true, preferred_venv_name = stubs.preferred } }
			end,
		}

		vim.fn.isdirectory = function(path)
			return stubs.existing_dirs[path] and 1 or 0
		end
		vim.fn.executable = function(path)
			return stubs.executables[path] and 1 or 0
		end
		vim.fn.exepath = function(name)
			if name == "python3" then
				return "/usr/bin/python3"
			end
			return ""
		end
		vim.notify = function() end

		package.loaded["pyworks.diagnostics"] = nil
		diagnostics = require("pyworks.diagnostics")

		-- Deterministic capability state: reset anything left by an earlier
		-- test and pin matplotlib so ensure_matplotlib_probe never schedules a
		-- stray async probe callback.
		local cap_ok, capability = pcall(require, "pyworks.image.capability")
		if cap_ok and type(capability) == "table" then
			if type(capability._reset_matplotlib_probe) == "function" then
				capability._reset_matplotlib_probe()
			end
			if type(capability._set_matplotlib_state) == "function" then
				capability._set_matplotlib_state({ status = "no_venv", detail = "test stub" })
			end
		end
	end)

	after_each(function()
		cleanup_diag_buffers()
		local cap_ok, capability = pcall(require, "pyworks.image.capability")
		if cap_ok and type(capability) == "table" and type(capability._reset_matplotlib_probe) == "function" then
			capability._reset_matplotlib_probe()
		end
		package.loaded["pyworks.diagnostics"] = saved.diagnostics
		package.loaded["pyworks.utils"] = saved.utils
		package.loaded["pyworks"] = saved.pyworks
		package.loaded["pyworks.image.capability"] = saved.capability
		vim.notify = saved.notify
		vim.fn.isdirectory = saved.isdirectory
		vim.fn.executable = saved.executable
		vim.fn.exepath = saved.exepath
	end)

	it("runs twice without bdelete, avoids E95, and uses unique buffer names", function()
		local ok1, err1 = pcall(diagnostics.run_diagnostics)
		assert.is_true(ok1, "first diagnostics run failed: " .. tostring(err1))
		local buf1 = vim.api.nvim_get_current_buf()
		local name1 = vim.api.nvim_buf_get_name(buf1)
		assert.is_truthy(name1:match("Pyworks Diagnostics$"))

		-- Deliberately keep the first diagnostics buffer open (no bdelete).
		local ok2, err2 = pcall(diagnostics.run_diagnostics)
		assert.is_true(ok2, "second diagnostics run failed: " .. tostring(err2))
		local buf2 = vim.api.nvim_get_current_buf()
		local name2 = vim.api.nvim_buf_get_name(buf2)
		assert.are_not.equal(name1, name2)
		assert.is_truthy(name2:match("Pyworks Diagnostics 2$"))
		assert.is_true(vim.api.nvim_buf_is_valid(buf1), "first report buffer should still exist")

		local content = table.concat(vim.api.nvim_buf_get_lines(buf2, 0, -1, false), "\n")
		assert.is_truthy(content:match("Working Directory"))
		assert.is_truthy(content:match("Virtual Environment"))
		assert.is_truthy(content:match("Plugin Dependencies"))
		assert.is_truthy(content:match("Python Dependencies"))
	end)

	it("reports the resolved configured venv path matching config display", function()
		assert.is_true(diagnostics.run_diagnostics())
		local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")

		assert.is_truthy(content:match("preferred_venv_name: %.customvenv"))
		assert.is_truthy(content:match("/proj/%.customvenv: EXISTS"))
		assert.is_truthy(content:match("/proj/%.customvenv/bin/python: FOUND"))
		assert.is_truthy(content:match("/proj/%.customvenv/bin/pip: FOUND"))
		-- Old hardcoded path must not be reported when a different venv is configured.
		assert.is_nil(content:match("/proj/%.venv:"))
	end)

	it("reports jupytext CLI only once (duplicate PATH probe removed)", function()
		assert.is_true(diagnostics.run_diagnostics())
		local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		local _, count = content:gsub("jupytext CLI", "")
		assert.equals(1, count)
	end)

	it("reports surfaces, resolved options and the shared capability verdict", function()
		local saved_cap = package.loaded["pyworks.image.capability"]
		package.loaded["pyworks.image.capability"] = {
			ensure_matplotlib_probe = function()
				return { status = "installed", python = "/proj/.customvenv/bin/python3" }
			end,
			get = function()
				return {
					schema = "pyworks.capabilities/1",
					level = "degraded",
					backend = "kitty",
					terminal = "ghostty",
					multiplexer = "tmux",
					reason = "tmux: allow-passthrough off",
					fixes = { "set -g allow-passthrough on" },
					matplotlib = { status = "installed", python = "/proj/.customvenv/bin/python3" },
					surfaces = {
						text = { configured = "inline", resolved = "inline", reason = "default" },
						error = { configured = "float", resolved = "float", reason = "default" },
						image = { configured = "inline", resolved = "inline", reason = "default" },
					},
				}
			end,
			headline = function(r)
				return string.format(
					"Image capability: %s (backend=%s, terminal=%s, multiplexer=%s)",
					r.level,
					r.backend,
					r.terminal,
					r.multiplexer
				)
			end,
			format_matplotlib = function()
				return "Matplotlib in project venv: installed (/proj/.customvenv/bin/python3)"
			end,
		}
		package.loaded["pyworks"].get_config = function()
			return {
				python = { use_uv = true, preferred_venv_name = stubs.preferred },
				image = { enabled = true, backend = "auto" },
				execution = { transport = "molten" },
				output = { panel = { enabled = false }, float = { enabled = true } },
			}
		end
		local ok, err = pcall(diagnostics.run_diagnostics)
		package.loaded["pyworks.image.capability"] = saved_cap
		assert.is_true(ok, tostring(err))
		local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		assert.is_truthy(content:match("output%.surfaces%.text: configured=inline resolved=inline %(default%)"))
		assert.is_truthy(content:match("output%.surfaces%.image: configured=inline resolved=inline %(default%)"))
		assert.is_truthy(content:match("image%.enabled=true image%.backend=auto execution%.transport=molten"))
		assert.is_truthy(
			content:match("Image capability: degraded %(backend=kitty, terminal=ghostty, multiplexer=tmux%)")
		)
		assert.is_truthy(content:match("Capability reason: tmux: allow%-passthrough off"))
		assert.is_truthy(content:match("Capability fix: set %-g allow%-passthrough on"))
		assert.is_truthy(content:match("Matplotlib in project venv: installed"))
	end)

	it("survives a capability module missing headline/format_matplotlib hooks", function()
		local saved_cap = package.loaded["pyworks.image.capability"]
		package.loaded["pyworks.image.capability"] = {
			ensure_matplotlib_probe = function() end,
			get = function()
				return {
					level = "degraded",
					backend = "kitty",
					terminal = "ghostty",
					multiplexer = "tmux",
					reason = "tmux: allow-passthrough off",
					fixes = { "set -g allow-passthrough on" },
					matplotlib = { status = "missing" },
					surfaces = {
						text = { configured = "inline", resolved = "inline", reason = "default" },
					},
				}
			end,
		}
		local ok, err = pcall(diagnostics.run_diagnostics)
		assert.is_true(ok, tostring(err))
		local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		assert.is_truthy(
			content:match("Image capability: degraded %(backend=kitty, terminal=ghostty, multiplexer=tmux%)")
		)
		assert.is_truthy(content:match("Matplotlib in project venv: MISSING"))
		assert.is_truthy(content:match("output%.surfaces%.text: configured=inline resolved=inline %(default%)"))

		-- A capability module with no get() at all is reported unavailable.
		package.loaded["pyworks.image.capability"] = {}
		local ok2, err2 = pcall(diagnostics.run_diagnostics)
		package.loaded["pyworks.image.capability"] = saved_cap
		assert.is_true(ok2, tostring(err2))
		local content2 = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		assert.is_truthy(content2:match("Capability report unavailable"))
	end)
end)
