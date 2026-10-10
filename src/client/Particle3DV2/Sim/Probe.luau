--!strict
--!native

-- Worker-side debug capture. Inert unless the Debug module enables it; every call site is guarded
-- by `Probe.enabled`, so the release cost is one table read per raycast/bounce.
-- Samples are flat number arrays published to a SharedTable for the main thread to draw.

const Probe = {
	enabled = false,
	captureRays = false,
	captureHits = false,
	captureRests = false,
	maxSamples = 512,

	rays = {} :: { number }, -- ax, ay, az, bx, by, bz, hit(0/1)
	rayN = 0,
	hits = {} :: { number }, -- px, py, pz, nx, ny, nz
	hitN = 0,
	rests = {} :: { number }, -- px, py, pz
	restN = 0,
}

--[[
	Applies debug capture flags from the main thread (Rays, Hits, Rests, MaxSamples).

	@param flags { [string]: any }
--]]
function Probe.configure(flags: { [string]: any })
	Probe.captureRays = flags.Rays == true
	Probe.captureHits = flags.Hits == true
	Probe.captureRests = flags.Rests == true
	Probe.maxSamples = flags.MaxSamples or 512
	Probe.enabled = Probe.captureRays or Probe.captureHits or Probe.captureRests
end

--[[
	Clears this frame's samples.
--]]
function Probe.reset()
	Probe.rayN = 0
	Probe.hitN = 0
	Probe.restN = 0
end

--[[
	Records a cast segment (capped by maxSamples).

	@param a Vector3
	@param b Vector3
	@param hit boolean
--]]
function Probe.ray(a: Vector3, b: Vector3, hit: boolean)
	local n = Probe.rayN
	if not Probe.captureRays or n >= Probe.maxSamples * 7 then
		return
	end
	local rays = Probe.rays
	rays[n + 1], rays[n + 2], rays[n + 3] = a.X, a.Y, a.Z
	rays[n + 4], rays[n + 5], rays[n + 6] = b.X, b.Y, b.Z
	rays[n + 7] = if hit then 1 else 0
	Probe.rayN = n + 7
end

--[[
	Records an impact point and its surface normal.

	@param p Vector3
	@param normal Vector3
--]]
function Probe.hit(p: Vector3, normal: Vector3)
	local n = Probe.hitN
	if not Probe.captureHits or n >= Probe.maxSamples * 6 then
		return
	end
	local hits = Probe.hits
	hits[n + 1], hits[n + 2], hits[n + 3] = p.X, p.Y, p.Z
	hits[n + 4], hits[n + 5], hits[n + 6] = normal.X, normal.Y, normal.Z
	Probe.hitN = n + 6
end

--[[
	Records a resting particle position.

	@param p Vector3
--]]
function Probe.rest(p: Vector3)
	local n = Probe.restN
	if not Probe.captureRests or n >= Probe.maxSamples * 3 then
		return
	end
	local rests = Probe.rests
	rests[n + 1], rests[n + 2], rests[n + 3] = p.X, p.Y, p.Z
	Probe.restN = n + 3
end

--[[
	Copies the first n entries of source into a new array.

	@param source { number }
	@param n number
	@return { number }
--]]
local function slice(source: { number }, n: number): { number }
	local out = table.create(n)
	table.move(source, 1, n, 1, out)
	return out
end

--[[
	Publishes this frame's samples for the main thread to draw. Parallel-safe: SharedTable
	writes are synchronized by the engine.

	@param target SharedTable
	@param index number
--]]
function Probe.publish(target: SharedTable, index: number)
	target[`Rays{index}`] = SharedTable.new(slice(Probe.rays, Probe.rayN))
	target[`Hits{index}`] = SharedTable.new(slice(Probe.hits, Probe.hitN))
	target[`Rests{index}`] = SharedTable.new(slice(Probe.rests, Probe.restN))
end

return Probe
