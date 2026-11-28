-- Minimal init for testing
-- Sets up the necessary paths and loads pyworks.nvim for testing

-- Add project directory to package path
local pyworks_path = vim.fn.fnamemodify(vim.fn.getcwd(), ":p")
package.path = package.path .. ";" .. pyworks_path .. "lua/?.lua"
package.path = package.path .. ";" .. pyworks_path .. "lua/?/init.lua"

-- Add plenary to runtimepath if available
local plenary_path = vim.fn.stdpath("data") .. "/lazy/plenary.nvim"
if vim.fn.isdirectory(plenary_path) == 1 then
	vim.opt.runtimepath:append(plenary_path)
end
-- Load plenary's busted test harness
pcall(vim.cmd, "runtime plugin/plenary.vim")

-- Hermeticity: redirect Neovim's persistent dirs to a throwaway root NOW that
-- plenary is located. Without this, any spec that calls pyworks.setup() (which
-- requires core/state) reads/writes the DEVELOPER's real stdpath("data")/
-- pyworks_state.json. This is the actual leak vector the old "runs last"
-- zzz_hermeticity guard never covered.
local xdg_root = vim.fn.tempname()
vim.fn.mkdir(xdg_root .. "/data", "p")
vim.fn.mkdir(xdg_root .. "/config", "p")
vim.fn.mkdir(xdg_root .. "/state", "p")
vim.fn.mkdir(xdg_root .. "/cache", "p")
vim.env.XDG_DATA_HOME = xdg_root .. "/data"
vim.env.XDG_CONFIG_HOME = xdg_root .. "/config"
vim.env.XDG_STATE_HOME = xdg_root .. "/state"
vim.env.XDG_CACHE_HOME = xdg_root .. "/cache"

-- Disable unnecessary features for testing
vim.opt.swapfile = false
vim.opt.backup = false
vim.opt.writebackup = false

-- Set up minimal environment
vim.g.loaded_node_provider = 0
vim.g.loaded_perl_provider = 0
vim.g.loaded_ruby_provider = 0

-- Ensure temp directory exists
local temp_dir = vim.fn.tempname()
vim.fn.mkdir(temp_dir, "p")
vim.env.TMPDIR = temp_dir

print("Minimal init loaded for pyworks.nvim tests")
print("Package path: " .. package.path)
