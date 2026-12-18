-- Caching layer for pyworks.nvim
-- Provides TTL-based caching for expensive operations

local M = {}

-- Cache storage
local cache = {}

-- Maximum cache entries to prevent unbounded growth
local MAX_CACHE_SIZE = 1000

-- Default TTL values (in seconds). Keys here MUST correspond to a real
-- cache.set producer (matched by prefix in get_ttl); entries with no writer
-- were removed (venv_check/notebook_metadata/package_detection/environment_status).
local default_ttl = {
	jupytext_installed = 3600, -- 1 hour (rarely changes); keyed per project as jupytext_installed_<root>
	kernel_list = 60, -- 1 minute
	installed_packages = 300, -- 5 minutes (keyed installed_packages_<root>)
}

local function is_valid_ttl(value)
	return type(value) == "number" and value == value and value > 0 and value < math.huge
end

-- Get TTL for a key type (case-insensitive prefix matching)
local function get_ttl(key)
	-- Normalize key to lowercase for consistent matching
	local key_lower = key:lower()

	-- Check exact prefix matches (more predictable than pattern matching)
	for key_type, ttl in pairs(default_ttl) do
		if key_lower:sub(1, #key_type) == key_type and is_valid_ttl(ttl) then
			return ttl
		end
	end
	-- Default TTL if no match (or a defensively skipped invalid override)
	return 60
end

-- Get cached value if not expired
function M.get(key)
	vim.validate({ key = { key, "string" } })
	local entry = cache[key]
	if not entry then
		return nil
	end

	local now = os.time()
	-- Honor a valid per-entry TTL override; invalid/missing overrides fall
	-- back to the default table (set/configure validate, but entries can
	-- also come from older state).
	local ttl = entry.ttl
	if not is_valid_ttl(ttl) then
		ttl = get_ttl(key)
	end

	if now - entry.timestamp > ttl then
		-- Expired, remove from cache
		cache[key] = nil
		return nil
	end

	return entry.value
end

-- Evict oldest entries if cache exceeds max size.
-- Policy: oldest-INSERTION (FIFO by set() timestamp) — get() never
-- refreshes recency, so this is not LRU despite earlier "LRU-ish"
-- descriptions; kept because entry counts stay small in practice and
-- recency-refresh would change TTL semantics.
local function evict_if_needed()
	-- Count entries
	local count = 0
	for _ in pairs(cache) do
		count = count + 1
	end

	-- If under limit, nothing to do
	if count < MAX_CACHE_SIZE then
		return
	end

	-- Find and remove oldest entries (remove 10% to avoid frequent evictions)
	local entries = {}
	for key, entry in pairs(cache) do
		table.insert(entries, { key = key, timestamp = entry.timestamp })
	end

	-- Sort by timestamp (oldest first)
	table.sort(entries, function(a, b)
		return a.timestamp < b.timestamp
	end)

	-- Remove oldest 10%
	local to_remove = math.floor(count * 0.1)
	to_remove = math.max(to_remove, 1) -- Remove at least 1

	for i = 1, to_remove do
		if entries[i] then
			cache[entries[i].key] = nil
		end
	end
end

-- Set cache value with current timestamp
function M.set(key, value, ttl)
	vim.validate({
		key = { key, "string" },
		ttl = {
			ttl,
			function(candidate)
				return is_valid_ttl(candidate)
			end,
			true,
		},
	})
	-- Evict old entries if cache is full
	evict_if_needed()

	cache[key] = {
		value = value,
		timestamp = os.time(),
		ttl = ttl,
	}
end

-- Clear specific cache entry
function M.invalidate(key)
	vim.validate({ key = { key, "string" } })
	cache[key] = nil
end

-- Clear all cache entries matching pattern (thread-safe)
function M.invalidate_pattern(pattern)
	vim.validate({ pattern = { pattern, "string" } })
	-- Collect keys to delete first (safer than modifying during iteration)
	local keys_to_delete = {}
	for key, _ in pairs(cache) do
		if key:match(pattern) then
			table.insert(keys_to_delete, key)
		end
	end

	-- Delete collected keys
	for _, key in ipairs(keys_to_delete) do
		cache[key] = nil
	end
end

-- Get cache statistics
function M.stats()
	local count = 0
	local expired = 0
	local now = os.time()

	for key, entry in pairs(cache) do
		count = count + 1
		-- Respect a valid per-entry TTL override: get() honors entry.ttl, so
		-- the stats view must too (previously it used the default table and
		-- misreported custom-TTL entries as expired). Invalid overrides fall
		-- back to the default table, matching get().
		local ttl = entry.ttl
		if not is_valid_ttl(ttl) then
			ttl = get_ttl(key)
		end
		if now - entry.timestamp > ttl then
			expired = expired + 1
		end
	end

	return {
		total = count,
		expired = expired,
		active = count - expired,
	}
end

-- Override default TTL values (invalid overrides are ignored)
function M.configure(ttl_overrides)
	vim.validate({ ttl_overrides = { ttl_overrides, "table", true } })
	for key, value in pairs(ttl_overrides or {}) do
		if default_ttl[key] and is_valid_ttl(value) then
			default_ttl[key] = value
		end
	end
end

return M
