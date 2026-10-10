--!strict
--!native

local Types = require(script.Parent.Parent.Types)
local CONFIG = require(script.Parent.Parent.Config)

local FrustumPlanes = require(script.Parent.Parent.Frustum)
local InstancePool = require(script.Parent.Parent.InstancePool)

local Actor = script:GetActor()
local Camera = workspace.CurrentCamera

--local Gizmo = require(game:GetService("ReplicatedStorage").Gizmo)
--Gizmo.Init()

-- Actor action bindings --

local Initialized = false
local ActiveParticles: {Types.Particle3D} = {}

local ParticleInstancePool: InstancePool.InstancePool<BasePart> 
local ParticleContainer: WorldModel

local ParticleBehavior: Types.Particle3DBehavior
local EmitterBehavior: Types.Particle3DEmitterBehavior
local RenderThread: RBXScriptConnection

local function TrueRandom()
	return math.random() - math.random()
end

local function Emit()
	local ParticleModel = ParticleInstancePool:GetInstance()
	if not ParticleModel then return end
	
	ParticleModel.CFrame = CFrame.new(EmitterBehavior.Position or Vector3.zero)

	local Particle3D = {
		Model = ParticleModel,
		CFrame = ParticleModel.CFrame,
		Velocity = (ParticleBehavior.InitialVelocity or Vector3.zero) 
			+ (Vector3.new(TrueRandom(), TrueRandom(), TrueRandom()) * 20),
		Lifetime = 0.0,
		LastUpdate = tick(),
	}

	table.insert(ActiveParticles, Particle3D)
end

Actor:BindToMessage(`Initialize`, function(
	particleCount: number, 
	particleModel: BasePart,
	particleBehavior: Types.Particle3DBehavior,
	emitterBehavior: Types.Particle3DEmitterBehavior
)

	ParticleInstancePool = InstancePool.new(particleModel, particleCount)
	ParticleBehavior = particleBehavior
	EmitterBehavior = emitterBehavior
	
	ParticleContainer = Instance.new("WorldModel")
	ParticleContainer.Parent = workspace
	
	for _, particle in ParticleInstancePool.Instances do
		particle.Parent = ParticleContainer
	end
	
	RenderThread = game:GetService("RunService").RenderStepped:ConnectParallel(function()
		if not Initialized then return end
		if not ParticleContainer then return end
		
		local activeFrameParticles: {[number]: BasePart} = {}
		local bulkCFrames: {[number]: CFrame} = {}
		
		-- Emitter Broadphase --
		
		EmitterBehavior.DynamicRate = 1 - (Camera.CFrame.Position - EmitterBehavior.Position).Magnitude / 256 
		
		-- Voxel Broadphase --
		
		local CameraFrustumPlanes = FrustumPlanes:GetIntersectionPlanes(
			Camera.CFrame, 
			Camera.FieldOfView * 0.8, 
			Camera.MaxAxisFieldOfView*0.8, 
			64.0
		)
	
		local Voxels = {}
		local VoxelsInFrustum = {}
		
		local distances:{number} = {}
		
		for i, particle in ActiveParticles do
			local particlePosition = particle.CFrame.Position
			
			local s = CONFIG.GLOBAL_CHUNK_VOX_SIZE
			local sH = s * 0.5
			
			local vox = Vector3.new(
				math.floor(particlePosition.X / s) * s + sH, 
				math.floor(particlePosition.Y / s) * s + sH, 
				math.floor(particlePosition.Z / s) * s + sH
			)
			
			local distance: number
			
			if distances[i] then
				distance = distances[i]
			else
				distance = (EmitterBehavior.Position - vox).Magnitude
			end

			if distance > 64 then
				ParticleInstancePool:ReturnInstance(particle.Model)
				table.remove(ActiveParticles, i)

				continue
			end
			
			if Voxels[vox] then
				table.insert(Voxels[vox], particle)
			else
				Voxels[vox] = {particle}
			end
		end
		
		for i, vox in Voxels do
			if FrustumPlanes:IntersectCheck(CameraFrustumPlanes, i, CONFIG.GLOBAL_CHUNK_VOX_SIZE * 0.8) then
				VoxelsInFrustum[#VoxelsInFrustum+1] = vox
			end
		end
		
		-- Particle Simulation
		
		for i, particle in ActiveParticles do
			--if tick() - particle.LastUpdate < 1/120 then continue end
			
			local deltaTime = (tick() - particle.LastUpdate)
			
			local inFrustum = false
			for i, vox in VoxelsInFrustum do
				if table.find(vox, particle) then
					inFrustum = true	
				end
			end
			
			if inFrustum then
				if tick() - particle.LastUpdate < 1/60 then 
					continue 
				end
			else
				if tick() - particle.LastUpdate < 1/16 then 
					continue 
				end
			end
			
			particle.Lifetime = particle.Lifetime + deltaTime
			
			if particle.Lifetime > ParticleBehavior.Lifespan then
				local collisionRaycast = workspace:Raycast(
					particle.CFrame.Position,
					-Vector3.yAxis * 16.0
				)
				
				if not collisionRaycast then
					table.insert(bulkCFrames, CFrame.new())
					table.insert(activeFrameParticles, particle.Model)
				else
					table.insert(bulkCFrames, CFrame.lookAlong(collisionRaycast.Position, collisionRaycast.Position + (collisionRaycast.Normal) , collisionRaycast.Normal + Vector3.new(math.random(), 0, math.random())))
					table.insert(activeFrameParticles, particle.Model)
				end
				
				ParticleInstancePool:ReturnInstance(particle.Model)
				table.remove(ActiveParticles, i)

				continue
			end
			
			if ParticleBehavior.AffectedByGravity then
				particle.Velocity = particle.Velocity + Vector3.new(
					0.0, 
					(-CONFIG.G_CONSTANT) * deltaTime, 
					0.0)
			end
			
			local nextPosition = particle.CFrame.Position + particle.Velocity * deltaTime

			local rayDirection = (nextPosition - particle.CFrame.Position)
			local rayDirectionNormalized = rayDirection.Unit
			
			local collisionRaycast = workspace:Raycast(
				particle.CFrame.Position,
				rayDirectionNormalized
			)
			
			local particleDeltaTime = (ParticleBehavior.Lifespan - particle.Lifetime) * ParticleBehavior.TimeScale

			particle.Velocity += ParticleBehavior.Acceleration

			if collisionRaycast then
				
				local normal = collisionRaycast.Normal
				local collisionPoint = collisionRaycast.Position

				local dotProduct = particle.Velocity:Dot(normal)
				local reflectedVelocity = particle.Velocity - (2.0 * dotProduct * normal)

				local restitution = ParticleBehavior.Restitution
				reflectedVelocity = reflectedVelocity * restitution
				
				particle.Velocity = reflectedVelocity + collisionRaycast.Instance.AssemblyLinearVelocity * 10.0
				
				local offsetPosition = collisionPoint + (normal * 0.01)
				
				local particleCFrame = particle.CFrame:Lerp(
					CFrame.lookAt(offsetPosition, offsetPosition + (particle.Velocity * Vector3.new(1 - particleDeltaTime, 0, 1 - particleDeltaTime)), Vector3.yAxis), 
					0.333
				)
				
				table.insert(bulkCFrames, particleCFrame)
				table.insert(activeFrameParticles, particle.Model)
				
				particle.CFrame = particleCFrame
			else
				local particleCFrame = particle.CFrame:Lerp(
					CFrame.lookAt(nextPosition, nextPosition + particle.Velocity, Vector3.yAxis), 
					0.333
				)
				
				table.insert(bulkCFrames, particleCFrame)
				table.insert(activeFrameParticles, particle.Model)

				particle.CFrame = particleCFrame
			end
			
			particle.LastUpdate = tick()
		end
		
		task.synchronize()

		--for i, vox in Voxels do
			
		--	if table.find(VoxelsInFrustum, vox) then
		--		Gizmo.PushProperty("Color3", Color3.new(0,1,0))
		--		Gizmo.Box:Draw(CFrame.new(i), Vector3.new(CONFIG.GLOBAL_CHUNK_VOX_SIZE,CONFIG.GLOBAL_CHUNK_VOX_SIZE,CONFIG.GLOBAL_CHUNK_VOX_SIZE), false)
		--	else
		--		Gizmo.PushProperty("Color3", Color3.new(1,0,0))
		--		Gizmo.Box:Draw(CFrame.new(i), Vector3.new(CONFIG.GLOBAL_CHUNK_VOX_SIZE,CONFIG.GLOBAL_CHUNK_VOX_SIZE,CONFIG.GLOBAL_CHUNK_VOX_SIZE), false)
		--	end
			
			
		--end

		for i,v in bulkCFrames do
			--Gizmo.PushProperty("Color3", Color3.new(1,1,1))
			--Gizmo.Box:Draw(v, Vector3.new(0.2, 0.2, 0.2), false)
			activeFrameParticles[i].CFrame = v
		end
	end)
	
	Initialized = true
end)

Actor:BindToMessage(`Emit`, function(amount: number)
	if not Initialized then
		return warn("[PARTICLE_3D]: Emit failed, thread is not yet initialized")
	end
	
	for _ = 1, math.floor(amount * EmitterBehavior.DynamicRate) do
		Emit()
	end
end)

Actor:BindToMessage(`Destroy`, function()
	table.clear(ActiveParticles)
	
	ParticleInstancePool:Destroy()
	ParticleContainer:ClearAllChildren()
	ParticleContainer:Destroy()
	
	RenderThread:Disconnect()
end)