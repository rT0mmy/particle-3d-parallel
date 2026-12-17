--!strict

local Distribution = require("../src/Particle3D/Distribution")

-- Use a particle-by-particle walk as an independent check of the scheduler's
-- constant-time per-worker calculation, including partial final rounds.
local function check(total: number, workers: number)
	local capacities = table.create(workers, 0)
	for particle = 0, total - 1 do
		capacities[particle % workers + 1] += 1
	end
	for slot = 1, workers do
		assert(Distribution.capacity(total, slot, workers) == capacities[slot])
	end

	local cursor = 0
	for _, amount in { 1, 1, workers, total - 1, total, total + 1, 3 * total, 1 } do
		local expected = table.create(workers, 0)
		local finish = cursor
		for _ = 1, math.min(amount, total) do
			expected[finish % workers + 1] += 1
			finish = (finish + 1) % total
		end
		if amount > 0 then
			for slot = 1, workers do
				local actual = Distribution.burst(total, slot, workers, cursor, finish)
				assert(actual == expected[slot] and actual <= capacities[slot],
					`pool={total}, workers={workers}, cursor={cursor}, burst={amount}, slot={slot}`)
			end
		end
		cursor = finish
	end
end

for _, total in { 1, 2, 17, 255, 256, 257, 512, 513, 1025, 4095, 4096, 4097 } do
	for workers = 1, math.min(total, 16) do
		check(total, workers)
	end
end
print("Distribution checks passed")
