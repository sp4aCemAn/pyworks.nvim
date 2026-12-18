-- Test suite for pyworks.core.packages module
-- Tests import detection and package mapping

local cache = require("pyworks.core.cache")
local packages = require("pyworks.core.packages")

describe("packages", function()
	describe("scan_imports", function()
		it("should extract package names from simple imports", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"import os",
				"import json",
				"import numpy",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			assert.is_true(vim.tbl_contains(imports, "os"))
			assert.is_true(vim.tbl_contains(imports, "json"))
			assert.is_true(vim.tbl_contains(imports, "numpy"))

			vim.fn.delete(temp_file)
		end)

		it("should NOT extract alias names from 'import X as Y'", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"import numpy as np",
				"import pandas as pd",
				"import matplotlib.pyplot as plt",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			-- Should have the package names
			assert.is_true(vim.tbl_contains(imports, "numpy"))
			assert.is_true(vim.tbl_contains(imports, "pandas"))
			assert.is_true(vim.tbl_contains(imports, "matplotlib"))

			-- Should NOT have the aliases
			assert.is_false(vim.tbl_contains(imports, "np"))
			assert.is_false(vim.tbl_contains(imports, "pd"))
			assert.is_false(vim.tbl_contains(imports, "plt"))

			vim.fn.delete(temp_file)
		end)

		it("should handle comma-separated imports with aliases", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"import os, sys, json",
				"import numpy as np, pandas as pd",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			-- Should have the package names
			assert.is_true(vim.tbl_contains(imports, "os"))
			assert.is_true(vim.tbl_contains(imports, "sys"))
			assert.is_true(vim.tbl_contains(imports, "json"))
			assert.is_true(vim.tbl_contains(imports, "numpy"))
			assert.is_true(vim.tbl_contains(imports, "pandas"))

			-- Should NOT have the aliases
			assert.is_false(vim.tbl_contains(imports, "np"))
			assert.is_false(vim.tbl_contains(imports, "pd"))

			vim.fn.delete(temp_file)
		end)

		it("should extract package from 'from X import Y'", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"from collections import defaultdict",
				"from pathlib import Path",
				"from sklearn.model_selection import train_test_split",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			assert.is_true(vim.tbl_contains(imports, "collections"))
			assert.is_true(vim.tbl_contains(imports, "pathlib"))
			assert.is_true(vim.tbl_contains(imports, "sklearn"))

			vim.fn.delete(temp_file)
		end)

		it("should skip relative imports", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"from . import utils",
				"from .. import config",
				"from .helpers import foo",
				"import numpy",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			-- Should NOT have relative imports
			assert.is_false(vim.tbl_contains(imports, "utils"))
			assert.is_false(vim.tbl_contains(imports, "config"))
			assert.is_false(vim.tbl_contains(imports, "helpers"))

			-- Should have regular imports
			assert.is_true(vim.tbl_contains(imports, "numpy"))

			vim.fn.delete(temp_file)
		end)

		it("should skip comments", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"# import fake_package",
				"import numpy  # real import",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			assert.is_false(vim.tbl_contains(imports, "fake_package"))
			assert.is_true(vim.tbl_contains(imports, "numpy"))

			vim.fn.delete(temp_file)
		end)

		local function imports_from_lines(lines)
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile(lines, temp_file)
			local imports = packages.scan_imports(temp_file, "python")
			vim.fn.delete(temp_file)
			return imports
		end

		it("ignores imports inside single- and double-quoted strings", function()
			local imports = imports_from_lines({
				'x = "import fake_single"',
				"y = 'from fake_double import (alpha, beta)'",
				"z = 'escaped \\' import fake_escaped_single \\''",
				'w = "escaped \\" import fake_escaped_double \\""',
				"import real_after_quotes",
			})
			assert.is_false(vim.tbl_contains(imports, "fake_single"))
			assert.is_false(vim.tbl_contains(imports, "fake_double"))
			assert.is_false(vim.tbl_contains(imports, "fake_escaped_single"))
			assert.is_false(vim.tbl_contains(imports, "fake_escaped_double"))
			assert.is_true(vim.tbl_contains(imports, "real_after_quotes"))
		end)

		it("ignores imports inside triple-quoted docstrings (both quote styles)", function()
			local imports = imports_from_lines({
				'"""Docstring:',
				"import fake_triple_double",
				"from fake_triple_from import (",
				"    nope,",
				")",
				'"""',
				"'''Another docstring:",
				"import fake_triple_single",
				"'''",
				"import real_after_docstrings",
			})
			assert.is_false(vim.tbl_contains(imports, "fake_triple_double"))
			assert.is_false(vim.tbl_contains(imports, "fake_triple_from"))
			assert.is_false(vim.tbl_contains(imports, "fake_triple_single"))
			assert.is_false(vim.tbl_contains(imports, "nope"))
			assert.is_true(vim.tbl_contains(imports, "real_after_docstrings"))
		end)

		it("handles prefixed string literals (r/f/b/u) as strings", function()
			local imports = imports_from_lines({
				'r = r"import fake_raw"',
				"f = f'import fake_fstring'",
				'b = b"import fake_bytes"',
				"u = u'''import fake_unicode'''",
				'rf = rf"from fake_raw_f import thing"',
				"import real_after_prefixes",
			})
			for _, fake in ipairs({
				"fake_raw",
				"fake_fstring",
				"fake_bytes",
				"fake_unicode",
				"fake_raw_f",
			}) do
				assert.is_false(vim.tbl_contains(imports, fake), fake .. " must not be extracted")
			end
			assert.is_true(vim.tbl_contains(imports, "real_after_prefixes"))
		end)

		it("handles escaped triple quotes without closing the string or opening state", function()
			local imports = imports_from_lines({
				'"""doc with escaped \\""" triple import fake_after_escaped_triple"""',
				"import real_after_escaped_triple",
				's = "a quote \\" then import fake_after_escaped_quote"',
				"import real_after_escaped_quote",
			})
			assert.is_false(vim.tbl_contains(imports, "fake_after_escaped_triple"))
			assert.is_false(vim.tbl_contains(imports, "fake_after_escaped_quote"))
			assert.is_true(vim.tbl_contains(imports, "real_after_escaped_triple"))
			assert.is_true(vim.tbl_contains(imports, "real_after_escaped_quote"))
		end)

		it("ignores quotes inside comments and extracts imports after comments", function()
			local imports = imports_from_lines({
				'# don\'t import fake_comment_quote """',
				'import real_after_comment  # "unterminated quote in comment',
				"import real_after_inline_comment",
			})
			assert.is_false(vim.tbl_contains(imports, "fake_comment_quote"))
			assert.is_false(vim.tbl_contains(imports, "don"))
			assert.is_true(vim.tbl_contains(imports, "real_after_comment"))
			assert.is_true(vim.tbl_contains(imports, "real_after_inline_comment"))
		end)

		it("honors backslash-newline continuations and bounds malformed strings at newline", function()
			local imports = imports_from_lines({
				'continued = "still string \\',
				'import fake_continuation"',
				"import real_after_continuation",
				'unterminated = "broken',
				"import real_after_unterminated",
			})
			assert.is_false(vim.tbl_contains(imports, "fake_continuation"))
			assert.is_true(vim.tbl_contains(imports, "real_after_continuation"))
			assert.is_true(vim.tbl_contains(imports, "real_after_unterminated"))
		end)
	end)

	describe("map_import_to_package", function()
		it("should map common aliases to package names", function()
			assert.equals("scikit-learn", packages.map_import_to_package("sklearn", "python"))
			assert.equals("opencv-python", packages.map_import_to_package("cv2", "python"))
			assert.equals("Pillow", packages.map_import_to_package("PIL", "python"))
			assert.equals("beautifulsoup4", packages.map_import_to_package("bs4", "python"))
		end)

		it("should return same name if no mapping exists", function()
			assert.equals("numpy", packages.map_import_to_package("numpy", "python"))
			assert.equals("pandas", packages.map_import_to_package("pandas", "python"))
		end)
	end)

	describe("is_stdlib", function()
		it("should recognize standard library modules", function()
			assert.is_true(packages.is_stdlib("os", "python"))
			assert.is_true(packages.is_stdlib("sys", "python"))
			assert.is_true(packages.is_stdlib("json", "python"))
			assert.is_true(packages.is_stdlib("collections", "python"))
			assert.is_true(packages.is_stdlib("pathlib", "python"))
			assert.is_true(packages.is_stdlib("asyncio", "python"))
		end)

		it("should not recognize third-party packages as stdlib", function()
			assert.is_false(packages.is_stdlib("numpy", "python"))
			assert.is_false(packages.is_stdlib("pandas", "python"))
			assert.is_false(packages.is_stdlib("requests", "python"))
		end)

		it("recognizes GUI and WSGI stdlib modules (v0.4.1 gap fix)", function()
			-- These were missing: `import tkinter` suggested installing the
			-- PyPI placeholder "tkinter" package (same false-suggestion class
			-- as the "comment" import bug fixed in v0.4.0).
			assert.is_true(packages.is_stdlib("tkinter", "python"))
			assert.is_true(packages.is_stdlib("turtle", "python"))
			assert.is_true(packages.is_stdlib("wsgiref", "python"))
		end)

		it("recognizes the complete Python 3.8+ public stdlib set", function()
			local added = {
				"ast",
				"venv",
				"ensurepip",
				"tokenize",
				"keyword",
				"zipapp",
				"pydoc",
				"site",
				"wave",
				"heapq",
				"bisect",
				"shlex",
				"calendar",
				"optparse",
				"mimetypes",
				"pty",
				"pwd",
				"grp",
				"fcntl",
				"resource",
				"termios",
				"tty",
				"py_compile",
				"compileall",
				"tracemalloc",
				"tkinter",
				"wsgiref",
				"copyreg",
				"marshal",
				"encodings",
				"bdb",
				"cmd",
				"code",
				"codeop",
				"colorsys",
				"genericpath",
				"idlelib",
				"mailbox",
				"modulefinder",
				"ntpath",
				"opcode",
				"pickletools",
				"posixpath",
				"pstats",
				"pyclbr",
				"pydoc_data",
				"pyexpat",
				"stringprep",
				"symtable",
				"syslog",
				"tabnanny",
				"this",
				"token",
				"turtle",
				"turtledemo",
				"webbrowser",
				"antigravity",
				"msvcrt",
				"winreg",
				"winsound",
				"_thread",
			}
			for _, name in ipairs(added) do
				assert.is_true(packages.is_stdlib(name, "python"), name .. " should be stdlib")
			end
		end)

		it("does not mark third-party packages as stdlib", function()
			local third_party = {
				"numpy",
				"pandas",
				"requests",
				"pydantic",
				"pytest",
				"yaml",
				"sklearn",
				"torch",
				"typing_extensions",
				"dotenv",
				"httpx",
				"pydantic_settings",
			}
			for _, name in ipairs(third_party) do
				assert.is_false(packages.is_stdlib(name, "python"), name .. " must not be stdlib")
			end
		end)
	end)

	describe("is_custom_package", function()
		it("should recognize test modules as custom", function()
			assert.is_true(packages.is_custom_package("test_utils", "python"))
			assert.is_true(packages.is_custom_package("utils_test", "python"))
			assert.is_true(packages.is_custom_package("conftest", "python"))
		end)

		it("should recognize private modules as custom", function()
			assert.is_true(packages.is_custom_package("_internal", "python"))
		end)

		it("should not flag regular packages as custom", function()
			assert.is_false(packages.is_custom_package("numpy", "python"))
			assert.is_false(packages.is_custom_package("pandas", "python"))
		end)
	end)

	describe("is_typosquat", function()
		it("flags 1-edit near-misses of known packages", function()
			assert.are.equal("requests", packages.is_typosquat("reqeusts"))
			assert.are.equal("numpy", packages.is_typosquat("numpi"))
			assert.are.equal("matplotlib", packages.is_typosquat("matplotlb"))
			assert.are.equal("pandas", packages.is_typosquat("pandas2"))
			assert.are.equal("scikit-learn", packages.is_typosquat("scikit-lern"))
		end)

		it("flags 2-edit near-misses (transpositions) for longer names", function()
			assert.are.equal("pandas", packages.is_typosquat("pnadas"))
			assert.are.equal("tqdm", packages.is_typosquat("tdqm"))
		end)

		it("uses the stricter 1-edit threshold for short names", function()
			assert.are.equal("jax", packages.is_typosquat("jaz")) -- 1 edit
			assert.are.equal("ray", packages.is_typosquat("raxy")) -- 1 edit
			assert.is_nil(packages.is_typosquat("xyz")) -- >=2 edits from any short known name
		end)

		it("passes known packages in any spelling", function()
			assert.is_nil(packages.is_typosquat("numpy"))
			assert.is_nil(packages.is_typosquat("SciKit-Learn"))
			assert.is_nil(packages.is_typosquat("opencv_python"))
			assert.is_nil(packages.is_typosquat("jupytext")) -- real neighbor of jupyter
			assert.is_nil(packages.is_typosquat("httpie")) -- real neighbor of httpx
		end)

		it("passes unknown-but-distant names", function()
			assert.is_nil(packages.is_typosquat("zebrafish"))
			assert.is_nil(packages.is_typosquat("fork"))
		end)

		it("flags prefix-squats of known packages regardless of edit distance", function()
			-- "scikit" ties between scikit-image/scikit-learn (same length);
			-- the lexicographic tie-break makes the winner deterministic
			assert.are.equal("scikit-image", packages.is_typosquat("scikit"))
			assert.are.equal("pandas", packages.is_typosquat("panda"))
			assert.are.equal("matplotlib", packages.is_typosquat("matplot"))
			assert.are.equal("torchvision", packages.is_typosquat("torchvisio"))
		end)

		it("does not prefix-flag known packages or short candidates", function()
			assert.is_nil(packages.is_typosquat("jupyter")) -- known, though prefix of jupyterlab
			assert.is_nil(packages.is_typosquat("vex")) -- ≥2 edits from any short known name (tox/jax/ray)
			-- "fast" ties at 2 edits between dash and dask; the lexicographic
			-- tie-break picks "dash" deterministically (precedent: "scikit").
			assert.are.equal("dash", packages.is_typosquat("fast"))
			assert.is_nil(packages.is_typosquat("dask")) -- known
		end)

		it("is deterministic across repeated calls (no pairs-order tie flakiness)", function()
			local scikit_answer = packages.is_typosquat("scikit")
			local fast_answer = packages.is_typosquat("fast")
			for _ = 1, 20 do
				assert.are.equal(scikit_answer, packages.is_typosquat("scikit"))
				assert.are.equal(fast_answer, packages.is_typosquat("fast"))
			end
		end)

		it("strips version specifiers and extras before matching", function()
			assert.are.equal("numpy", packages.is_typosquat("numpi>=1.24"))
			assert.is_nil(packages.is_typosquat("numpy[extra]==2.0"))
		end)
	end)

	describe("filter_typosquats", function()
		it("splits safe and blocked names", function()
			local safe, blocked = packages.filter_typosquats({ "requests", "reqeusts", "pandas", "zebrafish" })
			assert.are.same({ "requests", "pandas", "zebrafish" }, safe)
			assert.are.equal("requests", blocked["reqeusts"])
			assert.is_nil(blocked["requests"])
		end)
	end)

	describe("dotted namespace imports", function()
		it("keeps known multi-segment prefixes instead of confusion-bait roots", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"from google.cloud import storage",
				"from google.oauth2 import service_account",
				"import os.path",
			}, temp_file)

			local imports = packages.scan_imports(temp_file, "python")

			assert.is_true(vim.tbl_contains(imports, "google.cloud"))
			assert.is_true(vim.tbl_contains(imports, "google.oauth2"))
			assert.is_false(vim.tbl_contains(imports, "google"))
			assert.is_true(vim.tbl_contains(imports, "os")) -- stdlib roots unaffected

			vim.fn.delete(temp_file)
		end)
	end)

	describe("validate_package_names", function()
		it("accepts plain PyPI names, extras, and version specifiers", function()
			local valid = {
				"requests",
				"scikit-learn",
				"some_pkg",
				"my.pkg",
				"l",
				"requests[security]",
				"numpy>=1.20",
				"pandas==2.0.1",
				"pkg!=1.2",
				"pkg~=1.0",
			}
			local ok, invalid = packages.validate_package_names(valid)
			assert.same(valid, ok)
			assert.is_true(#invalid == 0)
		end)

		it("rejects pip option smuggling and malformed names", function()
			local invalid_input = {
				"--index-url",
				"-y",
				"--",
				"",
				"requests; rm -rf /",
				"a b",
				"pandas==",
				"requests[",
				"pkg,other",
			}
			local _, invalid = packages.validate_package_names(invalid_input)
			assert.equals(#invalid_input, #invalid, "every malformed entry must be rejected")
		end)

		it("rejects pip option lookalikes spelled without leading dashes", function()
			-- Charset-valid names, so layer 1 alone passes them; the option
			-- lookalike layer must reject them (a user typing one meant the
			-- pip OPTION, and the PyPI package registered under that name is
			-- a squat vector).
			local lookalikes = {
				"extra-index-url",
				"index-url",
				"find-links",
				"trusted-host",
				"no-deps",
				"dry-run",
			}
			local _, invalid = packages.validate_package_names(lookalikes)
			assert.equals(#lookalikes, #invalid, "every option lookalike must be rejected")
		end)

		it("rejects option lookalikes in alternate spellings and with specifiers", function()
			local _, invalid = packages.validate_package_names({
				"extra_index_url", -- underscores normalize to dashes
				"Extra-Index.URL", -- case + dot normalize too
				"index-url>=1.0", -- version suffix does not rescue it
				"no_deps[extra]", -- extras do not either
			})
			assert.equals(4, #invalid, "normalization must not be fooled by case/separator spelling")
		end)

		it("does NOT deny single common words that are real/plausible packages", function()
			-- False-positive doctrine (httpie precedent): words that are also
			-- ordinary package names stay installable even though some are
			-- single-word pip options.
			local ok, invalid = packages.validate_package_names({ "user", "pre", "target", "upgrade", "zebrafish" })
			assert.same({ "user", "pre", "target", "upgrade", "zebrafish" }, ok)
			assert.is_true(#invalid == 0)
		end)
	end)

	describe("installed-packages cache keying and invalidation", function()
		after_each(function()
			package.loaded["pyworks.languages.python"] = nil
		end)

		it("keys the cache per project root, so files in one project share an entry", function()
			local root = vim.fn.tempname()
			vim.fn.mkdir(root, "p")
			vim.fn.mkdir(root .. "/sub", "p")
			vim.fn.writefile({}, root .. "/pyproject.toml")
			local f1 = root .. "/a.py"
			local f2 = root .. "/sub/b.py"
			vim.fn.writefile({}, f1)
			vim.fn.writefile({}, f2)

			local calls = 0
			package.loaded["pyworks.languages.python"] = {
				get_installed_packages = function(_, cb)
					calls = calls + 1
					cb({ "requests" })
				end,
			}

			local first, second
			packages.get_installed_packages("python", f1, function(r)
				first = r
			end)
			packages.get_installed_packages("python", f2, function(r)
				second = r
			end)

			assert.same(first, second)
			assert.equals(1, calls, "second file in the same project must be served from cache")

			vim.fn.delete(root, "rf")
		end)

		it("invalidate_pattern('^installed_packages_') clears every per-project entry", function()
			local root = vim.fn.tempname()
			vim.fn.mkdir(root, "p")
			vim.fn.writefile({}, root .. "/pyproject.toml")
			local f = root .. "/a.py"
			vim.fn.writefile({}, f)

			local calls = 0
			package.loaded["pyworks.languages.python"] = {
				get_installed_packages = function(_, cb)
					calls = calls + 1
					cb({ "requests" })
				end,
			}

			local results = 0
			packages.get_installed_packages("python", f, function()
				results = results + 1
			end)
			assert.equals(1, calls)

			cache.invalidate_pattern("^installed_packages_")

			packages.get_installed_packages("python", f, function()
				results = results + 1
			end)
			assert.equals(2, calls, "entry must be re-fetched after pattern invalidation")
			assert.equals(2, results, "callback must fire on every call")

			vim.fn.delete(root, "rf")
		end)
	end)

	describe("deterministic import ordering", function()
		it("returns scan_imports results sorted and stable across rescans", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"import zeta_pkg",
				"from middle_pkg import thing",
				"import alpha_pkg",
			}, temp_file)

			local expected = { "alpha_pkg", "middle_pkg", "zeta_pkg" }
			local first = packages.scan_imports(temp_file, "python")
			assert.are.same(expected, first)

			-- Bypass the cache to exercise extraction again.
			cache.invalidate("imports_" .. temp_file .. "_python")
			local second = packages.scan_imports(temp_file, "python")
			assert.are.same(expected, second)
			assert.are.same(first, second)

			vim.fn.delete(temp_file)
		end)

		it("returns detect_missing_packages results sorted", function()
			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile({
				"import zeta_missing_pkg",
				"import alpha_missing_pkg",
				"import middle_missing_pkg",
			}, temp_file)

			package.loaded["pyworks.languages.python"] = {
				get_installed_packages = function(_, cb)
					cb({})
				end,
			}
			cache.invalidate_pattern("^installed_packages_")

			local results = {}
			packages.detect_missing_packages(temp_file, "python", function(missing)
				table.insert(results, missing)
			end)
			packages.detect_missing_packages(temp_file, "python", function(missing)
				table.insert(results, missing)
			end)

			local expected = { "alpha_missing_pkg", "middle_missing_pkg", "zeta_missing_pkg" }
			assert.are.same(expected, results[1])
			assert.are.same(expected, results[2])

			package.loaded["pyworks.languages.python"] = nil
			cache.invalidate_pattern("^installed_packages_")
			vim.fn.delete(temp_file)
		end)
	end)

	describe("detect_missing_packages normalization", function()
		after_each(function()
			package.loaded["pyworks.languages.python"] = nil
			cache.invalidate_pattern("^installed_packages_")
		end)

		local function missing_for(import_lines, installed)
			package.loaded["pyworks.languages.python"] = {
				get_installed_packages = function(_, cb)
					cb(installed)
				end,
			}
			cache.invalidate_pattern("^installed_packages_")

			local temp_file = vim.fn.tempname() .. ".py"
			vim.fn.writefile(import_lines, temp_file)

			local result
			packages.detect_missing_packages(temp_file, "python", function(missing)
				result = missing
			end)

			vim.fn.delete(temp_file)
			return result
		end

		it("matches pydantic_settings against Pydantic-Settings", function()
			assert.are.same({}, missing_for({ "import pydantic_settings" }, { "Pydantic-Settings" }))
		end)

		it("matches some_pkg against some-pkg", function()
			assert.are.same({}, missing_for({ "import some_pkg" }, { "some-pkg" }))
		end)

		it("matches some_pkg against some.pkg", function()
			assert.are.same({}, missing_for({ "import some_pkg" }, { "some.pkg" }))
		end)

		it("still reports genuinely missing packages", function()
			assert.are.same(
				{ "definitely_missing_pkg" },
				missing_for({ "import requests", "import definitely_missing_pkg" }, { "requests" })
			)
		end)
	end)
end)
