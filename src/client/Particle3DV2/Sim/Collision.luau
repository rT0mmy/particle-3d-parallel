--!strict
--!native

-- Two collision modes, both on top of closed-form motion segments:
--
--  Static (CollideWithMovingParts = false)
--    The trajectory is cast *ahead* in chords of Spec.ChordTime (sagitta <= CHORD_TOLERANCE).
--    A clear chord is never re-cast and a hit is stored as a predicted impact time, so a particle
--    costs ~1/ChordTime rays per second (≈10/s under default gravity) instead of one per frame.
--    Moving geometry is not tracked.
--
--  Dynamic (CollideWithMovingParts = true)
--    Each update sweeps from the last checked position to the current one, bounces use the
--    surface's velocity at the contact point, and resting particles ride the part they landed on
--    (and fall again if it is removed).

const Config = require("../Config")
const Store = require("./Store")
const Probe = require("./Probe")

type Store = Store.Store

const INF = math.huge
const ZERO = Vector3.zero
const MAX_CASTS = Config.MAX_CASTS_PER_FRAME
const MAX_BOUNCES = Config.MAX_BOUNCES_PER_FRAME
const REST_NORMAL_SPEED = Config.REST_NORMAL_SPEED
const REST_TANGENT_SPEED = Config.REST_TANGENT_SPEED
const REST_MIN_NORMAL_Y = Config.REST_MIN_NORMAL_Y
const ORIENT_VELOCITY = 2
const ORIENT_SPIN = 3

const Collision = {
	casts = 0, -- raycasts this frame, reset by the worker
}

--[[
	Closed-form position of particle i at emitter time t (ballistic, or linear drag).

	@param s Store
	@param i number
	@param t number
	@return Vector3
--]]
local function position(s: Store, i: number, t: number): Vector3
	local dt = t - s.t0[i]
	local drag = s.drag
	if drag > 0 then
		local terminal = s.terminal
		return s.p0[i] + terminal * dt + (s.v0[i] - terminal) * ((1 - math.exp(-drag * dt)) / drag)
	end
	return s.p0[i] + s.v0[i] * dt + s.halfAccel * (dt * dt)
end

--[[
	Closed-form velocity of particle i at emitter time t.

	@param s Store
	@param i number
	@param t number
	@return Vector3
--]]
local function velocity(s: Store, i: number, t: number): Vector3
	local dt = t - s.t0[i]
	local drag = s.drag
	if drag > 0 then
		local terminal = s.terminal
		return terminal + (s.v0[i] - terminal) * math.exp(-drag * dt)
	end
	return s.v0[i] + s.accel * dt
end

Collision.position = position
Collision.velocity = velocity

--[[
	Raycasts with the store's params, counting the cast and feeding the debug probe.

	@param s Store
	@param from Vector3
	@param direction Vector3
	@return RaycastResult?
--]]
local function cast(s: Store, from: Vector3, direction: Vector3): RaycastResult?
	Collision.casts += 1
	local result = workspace:Raycast(from, direction, s.params)
	if Probe.enabled then
		Probe.ray(from, if result then result.Position else from + direction, result ~= nil)
	end
	return result
end

--[[
	Velocity of a part's surface at a world point (linear + angular).

	@param part BasePart
	@param at Vector3
	@return Vector3
--]]
local function surfaceVelocity(part: BasePart, at: Vector3): Vector3
	return part.AssemblyLinearVelocity + part.AssemblyAngularVelocity:Cross(at - part.AssemblyCenterOfMass)
end

--[[
	Starts a new motion segment for particle i and resets its collision bookkeeping.

	@param s Store
	@param i number
	@param p Vector3
	@param v Vector3
	@param t number
--]]
local function setSegment(s: Store, i: number, p: Vector3, v: Vector3, t: number)
	s.p0[i] = p
	s.v0[i] = v
	s.t0[i] = t
	s.clearT[i] = t
	s.hitT[i] = INF
	s.checkT[i] = t
	s.checkPos[i] = p
end

--[[
	Puts particle i to rest at p, freezing its orientation. In dynamic mode it rides support.

	@param s Store
	@param i number
	@param p Vector3
	@param normal Vector3
	@param v Vector3
	@param t number
	@param support BasePart?
--]]
local function rest(s: Store, i: number, p: Vector3, normal: Vector3, v: Vector3, t: number, support: BasePart?)
	s.resting[i] = true
	s.restPos[i] = p
	s.hitT[i] = INF

	-- Freeze the orientation so resting particles never need a new CFrame.
	local orientation = s.spec.Orientation
	if orientation == ORIENT_VELOCITY then
		local tangent = v - normal * v:Dot(normal)
		if tangent:Dot(tangent) < 1e-6 then
			tangent = normal:Cross(if math.abs(normal.Y) < 0.9 then Vector3.yAxis else Vector3.xAxis)
		end
		s.rot[i] = CFrame.lookAlong(ZERO, tangent, normal)
	elseif orientation == ORIENT_SPIN then
		s.rot[i] = CFrame.fromAxisAngle(s.spinAxis[i], s.spinRate[i] * (t - s.born[i]))
	end

	if support and s.dynamic then
		s.restInst[i] = support
		s.restLocal[i] = support.CFrame:ToObjectSpace(s.rot[i] + p)
	else
		s.restInst[i] = false
	end
end

--[[
	Resolves an impact at time t: restitution, friction, surface velocity (dynamic), or rest.

	@param s Store
	@param i number
	@param t number
	@param hitPos Vector3
	@param normal Vector3
	@param support BasePart?
--]]
local function bounce(s: Store, i: number, t: number, hitPos: Vector3, normal: Vector3, support: BasePart?)
	local spec = s.spec
	local v = velocity(s, i, t)
	local surface = if support and s.dynamic then surfaceVelocity(support, hitPos) else ZERO
	local relative = v - surface
	local vn = relative:Dot(normal)
	local p = hitPos + normal * spec.SurfaceOffset

	if Probe.enabled then
		Probe.hit(hitPos, normal)
	end

	if vn >= 0 then
		-- Already separating (grazing hit): restart from the surface, keep velocity.
		setSegment(s, i, p, v, t)
		return
	end

	local outNormal = -vn * spec.Restitution
	local outTangent = (relative - normal * vn) * (1 - spec.Friction)

	if
		spec.RestOnSurfaces
		and normal.Y >= REST_MIN_NORMAL_Y
		and outNormal < REST_NORMAL_SPEED
		and outTangent.Magnitude < REST_TANGENT_SPEED
	then
		rest(s, i, p, normal, v, t, support)
		return
	end

	setSegment(s, i, p, outTangent + normal * outNormal + surface, t)
end

--[[
	Lookahead casting against a static world: casts the trajectory ahead in chords, stores the
	predicted impact, and bounces when emitter time reaches it.

	@param s Store
	@param i number
	@param T number
--]]
function Collision.static(s: Store, i: number, T: number)
	local deathT = s.born[i] + s.life[i]
	local chord = s.spec.ChordTime
	local clearT, hitT = s.clearT, s.hitT
	local casts, bounces = 0, 0

	while not s.resting[i] do
		local impact = hitT[i]
		if impact <= T then
			bounces += 1
			if bounces > MAX_BOUNCES then
				rest(s, i, s.p0[i], s.hitNormal[i], ZERO, T, nil)
				return
			end
			bounce(s, i, impact, s.hitPos[i], s.hitNormal[i], nil)
			continue
		end
		if impact ~= INF then
			return -- path verified up to a known future impact
		end

		local from = clearT[i]
		if from >= T or from >= deathT or casts >= MAX_CASTS then
			return
		end

		local to = math.min(from + chord, deathT)
		local a = position(s, i, from)
		local direction = position(s, i, to) - a
		casts += 1

		local result = cast(s, a, direction)
		if result then
			local length = direction.Magnitude
			local fraction = if length > 0 then (result.Position - a).Magnitude / length else 0
			hitT[i] = from + (to - from) * fraction
			s.hitPos[i] = result.Position
			s.hitNormal[i] = result.Normal
		else
			clearT[i] = to
		end
	end
end

--[[
	Swept casting against a moving world, from the last checked position to the current one.

	@param s Store
	@param i number
	@param T number
--]]
function Collision.dynamic(s: Store, i: number, T: number)
	local checkT, checkPos = s.checkT, s.checkPos

	for _ = 1, MAX_BOUNCES do
		local from = checkT[i]
		if from >= T then
			return
		end

		local a = checkPos[i]
		local b = position(s, i, T)
		local direction = b - a
		if direction:Dot(direction) < 1e-8 then
			checkT[i] = T
			checkPos[i] = b
			return
		end

		local result = cast(s, a, direction)
		if not result then
			checkT[i] = T
			checkPos[i] = b
			return
		end

		local fraction = (result.Position - a).Magnitude / direction.Magnitude
		s.hitNormal[i] = result.Normal
		bounce(s, i, from + (T - from) * fraction, result.Position, result.Normal, result.Instance :: BasePart)
		if s.resting[i] then
			return
		end
	end

	-- Bounce budget exhausted: settle where we are.
	rest(s, i, checkPos[i], s.hitNormal[i], ZERO, T, nil)
end

--[[
	A dynamic resting particle lost its support: let it fall from where it was.

	@param s Store
	@param i number
	@param T number
--]]
function Collision.release(s: Store, i: number, T: number)
	s.resting[i] = false
	s.restInst[i] = false
	setSegment(s, i, s.restPos[i], ZERO, T)
end

return Collision
