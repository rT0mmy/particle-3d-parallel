local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local V, C = roblox.Vector3, roblox.CFrame
-- Run the simulation modules against a flat floor without a Studio session.
-- Lune 0.10.5 needs local declarations in place of Luau's newer const syntax.
local modules = {}
local env = {
	Vector3 = V,
	CFrame = C,
	Enum = roblox.Enum,
	RaycastParams = {
		new = function()
			return {}
		end,
	},
	debug = { profilebegin = function() end, profileend = function() end },
	workspace = {},
	require = function(path)
		return modules[path:match("[^/]+$")]
	end,
}
for _, path in
	{
		"Types",
		"Config",
		"Distribution",
		"Defaults",
		"Sim/Probe",
		"Sim/Tuning",
		"Sim/Store",
		"Sim/View",
		"Sim/Collision",
		"Render/Output",
		"Sim/Step",
	}
do
	local code = fs.readFile("src/Particle3D/" .. path .. ".luau"):gsub("\nconst ", "\nlocal ")
	modules[path:match("[^/]+$")] =
		luau.load(code, { debugName = path, environment = env, injectGlobals = true })()
end
local template = roblox.Instance.new("Part")
template.Archivable = true
template.Size = V.one
template.CFrame = C.identity
local Store = modules.Store
local floor = {
	Parent = true,
	CFrame = C.identity,
	AssemblyLinearVelocity = V.zero,
	AssemblyAngularVelocity = V.zero,
	AssemblyCenterOfMass = V.zero,
}
function env.workspace:Raycast(origin, delta)
	if delta.Y < 0 and origin.Y + delta.Y <= 0 then
		return { Position = origin + delta * (-origin.Y / delta.Y), Normal = V.yAxis, Instance = floor }
	end
	return nil
end
local rng = {
	NextNumber = function()
		return 0.5
	end,
}
-- Inactive columns must share one immutable empty array across stores.
local unused
for _, mode in { "off", "static", "dynamic", "legacy" } do
	local dynamic = mode == "dynamic"
	local collide = dynamic or mode == "static"
	for _, speed in { 2, 20 } do
		local spec = modules.Defaults.build(
			template,
			{ MaxParticles = 257, Position = V.new(0, 1, -10), Direction = -V.yAxis, SpreadAngle = 0, Speed = speed },
			{
				CanCollide = mode ~= "off",
				EnablePhysics = mode ~= "legacy",
				CollideWithMovingParts = mode ~= "static",
				GravityScale = 0,
				Lifespan = 2,
			},
			196
		)
		local s = Store.new(1, spec, 1, 2, {}, {})
		assert(s.cap == 129)
		local function check(keys, active)
			for _, key in keys do
				if active then
					assert(#s[key] == 129 and not table.isfrozen(s[key]), key)
				else
					unused = unused or s[key]
					assert(s[key] == unused and table.isfrozen(s[key]) and #s[key] == 0, key)
				end
			end
		end
		check({ "resting", "restPos" }, collide)
		check({ "hitT", "hitPos", "hitNormal", "clearT" }, mode == "static")
		check({ "checkT", "checkPos", "restLocal", "restInst" }, dynamic)
		s.free[1] = {}
		s.free[2] = {}
		s.freeN = 2
		assert(Store.spawn(s, 2, 0, 0, rng) == 0)
		Store.setIgnore(s, {})
		local dt = 0.8 / speed
		local out = modules.Output.new()
		local view = modules.View.new()
		-- Force a swept check on the first frame regardless of hidden-particle staggering.
		for i = 1, 2 do
			s.shown[i] = Store.SHOWN
		end
		modules.Step.run(s, view, out, dt, 1, rng)
		if collide then
			assert(s.resting[2] == (speed == 2), mode .. " rest " .. speed)
			if speed == 20 then
				assert(s.v0[2].Y > 0, mode .. " bounce")
			end
		end
		-- Swap-remove, release a moving support, then reuse the dead slot.
		Store.kill(s, 1)
		if dynamic and speed == 2 then
			assert(s.restInst[1] == floor and s.restInst[2] == false)
			floor.Parent = nil
			modules.Output.reset(out)
			modules.Step.run(s, view, out, 0.01, 2, rng)
			assert(not s.resting[1] and s.checkT[1] == s.clock)
			floor.Parent = true
		end
		assert(Store.spawn(s, 1, s.clock, 0, rng) == 0)
		if collide then
			assert(not s.resting[2])
		end
		Store.kill(s, 2)
		Store.kill(s, 1)
		print(mode, speed, "passed")
	end
end
