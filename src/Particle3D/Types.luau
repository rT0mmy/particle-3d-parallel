--!strict

-- A begin/end pair for main-thread profiling labels (defaults to debug.profilebegin/profileend)
export type Profiler = {
	Begin: (label: string) -> (),
	End: () -> (),
}

export type Orientation = "Template" | "Random" | "Velocity" | "Spin"

-- Public: emitter props (all optional) --

export type EmitterProps = {
	-- Placement. Adornee (BasePart or Attachment) is followed every frame and overrides CFrame/Position.
	CFrame: CFrame?,
	Position: Vector3?,
	Adornee: Instance?,

	-- Emission shape. Direction is in the emitter's local space; SpreadAngle is the cone half-angle in degrees.
	Direction: Vector3?,
	SpreadAngle: number?,
	Speed: (number | NumberRange)?,
	SpawnRadius: number?,

	-- Continuous emission in particles/second. Enabled = false stops both Rate and Emit() bursts.
	Rate: number?,
	Enabled: boolean?,

	-- Pool. Creation-time only. Prewarm clones the whole pool up front and never trims it (default false:
	-- grow on demand, trim when idle — see Config.POOL_*).
	MaxParticles: number?,
	Prewarm: boolean?,

	-- Particles beyond CullDistance from the camera are hidden; with SkipWhenFar the emitter stops
	-- spawning while its origin is beyond CullDistance.
	CullDistance: number?,
	SkipWhenFar: boolean?,

	-- Legacy (Particle3D v1) --
	ParticlePoolSize: number?, -- alias of MaxParticles
	DedicatedThreadCount: number?, -- ignored, see Config.WORKER_COUNT
	DynamicRate: number?, -- ignored
}

-- Public: particle props (all optional) --

export type ParticleProps = {
	Lifespan: (number | NumberRange)?,
	TimeScale: number?,

	-- Motion. Closed-form: gravity * GravityScale + Acceleration, with optional linear Drag.
	GravityScale: number?,
	AffectedByGravity: boolean?,
	Acceleration: Vector3?,
	Drag: number?,
	InitialVelocity: Vector3?,

	-- Collision. CollideWithMovingParts switches from lookahead casting against a static world to
	-- per-frame swept casts that pick up surface velocity and let resting particles ride moving parts.
	CanCollide: boolean?,
	CollideWithMovingParts: boolean?,
	Restitution: number?,
	Friction: number?,
	RestOnSurfaces: boolean?,
	CollisionGroup: string?,
	EnablePhysics: boolean?, -- legacy: false disables gravity, acceleration and collision

	-- Rotation.
	Orientation: Orientation?,
	SpinSpeed: (number | NumberRange)?, -- degrees/second, Orientation = "Spin"

	-- Static visuals, baked into the template (zero runtime cost).
	Size: number?, -- uniform scale of the template
	Color: Color3?,
	Transparency: number?,
	CastShadow: boolean?,

	-- Over-lifetime visuals. Opt-in: emitters without them pay nothing. Written only for visible
	-- particles, at most once per LUT step (coarser steps when small on screen). SizeOverLife is much
	-- costlier per write than Color/Transparency: each write resizes the part's geometry.
	SizeOverLife: NumberSequence?, -- multiplier of the template size
	ColorOverLife: ColorSequence?,
	TransparencyOverLife: NumberSequence?,

	-- Death. By default a particle that dies on screen has its part moved out of sight (one extra
	-- write) unless a new particle reuses it that frame. false leaves dead parts where they died
	-- until reused: no park writes, but only correct if particles are invisible at the end of their
	-- life (e.g. TransparencyOverLife ending at 1, SizeOverLife ending at 0) or a frozen leftover
	-- is acceptable.
	ParkOnDeath: boolean?,
}

-- Internal: flat, normalized description sent to every worker --

export type Spec = {
	Template: BasePart,
	TemplateRotation: CFrame,
	Radius: number,
	SurfaceOffset: number,

	Origin: CFrame,
	Adornee: Instance?,
	AdorneeIsAttachment: boolean,
	DirectionRotation: CFrame,
	CosSpread: number,
	SpeedMin: number,
	SpeedMax: number,
	SpawnRadius: number,
	Rate: number,
	Enabled: boolean,
	MaxParticles: number,
	Prewarm: boolean,
	CullDistance: number,
	SkipWhenFar: boolean,

	LifeMin: number,
	LifeMax: number,
	TimeScale: number,
	Acceleration: Vector3,
	Drag: number,
	InitialVelocity: Vector3,
	CanCollide: boolean,
	CollideWithMovingParts: boolean,
	Restitution: number,
	Friction: number,
	RestOnSurfaces: boolean,
	CollisionGroup: string?,
	ChordTime: number,

	Orientation: number,
	RandomRotation: boolean,
	SpinMin: number,
	SpinMax: number,

	LUTSize: number,
	SizeLUT: { Vector3 }?,
	ColorLUT: { Color3 }?,
	TransparencyLUT: { number }?,

	ParkOnDeath: boolean,
}

return nil
