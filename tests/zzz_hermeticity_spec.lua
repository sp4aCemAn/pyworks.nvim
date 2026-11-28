-- Hermeticity canary.
--
-- NOTE ON SCOPE: plenary's test_directory launches one headless nvim job PER
-- spec file (concurrently), so this file cannot observe other jobs' mutations.
-- Treat it as a per-process canary, not a "runs last" global sweep. The real
-- cross-process leak is prevented by tests/minimal_init.lua, which redirects
-- XDG_* to a throwaway root; the isolation assertion below proves that hook
-- actually took effect in THIS process.
--
-- Why it exists: a bare tempname() "filepath" once hit the cwd fallback in
-- utils.get_project_paths, made the repo root the "project", and install_packages
-- spawned a real .venv in the repo — green in the read-only container, red (and
-- polluting) on a writable host. The path-anchoring fix + per-spec stubs make
-- that impossible; this proves it.
describe("hermeticity canary", function()
	it("isolates Neovim's persistent dirs to a throwaway XDG root", function()
		-- minimal_init must have redirected stdpath before pyworks.state is
		-- ever required; otherwise setup()-calling specs write the dev's real
		-- ~/.local/share/nvim/pyworks_state.json.
		assert.is_not_nil(vim.env.XDG_DATA_HOME, "XDG_DATA_HOME must be redirected for tests")
		local data = vim.fn.stdpath("data")
		assert.is_true(
			data:sub(1, #vim.env.XDG_DATA_HOME) == vim.env.XDG_DATA_HOME,
			"stdpath('data') must resolve under the isolated XDG_DATA_HOME, got: " .. data
		)
		-- And NOT the developer's home directory.
		assert.is_nil(data:match(vim.fn.expand("~")))
	end)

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
