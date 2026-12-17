--!strict

-- Particle3D demo: every part placed in workspace.Particle3DEmitters becomes an emitter that uses
-- its "Particle" child as the template. F3 toggles the debug panel / gizmos.
-- Uncomment the performance report at the bottom to print averaged stats every few seconds.

const ReplicatedStorage = game:GetService("ReplicatedStorage")
const UserInputService = game:GetService("UserInputService")

const Particle3D = require(ReplicatedStorage:WaitForChild("Particle3D"))

local function createEmitter(template: BasePart, position: Vector3)
	Particle3D.new(
		template,
		{
			MaxParticles = 4096,
			Position = position,
			SkipWhenFar = true,
			SpreadAngle = 180,
			Speed = NumberRange.new(0, 20),
			Rate = 64,
		},

		{
			--Orientation = "Velocity",
			--Acceleration = Vector3.zAxis * 1.8,
			AffectedByGravity = true,
			GravityScale = 1.0,
			Friction = 0.0,
			Lifespan = 4.0,
			InitialVelocity = Vector3.new(0, math.random(), 0) * 5,
			Restitution = 0.4,
			-- ColorOverLife = ColorSequence.new(Color3.new(0.345098, 0.2, 1), Color3.new(0.2, 1, 0)),
			-- TransparencyOverLife = NumberSequence.new(0, 1),
			-- CanCollide = true,
			-- CollideWithMovingParts = true,
			-- ParkOnDeath = true
		}
	)
end

local emitterFolder = workspace:WaitForChild("Particle3DEmitters", 2)
if emitterFolder then
	Particle3D.SetCollisionIgnoreList({ emitterFolder })
	for _, source in emitterFolder:GetChildren() do
		if not source:IsA("BasePart") then
			continue
		end
		local template = source:FindFirstChild("Particle")
		if template and template:IsA("BasePart") then
			createEmitter(template, source.Position)
		else
			warn(`[Particle3D demo] Skipping {source:GetFullName()} without a Particle BasePart`)
		end
	end
else
	-- A fresh dev build has no authored emitters.
	local template = Instance.new("Part")
	template.Size = Vector3.one * 0.4
	template.Color = Color3.fromRGB(80, 170, 255)
	createEmitter(template, Vector3.new(0, 12, 0))
	template:Destroy()
end

-- F3: debug --

local debugOn = false
UserInputService.InputBegan:Connect(function(input, processed)
	if processed or input.KeyCode ~= Enum.KeyCode.F3 then
		return
	end
	debugOn = not debugOn
	if debugOn then
		Particle3D.EnableDebug()
	else
		Particle3D.DisableDebug()
	end
end)

-- -- Performance report: averages over each window, printed to the output. --

-- const RunService = game:GetService("RunService")
-- const REPORT_INTERVAL = 5 -- seconds per report
-- const WARMUP = 3 -- seconds ignored at start (pool prewarm, first bursts)

-- const sums: { [string]: number } = { Alive = 0, Visible = 0, Casts = 0, Writes = 0, SimMs = 0, FlushMs = 0 }
-- local samples, frameSum, worstFrame, windowStart = 0, 0, 0, os.clock() + WARMUP

-- RunService.RenderStepped:Connect(function(dt)
-- 	local now = os.clock()
-- 	if now < windowStart then
-- 		return
-- 	end

-- 	local stats = Particle3D.GetStats()
-- 	for name in sums do
-- 		sums[name] += stats[name]
-- 	end
-- 	samples += 1
-- 	frameSum += dt
-- 	worstFrame = math.max(worstFrame, dt)

-- 	if now - windowStart < REPORT_INTERVAL then
-- 		return
-- 	end

-- 	local avgFrame = frameSum / samples
-- 	print(
-- 		string.format(
-- 			"[P3D perf | %s | lod x%.2f | min %.1fpx] fps %.1f | frame avg %.2fms worst %.2fms | alive %d visible %d | rays/f %d writes/f %d | sim %.3fms (all workers) | main-thread flush %.3fms",
-- 			tostring(Particle3D._internal.config.CONTAINER_CLASS),
-- 			Particle3D.GetTuning().LodScale,
-- 			Particle3D.GetTuning().MinScreenMovement,
-- 			1 / avgFrame,
-- 			avgFrame * 1000,
-- 			worstFrame * 1000,
-- 			sums.Alive / samples,
-- 			sums.Visible / samples,
-- 			sums.Casts / samples,
-- 			sums.Writes / samples,
-- 			sums.SimMs / samples,
-- 			sums.FlushMs / samples
-- 		)
-- 	)

-- 	for name in sums do
-- 		sums[name] = 0
-- 	end
-- 	samples, frameSum, worstFrame, windowStart = 0, 0, 0, now
-- end)

--print(`[Particle3D demo] {#emitterFolder:GetChildren()} emitter(s) from workspace.Particle3DEmitters - press F3 for the debug panel`)
