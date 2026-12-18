describe("cache", function()
	local cache_module

	before_each(function()
		package.loaded["pyworks.core.cache"] = nil
		cache_module = require("pyworks.core.cache")
	end)

	describe("basic operations", function()
		it("should store and retrieve values", function()
			cache_module.set("test_key", "test_value")
			assert.are.equal("test_value", cache_module.get("test_key"))
		end)

		it("should return nil for missing keys", function()
			assert.is_nil(cache_module.get("nonexistent"))
		end)

		it("should invalidate keys", function()
			cache_module.set("test_key", true)
			assert.is_true(cache_module.get("test_key"))
			cache_module.invalidate("test_key")
			assert.is_nil(cache_module.get("test_key"))
		end)
	end)

	describe("custom TTL", function()
		it("should accept optional TTL parameter without error", function()
			assert.has_no.errors(function()
				cache_module.set("test_key", "value", 120)
			end)
			assert.are.equal("value", cache_module.get("test_key"))
		end)

		it("should reject invalid TTL values on set", function()
			local invalid_ttls = { 0, -1, math.huge, -math.huge, 0 / 0 }
			for _, ttl in ipairs(invalid_ttls) do
				assert.has_error(function()
					cache_module.set("bad_ttl_key", "value", ttl)
				end)
			end
			assert.is_nil(cache_module.get("bad_ttl_key"))
		end)
	end)

	describe("configure validation", function()
		it("validates the opts argument", function()
			assert.has_no.errors(function()
				cache_module.configure(nil)
			end)
			assert.has_error(function()
				cache_module.configure("not-a-table")
			end)
		end)

		it("ignores non-numeric and non-positive/non-finite overrides", function()
			cache_module.configure({ kernel_list = 120 })
			local invalid_values = { "oops", 0, -5, math.huge, 0 / 0 }
			for _, value in ipairs(invalid_values) do
				assert.has_no.errors(function()
					cache_module.configure({ kernel_list = value })
				end)
			end

			assert.has_no.errors(function()
				cache_module.set("kernel_list_probe", "ok")
			end)
			assert.are.equal("ok", cache_module.get("kernel_list_probe"))
		end)
	end)

	describe("invalidation correctness", function()
		it("should invalidate jupytext_installed key", function()
			cache_module.set("jupytext_installed", true)
			assert.is_true(cache_module.get("jupytext_installed"))
			cache_module.invalidate("jupytext_installed")
			assert.is_nil(cache_module.get("jupytext_installed"))
		end)

		it("should invalidate patterns", function()
			cache_module.set("installed_packages_python", { "numpy" })
			cache_module.set("installed_packages_r", { "ggplot2" })
			cache_module.invalidate_pattern("installed_packages_")
			assert.is_nil(cache_module.get("installed_packages_python"))
			assert.is_nil(cache_module.get("installed_packages_r"))
		end)
	end)

	describe("stats", function()
		it("should report correct counts", function()
			cache_module.set("key1", "val1")
			cache_module.set("key2", "val2")
			local stats = cache_module.stats()
			assert.are.equal(2, stats.total)
			assert.are.equal(2, stats.active)
			assert.are.equal(0, stats.expired)
		end)

		it("respects a per-entry TTL override (v0.4.1)", function()
			-- "jupytext_installed" defaults to a 1h TTL; set it with a short
			-- positive TTL and advance a stubbed clock so it is expired
			-- deterministically (os.time has 1s granularity, so a same-second
			-- read could not tell an expired 1s override from the 1h default).
			-- stats() previously ignored the override entirely and reported
			-- the entry active.
			local orig_time = os.time
			local now = 1000
			os.time = function()
				return now
			end
			local ok, err = pcall(function()
				cache_module.set("jupytext_installed", true, 1)
				now = 1002

				local stats = cache_module.stats()
				assert.are.equal(1, stats.total)
				assert.are.equal(1, stats.expired, "a custom-TTL entry must be counted by ITS ttl, not the default")
				assert.are.equal(0, stats.active)
			end)
			os.time = orig_time
			assert.is_true(ok, tostring(err))
		end)
	end)
end)
