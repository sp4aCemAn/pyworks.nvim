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
end)
