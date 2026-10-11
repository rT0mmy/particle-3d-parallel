--!strict

-- Turns user-facing props into the flat Spec workers consume. Runs on the main thread (workers only
-- read EMITTER_FIELDS).

const Config = require("./Config")
const Types = require("./Types")

type Spec = Types.Spec
type EmitterProps = Types.EmitterProps
type ParticleProps = Types.ParticleProps

const Defaults = {}

const ORIENTATIONS = { Template = 1, Random = 1, Velocity = 2, Spin = 3 }

-- The Spec fields applyEmitter writes: the only ones Emitter:Update can change, so the only ones
-- an "Update" message carries.
Defaults.EMITTER_FIELDS = table.freeze({
	"Origin",
	"Adornee",
	"AdorneeIsAttachment",
	"DirectionRotation",
	"CosSpread",
	"SpeedMin",
	"SpeedMax",
	"SpawnRadius",
	"Rate",
	"Enabled",
	"CullDistance",
	"SkipWhenFar",
})

--[[
	Returns value, or default when value is nil (so an explicit false is kept).

	@param value boolean?
	@param default boolean
	@return boolean
--]]
local function bool(value: boolean?, default: boolean): boolean
	if value == nil then
		return default
	end
	return value
end

--[[
	Normalizes a number or NumberRange prop into (min, max).

	@param value any
	@param default number
	@return (number, number)
--]]
local function range(value: any, default: number): (number, number)
	if value == nil then
		return default, default
	elseif typeof(value) == "number" then
		return value, value
	elseif typeof(value) == "NumberRange" then
		return value.Min, value.Max
	end
	error(`[Particle3D]: expected number or NumberRange, got {typeof(value)}`)
end

--[[
	Shortest rotation taking one unit vector onto another.

	@param from Vector3
	@param to Vector3
	@return CFrame
--]]
local function rotationBetween(from: Vector3, to: Vector3): CFrame
	local d = from:Dot(to)
	if d > 0.99999 then
		return CFrame.identity
	elseif d < -0.99999 then
		return CFrame.fromAxisAngle(Vector3.xAxis, math.pi)
	end
	return CFrame.fromAxisAngle(from:Cross(to).Unit, math.acos(d))
end

--[[
	Samples a NumberSequence at t (linear, envelope ignored).

	@param sequence NumberSequence
	@param t number
	@return number
--]]
local function sampleNumber(sequence: NumberSequence, t: number): number
	local keypoints = sequence.Keypoints
	for k = 1, #keypoints - 1 do
		local a, b = keypoints[k], keypoints[k + 1]
		if t <= b.Time then
			local span = b.Time - a.Time
			if span <= 0 then
				return b.Value
			end
			return a.Value + (b.Value - a.Value) * (t - a.Time) / span
		end
	end
	return keypoints[#keypoints].Value
end

--[[
	Samples a ColorSequence at t (linear).

	@param sequence ColorSequence
	@param t number
	@return Color3
--]]
local function sampleColor(sequence: ColorSequence, t: number): Color3
	local keypoints = sequence.Keypoints
	for k = 1, #keypoints - 1 do
		local a, b = keypoints[k], keypoints[k + 1]
		if t <= b.Time then
			local span = b.Time - a.Time
			if span <= 0 then
				return b.Value
			end
			return a.Value:Lerp(b.Value, (t - a.Time) / span)
		end
	end
	return keypoints[#keypoints].Value
end

--[[
	Clones the template and bakes static visuals into it (Size scale, Color, Transparency,
	CastShadow). The clone is anchored, non-collidable, non-queryable and parked.

	@param template BasePart
	@param props ParticleProps
	@return BasePart
--]]
local function prepareTemplate(template: BasePart, props: ParticleProps): BasePart
	assert(
		typeof(template) == "Instance" and template:IsA("BasePart"),
		"[Particle3D]: the particle template must be a BasePart"
	)

	local prepared = template:Clone()
	local scale = props.Size or 1
	if scale ~= 1 then
		prepared.Size *= scale
	end
	if props.Color then
		prepared.Color = props.Color
	end
	if props.Transparency then
		prepared.Transparency = props.Transparency
	end

	prepared.CastShadow = bool(props.CastShadow, false)
	prepared.Anchored = true
	prepared.CanCollide = false
	prepared.CanQuery = false
	prepared.CanTouch = false
	prepared.Locked = true
	pcall(function()
		(prepared :: any).AudioCanCollide = false
	end)
	pcall(function()
		(prepared :: any).EnableFluidForces = false
	end)

	-- Clones spawn parked, keeping the template's rotation.
	prepared.CFrame = prepared.CFrame.Rotation + Config.PARK_POSITION
	return prepared
end

--[[
	Writes the emitter-level fields of a spec. Safe to re-run on Update (pool size and prewarm
	are creation-only).

	@param spec Spec
	@param props EmitterProps
--]]
function Defaults.applyEmitter(spec: Spec, props: EmitterProps)
	local adornee = props.Adornee
	if adornee ~= nil then
		assert(
			adornee:IsA("BasePart") or adornee:IsA("Attachment"),
			"[Particle3D]: Adornee must be a BasePart or Attachment"
		)
	end

	local direction = props.Direction or Vector3.yAxis
	assert(direction.Magnitude > 0, "[Particle3D]: Direction must be non-zero")

	local speedMin, speedMax = range(props.Speed, 10)
	local spread = math.clamp(props.SpreadAngle or 15, 0, 180)

	spec.Origin = props.CFrame or CFrame.new(props.Position or Vector3.zero)
	spec.Adornee = adornee
	spec.AdorneeIsAttachment = adornee ~= nil and adornee:IsA("Attachment")
	spec.DirectionRotation = rotationBetween(Vector3.yAxis, direction.Unit)
	spec.CosSpread = math.cos(math.rad(spread))
	spec.SpeedMin = speedMin
	spec.SpeedMax = speedMax
	spec.SpawnRadius = props.SpawnRadius or 0
	spec.Rate = math.max(props.Rate or 0, 0)
	spec.Enabled = bool(props.Enabled, true)
	spec.CullDistance = props.CullDistance or 512
	spec.SkipWhenFar = bool(props.SkipWhenFar, true)
end

--[[
	Copies the emitter fields out of a spec (the payload of an "Update" message).

	@param spec Spec
	@return { [string]: any }
--]]
function Defaults.emitterFields(spec: Spec): { [string]: any }
	local fields = {}
	for _, key in Defaults.EMITTER_FIELDS do
		fields[key] = (spec :: any)[key]
	end
	return fields
end

--[[
	Builds the full worker spec and the prepared template from user props.

	@param template BasePart
	@param emitterProps EmitterProps
	@param particleProps ParticleProps
	@param gravity number
	@return (Spec, BasePart)
--]]
function Defaults.build(
	template: BasePart,
	emitterProps: EmitterProps,
	particleProps: ParticleProps,
	gravity: number
): (Spec, BasePart)
	local prepared = prepareTemplate(template, particleProps)
	local size = prepared.Size

	-- Motion --

	local physics = bool(particleProps.EnablePhysics, true)
	local gravityScale = particleProps.GravityScale
		or (if bool(particleProps.AffectedByGravity, true) then 1 else 0)
	local acceleration = Vector3.new(0, -gravity * gravityScale, 0) + (particleProps.Acceleration or Vector3.zero)
	if not physics then
		acceleration = Vector3.zero
	end

	local accelMagnitude = acceleration.Magnitude
	local chordTime = if accelMagnitude > 0
		then math.clamp(
			math.sqrt(8 * Config.CHORD_TOLERANCE / accelMagnitude),
			Config.CHORD_MIN_TIME,
			Config.CHORD_MAX_TIME
		)
		else Config.CHORD_MAX_TIME

	local lifeMin, lifeMax = range(particleProps.Lifespan, 1)
	local spinMin, spinMax = range(particleProps.SpinSpeed, 180)

	local orientationName = particleProps.Orientation or "Template"
	local orientation = ORIENTATIONS[orientationName]
	assert(orientation, `[Particle3D]: unknown Orientation "{orientationName}"`)

	-- Over-lifetime lookup tables --

	local lutSize = Config.OVERLIFE_RESOLUTION
	local maxSizeMultiplier = 1
	local sizeLUT: { Vector3 }? = nil
	local colorLUT: { Color3 }? = nil
	local transparencyLUT: { number }? = nil

	if particleProps.SizeOverLife then
		local lut = table.create(lutSize)
		for k = 1, lutSize do
			local multiplier = sampleNumber(particleProps.SizeOverLife, (k - 1) / (lutSize - 1))
			maxSizeMultiplier = math.max(maxSizeMultiplier, multiplier)
			lut[k] = size * multiplier
		end
		sizeLUT = lut
	end
	if particleProps.ColorOverLife then
		local lut = table.create(lutSize)
		for k = 1, lutSize do
			lut[k] = sampleColor(particleProps.ColorOverLife, (k - 1) / (lutSize - 1))
		end
		colorLUT = lut
	end
	if particleProps.TransparencyOverLife then
		local lut = table.create(lutSize)
		for k = 1, lutSize do
			lut[k] = sampleNumber(particleProps.TransparencyOverLife, (k - 1) / (lutSize - 1))
		end
		transparencyLUT = lut
	end

	local spec: Spec = {
		Template = prepared,
		TemplateRotation = prepared.CFrame.Rotation,
		Radius = size.Magnitude * 0.5 * maxSizeMultiplier,
		SurfaceOffset = math.min(size.X, size.Y, size.Z) * 0.5,

		-- Emitter fields, filled by applyEmitter
		Origin = CFrame.identity,
		Adornee = nil,
		AdorneeIsAttachment = false,
		DirectionRotation = CFrame.identity,
		CosSpread = 1,
		SpeedMin = 0,
		SpeedMax = 0,
		SpawnRadius = 0,
		Rate = 0,
		Enabled = true,
		MaxParticles = math.max(1, emitterProps.MaxParticles or emitterProps.ParticlePoolSize or 256),
		Prewarm = bool(emitterProps.Prewarm, false),
		CullDistance = 512,
		SkipWhenFar = true,

		LifeMin = lifeMin,
		LifeMax = lifeMax,
		TimeScale = particleProps.TimeScale or 1,
		Acceleration = acceleration,
		Drag = if physics then math.max(particleProps.Drag or 0, 0) else 0,
		InitialVelocity = particleProps.InitialVelocity or Vector3.zero,
		CanCollide = physics and bool(particleProps.CanCollide, true),
		CollideWithMovingParts = bool(particleProps.CollideWithMovingParts, false),
		Restitution = particleProps.Restitution or 0.333,
		Friction = math.clamp(particleProps.Friction or 0.2, 0, 1),
		RestOnSurfaces = bool(particleProps.RestOnSurfaces, true),
		CollisionGroup = particleProps.CollisionGroup,
		ChordTime = chordTime,

		Orientation = orientation,
		RandomRotation = orientationName == "Random",
		SpinMin = math.rad(spinMin),
		SpinMax = math.rad(spinMax),

		LUTSize = lutSize,
		SizeLUT = sizeLUT,
		ColorLUT = colorLUT,
		TransparencyLUT = transparencyLUT,

		ParkOnDeath = bool(particleProps.ParkOnDeath, true),
	}

	Defaults.applyEmitter(spec, emitterProps)
	return spec, prepared
end

return Defaults
