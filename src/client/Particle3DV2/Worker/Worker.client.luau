--!strict
--!native

-- One simulation worker (Actor). Owns a slice of every emitter's particles.
-- Frame: PreRender (parallel) simulate all stores → task.synchronize only if there is anything to
-- write → one BulkMoveTo + quantized property writes + amortized pool growth.

const RunService = game:GetService("RunService")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

const actor = script:GetActor()
assert(actor, "[Particle3D]: worker script must run inside an Actor")

-- Clones are parented next to the template, so these paths hold for every worker.
const Config = require("../Config")
const Store = require("../Sim/Store")
const View = require("../Sim/View")
const Step = require("../Sim/Step")
const Collision = require("../Sim/Collision")
const Probe = require("../Sim/Probe")
const Output = require("../Render/Output")
const Tuning = require("../Sim/Tuning")

type Store = Store.Store

const STATS_INTERVAL = 10

local index = 1
local workerCount = 1
local container: Instance = workspace
local ignore: { Instance } = {}

const stores: { [number]: Store } = {}
const list: { Store } = {}

const view = View.new()
const out = Output.new()
local rng = Random.new()
local frame = 0
local lastFlushMs = 0

const stats = SharedTableRegistry:GetSharedTable(Config.STATS_TABLE)
const debugTable = SharedTableRegistry:GetSharedTable(`{Config.STATS_TABLE}Debug`)
const keys = {
	Alive = "",
	Visible = "",
	Casts = "",
	Writes = "",
	SimMs = "",
	FlushMs = "",
}

-- Messages (serial) --

actor:BindToMessage("Init", function(workerIndex: number, count: number, folder: Instance, seed: number)
	index = workerIndex
	workerCount = count
	container = folder
	out.mover = if folder:IsA("WorldRoot") then folder else workspace
	rng = Random.new(seed)
	for name in keys do
		keys[name] = `{name}{index}`
	end
end)

-- The frame loop is only connected while there is work; an idle worker costs the engine nothing.
local connection: RBXScriptConnection? = nil
local wake: () -> ()

actor:BindToMessage("Register", function(id: number, spec: any)
	local s = Store.new(id, spec, workerCount, container, ignore)
	stores[id] = s
	table.insert(list, s)
	wake()
end)

actor:BindToMessage("Update", function(id: number, spec: any)
	local s = stores[id]
	if s then
		Store.apply(s, spec, workerCount)
		wake()
	end
end)

actor:BindToMessage("Unregister", function(id: number)
	local s = stores[id]
	if not s then
		return
	end
	stores[id] = nil
	local at = table.find(list, s)
	if at then
		list[at] = list[#list]
		list[#list] = nil
	end
	Store.destroy(s)
end)

actor:BindToMessage("Emit", function(packed: { number })
	for k = 1, #packed, 2 do
		local s = stores[packed[k]]
		if s then
			s.pending += packed[k + 1]
		end
	end
	wake()
end)

actor:BindToMessage("SetIgnore", function(instances: { Instance })
	ignore = instances
	for _, s in list do
		Store.setIgnore(s, instances)
	end
end)

actor:BindToMessage("SetTuning", function(values: { [string]: number })
	for key, value in values do
		if (Tuning :: any)[key] ~= nil then
			(Tuning :: any)[key] = value
		end
	end
end)

actor:BindToMessage("SetDebug", function(flags: { [string]: any })
	Probe.configure(flags)
end)

-- Frame loop --

--[[
	Zeroes this worker's stats (and debug samples) before it goes to sleep.
--]]
local function publishIdle()
	for _, key in keys do
		stats[key] = 0
	end
	if Probe.enabled then
		Probe.reset()
		Probe.publish(debugTable, index)
	end
end

--[[
	PreRender (parallel): simulates every store, then synchronizes only if there is anything to
	write, grow or trim. Disconnects itself when the worker becomes idle.

	@param dt number
--]]
local function onFrame(dt: number)
	frame += 1

	debug.profilebegin("Particle3D.Simulate")
	local simStart = os.clock()

	View.update(view)
	Output.reset(out)
	Collision.casts = 0
	Step.visible = 0
	if Probe.enabled then
		Probe.reset()
	end

	local now = os.clock()
	local alive, grow, trim, awake = 0, false, false, false
	for _, s in list do
		Step.run(s, view, out, dt, frame, rng)
		Store.updateTrim(s, now)
		alive += s.n
		grow = grow or s.growWanted > 0
		trim = trim or s.trimWanted > 0
		-- Stay awake for rate emission, deferred spawns, or a running idle-trim countdown.
		awake = awake or s.pending > 0 or (s.spec.Enabled and s.ratePerWorker > 0) or s.idleSince >= 0
	end

	if alive == 0 and not (grow or trim or awake or Output.hasWork(out)) then
		debug.profileend()
		publishIdle()
		task.synchronize()
		if connection then
			connection:Disconnect()
			connection = nil
		end
		return
	end

	local simMs = (os.clock() - simStart) * 1000
	debug.profileend()

	if frame % STATS_INTERVAL == 0 then
		stats[keys.Alive] = alive
		stats[keys.Visible] = Step.visible
		stats[keys.Casts] = Collision.casts
		stats[keys.Writes] = out.n
		stats[keys.SimMs] = simMs
		stats[keys.FlushMs] = lastFlushMs
	end
	if Probe.enabled then
		Probe.publish(debugTable, index)
	end

	if not (grow or trim or Output.hasWork(out)) then
		lastFlushMs = 0
		return
	end

	task.synchronize()

	debug.profilebegin("Particle3D.Flush")
	local flushStart = os.clock()

	Output.flush(out)
	if grow or trim then
		for _, s in list do
			if s.growWanted > 0 then
				Store.grow(s)
			end
			if s.trimWanted > 0 then
				Store.trim(s)
			end
		end
	end

	lastFlushMs = (os.clock() - flushStart) * 1000
	debug.profileend()
end

--[[
	Connects the frame loop if it is not running. Called by messages that bring new work.
--]]
wake = function()
	if not connection and #list > 0 then
		connection = RunService.PreRender:ConnectParallel(onFrame)
	end
end

actor:SetAttribute("Ready", true)
