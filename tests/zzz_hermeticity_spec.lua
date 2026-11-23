-- Suite-wide hermeticity guard (F2 regression canary).
--
-- Runs LAST (plenary executes test files in alphabetical order; the zzz_
-- prefix pins this file to the end) and asserts the unit suite left the
-- REPO ROOT untouched by environment side effects.
--
-- Why this exists: a bare-tempname() "filepath" once hit the cwd fallback
-- in utils.get_project_paths, made the repo root the "project", and
-- install_packages spawned a real .venv in the repo — green in the
-- read-only container, red (and polluting) on a writable host. The path
-- anchoring fix plus the per-spec stubs make that impossible; this guard
-- proves it on every run.
describe("suite hermeticity (runs last)", function()
	it("did not spawn a .venv in the repo root", function()
		-- "lua/.." resolves to the repo root regardless of the cwd plenary
		-- runs from, matching the canary in python_security_spec.
		assert.equals(0, vim.fn.isdirectory("lua/../.venv"), "unit tests must never create a venv in the repo root")
	end)

	it("did not leave pyworks state files in the repo", function()
		-- state.lua persists to stdpath("data"), never the repo; assert the
		-- cheap invariant anyway so a future refactor cannot move it.
		assert.equals(0, vim.fn.filereadable("lua/pyworks_state.json"))
		assert.equals(0, vim.fn.filereadable("pyworks_state.json"))
	end)
end)
