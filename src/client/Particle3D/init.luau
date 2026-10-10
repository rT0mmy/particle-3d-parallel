--!strict
--!native

local CONFIG = require(script.Config)
local Types = require(script.Types)
local Actor = script:WaitForChild("Actor")

local Particle3D = {}

local function PrepareModel(particleModel: BasePart): BasePart
	particleModel = particleModel:Clone()
	
	particleModel.Anchored = true
	particleModel.CanCollide = false
	particleModel.CanQuery = false
	particleModel.CanTouch = false
	particleModel.CastShadow = false
	
	return particleModel
end

function Particle3D.Particle(self: Types.Particle3DEmitter)
	self.Threads[math.random(#self.Threads)]:SendMessage("Emit")
	
	return nil
end

function Particle3D.new(
	particleModel: BasePart,
	emitterBehavior: Types.Particle3DEmitterBehavior,
	particleBehavior: Types.Particle3DBehavior
): Types.Particle3DEmitter
	
	particleModel = PrepareModel(particleModel)
	
	-- Prepare Parallel Workers --
	
	local Threads: {Actor} = {}
	
	local ParticleBehavior = {
		TimeScale = particleBehavior.TimeScale or 1.0,
		Lifespan = particleBehavior.Lifespan or 1.0,

		AffectedByGravity = particleBehavior.AffectedByGravity or true,
		EnablePhysics = particleBehavior.EnablePhysics or true,
		CanCollide = particleBehavior.CanCollide or true,

		InitialVelocity = particleBehavior.InitialVelocity or Vector3.zero,
		Acceleration = particleBehavior.Acceleration or Vector3.zero,
		Restitution = particleBehavior.Restitution or 0.333,

		Transparency = particleBehavior.Transparency or 0.0,
		CastShadow = particleBehavior.CastShadow or false,
		Color = particleBehavior.Color or Color3.new(1.0, 1.0, 1.0),
		Size = particleBehavior.Size or 1.0,
	}
	
	local EmitterBehavior = {
		DedicatedThreadCount = emitterBehavior.DedicatedThreadCount or CONFIG.SIM_DEDICATED_THREAD_COUNT,
		ParticlePoolSize = emitterBehavior.ParticlePoolSize or 256.0,

		Position = emitterBehavior.Position or Vector3.zero,
		Direction = emitterBehavior.Direction or Vector3.xAxis,

		Enabled = emitterBehavior.Enabled or true,
		
		DynamicRate = 1.0,
		Rate = emitterBehavior.Rate or 8.0,
	}
	
	for _ = 1, (CONFIG.SIM_DEDICATED_THREAD_COUNT) do
		local Thread = Actor:Clone()
		Thread.Parent = script

		table.insert(Threads, Thread)

		Thread:SendMessage("Initialize", math.floor((emitterBehavior.ParticlePoolSize or 32.0) / CONFIG.SIM_DEDICATED_THREAD_COUNT), particleModel, ParticleBehavior, EmitterBehavior)
	end
	
	return {
		Threads = Threads,
		Particles = {},
		
		ParticleModel = particleModel,
		
		ParticleBehavior = ParticleBehavior,
		EmitterBehavior = emitterBehavior,
	
		-- Methods --
		
		Particle = Particle3D.Particle,
		Destroy = Particle3D.Destroy,
		Emit = Particle3D.Emit,
		
	}
end

function Particle3D.Emit(self: Types.Particle3DEmitter, amount: number)
	self.Threads[math.random(#self.Threads)]:SendMessage("Emit", amount)

	return nil
end

function Particle3D.Destroy(self: Types.Particle3DEmitter)
	for i, v in self.Threads do
		v:SendMessage("Destroy")
	end

	for i, v in self.Threads do
		v:Destroy()
	end
	
	table.clear(self)
	
	return nil
end

return Particle3D
