--!strict

--[[
	Particle3D — parallel 3D part particles.

	local Particle3D = require(ReplicatedStorage.Particle3D)

	local emitter = Particle3D.new(templatePart, {
		Position = Vector3.new(0, 10, 0),   -- or CFrame / Adornee (BasePart | Attachment)
		Direction = Vector3.yAxis, SpreadAngle = 30, Speed = NumberRange.new(20, 40),
		Rate = 50, MaxParticles = 4096,
	}, {
		Lifespan = NumberRange.new(4, 6), Restitution = 0.4,
		CollideWithMovingParts = false,      -- true: swept casts, surface velocity, ride moving parts
		Orientation = "Velocity",            -- "Template" | "Random" | "Velocity" | "Spin"
		TransparencyOverLife = NumberSequence.new(0, 1), -- optional, zero cost when omitted
	})

	emitter:Emit(128)            -- burst
	emitter:SetEnabled(false)    -- stops all emission (Rate and Emit bursts)
	emitter:Update({ Rate = 10, Position = ... })
	emitter:Destroy()

	Particle3D.Configure({ WorkerCount = 8 })   -- before the first emitter
	Particle3D.Configure({ Profiler = { Begin = ..., End = ... } }) -- main-thread labels, any time
	Particle3D.SetCollisionIgnoreList({ ... })  -- local character is always ignored
	Particle3D.GetStats()
	Particle3D.EnableDebug()                    -- Iris panel + ImGizmo overlays (see README)
]]

const Players = game:GetService("Players")
const RunService = game:GetService("RunService")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

const Config = require("@self/Config")
const Types = require("@self/Types")
const Defaults = require("@self/Defaults")

export type EmitterProps = Types.EmitterProps
export type Profiler = Types.Profiler
export type ParticleProps = Types.ParticleProps
type Spec = Types.Spec

const WorkerTemplate = script:WaitForChild("Worker") :: Actor

-- Emitter --

const Emitter = {}
Emitter.__index = Emitter

type EmitterData = {
	Id: number,
	_spec: Spec,
	_props: EmitterProps,
	_template: BasePart,
	_destroyed: boolean,
	_workers: { number }, -- worker indices this emitter is split across (slot order)
	_perWorker: number, -- particle capacity per worker, counted in workerLoad
	_emitCursor: number, -- rotates burst remainders over _workers
}
export type Emitter = typeof(setmetatable({} :: EmitterData, Emitter))

-- Scheduler state --

local started = false
local workerCount = Config.WORKER_COUNT
-- Brackets the main-thread work; the workers run in their own Actors and always use debug.profilebegin.
const profiler: Profiler = { Begin = debug.profilebegin, End = debug.profileend }
const workers: { Actor } = {}
const ready: { boolean } = {}
const workerLoad: { number } = {} -- particle capacity assigned to each worker
type Message = { n: number, [number]: any }
const outbox: { { Message } } = {}

local container: Folder
local templates: Folder

const emitters: { [number]: Emitter } = {}
local nextId = 0
const pendingEmit: { [number]: number } = {}
local emitDirty = false
const pendingMove: { [number]: CFrame } = {}
local moveDirty = false

local userIgnore: { Instance } = {}
const tuning: { LodScale: number, MinScreenMovement: number } = table.clone(require("@self/Sim/Tuning"))

--[[
	Sends a message to one worker, or queues it until that worker reports Ready.

	@param w number
	@param topic string
	@param ... any
--]]
local function post(w: number, topic: string, ...: any)
	if ready[w] then
		workers[w]:SendMessage(topic, ...)
	else
		table.insert(outbox[w], table.pack(topic, ...) :: any)
	end
end

--[[
	Sends the same message to every worker.

	@param topic string
	@param ... any
--]]
local function broadcast(topic: string, ...: any)
	for w = 1, #workers do
		post(w, topic, ...)
	end
end

--[[
	Rebuilds the collision ignore list (user list + local character + particle container) and
	sends it to every worker.
--]]
local function pushIgnoreList()
	local list = table.clone(userIgnore)
	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	if character then
		table.insert(list, character)
	end
	table.insert(list, container)
	broadcast("SetIgnore", list)
end

--[[
	Sends a message to every worker the emitter is split across.

	@param emitter Emitter
	@param topic string
	@param ... any
--]]
local function postEmitter(emitter: Emitter, topic: string, ...: any)
	for _, w in emitter._workers do
		post(w, topic, ...)
	end
end

--[[
	Picks the least-loaded workers for a new emitter: ceil(MaxParticles / PARTICLES_PER_WORKER) of
	them, at most the whole pool. Returns them in slot order and the capacity each one takes.

	@param maxParticles number
	@return ({ number }, number)
--]]
local function assignWorkers(maxParticles: number): ({ number }, number)
	local count = #workers
	local share = math.clamp(math.ceil(maxParticles / Config.PARTICLES_PER_WORKER), 1, count)
	local perWorker = math.ceil(maxParticles / share)

	local order = table.create(count)
	for w = 1, count do
		order[w] = w
	end
	table.sort(order, function(a, b)
		if workerLoad[a] ~= workerLoad[b] then
			return workerLoad[a] < workerLoad[b]
		end
		return a < b
	end)

	local chosen = table.create(share)
	for k = 1, share do
		local w = order[k]
		chosen[k] = w
		workerLoad[w] += perWorker
	end
	return chosen, perWorker
end

--[[
	Sends this frame's coalesced emitter moves (latest origin per emitter), one packet per worker
	holding only the emitters it simulates.
--]]
local function flushMoves()
	if not moveDirty then
		return
	end
	moveDirty = false

	local packets: { [number]: { any } } = {}
	for id, origin in pendingMove do
		local emitter = emitters[id]
		if emitter then
			for _, w in emitter._workers do
				local packet = packets[w]
				if not packet then
					packet = {}
					packets[w] = packet
				end
				packet[#packet + 1] = id
				packet[#packet + 1] = origin
			end
		end
	end
	table.clear(pendingMove)

	for w, packet in packets do
		post(w, "Move", packet)
	end
end

--[[
	Sends this frame's batched Emit() requests. Each burst is split evenly across the emitter's
	workers; the remainder rotates so single-particle emits still spread over them.
--]]
local function flushEmits()
	if not emitDirty then
		return
	end
	emitDirty = false

	local packets: { [number]: { number } } = {}
	for id, amount in pendingEmit do
		local emitter = emitters[id]
		if not emitter then
			continue
		end
		local targets = emitter._workers
		local count = #targets
		local cursor = emitter._emitCursor
		local base = amount // count
		local remainder = amount - base * count
		for slot = 1, count do
			local share = base
			if (slot - 1 - cursor) % count < remainder then
				share += 1
			end
			if share > 0 then
				local w = targets[slot]
				local packet = packets[w]
				if not packet then
					packet = {}
					packets[w] = packet
				end
				packet[#packet + 1] = id
				packet[#packet + 1] = share
			end
		end
		emitter._emitCursor = (cursor + remainder) % count
	end
	table.clear(pendingEmit)

	for w, packet in packets do
		post(w, "Emit", packet)
	end
end

--[[
	Lazily creates the particle container, the worker Actors and the Heartbeat/character hooks.
	Called by the first Particle3D.new().
--]]
local function start()
	if started then
		return
	end
	started = true

	container = Instance.new("Folder")
	container.Name = "Particle3D"
	container.Parent = workspace

	templates = Instance.new("Folder")
	templates.Name = "Templates"
	templates.Parent = script

	for w = 1, workerCount do
		local actor = WorkerTemplate:Clone()
		actor.Name = `Worker{w}`
		workers[w] = actor
		ready[w] = false
		workerLoad[w] = 0
		outbox[w] = {}

		--[[
			Marks this worker as ready and delivers every message queued for it.
		--]]
		local function markReady()
			if ready[w] then
				return
			end
			ready[w] = true
			for _, message in outbox[w] do
				actor:SendMessage(table.unpack(message, 1, message.n))
			end
			outbox[w] = {}
		end
		actor:GetAttributeChangedSignal("Ready"):Once(markReady)

		actor.Parent = script
		local workerScript = actor:FindFirstChild("Worker") :: Script
		workerScript.Enabled = true
		if actor:GetAttribute("Ready") then
			markReady()
		end

		-- Each worker parents its parts (and in WorldModel mode, moves them) through its own root.
		local workerContainer: Instance = container
		if Config.CONTAINER_CLASS == "WorldModel" then
			local worldModel = Instance.new("WorldModel")
			worldModel.Name = `Worker{w}`
			worldModel.Parent = container
			workerContainer = worldModel
		end

		post(w, "Init", w, workerCount, workerContainer, math.random(1, 2 ^ 30))
	end

	-- Moves first, so a burst queued after a move in the same frame spawns at the new origin.
	RunService.Heartbeat:Connect(function()
		profiler.Begin("Particle3D.SendMessages")
		flushMoves()
		flushEmits()
		profiler.End()
	end)

	local player = Players.LocalPlayer
	if player then
		player.CharacterAdded:Connect(pushIgnoreList)
	end
	pushIgnoreList()
	broadcast("SetTuning", tuning)
end

-- Public API --

const Particle3D = {}

--[[
	Sets global options. WorkerCount must be set before the first emitter is created; Profiler can
	change at any time.

	@param options { WorkerCount: number?, Profiler: Profiler? }
--]]
function Particle3D.Configure(options: { WorkerCount: number?, Profiler: Profiler? })
	if options.WorkerCount then
		assert(not started, "[Particle3D]: WorkerCount must be set before the first emitter is created")
		workerCount = math.max(1, math.floor(options.WorkerCount))
	end
	if options.Profiler then
		profiler.Begin = options.Profiler.Begin
		profiler.End = options.Profiler.End
	end
end

--[[
	Creates an emitter. The template is cloned and prepared once (anchored, non-collidable,
	non-queryable); its particles are simulated across the worker pool.

	@param template BasePart
	@param emitterProps EmitterProps?
	@param particleProps ParticleProps?
	@return Emitter
--]]
function Particle3D.new(template: BasePart, emitterProps: EmitterProps?, particleProps: ParticleProps?): Emitter
	start()
	profiler.Begin("Particle3D.NewEmitter")

	local props = table.clone(emitterProps or {})
	local spec, prepared = Defaults.build(template, props, particleProps or {}, workspace.Gravity)
	prepared.Parent = templates

	local assigned, perWorker = assignWorkers(spec.MaxParticles)

	nextId += 1
	local self = setmetatable({
		Id = nextId,
		_spec = spec,
		_props = props,
		_template = prepared,
		_destroyed = false,
		_workers = assigned,
		_perWorker = perWorker,
		_emitCursor = 0,
	}, Emitter)

	emitters[nextId] = self
	for slot, w in assigned do
		post(w, "Register", nextId, spec, slot, #assigned)
	end
	profiler.End()
	return self
end

--[[
	Replaces the user collision ignore list. The local character is always ignored.

	@param instances { Instance }
--]]
function Particle3D.SetCollisionIgnoreList(instances: { Instance })
	userIgnore = table.clone(instances)
	if started then
		pushIgnoreList()
	end
end

--[[
	Sets runtime quality/performance knobs (see Sim/Tuning.luau). Works before or after start.

	@param values { LodScale: number?, MinScreenMovement: number? }
--]]
function Particle3D.SetTuning(values: { LodScale: number?, MinScreenMovement: number? })
	local target = tuning :: any
	for key, value in values :: any do
		assert(target[key] ~= nil, `[Particle3D]: unknown tuning key "{key}"`)
		target[key] = value
	end
	if started then
		broadcast("SetTuning", tuning)
	end
end

--[[
	Returns a copy of the current tuning values.

	@return { LodScale: number, MinScreenMovement: number }
--]]
function Particle3D.GetTuning(): { LodScale: number, MinScreenMovement: number }
	return table.clone(tuning)
end

--[[
	Sums the per-worker stats (Alive, Visible, Casts, Writes, SimMs, FlushMs) and adds Workers.
	Workers publish every few frames, so values can lag slightly.

	@return { [string]: number }
--]]
function Particle3D.GetStats(): { [string]: number }
	local stats = SharedTableRegistry:GetSharedTable(Config.STATS_TABLE)
	local totals = { Alive = 0, Visible = 0, Casts = 0, Writes = 0, SimMs = 0, FlushMs = 0 }
	for w = 1, #workers do
		for name in totals do
			totals[name] += (stats[`{name}{w}`] or 0) :: number
		end
	end
	totals.Workers = #workers
	return totals
end

-- Internal hooks for the Debug module.
Particle3D._internal = {
	emitters = emitters,
	workers = workers,
	broadcast = broadcast,
	config = Config,
	profiler = profiler,
}

local debugModule: any = nil
--[[
	Opens the Iris debug panel and ImGizmo overlays. Loads the Debug module (and the packages)
	on first use only. Without packages, Iris and ImGizmo are looked up in ReplicatedStorage.Packages.

	@param packages { Iris: ModuleScript?, ImGizmo: ModuleScript? }?
--]]
function Particle3D.EnableDebug(packages: { Iris: ModuleScript?, ImGizmo: ModuleScript? }?)
	if not debugModule then
		debugModule = require("@self/Debug") :: any
	end
	debugModule.Enable(Particle3D, packages)
end

--[[
	Hides the debug panel and gizmos and stops worker debug capture.
--]]
function Particle3D.DisableDebug()
	if debugModule then
		debugModule.Disable()
	end
end

-- Emitter methods --

--[[
	Queues a burst. Batched and sent to the workers once per frame. Ignored while disabled.

	@param self Emitter
	@param amount number?
--]]
function Emitter.Emit(self: Emitter, amount: number?)
	if self._destroyed or not self._spec.Enabled then
		return
	end
	local count = math.floor(amount or 1)
	if count <= 0 then
		return
	end
	pendingEmit[self.Id] = (pendingEmit[self.Id] or 0) + count
	emitDirty = true
end

--[[
	Changes emitter props in place (rate, enabled, placement, shape). MaxParticles and Prewarm
	are creation-only. Setting Position clears CFrame and vice versa.

	@param self Emitter
	@param props EmitterProps
--]]
function Emitter.Update(self: Emitter, props: EmitterProps)
	if self._destroyed then
		return
	end
	for key, value in props :: any do
		(self._props :: any)[key] = value
	end
	-- Position/CFrame are alternatives: setting one clears the other.
	local changed = props :: any
	if changed.Position ~= nil and changed.CFrame == nil then
		self._props.CFrame = nil
	elseif changed.CFrame ~= nil and changed.Position == nil then
		self._props.Position = nil
	end

	local onlyMove = true
	for key in changed do
		if key ~= "Position" and key ~= "CFrame" then
			onlyMove = false
			break
		end
	end

	if onlyMove then
		-- Fast path for emitters moved every frame: coalesced, sent once per frame on Heartbeat.
		local origin = self._props.CFrame or CFrame.new(self._props.Position or Vector3.zero)
		self._spec.Origin = origin
		pendingMove[self.Id] = origin
		moveDirty = true
	else
		Defaults.applyEmitter(self._spec, self._props)
		pendingMove[self.Id] = nil -- the fields below carry the origin too
		postEmitter(self, "Update", self.Id, Defaults.emitterFields(self._spec))
	end
end

--[[
	Enables or disables all emission (Rate and Emit bursts). Live particles finish their lifespan.

	@param self Emitter
	@param enabled boolean
--]]
function Emitter.SetEnabled(self: Emitter, enabled: boolean)
	self:Update({ Enabled = enabled })
end

--[[
	Sets continuous emission in particles per second.

	@param self Emitter
	@param rate number
--]]
function Emitter.SetRate(self: Emitter, rate: number)
	self:Update({ Rate = rate })
end

--[[
	Moves and orients the emitter.

	@param self Emitter
	@param cframe CFrame
--]]
function Emitter.SetCFrame(self: Emitter, cframe: CFrame)
	self:Update({ CFrame = cframe })
end

--[[
	Moves the emitter (world-aligned orientation).

	@param self Emitter
	@param position Vector3
--]]
function Emitter.SetPosition(self: Emitter, position: Vector3)
	self:Update({ Position = position })
end

--[[
	Returns the normalized spec the workers simulate with. Treat as read-only.

	@param self Emitter
	@return Spec
--]]
function Emitter.GetSpec(self: Emitter): Spec
	return self._spec
end

--[[
	Destroys the emitter and all its particles. Safe to call more than once.

	@param self Emitter
--]]
function Emitter.Destroy(self: Emitter)
	if self._destroyed then
		return
	end
	self._destroyed = true
	emitters[self.Id] = nil
	pendingEmit[self.Id] = nil
	pendingMove[self.Id] = nil
	postEmitter(self, "Unregister", self.Id)
	for _, w in self._workers do
		workerLoad[w] -= self._perWorker
	end

	-- Workers may still clone from the template until they handle Unregister.
	local template = self._template
	task.delay(1, function()
		template:Destroy()
	end)
end

return Particle3D
