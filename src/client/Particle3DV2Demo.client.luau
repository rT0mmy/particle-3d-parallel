--!strict

-- Particle3D v2 demo, mirroring the v1 init.client.luau: every emitter placed in
-- workspace.Particle3DEmitters uses its "Particle" child as the template and bursts every second.
-- F3 toggles the debug panel / gizmos. A performance line is printed every few seconds.

-- if true then
-- 	return
-- end

const RunService = game:GetService("RunService")
const UserInputService = game:GetService("UserInputService")

const Particle3D = require("./Particle3DV2")

const emitterFolder = workspace:WaitForChild("Particle3DEmitters")

-- Particles shouldn't bounce off the emitter parts or their templates.
Particle3D.SetCollisionIgnoreList({ emitterFolder })

for _, v in emitterFolder:GetChildren() do
	local Emitter = Particle3D.new(
		v:FindFirstChild("Particle") :: BasePart,

		{
			MaxParticles = 4096,
			Position = (v :: BasePart).Position,
			SkipWhenFar = true,
			-- v1 added a random [-20, 20] velocity per axis; a full-sphere spread is the closest match.
			SpreadAngle = 180,
			Speed = NumberRange.new(0, 20),
			Rate = 64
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

	-- task.spawn(function()
	-- 	while task.wait(1) do
	-- 		Emitter:Emit(512)
	-- 	end
	-- end)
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

--print(`[Particle3D v2 demo] {#emitterFolder:GetChildren()} emitter(s) from workspace.Particle3DEmitters - press F3 for the debug panel`)
