-- Security spec for python-module exec paths.
--
-- HERMETIC: every test controls its own cwd/environment and stubs any
-- function that could touch a real venv, so the suite cannot create a
-- .venv in the repo root (that actually happened — a tempdir "filepath"
-- hit the cwd fallback in get_project_paths and spawned a venv in the
-- repo; see utils.get_project_paths and the integration_spec
-- hermeticity guard).

describe("python command security", function()
	local python

	before_each(function()
		package.loaded["pyworks.languages.python"] = nil
		python = require("pyworks.languages.python")
	end)

	describe("shell safety", function()
		it("should not contain sh -c wrapping pattern in python.lua", function()
			local source_path = "lua/pyworks/languages/python.lua"
			local lines = vim.fn.readfile(source_path)
			local source = table.concat(lines, "\n")
			assert.is_nil(source:match('"sh",%s*"-c"'), "python.lua should not use sh -c wrapping")
		end)

		it("should not contain sh -c wrapping pattern in utils.lua", function()
			local source_path = "lua/pyworks/utils.lua"
			local lines = vim.fn.readfile(source_path)
			local source = table.concat(lines, "\n")
			assert.is_nil(source:match('"sh",%s*"-c"'), "utils.lua should not use sh -c wrapping")
		end)
	end)

	describe("pip_path nil safety", function()
		it("get_pip_path should return nil when no venv exists", function()
			-- Hermeticity: get_project_paths falls back to cwd when the path
			-- is not a readable file, and to VIRTUAL_ENV/CONDA_PREFIX when
			-- the project venv is missing. Pin ALL of those so the result
			-- reflects the test, not the host.
			local saved_cwd = vim.fn.getcwd()
			local saved_virtual_env = vim.env.VIRTUAL_ENV
			local saved_conda_prefix = vim.env.CONDA_PREFIX

			local scratch = vim.fn.tempname()
			vim.fn.mkdir(scratch, "p")
			vim.cmd("cd " .. vim.fn.fnameescape(scratch))
			vim.env.VIRTUAL_ENV = nil
			vim.env.CONDA_PREFIX = nil

			local ok, result = pcall(python.get_pip_path, "/nonexistent/path/file.py")

			vim.cmd("cd " .. vim.fn.fnameescape(saved_cwd))
			vim.env.VIRTUAL_ENV = saved_virtual_env
			vim.env.CONDA_PREFIX = saved_conda_prefix
			vim.fn.delete(scratch, "rf")

			assert.is_true(ok, "get_pip_path must not error on a nonexistent path")
			assert.is_nil(result)
		end)
	end)

	describe("package-name validation on exec paths", function()
		it("install_packages rejects pip option smuggling before any venv work", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local filepath = dir .. "/file.py" -- a real FILE: no cwd fallback
			vim.fn.writefile({}, filepath)

			-- Spy on create_venv: the validator must short-circuit BEFORE
			-- any environment work, so this must stay at zero calls.
			local create_venv_calls = 0
			local original_create_venv = python.create_venv
			python.create_venv = function()
				create_venv_calls = create_venv_calls + 1
				return true
			end

			local ok, result = pcall(python.install_packages, {
				"--index-url",
				"http://evil/simple",
				"--extra-index-url",
				"extra-index-url", -- option lookalike: charset-valid, denied
			}, filepath)

			python.create_venv = original_create_venv

			assert.is_true(ok, "install_packages must not error on invalid names")
			assert.is_false(result)
			assert.equals(0, create_venv_calls, "validation must short-circuit before any venv work")
			assert.equals(0, vim.fn.isdirectory(dir .. "/.venv"), "no venv may be created in the target dir")
			-- Repo-root canary: this exact bug polluted the working tree once.
			assert.equals(0, vim.fn.isdirectory("lua/../.venv"), "no venv may be created in the repo root")

			vim.fn.delete(dir, "rf")
		end)

		it("uninstall path strips invalid names instead of passing them to pip", function()
			-- Direct validator coverage for the uninstall wiring
			local valid, invalid = require("pyworks.core.packages").validate_package_names({
				"requests",
				"--user",
			})
			assert.same({ "requests" }, valid)
			assert.same({ "--user" }, invalid)
		end)
	end)

	describe("config.use_uv is honored", function()
		-- Regression: create_venv hardcoded `executable("uv")==1` and ignored
		-- config.use_uv entirely, so use_uv=false still produced uv venvs.
		local utils
		local orig_system, orig_executable, orig_has_venv, orig_gpp

		before_each(function()
			utils = require("pyworks.utils")
			orig_system = utils.system_with_timeout
			orig_executable = vim.fn.executable
			orig_has_venv = python.has_venv
			orig_gpp = utils.get_project_paths
			python.has_venv = function()
				return false
			end
			utils.get_project_paths = function()
				return "/tmp/pw_proj", "/tmp/pw_proj/.venv"
			end
			-- uv is installed on PATH
			vim.fn.executable = function(x)
				return x == "uv" and 1 or 0
			end
		end)
		after_each(function()
			utils.system_with_timeout = orig_system
			vim.fn.executable = orig_executable
			python.has_venv = orig_has_venv
			utils.get_project_paths = orig_gpp
		end)

		it("uses uv when use_uv=true (uv available)", function()
			python.configure({ use_uv = true })
			local captured
			utils.system_with_timeout = function(cmd)
				captured = cmd
				return true, "", nil
			end
			python.create_venv("/tmp/pw_proj/file.py")
			assert.equals("uv", captured[1])
			assert.equals("venv", captured[2])
		end)

		it("uses python -m venv when use_uv=false even though uv is available", function()
			python.configure({ use_uv = false })
			local captured
			utils.system_with_timeout = function(cmd)
				captured = cmd
				return true, "", nil
			end
			python.create_venv("/tmp/pw_proj/file.py")
			assert.is_not.equals("uv", captured[1])
			assert.equals("-m", captured[2])
			assert.equals("venv", captured[3])
		end)
	end)

	describe("install_essentials validates config.essentials before exec", function()
		-- Doctrine: every exec path sits behind the charset validator. essentials
		-- previously reached pip unvalidated, so a typo'd option like "--index-url"
		-- in config.essentials would be passed to pip.
		local utils, state, python_mod

		before_each(function()
			package.loaded["pyworks.languages.python"] = nil
			python = require("pyworks.languages.python")
			python_mod = python
			utils = require("pyworks.utils")
			state = require("pyworks.core.state")

			python_mod.configure({ essentials = { "goodpkg", "--index-url" }, auto_install_essentials = true })
			python_mod.has_venv = function()
				return true
			end
			-- Everything reports "missing" so both reach the install step.
			python_mod.is_package_installed_async = function(_, _, cb)
				cb(false)
			end
			python_mod.get_package_manager = function()
				return "/venv/bin/pip"
			end
			python_mod.get_pip_path = function()
				return "/venv/bin/pip"
			end
			utils.get_project_paths = function()
				return "/tmp/pw_proj", "/tmp/pw_proj/.venv"
			end
			-- no in-flight guard interference
			local orig_get = state.get
			state.get = function(k)
				if k:match("installing") then
					return nil
				end
				return orig_get(k)
			end
		end)

		it("drops the invalid essential and never passes it to pip", function()
			local captured_cmd
			local orig_system, orig_exec, orig_isdir
			orig_system = vim.system
			orig_exec = vim.fn.executable
			orig_isdir = vim.fn.isdirectory
			vim.system = function(cmd)
				captured_cmd = cmd
				return {
					wait = function()
						return { code = 0 }
					end,
				}
			end
			vim.fn.executable = function()
				return 1
			end
			vim.fn.isdirectory = function()
				return 1
			end

			python_mod.install_essentials("/tmp/pw_proj/file.py")
			-- run any pending vim.schedule callbacks
			vim.wait(100)

			vim.system = orig_system
			vim.fn.executable = orig_exec
			vim.fn.isdirectory = orig_isdir

			assert.is_not_nil(captured_cmd, "pip install should still run for the valid essential")
			local joined = " " .. table.concat(captured_cmd, " ") .. " "
			assert.is_truthy(joined:find(" goodpkg ", 1, true), "valid essential must be installed")
			assert.is_nil(joined:find("index-url", 1, true), "option lookalike must be rejected, not exec'd")
		end)
	end)
end)
