--!strict
--!native
-- Behavior Definitions

export type Particle3DBehavior = {

	-- Behavior
	
	TimeScale: number,
	Lifespan: number,
	
	-- Physics
	
	AffectedByGravity: boolean,
	EnablePhysics: boolean,
	CanCollide: boolean,
	
	InitialVelocity: Vector3,
	Acceleration: Vector3,
	Restitution: number,
	
	-- Visual
	
	Transparency: number,
	CastShadow: boolean,
	Color: Color3,
	Size: number,
	
}

export type Particle3DEmitterBehavior = {
	
	-- General
	
	DedicatedThreadCount: number,
	ParticlePoolSize: number,
	
	-- Positioning
	
	Position: Vector3,
	Direction: Vector3,
	
	-- Emit behavior
	
	Enabled: boolean,
	
	DynamicRate: number,
	Rate: number,
	
}

export type Particle3D = {
	Model: BasePart,
	Velocity: Vector3,
	Lifetime: number,
	CFrame: CFrame,
	LastUpdate: number,
}

export type Particle3DEmitter = {
	
	-- General
	
	--ParticlesContainer: WorldModel,
	--WorldModel: WorldModel,
	Threads: {Actor},
	
	-- Data
	
	ParticleBehavior: Particle3DBehavior,
	EmitterBehavior: Particle3DEmitterBehavior,
	
	ParticleModel: BasePart,
	Particles: {Particle3D?},

	-- Methods

	Particle: (self: Particle3DEmitter) -> nil,
	Emit: (self: Particle3DEmitter, amount: number) -> nil,
	--Update: (self: Particle3DEmitter, deltaTime: number) -> nil,
	
}

return 'Particle3DTypes'