--!strict
--!native

const RunService = game:GetService("RunService")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

const actor = script:GetActor()
assert(actor, "[Particle3D]: worker script must run inside an Actor")

const Config = require("../Config")
const Store = require("../Sim/Store")
const View = require("../Sim/View")
const Step = require("../Sim/Step")
const Collision = require("../Sim/Collision")
const Probe = require("../Sim/Probe")
const Output = require("../Render/Output")
const Tuning = require("../Sim/Tuning")
const EMITTER_FIELDS = require("../Defaults").EMITTER_FIELDS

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

local connection: RBXScriptConnection? = nil
local wake: () -> ()

-- slot / share: this worker's index among the emitter's workers, and how many it is split across.
actor:BindToMessage("Register", function(id: number, spec: any, slot: number, share: number)
	debug.profilebegin("Particle3D.Register")
	local s = Store.new(id, spec, slot, share, container, ignore)
	stores[id] = s
	table.insert(list, s)
	wake()
	debug.profileend()
end)

-- Carries only the emitter fields 
actor:BindToMessage("Update", function(id: number, fields: { [string]: any })
	local s = stores[id]
	if s then
		local spec = s.spec :: any
		for _, key in EMITTER_FIELDS do
			spec[key] = fields[key]
		end
		Store.apply(s, s.spec)
		wake()
	end
end)

-- Coalesced per-frame origin changes: { id, origin, id, origin, ... }.
actor:BindToMessage("Move", function(packed: { any })
	for k = 1, #packed, 2 do
		local s = stores[packed[k]]
		if s then
			s.spec.Origin = packed[k + 1]
			s.origin = packed[k + 1]
		end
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
	debug.profilebegin("Particle3D.Unregister")
	Store.destroy(s)
	debug.profileend()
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
	-- No later flush is guaranteed to trim the previous BulkMoveTo batch.
	table.clear(out.parts)
	table.clear(out.cframes)
	out.flushedN = 0
	lastFlushMs = 0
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

	debug.profilebegin("Particle3D.View")
	View.update(view)
	debug.profileend()
	Output.reset(out)
	Collision.casts = 0
	Step.visible = 0
	if Probe.enabled then
		Probe.reset()
	end

	local now = os.clock()
	local alive, grow, trim, awake = 0, false, false, false
	for _, s in list do
		-- Empty stores still need pool maintenance while another emitter keeps this worker awake.
		if s.n > 0 or s.pending > 0 or (s.spec.Enabled and s.ratePerWorker > 0) then
			debug.profilebegin(s.profileLabel)
			Step.run(s, view, out, dt, frame, rng)
			debug.profileend()
		end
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

	debug.profilebegin("Particle3D.Stats")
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
	debug.profileend()

	if not (grow or trim or Output.hasWork(out)) then
		lastFlushMs = 0
		return
	end

	task.synchronize()

	debug.profilebegin("Particle3D.Flush")
	local flushStart = os.clock()

	Output.flush(out)
	if grow or trim then
		-- This worker's share of the frame-wide clone/destroy budgets, shared by all its stores.
		local growBudget = math.max(math.ceil(Config.GROW_PER_FRAME / workerCount), Config.GROW_MIN_PER_WORKER)
		local trimBudget = math.ceil(Config.TRIM_PER_FRAME / workerCount)
		for _, s in list do
			if s.growWanted > 0 and growBudget > 0 then
				debug.profilebegin("Particle3D.Grow")
				growBudget -= Store.grow(s, growBudget)
				debug.profileend()
			end
			if s.trimWanted > 0 and trimBudget > 0 then
				debug.profilebegin("Particle3D.Trim")
				trimBudget -= Store.trim(s, trimBudget)
				debug.profileend()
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
