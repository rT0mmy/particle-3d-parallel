--!strict
--!native

const Config = require("../Config")
const Distribution = require("../Distribution")
const Types = require("../Types")

type Spec = Types.Spec

const INF = math.huge
const TAU = math.pi * 2
const HIDDEN = 0
const STALE = 3

-- Collision mode is fixed at creation. Unused fields share one empty array
-- so the hot loop keeps a flat store and accidental writes fail immediately.
const UNUSED: { any } = table.freeze({})

export type Store = {
	id: number,
	profileLabel: string, -- microprofiler label for this emitter's per-frame step
	spec: Spec,
	container: Instance,
	params: RaycastParams,
	share: number, -- workers this emitter is split across (this store is one of them)

	-- Capacity & pool --
	cap: number,
	n: number,
	total: number, -- parts cloned so far (<= cap)
	free: { BasePart }, -- parked parts
	freeN: number,
	stale: { BasePart }, -- parts of particles that died this frame while shown; Step parks the unused ones
	staleN: number,
	chunks: { Folder },
	growWanted: number,
	idleSince: number, -- os.clock() when the store last became empty (-1 while busy)
	trimWanted: number,

	-- Emission --
	pending: number,
	rateAcc: number,
	ratePerWorker: number,
	clock: number, -- emitter-local time (scaled by TimeScale)
	origin: CFrame,

	-- Derived motion constants --
	accel: Vector3,
	halfAccel: Vector3,
	drag: number,
	invDrag: number,
	terminal: Vector3,
	collide: boolean,
	dynamic: boolean,
	spin: boolean,
	hasLUT: boolean,

	-- Particle columns --
	part: { BasePart },
	born: { number },
	life: { number },
	p0: { Vector3 }, -- motion segment start position
	v0: { Vector3 }, -- motion segment start velocity
	t0: { number }, -- motion segment start time
	rot: { CFrame }, -- base / frozen rotation
	spinAxis: { Vector3 },
	spinRate: { number },
	clearT: { number }, -- static: trajectory verified free up to this time
	hitT: { number }, -- static: predicted impact time (INF = none known)
	hitPos: { Vector3 }, -- static: particle centre at the predicted impact (SurfaceOffset off the surface)
	hitNormal: { Vector3 },
	checkT: { number }, -- dynamic: last swept check time
	checkPos: { Vector3 }, -- dynamic: position at checkT
	resting: { boolean },
	restPos: { Vector3 },
	restInst: { BasePart | false }, -- dynamic: part a resting particle rides on
	restLocal: { CFrame }, -- dynamic: particle CFrame in restInst space
	shown: { number }, -- HIDDEN / SHOWN / OUT / STALE, see below
	lut: { number }, -- over-lifetime LUT step currently applied to the part (0 = none)
	lutRate: { number }, -- LUT steps per second of age (LUTSize - 1) / life
	written: { Vector3 }, -- position of the last CFrame write (screen-movement threshold)
	skip: { number }, -- SHOWN: LOD frame mask (0 / 1 / 3); otherwise: visibility re-test mask (near / far)

	-- Emitter-level culling: a box around every particle (and every frozen OUT part), valid from
	-- emitter time boxT. Expanded by the farthest any particle can travel since, it lets whole
	-- frames skip the per-particle pass while it stays off screen. See Step.run.
	cullable: boolean, -- motion is boundable: no moving-part collision, Restitution <= 1
	cullMaxTime: number, -- longest culled stretch (static collision must be able to catch up)
	spawnSpeed: number, -- fastest possible spawn speed
	boxValid: boolean,
	boxMin: Vector3,
	boxMax: Vector3,
	boxT: number,
	boxSpeed: number, -- speed bound of every particle from boxT on
	boxHasOut: boolean, -- box holds frozen OUT parts: they stay drawn past CullDistance, so ignore it
	nextCensus: number, -- frame before which no census is attempted (back-off)
	lastVisible: number, -- particles drawn last frame
}

const Store = {
	-- Part states (shown column). Anything but HIDDEN holds a real, non-parked CFrame.
	HIDDEN = 0, -- parked
	SHOWN = 1, -- in view, CFrame kept current
	OUT = 2, -- out of view, CFrame frozen at written[i] (which is itself out of view)
	STALE = 3, -- reused part still at the previous particle's CFrame; must be written or parked
}

--[[
	Creates the raycast params for a store (exclude list, respects CanCollide, ignores water).

	@param spec Spec
	@param ignore { Instance }
	@return RaycastParams
--]]
local function makeParams(spec: Spec, ignore: { Instance }): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	params.RespectCanCollide = true
	params.IgnoreWater = true
	if spec.CollisionGroup then
		params.CollisionGroup = spec.CollisionGroup
	end
	return params
end

--[[
	Applies a (possibly updated) spec and recomputes the derived motion constants.

	@param s Store
	@param spec Spec
--]]
function Store.apply(s: Store, spec: Spec)
	s.spec = spec
	s.ratePerWorker = spec.Rate / s.share
	s.origin = spec.Origin

	local accel = spec.Acceleration
	s.accel = accel
	s.halfAccel = accel * 0.5
	s.drag = spec.Drag
	s.invDrag = if spec.Drag > 0 then 1 / spec.Drag else 0
	s.terminal = if spec.Drag > 0 then accel / spec.Drag else Vector3.zero
	s.spin = spec.Orientation == 3
	s.hasLUT = spec.SizeLUT ~= nil or spec.ColorLUT ~= nil or spec.TransparencyLUT ~= nil

	-- Bounces with Restitution <= 1 and Friction >= 0 never gain speed; moving parts can add any.
	s.cullable = not s.dynamic and (not s.collide or spec.Restitution <= 1)
	s.cullMaxTime = if s.collide
		then math.min(Config.EMITTER_CULL_MAX_TIME, spec.ChordTime * (Config.MAX_CASTS_PER_FRAME - 1))
		else Config.EMITTER_CULL_MAX_TIME
	s.spawnSpeed = math.max(math.abs(spec.SpeedMin), math.abs(spec.SpeedMax)) + spec.InitialVelocity.Magnitude
	s.boxValid = false -- spawn speed or origin may have changed

	if spec.CollisionGroup then
		s.params.CollisionGroup = spec.CollisionGroup
	end
end

--[[
	Creates this worker's share of an emitter. Earlier slots take any remainder.

	@param id number
	@param spec Spec
	@param slot number -- this store's index among the emitter's workers
	@param share number -- workers the emitter is split across
	@param container Instance
	@param ignore { Instance }
	@return Store
--]]
function Store.new(
	id: number,
	spec: Spec,
	slot: number,
	share: number,
	container: Instance,
	ignore: { Instance }
): Store
	local cap = Distribution.capacity(spec.MaxParticles, slot, share)
	local collide = spec.CanCollide
	local dynamic = collide and spec.CollideWithMovingParts
	local predictive = collide and not dynamic
	local zero = Vector3.zero

	local s: Store = {
		id = id,
		profileLabel = `Particle3D.Emitter{id} ({spec.Template.Name})`,
		spec = spec,
		container = container,
		params = makeParams(spec, ignore),
		share = share,

		cap = cap,
		n = 0,
		total = 0,
		free = table.create(cap),
		freeN = 0,
		stale = table.create(cap),
		staleN = 0,
		chunks = {},
		growWanted = if spec.Prewarm then cap else 0,
		idleSince = -1,
		trimWanted = 0,

		pending = 0,
		rateAcc = (share - slot) / share, -- larger slots receive the first particles
		ratePerWorker = 0,
		clock = 0,
		origin = spec.Origin,

		accel = zero,
		halfAccel = zero,
		drag = 0,
		invDrag = 0,
		terminal = zero,
		collide = collide,
		dynamic = dynamic,
		spin = false,
		hasLUT = false,

		part = table.create(cap),
		born = table.create(cap, 0),
		life = table.create(cap, 0),
		p0 = table.create(cap, zero),
		v0 = table.create(cap, zero),
		t0 = table.create(cap, 0),
		rot = table.create(cap, CFrame.identity),
		spinAxis = table.create(cap, Vector3.yAxis),
		spinRate = table.create(cap, 0),
		resting = if collide then table.create(cap, false) else UNUSED,
		restPos = if collide then table.create(cap, zero) else UNUSED,
		clearT = if predictive then table.create(cap, 0) else UNUSED,
		hitT = if predictive then table.create(cap, INF) else UNUSED,
		hitPos = if predictive then table.create(cap, zero) else UNUSED,
		hitNormal = if predictive then table.create(cap, Vector3.yAxis) else UNUSED,
		checkT = if dynamic then table.create(cap, 0) else UNUSED,
		checkPos = if dynamic then table.create(cap, zero) else UNUSED,
		restInst = if dynamic then table.create(cap, false) :: any else UNUSED,
		restLocal = if dynamic then table.create(cap, CFrame.identity) else UNUSED,
		shown = table.create(cap, 0),
		lut = table.create(cap, 0),
		lutRate = table.create(cap, 0),
		written = table.create(cap, zero),
		skip = table.create(cap, 0),

		cullable = false,
		cullMaxTime = 0,
		spawnSpeed = 0,
		boxValid = false,
		boxMin = zero,
		boxMax = zero,
		boxT = 0,
		boxSpeed = 0,
		boxHasOut = false,
		nextCensus = 0,
		lastVisible = 0,
	}

	Store.apply(s, spec)
	return s
end

--[[
	Replaces the store's raycast exclude list.

	@param s Store
	@param ignore { Instance }
--]]
function Store.setIgnore(s: Store, ignore: { Instance })
	s.params.FilterDescendantsInstances = ignore
	-- Both predicted hits and verified clear paths used the previous filter.
	if s.collide and not s.dynamic then
		for i = 1, s.n do
			s.hitT[i] = INF
			s.clearT[i] = s.clock
		end
	end
end

--[[
	Spawns up to count particles. Parallel-safe (touches only Luau tables)

	@param s Store
	@param count number
	@param T number
	@param window number
	@param rng Random
	@return number -- particles that could not be spawned for lack of pooled parts
--]]
function Store.spawn(s: Store, count: number, T: number, window: number, rng: Random): number
	local k = math.min(count, s.freeN + s.staleN)
	if k <= 0 then
		return count
	end

	local spec = s.spec
	local origin = s.origin
	local originPos = origin.Position
	local emitRotation = origin.Rotation * spec.DirectionRotation

	local cosSpread = spec.CosSpread
	local speedMin, speedSpan = spec.SpeedMin, spec.SpeedMax - spec.SpeedMin
	local lifeMin, lifeSpan = spec.LifeMin, spec.LifeMax - spec.LifeMin
	local spawnRadius = spec.SpawnRadius
	local initialVelocity = spec.InitialVelocity
	local randomRotation = spec.RandomRotation
	local spin = s.spin
	local collide, dynamic = s.collide, s.dynamic
	local hasLUT = s.hasLUT
	local lutSteps = spec.LUTSize - 1
	local spinMin, spinSpan = spec.SpinMin, spec.SpinMax - spec.SpinMin
	local templateRotation = spec.TemplateRotation

	local free, freeN, n = s.free, s.freeN, s.n
	local stale, staleN = s.stale, s.staleN
	local part, born, life, p0, v0, t0 = s.part, s.born, s.life, s.p0, s.v0, s.t0
	local rot, spinAxis, spinRate = s.rot, s.spinAxis, s.spinRate
	local clearT, hitT, checkT, checkPos = s.clearT, s.hitT, s.checkT, s.checkPos
	local resting, restInst, shown, lut, lutRate = s.resting, s.restInst, s.shown, s.lut, s.lutRate
	local skip = s.skip

	for _ = 1, k do
		n += 1
		if staleN > 0 then
			part[n] = stale[staleN]
			stale[staleN] = nil
			staleN -= 1
			shown[n] = STALE
		else
			part[n] = free[freeN]
			free[freeN] = nil
			freeN -= 1
			shown[n] = HIDDEN
		end

		local birth = if window > 0 then T - rng:NextNumber() * window else T

		-- Uniform direction inside a cone around +Y, rotated onto the emit direction.
		local cosTheta = 1 - rng:NextNumber() * (1 - cosSpread)
		local sinTheta = math.sqrt(math.max(0, 1 - cosTheta * cosTheta))
		local phi = rng:NextNumber() * TAU
		local direction = emitRotation:VectorToWorldSpace(
			Vector3.new(sinTheta * math.cos(phi), cosTheta, sinTheta * math.sin(phi))
		)

		local position = originPos
		if spawnRadius > 0 then
			position += rng:NextUnitVector() * (spawnRadius * rng:NextNumber() ^ (1 / 3))
		end

		local lifespan = lifeMin + lifeSpan * rng:NextNumber()
		born[n] = birth
		life[n] = lifespan
		p0[n] = position
		v0[n] = direction * (speedMin + speedSpan * rng:NextNumber()) + initialVelocity
		t0[n] = birth
		if collide then
			resting[n] = false
			if dynamic then
				checkT[n] = birth
				checkPos[n] = position
				restInst[n] = false
			else
				clearT[n] = birth
				hitT[n] = INF
			end
		end
		skip[n] = 0
		lut[n] = 0
		if hasLUT then
			lutRate[n] = lutSteps / lifespan
		end

		if randomRotation then
			-- Uniform random quaternion (Shoemake).
			local u1, u2, u3 = rng:NextNumber(), rng:NextNumber() * TAU, rng:NextNumber() * TAU
			local a, b = math.sqrt(1 - u1), math.sqrt(u1)
			rot[n] = CFrame.new(0, 0, 0, a * math.sin(u2), a * math.cos(u2), b * math.sin(u3), b * math.cos(u3))
		else
			rot[n] = templateRotation
		end

		if spin then
			spinAxis[n] = rng:NextUnitVector()
			spinRate[n] = spinMin + spinSpan * rng:NextNumber()
		end
	end

	s.n = n
	s.freeN = freeN
	s.staleN = staleN
	return count - k
end

--[[
	Swap-removes particle

	@param s Store
	@param i number
--]]
function Store.kill(s: Store, i: number)
	local n = s.n
	local part, shown = s.part, s.shown

	if shown[i] ~= HIDDEN and s.spec.ParkOnDeath then
		local staleN = s.staleN + 1
		s.stale[staleN] = part[i]
		s.staleN = staleN
	else
		local freeN = s.freeN + 1
		s.free[freeN] = part[i]
		s.freeN = freeN
	end

	if i ~= n then
		part[i] = part[n]
		shown[i] = shown[n]
		s.born[i] = s.born[n]
		s.life[i] = s.life[n]
		s.p0[i] = s.p0[n]
		s.v0[i] = s.v0[n]
		s.t0[i] = s.t0[n]
		s.rot[i] = s.rot[n]
		s.written[i] = s.written[n]
		s.skip[i] = s.skip[n]

		if s.hasLUT then
			s.lut[i] = s.lut[n]
			s.lutRate[i] = s.lutRate[n]
		end
		if s.spin then
			s.spinAxis[i] = s.spinAxis[n]
			s.spinRate[i] = s.spinRate[n]
		end
		if s.collide then
			local resting, restPos = s.resting, s.restPos
			resting[i] = resting[n]
			restPos[i] = restPos[n]
			if s.dynamic then
				local checkT, checkPos, restInst, restLocal = s.checkT, s.checkPos, s.restInst, s.restLocal
				checkT[i] = checkT[n]
				checkPos[i] = checkPos[n]
				restInst[i] = restInst[n]
				restLocal[i] = restLocal[n]
			else
				local clearT, hitT, hitPos = s.clearT, s.hitT, s.hitPos
				clearT[i] = clearT[n]
				hitT[i] = hitT[n]
				hitPos[i] = hitPos[n]
				s.hitNormal[i] = s.hitNormal[n]
			end
		end
	end

	part[n] = nil
	if s.dynamic then
		s.restInst[n] = false
	end
	s.n = n - 1
end

--[[
	Serial only. Clones up to budget parts into an unparented folder, then inserts the whole
	folder into the DataModel in one go.

	@param s Store
	@param budget number -- clones left in this worker's frame budget
	@return number -- clones performed
--]]
function Store.grow(s: Store, budget: number): number
	local room = s.cap - s.total
	if room <= 0 then
		s.growWanted = 0
		return 0
	end
	local want = math.min(s.growWanted, budget, room)
	if want <= 0 then
		return 0
	end

	local folder = Instance.new("Folder")
	folder.Name = `Emitter{s.id}_{#s.chunks + 1}`

	local template = s.spec.Template
	local free, freeN = s.free, s.freeN
	for _ = 1, want do
		local part = template:Clone()
		part.Parent = folder
		freeN += 1
		free[freeN] = part
	end

	folder.Parent = s.container
	table.insert(s.chunks, folder)

	s.freeN = freeN
	s.total += want
	s.growWanted -= want
	return want
end

--[[
	Parallel-safe. Decides whether an idle store should shed pooled parts.

	@param s Store
	@param now number
--]]
function Store.updateTrim(s: Store, now: number)
	local reserve = if s.spec.Prewarm then s.cap else Config.POOL_IDLE_RESERVE
	if s.n > 0 or s.pending > 0 or s.growWanted > 0 or s.freeN <= reserve then
		s.idleSince = -1
		s.trimWanted = 0
		return
	end
	if s.idleSince < 0 then
		s.idleSince = now
	end
	s.trimWanted = if now - s.idleSince >= Config.POOL_TRIM_DELAY then s.freeN - reserve else 0
end

--[[
	Serial only. Destroys free (parked) parts from the top of the free stack and drops empty
	chunk folders.

	@param s Store
	@param budget number -- destroys left in this worker's frame budget
	@return number -- parts destroyed
--]]
function Store.trim(s: Store, budget: number): number
	if s.freeN <= 0 then
		s.trimWanted = 0
		return 0
	end
	local k = math.min(s.trimWanted, budget, s.freeN)
	if k <= 0 then
		return 0
	end

	local free, freeN = s.free, s.freeN
	for _ = 1, k do
		free[freeN]:Destroy()
		free[freeN] = nil
		freeN -= 1
	end
	s.freeN = freeN
	s.total -= k
	s.trimWanted -= k
	if s.trimWanted > 0 then
		return k -- scan for empty chunks once, when the trim is done (GetChildren allocates)
	end

	-- Drop chunk folders that are now empty.
	local chunks = s.chunks
	for c = #chunks, 1, -1 do
		if #chunks[c]:GetChildren() == 0 then
			chunks[c]:Destroy()
			chunks[c] = chunks[#chunks]
			chunks[#chunks] = nil
		end
	end
	return k
end

--[[
	Serial only. Destroys every part of the store.

	@param s Store
--]]
function Store.destroy(s: Store)
	for _, folder in s.chunks do
		folder:Destroy()
	end
	table.clear(s.chunks)
	table.clear(s.free)
	table.clear(s.stale)
	table.clear(s.part)
	s.n = 0
	s.freeN = 0
	s.staleN = 0
	s.total = 0
	s.growWanted = 0
end

return Store
