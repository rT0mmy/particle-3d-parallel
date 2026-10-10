--!strict

--[[
	Particle3D v3 — parallel 3D part particles, minimal edition.

	local emitter = Particle3D.new(templatePart, {
		Position = Vector3.new(0, 10, 0), -- or CFrame
		Direction = Vector3.yAxis, SpreadAngle = 30, Speed = NumberRange.new(20, 40),
		Rate = 50, MaxParticles = 4096,
	}, {
		Lifespan = NumberRange.new(4, 6), Restitution = 0.4,
		Orientation = "Velocity", -- or "Template"
	})

	emitter:Emit(128)
	emitter:Update({ Rate = 10, Enabled = false })
	emitter:Destroy()

	Particle3D.SetCollisionIgnoreList({ ... }) -- local character is always ignored
	Particle3D.GetStats()

	The first Particle3D.new() yields until the workers are up (about a frame).
]]

const Players = game:GetService("Players")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

const WORKER_COUNT = 8
const WorkerTemplate = script:WaitForChild("Worker") :: Actor

export type EmitterProps = {
	CFrame: CFrame?,
	Position: Vector3?,
	Direction: Vector3?, -- in the emitter's local space
	SpreadAngle: number?, -- cone half-angle, degrees
	Speed: (number | NumberRange)?,
	Rate: number?, -- particles/second
	Enabled: boolean?, -- false stops Rate and Emit()
	MaxParticles: number?, -- creation-time only
	CullDistance: number?,
}

export type ParticleProps = {
	Lifespan: (number | NumberRange)?,
	AffectedByGravity: boolean?,
	Acceleration: Vector3?,
	InitialVelocity: Vector3?,
	CanCollide: boolean?,
	Restitution: number?,
	Friction: number?,
	Orientation: ("Template" | "Velocity")?,
}

const workers: { Actor } = {}
local world: WorldModel? = nil
local userIgnore: { Instance } = {}
local nextId = 0
local emitCursor = 0

local function range(value: any, default: number): (number, number)
	if typeof(value) == "NumberRange" then
		return value.Min, value.Max
	end
	return value or default, value or default
end

local function broadcast(topic: string, ...: any)
	for _, actor in workers do
		actor:SendMessage(topic, ...)
	end
end

local function pushIgnoreList()
	local list = table.clone(userIgnore)
	table.insert(list, world :: WorldModel)
	local character = Players.LocalPlayer.Character
	if character then
		table.insert(list, character)
	end
	broadcast("SetIgnore", list)
end

local function start(): WorldModel
	if world then
		return world
	end
	local root = Instance.new("WorldModel")
	root.Name = "Particle3DV3"
	root.Parent = workspace
	world = root

	for w = 1, WORKER_COUNT do
		local actor = WorkerTemplate:Clone()
		actor.Name = `Worker{w}`
		actor.Parent = script;
		(actor:FindFirstChild("Worker") :: LocalScript).Enabled = true
		workers[w] = actor
	end
	-- Wait until each worker has bound its handlers, so no message arrives before them.
	for w, actor in workers do
		if not actor:GetAttribute("Ready") then
			actor:GetAttributeChangedSignal("Ready"):Wait()
		end
		actor:SendMessage("Init", w, WORKER_COUNT, root)
	end

	Players.LocalPlayer.CharacterAdded:Connect(pushIgnoreList)
	pushIgnoreList()
	return root
end

local function buildSpec(template: BasePart, e: EmitterProps, p: ParticleProps): { [string]: any }
	assert(
		p.Orientation == nil or p.Orientation == "Template" or p.Orientation == "Velocity",
		`[Particle3D]: Orientation must be "Template" or "Velocity"`
	)
	local direction = (e.Direction or Vector3.yAxis).Unit
	local speedMin, speedMax = range(e.Speed, 10)
	local lifeMin, lifeMax = range(p.Lifespan, 1)
	local gravity = if p.AffectedByGravity == false then 0 else workspace.Gravity

	return {
		Template = template,
		Origin = e.CFrame or CFrame.new(e.Position or Vector3.zero),
		-- The cone axis is Basis.LookVector; the up hint just has to not be parallel to it.
		Basis = CFrame.lookAlong(
			Vector3.zero,
			direction,
			if math.abs(direction.Y) > 0.99 then Vector3.zAxis else Vector3.yAxis
		),
		CosSpread = math.cos(math.rad(math.clamp(e.SpreadAngle or 15, 0, 180))),
		SpeedMin = speedMin,
		SpeedMax = speedMax,
		Rate = math.max(e.Rate or 0, 0),
		Enabled = e.Enabled ~= false,
		MaxParticles = math.max(1, e.MaxParticles or 256),
		CullDistance = e.CullDistance or 512,

		LifeMin = lifeMin,
		LifeMax = lifeMax,
		Acceleration = Vector3.new(0, -gravity, 0) + (p.Acceleration or Vector3.zero),
		InitialVelocity = p.InitialVelocity or Vector3.zero,
		CanCollide = p.CanCollide ~= false,
		Restitution = p.Restitution or 0.333,
		Friction = math.clamp(p.Friction or 0.2, 0, 1),
		Velocity = p.Orientation == "Velocity",
	}
end

const Emitter = {}
Emitter.__index = Emitter

export type Emitter = typeof(setmetatable(
	{} :: { Id: number, _template: BasePart, _emitter: EmitterProps, _particle: ParticleProps },
	Emitter
))

const Particle3D = {}

function Particle3D.new(template: BasePart, emitterProps: EmitterProps?, particleProps: ParticleProps?): Emitter
	assert(typeof(template) == "Instance" and template:IsA("BasePart"), "[Particle3D]: template must be a BasePart")
	start()
	nextId += 1
	local self = setmetatable({
		Id = nextId,
		_template = template,
		_emitter = table.clone(emitterProps or {}),
		_particle = table.clone(particleProps or {}),
	}, Emitter)
	broadcast("Register", self.Id, buildSpec(template, self._emitter, self._particle))
	return self
end

function Particle3D.SetCollisionIgnoreList(instances: { Instance })
	userIgnore = table.clone(instances)
	if world then
		pushIgnoreList()
	end
end

-- Sums of the per-worker stats: Alive, Visible, Casts, Writes, SimMs, FlushMs.
function Particle3D.GetStats(): { [string]: number }
	local shared = SharedTableRegistry:GetSharedTable("Particle3DV3Stats")
	local totals = { Alive = 0, Visible = 0, Casts = 0, Writes = 0, SimMs = 0, FlushMs = 0 }
	for name in totals do
		for w = 1, #workers do
			totals[name] += (shared[`{name}{w}`] or 0) :: number
		end
	end
	return totals
end

-- Splits the burst evenly; the remainder rotates so small bursts still spread over the workers.
function Emitter.Emit(self: Emitter, amount: number?)
	local count = math.floor(amount or 1)
	local n = #workers
	for k = 0, n - 1 do
		local share = count // n + (if k < count % n then 1 else 0)
		if share > 0 then
			workers[(emitCursor + k) % n + 1]:SendMessage("Emit", self.Id, share)
		end
	end
	emitCursor = (emitCursor + count) % n
end

-- Changes emitter props in place. Setting Position clears CFrame. MaxParticles is creation-only.
function Emitter.Update(self: Emitter, props: EmitterProps)
	for key, value in props :: any do
		(self._emitter :: any)[key] = value
	end
	if props.Position then
		self._emitter.CFrame = nil
	end
	broadcast("Update", self.Id, buildSpec(self._template, self._emitter, self._particle))
end

function Emitter.Destroy(self: Emitter)
	broadcast("Unregister", self.Id)
end

return Particle3D
