-- Minimal init for testing
-- Sets up the necessary paths and isolates XDG/HOME state under a temp dir
-- so tests never read or write the real host configuration/state.

-- Capture pre-isolation paths BEFORE overriding anything. Plenary spawns
-- child nvim processes that inherit our environment, so also propagate the
-- resolved plenary path via PYWORKS_PLENARY_PATH for child inits.
local orig_home = vim.env.HOME
local orig_xdg_data_home = vim.env.XDG_DATA_HOME
local orig_data = vim.fn.stdpath("data")

-- Add project directory to package path
local pyworks_path = vim.fn.fnamemodify(vim.fn.getcwd(), ":p")
package.path = package.path .. ";" .. pyworks_path .. "lua/?.lua"
package.path = package.path .. ";" .. pyworks_path .. "lua/?/init.lua"

-- Resolve plenary from pre-isolation locations (or inherited override).
local plenary_candidates = {}
local function add_candidate(path)
	if path and path ~= "" then
		for _, existing in ipairs(plenary_candidates) do
			if existing == path then
				return
			end
		end
		plenary_candidates[#plenary_candidates + 1] = path
	end
end
add_candidate(vim.env.PYWORKS_PLENARY_PATH)
add_candidate(orig_data .. "/lazy/plenary.nvim")
if orig_xdg_data_home and orig_xdg_data_home ~= "" then
	add_candidate(orig_xdg_data_home .. "/nvim/lazy/plenary.nvim")
	add_candidate(orig_xdg_data_home .. "/nvim/site/pack/vendor/start/plenary.nvim")
end
if orig_home and orig_home ~= "" then
	add_candidate(orig_home .. "/.local/share/nvim/lazy/plenary.nvim")
	add_candidate(orig_home .. "/.local/share/nvim/site/pack/vendor/start/plenary.nvim")
end

local plenary_path = nil
for _, candidate in ipairs(plenary_candidates) do
	if vim.fn.isdirectory(candidate) == 1 then
		plenary_path = candidate
		break
	end
end

-- Create an isolated test home. stdpath() reads vim.env dynamically, so
-- setting the XDG vars here isolates every module loaded afterwards
-- (e.g. pyworks.core.state resolves its state file inside this temp dir).
local test_home = vim.fn.tempname()
for _, sub in ipairs({ "data/nvim", "state/nvim", "config/nvim", "cache/nvim", "tmp", "home" }) do
	vim.fn.mkdir(test_home .. "/" .. sub, "p")
end

vim.env.XDG_DATA_HOME = test_home .. "/data"
vim.env.XDG_STATE_HOME = test_home .. "/state"
vim.env.XDG_CONFIG_HOME = test_home .. "/config"
vim.env.XDG_CACHE_HOME = test_home .. "/cache"
vim.env.TMPDIR = test_home .. "/tmp"
vim.env.HOME = test_home .. "/home"
-- Keep unit tests hermetic from a host tmux: visibility setup starts an async
-- tmux capture when TMUX is present. Tests that exercise tmux pin these vars.
vim.env.TMUX = nil
vim.env.TMUX_PANE = nil

-- Add plenary to runtimepath if available
if plenary_path then
	vim.env.PYWORKS_PLENARY_PATH = plenary_path
	vim.opt.runtimepath:append(plenary_path)
else
	print("Warning: plenary.nvim not found in pre-isolation data dirs")
end
-- Load plenary's busted test harness
pcall(vim.cmd, "runtime plugin/plenary.vim")

-- Disable unnecessary features for testing
vim.opt.swapfile = false
vim.opt.backup = false
vim.opt.writebackup = false

-- Set up minimal environment
vim.g.loaded_node_provider = 0
vim.g.loaded_perl_provider = 0
vim.g.loaded_ruby_provider = 0

print("Minimal init loaded for pyworks.nvim tests")
print("Package path: " .. package.path)
