-- Test suite for pyworks.utils module
-- Run with: nvim --headless -c "PlenaryBustedDirectory tests/ {minimal_init = 'tests/minimal_init.lua'}"

local utils = require("pyworks.utils")

describe("utils", function()
	describe("get_project_paths", function()
		it("should find project root from nested file", function()
			-- Setup: Create temp project structure
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project .. "/subdir", "p")
			vim.fn.mkdir(temp_project .. "/.venv", "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local test_file = temp_project .. "/subdir/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			-- Test
			local project_dir, venv_path = utils.get_project_paths(test_file)

			-- Assert
			assert.equals(temp_project, project_dir)
			assert.equals(temp_project .. "/.venv", venv_path)

			-- Cleanup
			vim.fn.delete(temp_project, "rf")
		end)

		it("should cache results for same project", function()
			-- Setup
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project .. "/.venv", "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local file1 = temp_project .. "/file1.py"
			local file2 = temp_project .. "/file2.py"
			vim.fn.writefile({ "print('1')" }, file1)
			vim.fn.writefile({ "print('2')" }, file2)

			-- Test: Both files should return same project_dir
			local proj1, venv1 = utils.get_project_paths(file1)
			local proj2, venv2 = utils.get_project_paths(file2)

			-- Assert
			assert.equals(proj1, proj2)
			assert.equals(venv1, venv2)
			assert.equals(temp_project, proj1)

			-- Cleanup
			vim.fn.delete(temp_project, "rf")
		end)

		it("should return different paths for different projects", function()
			-- Setup: Create two separate projects
			local project1 = vim.fn.tempname()
			local project2 = vim.fn.tempname()
			vim.fn.mkdir(project1 .. "/.venv", "p")
			vim.fn.mkdir(project2 .. "/.venv", "p")
			vim.fn.writefile({ "" }, project1 .. "/setup.py")
			vim.fn.writefile({ "" }, project2 .. "/setup.py")
			local file1 = project1 .. "/test1.py"
			local file2 = project2 .. "/test2.py"
			vim.fn.writefile({ "print('1')" }, file1)
			vim.fn.writefile({ "print('2')" }, file2)

			-- Test
			local proj1, venv1 = utils.get_project_paths(file1)
			local proj2, venv2 = utils.get_project_paths(file2)

			-- Assert: Should be different
			assert.is_not.equals(proj1, proj2)
			assert.equals(project1, proj1)
			assert.equals(project2, proj2)

			-- Cleanup
			vim.fn.delete(project1, "rf")
			vim.fn.delete(project2, "rf")
		end)

		it("should handle non-existent files gracefully", function()
			local fake_file = "/nonexistent/path/to/file.py"
			local project_dir, venv_path = utils.get_project_paths(fake_file)

			-- Should fall back to cwd
			assert.equals(vim.fn.getcwd(), project_dir)
			assert.equals(vim.fn.getcwd() .. "/.venv", venv_path)
		end)
	end)

	describe("find_project_root", function()
		it("should find .venv marker", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir .. "/nested/deep", "p")
			vim.fn.mkdir(temp_dir .. "/.venv", "p")

			local root = utils.find_project_root(temp_dir .. "/nested/deep")

			assert.equals(temp_dir, root)
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should find pyproject.toml marker", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir .. "/src", "p")
			vim.fn.writefile({ "" }, temp_dir .. "/pyproject.toml")

			local root = utils.find_project_root(temp_dir .. "/src")

			assert.equals(temp_dir, root)
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should prioritize .venv over other markers", function()
			-- Create nested structure with multiple markers
			local outer = vim.fn.tempname()
			local inner = outer .. "/inner"
			vim.fn.mkdir(inner .. "/.venv", "p")
			vim.fn.writefile({ "" }, outer .. "/pyproject.toml")

			-- Starting from inner, should find inner/.venv first
			local root = utils.find_project_root(inner)

			assert.equals(inner, root)
			vim.fn.delete(outer, "rf")
		end)

		it("should return start_dir if no markers found", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")

			local root = utils.find_project_root(temp_dir)

			-- Should return the directory itself or cwd
			assert.is_true(root == temp_dir or root == vim.fn.getcwd())
			vim.fn.delete(temp_dir, "rf")
		end)
	end)

	describe("detect_project_type", function()
		it("should detect Django projects", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")
			vim.fn.writefile({ "" }, temp_dir .. "/manage.py")

			local project_type = utils.detect_project_type(temp_dir)

			assert.equals("Django", project_type)
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should detect Flask projects", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")
			vim.fn.writefile({ "from flask import Flask", "app = Flask(__name__)" }, temp_dir .. "/app.py")

			local project_type = utils.detect_project_type(temp_dir)

			assert.equals("Flask", project_type)
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should detect Poetry projects", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")
			vim.fn.writefile({ "[tool.poetry]" }, temp_dir .. "/pyproject.toml")

			local project_type = utils.detect_project_type(temp_dir)

			assert.equals("Poetry/Modern Python", project_type)
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should return 'Python' for unknown projects", function()
			local temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")

			local project_type = utils.detect_project_type(temp_dir)

			assert.equals("Python", project_type)
			vim.fn.delete(temp_dir, "rf")
		end)
	end)

	describe("has_venv", function()
		local saved_cwd
		local saved_virtual_env
		local saved_conda_prefix
		local temp_dir

		before_each(function()
			saved_cwd = vim.fn.getcwd()
			saved_virtual_env = vim.env.VIRTUAL_ENV
			saved_conda_prefix = vim.env.CONDA_PREFIX
			temp_dir = vim.fn.tempname()
			vim.fn.mkdir(temp_dir, "p")
			vim.fn.chdir(temp_dir)
			vim.env.VIRTUAL_ENV = nil
			vim.env.CONDA_PREFIX = nil
			-- configure() clears the path cache so has_venv resolves from cwd
			utils.configure({ preferred_venv_name = ".venv" })
		end)

		after_each(function()
			vim.fn.chdir(saved_cwd)
			vim.env.VIRTUAL_ENV = saved_virtual_env
			vim.env.CONDA_PREFIX = saved_conda_prefix
			utils.configure({ preferred_venv_name = ".venv" })
			vim.fn.delete(temp_dir, "rf")
		end)

		it("should return false without a venv and true after it exists", function()
			assert.is_false(utils.has_venv())
			vim.fn.mkdir(temp_dir .. "/.venv", "p")
			assert.is_true(utils.has_venv())
		end)
	end)

	describe("preferred_venv_name", function()
		local saved_cwd
		local saved_virtual_env
		local saved_conda_prefix
		local saved_utils_module
		local saved_python_module
		local saved_host_prog
		local temp_dirs
		local fresh_utils

		local function make_temp_dir()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			table.insert(temp_dirs, dir)
			return dir
		end

		before_each(function()
			saved_cwd = vim.fn.getcwd()
			saved_virtual_env = vim.env.VIRTUAL_ENV
			saved_conda_prefix = vim.env.CONDA_PREFIX
			saved_utils_module = package.loaded["pyworks.utils"]
			saved_python_module = package.loaded["pyworks.languages.python"]
			saved_host_prog = vim.g.python3_host_prog
			temp_dirs = {}
			vim.env.VIRTUAL_ENV = nil
			vim.env.CONDA_PREFIX = nil
			package.loaded["pyworks.utils"] = nil
			package.loaded["pyworks.languages.python"] = nil
			fresh_utils = require("pyworks.utils")
		end)

		after_each(function()
			vim.fn.chdir(saved_cwd)
			vim.env.VIRTUAL_ENV = saved_virtual_env
			vim.env.CONDA_PREFIX = saved_conda_prefix
			vim.g.python3_host_prog = saved_host_prog
			package.loaded["pyworks.utils"] = saved_utils_module
			package.loaded["pyworks.languages.python"] = saved_python_module
			for _, dir in ipairs(temp_dirs) do
				vim.fn.delete(dir, "rf")
			end
		end)

		it("resolves the configured name first, then legacy .venv", function()
			local project = make_temp_dir()
			vim.fn.writefile({ "" }, project .. "/pyproject.toml")
			vim.fn.mkdir(project .. "/.venv", "p")
			vim.fn.mkdir(project .. "/.customvenv", "p")
			local test_file = project .. "/test.py"
			vim.fn.writefile({ "" }, test_file)

			fresh_utils.configure({ preferred_venv_name = ".customvenv" })
			local project_dir, venv_path = fresh_utils.get_project_paths(test_file)
			assert.equals(project, project_dir)
			assert.equals(project .. "/.customvenv", venv_path)

			-- Legacy fallback when the configured name does not exist.
			local legacy_project = make_temp_dir()
			vim.fn.writefile({ "" }, legacy_project .. "/pyproject.toml")
			vim.fn.mkdir(legacy_project .. "/.venv", "p")
			local legacy_file = legacy_project .. "/test.py"
			vim.fn.writefile({ "" }, legacy_file)

			local legacy_project_dir, legacy_venv_path = fresh_utils.get_project_paths(legacy_file)
			assert.equals(legacy_project, legacy_project_dir)
			assert.equals(legacy_project .. "/.venv", legacy_venv_path)
		end)

		it("uses the configured name for the nonexistent-file fallback", function()
			local project = make_temp_dir()
			vim.fn.chdir(project)
			local cwd = vim.fn.getcwd()
			fresh_utils.configure({ preferred_venv_name = ".customvenv" })

			local project_dir, venv_path = fresh_utils.get_project_paths("/nonexistent/path/file.py")
			assert.equals(cwd, project_dir)
			assert.equals(cwd .. "/.customvenv", venv_path)
		end)

		it("find_project_root recognizes configured and legacy markers", function()
			local configured_project = make_temp_dir()
			vim.fn.mkdir(configured_project .. "/nested/deep", "p")
			vim.fn.mkdir(configured_project .. "/.customvenv", "p")

			local legacy_project = make_temp_dir()
			vim.fn.mkdir(legacy_project .. "/nested/deep", "p")
			vim.fn.mkdir(legacy_project .. "/.venv", "p")

			fresh_utils.configure({ preferred_venv_name = ".customvenv" })
			assert.equals(configured_project, fresh_utils.find_project_root(configured_project .. "/nested/deep"))
			assert.equals(legacy_project, fresh_utils.find_project_root(legacy_project .. "/nested/deep"))
		end)

		it("clears cached paths when reconfigured", function()
			local project = make_temp_dir()
			vim.fn.writefile({ "" }, project .. "/pyproject.toml")
			vim.fn.mkdir(project .. "/.first", "p")
			vim.fn.mkdir(project .. "/.second", "p")
			local test_file = project .. "/test.py"
			vim.fn.writefile({ "" }, test_file)

			fresh_utils.configure({ preferred_venv_name = ".first" })
			local _, first_venv = fresh_utils.get_project_paths(test_file)
			assert.equals(project .. "/.first", first_venv)

			fresh_utils.configure({ preferred_venv_name = ".second" })
			local _, second_venv = fresh_utils.get_project_paths(test_file)
			assert.equals(project .. "/.second", second_venv)
		end)

		it("ignores invalid names and validates the opts argument", function()
			local invalid_names = { "", "   ", "a/b", "a\\b", ".", "..", 123, false, {} }
			for _, name in ipairs(invalid_names) do
				assert.has_no.errors(function()
					fresh_utils.configure({ preferred_venv_name = name })
				end)
			end
			assert.has_error(function()
				fresh_utils.configure("not-a-table")
			end)

			local project = make_temp_dir()
			vim.fn.chdir(project)
			local cwd = vim.fn.getcwd()
			local project_dir, venv_path = fresh_utils.get_project_paths("/nonexistent/path/file.py")
			assert.equals(cwd, project_dir)
			assert.equals(cwd .. "/.venv", venv_path)
		end)

		it("setup_python_host uses the configured venv", function()
			local project = make_temp_dir()
			vim.fn.writefile({ "" }, project .. "/pyproject.toml")
			vim.fn.mkdir(project .. "/.customvenv/bin", "p")
			local python_bin = project .. "/.customvenv/bin/python3"
			vim.fn.writefile({ "#!/bin/sh\nexit 0\n" }, python_bin)
			vim.uv.fs_chmod(python_bin, 493) -- 0755
			local test_file = project .. "/test.py"
			vim.fn.writefile({ "" }, test_file)

			fresh_utils.configure({ preferred_venv_name = ".customvenv" })
			vim.g.python3_host_prog = nil
			local python = require("pyworks.languages.python")
			python.setup_python_host(test_file)

			assert.equals(python_bin, vim.g.python3_host_prog)
		end)
	end)

	describe("path utilities", function()
		it("path_join should concatenate paths", function()
			local result = utils.path_join("foo", "bar", "baz.txt")
			assert.equals("foo/bar/baz.txt", result)
		end)

		it("path_exists should detect existing paths", function()
			local temp_file = vim.fn.tempname()
			vim.fn.writefile({ "" }, temp_file)

			assert.is_true(utils.path_exists(temp_file))
			assert.is_false(utils.path_exists("/nonexistent/path"))

			vim.fn.delete(temp_file)
		end)

		it("ensure_directory should create directories", function()
			local temp_dir = vim.fn.tempname() .. "/nested/deep"

			utils.ensure_directory(temp_dir)

			assert.is_true(utils.path_exists(temp_dir))
			vim.fn.delete(vim.fn.fnamemodify(temp_dir, ":h:h"), "rf")
		end)
	end)

	describe("system_with_timeout", function()
		it("should execute table commands successfully", function()
			local success, output, code = utils.system_with_timeout({ "echo", "hello world" }, 5000)

			assert.is_true(success)
			assert.equals(0, code)
			assert.equals("hello world", vim.trim(output))
		end)

		it("should handle paths with spaces via table args", function()
			local temp_dir = vim.fn.tempname() .. " with spaces"
			vim.fn.mkdir(temp_dir, "p")
			local test_file = temp_dir .. "/test.txt"
			vim.fn.writefile({ "content" }, test_file)

			local success, output, code = utils.system_with_timeout({ "cat", test_file }, 5000)

			assert.is_true(success)
			assert.equals(0, code)
			assert.equals("content", vim.trim(output))

			vim.fn.delete(temp_dir, "rf")
		end)

		it("should handle command failures", function()
			local success, output, code = utils.system_with_timeout({ "false" }, 5000)

			assert.is_false(success)
			assert.is_not.equals(0, code)
		end)

		it("should use default timeout when not specified", function()
			local success, output, code = utils.system_with_timeout({ "echo", "quick" })

			assert.is_true(success)
			assert.equals("quick", vim.trim(output))
		end)

		it("should reject string commands", function()
			assert.has_error(function()
				utils.system_with_timeout("echo hello", 5000)
			end)
		end)
	end)

	describe("async_system_call", function()
		it("should execute table commands asynchronously", function()
			local result_stdout = nil
			local result_success = nil

			utils.async_system_call({ "echo", "table test" }, function(success, stdout, stderr, exit_code)
				result_success = success
				result_stdout = vim.trim(stdout)
			end)

			vim.wait(1000, function()
				return result_stdout ~= nil
			end)

			assert.is_true(result_success)
			assert.equals("table test", result_stdout)
		end)

		it("should handle command failures", function()
			local result_success = nil
			local result_exit_code = nil

			utils.async_system_call({ "false" }, function(success, stdout, stderr, exit_code)
				result_success = success
				result_exit_code = exit_code
			end)

			vim.wait(1000, function()
				return result_exit_code ~= nil
			end)

			assert.is_false(result_success)
			assert.is_not.equals(0, result_exit_code)
		end)
	end)

	describe("external venv detection", function()
		local saved_virtual_env
		local saved_conda_prefix

		before_each(function()
			saved_virtual_env = vim.env.VIRTUAL_ENV
			saved_conda_prefix = vim.env.CONDA_PREFIX
			package.loaded["pyworks.utils"] = nil
		end)

		after_each(function()
			vim.env.VIRTUAL_ENV = saved_virtual_env
			vim.env.CONDA_PREFIX = saved_conda_prefix
			package.loaded["pyworks.utils"] = nil
		end)

		it("should use $VIRTUAL_ENV when set and no local .venv exists", function()
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project, "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			local external_venv = vim.fn.tempname()
			vim.fn.mkdir(external_venv .. "/bin", "p")

			vim.env.VIRTUAL_ENV = external_venv
			vim.env.CONDA_PREFIX = nil
			local fresh_utils = require("pyworks.utils")

			local project_dir, venv_path = fresh_utils.get_project_paths(test_file)

			assert.equals(temp_project, project_dir)
			assert.equals(external_venv, venv_path)

			vim.fn.delete(temp_project, "rf")
			vim.fn.delete(external_venv, "rf")
		end)

		it("should prefer local .venv over $VIRTUAL_ENV", function()
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project .. "/.venv", "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			local external_venv = vim.fn.tempname()
			vim.fn.mkdir(external_venv, "p")

			vim.env.VIRTUAL_ENV = external_venv
			local fresh_utils = require("pyworks.utils")

			local project_dir, venv_path = fresh_utils.get_project_paths(test_file)

			assert.equals(temp_project, project_dir)
			assert.equals(temp_project .. "/.venv", venv_path)

			vim.fn.delete(temp_project, "rf")
			vim.fn.delete(external_venv, "rf")
		end)

		it("should use $CONDA_PREFIX when set and no .venv or $VIRTUAL_ENV", function()
			local temp_project = vim.fn.tempname()
			vim.fn.mkdir(temp_project, "p")
			vim.fn.writefile({ "" }, temp_project .. "/pyproject.toml")
			local test_file = temp_project .. "/test.py"
			vim.fn.writefile({ "print('test')" }, test_file)

			local conda_env = vim.fn.tempname()
			vim.fn.mkdir(conda_env, "p")

			vim.env.VIRTUAL_ENV = nil
			vim.env.CONDA_PREFIX = conda_env
			local fresh_utils = require("pyworks.utils")

			local project_dir, venv_path = fresh_utils.get_project_paths(test_file)

			assert.equals(temp_project, project_dir)
			assert.equals(conda_env, venv_path)

			vim.fn.delete(temp_project, "rf")
			vim.fn.delete(conda_env, "rf")
		end)
	end)

	describe("check_python_import security", function()
		local utils_mod
		local original_module
		local original_host_prog

		before_each(function()
			original_module = package.loaded["pyworks.utils"]
			package.loaded["pyworks.utils"] = nil
			utils_mod = require("pyworks.utils")
			original_host_prog = vim.g.python3_host_prog
			vim.g.python3_host_prog = "/fake/python3"
		end)

		after_each(function()
			vim.g.python3_host_prog = original_host_prog
			package.loaded["pyworks.utils"] = original_module
		end)

		it("should reject module names with semicolons without invoking system", function()
			local calls = 0
			utils_mod.system_with_timeout = function()
				calls = calls + 1
				return true, "", 0
			end
			local result = utils_mod.check_python_import("os; import subprocess")
			assert.is_false(result)
			assert.equals(0, calls)
		end)

		it("should reject module names with spaces without invoking system", function()
			local calls = 0
			utils_mod.system_with_timeout = function()
				calls = calls + 1
				return true, "", 0
			end
			local result = utils_mod.check_python_import("os import sys")
			assert.is_false(result)
			assert.equals(0, calls)
		end)

		it("should reject nil module name without invoking system", function()
			local calls = 0
			utils_mod.system_with_timeout = function()
				calls = calls + 1
				return true, "", 0
			end
			local result = utils_mod.check_python_import(nil)
			assert.is_false(result)
			assert.equals(0, calls)
		end)

		it("should accept valid dotted module names with expected argv", function()
			local calls = {}
			utils_mod.system_with_timeout = function(cmd, timeout)
				table.insert(calls, { cmd = cmd, timeout = timeout })
				return true, "", 0
			end

			assert.is_true(utils_mod.check_python_import("numpy"))
			assert.is_true(utils_mod.check_python_import("jupyter_client"))
			assert.is_true(utils_mod.check_python_import("PIL.Image"))
			assert.equals(3, #calls)
			for _, call in ipairs(calls) do
				assert.equals(30000, call.timeout)
				assert.equals("/fake/python3", call.cmd[1])
				assert.equals("-c", call.cmd[2])
				assert.equals(3, #call.cmd)
			end
			assert.equals("import numpy", calls[1].cmd[3])
			assert.equals("import jupyter_client", calls[2].cmd[3])
			assert.equals("import PIL.Image", calls[3].cmd[3])
		end)

		it("should return false when the system probe fails", function()
			utils_mod.system_with_timeout = function()
				return false, "ImportError", 1
			end
			assert.is_false(utils_mod.check_python_import("numpy"))
		end)
	end)

	describe("file operations", function()
		it("safe_file_write should write content", function()
			local temp_file = vim.fn.tempname()
			local content = "test content\nline 2"

			local success = utils.safe_file_write(temp_file, content)

			assert.is_true(success)
			local read_content = table.concat(vim.fn.readfile(temp_file), "\n")
			assert.equals(content, read_content)

			vim.fn.delete(temp_file)
		end)

		it("safe_file_read should read content", function()
			local temp_file = vim.fn.tempname()
			local content = "test content"
			vim.fn.writefile({ content }, temp_file)

			local read_content, err = utils.safe_file_read(temp_file)

			assert.is_nil(err)
			assert.equals(content, vim.trim(read_content))

			vim.fn.delete(temp_file)
		end)

		it("safe_file_read should handle missing files", function()
			local content, err = utils.safe_file_read("/nonexistent/file")

			assert.is_nil(content)
			assert.is_not_nil(err)
			assert.is_not_nil(err:match("Failed to open file"))
		end)
	end)
end)
