--!strict

local Distribution = {}

-- Number of entries owned by a one-based worker slot in a round-robin prefix.
function Distribution.capacity(total: number, slot: number, workers: number): number
	return (total + workers - slot) // workers
end

-- Each nonempty burst walks a circular pool. Wrap at MaxParticles, including the final
-- partial round, so a full burst always reaches every slot's exact capacity.
function Distribution.burst(total: number, slot: number, workers: number, cursor: number, finish: number): number
	local count = Distribution.capacity(finish, slot, workers) - Distribution.capacity(cursor, slot, workers)
	if finish <= cursor then
		count += Distribution.capacity(total, slot, workers)
	end
	return count
end

return table.freeze(Distribution)
