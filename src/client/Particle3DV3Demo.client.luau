--!strict

-- Particle3D v3 demo: same emitters and props as the v2 demo, for side-by-side numbers.
-- Runs only when workspace has the attribute Particle3DDemo = "V3" (the v2 demo runs otherwise).

const RunService = game:GetService("RunService")

if workspace:GetAttribute("Particle3DDemo") ~= "V3" then
	return
end

const Particle3D = require("./Particle3DV3")

const emitterFolder = workspace:WaitForChild("Particle3DEmitters")

-- Particles shouldn't bounce off the emitter parts or their templates.
Particle3D.SetCollisionIgnoreList({ emitterFolder })

for _, v in emitterFolder:GetChildren() do
	local emitter = Particle3D.new(v:FindFirstChild("Particle") :: BasePart, {
		MaxParticles = 2048 * 4,
		Position = (v :: BasePart).Position,
		SpreadAngle = 180,
		Speed = NumberRange.new(0, 20),
	}, {
		Orientation = "Velocity",
		AffectedByGravity = true,
		Lifespan = 3.0,
		InitialVelocity = Vector3.new(0, math.random(), 0) * 5,
		Restitution = 0.4,
	})

	task.spawn(function()
		while task.wait(1) do
			emitter:Emit(512)
		end
	end)
end

-- Performance report, same format as the v2 demo --

const REPORT_INTERVAL = 5
const WARMUP = 3

const sums: { [string]: number } = { Alive = 0, Visible = 0, Casts = 0, Writes = 0, SimMs = 0, FlushMs = 0 }
local samples, frameSum, worstFrame, windowStart = 0, 0, 0, os.clock() + WARMUP

RunService.RenderStepped:Connect(function(dt)
	local now = os.clock()
	if now < windowStart then
		return
	end

	local stats = Particle3D.GetStats()
	for name in sums do
		sums[name] += stats[name]
	end
	samples += 1
	frameSum += dt
	worstFrame = math.max(worstFrame, dt)

	if now - windowStart < REPORT_INTERVAL then
		return
	end

	local avgFrame = frameSum / samples
	print(
		string.format(
			"[P3D perf | v3] fps %.1f | frame avg %.2fms worst %.2fms | alive %d visible %d | rays/f %d writes/f %d | sim %.3fms (all workers) | main-thread flush %.3fms",
			1 / avgFrame,
			avgFrame * 1000,
			worstFrame * 1000,
			sums.Alive / samples,
			sums.Visible / samples,
			sums.Casts / samples,
			sums.Writes / samples,
			sums.SimMs / samples,
			sums.FlushMs / samples
		)
	)

	for name in sums do
		sums[name] = 0
	end
	samples, frameSum, worstFrame, windowStart = 0, 0, 0, now
end)

print(`[Particle3D v3 demo] {#emitterFolder:GetChildren()} emitter(s) from workspace.Particle3DEmitters`)
