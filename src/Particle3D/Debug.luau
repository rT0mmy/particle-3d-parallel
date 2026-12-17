--!strict

const ReplicatedStorage = game:GetService("ReplicatedStorage")
const RunService = game:GetService("RunService")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

-- Resolved on first Enable: passed in by the caller, or found in ReplicatedStorage.Packages.
local Iris: any = nil
local Ceive: any = nil

export type Packages = { Iris: ModuleScript?, ImGizmo: ModuleScript? }

--[[
	Requires Iris and ImGizmo from the given modules, falling back to ReplicatedStorage.Packages.

	@param packages Packages?
--]]
local function loadPackages(packages: Packages?)
	local iris = packages and packages.Iris
	local gizmo = packages and packages.ImGizmo
	if not (iris and gizmo) then
		local folder = ReplicatedStorage:FindFirstChild("Packages")
		iris = iris or (folder and folder:FindFirstChild("Iris") :: ModuleScript?)
		gizmo = gizmo or (folder and folder:FindFirstChild("ImGizmo") :: ModuleScript?)
	end
	assert(
		iris and gizmo,
		"[Particle3D]: EnableDebug needs Iris and ImGizmo: pass { Iris = module, ImGizmo = module } "
			.. "or install them to ReplicatedStorage.Packages"
	)
	Iris = require(iris) :: any
	Ceive = require(gizmo) :: any
end

const HISTORY = 120

const COLOR_EMITTER = Color3.fromRGB(80, 170, 255)
const COLOR_CULL = Color3.fromRGB(90, 90, 110)
const COLOR_RAY_CLEAR = Color3.fromRGB(60, 220, 120)
const COLOR_RAY_HIT = Color3.fromRGB(255, 80, 80)
const COLOR_NORMAL = Color3.fromRGB(255, 210, 60)
const COLOR_REST = Color3.fromRGB(200, 120, 255)

const Debug = {}

local initialized = false
local active = false
local api: any = nil
-- Iris and ImGizmo are shared with the game, so Disable puts back the ImGizmo state Enable found.
local gizmosWereEnabled = false

const state: { [string]: any } = {}
type EmitterControls = { enabled: any, rate: any, burst: any, lastEnabled: boolean?, lastRate: number? }
const emitterStates: { [number]: EmitterControls } = {}
const aliveHistory: { number } = table.create(HISTORY, 0)
const simHistory: { number } = table.create(HISTORY, 0)
local lastProbeFlags = ""

--[[
	Shifts a fixed-size history buffer left and appends value.

	@param history { number }
	@param value number
--]]
local function pushHistory(history: { number }, value: number)
	table.remove(history, 1)
	history[HISTORY] = value
end

--[[
	Current emitter origin: the Adornee's (World)CFrame if alive, else the spec Origin.

	@param spec any
	@return CFrame
--]]
local function emitterOrigin(spec: any): CFrame
	local adornee = spec.Adornee
	if adornee and adornee.Parent then
		return if spec.AdorneeIsAttachment then adornee.WorldCFrame else adornee.CFrame
	end
	return spec.Origin
end

--[[
	Sends gizmo capture flags to the workers when the checkboxes changed.
--]]
local function syncProbeFlags()
	local flags = {
		Rays = state.rays:get(),
		Hits = state.hits:get(),
		Rests = state.rests:get(),
		MaxSamples = state.maxSamples:get(),
	}
	local signature = `{flags.Rays}{flags.Hits}{flags.Rests}{flags.MaxSamples}`
	if signature ~= lastProbeFlags then
		lastProbeFlags = signature
		api._internal.broadcast("SetDebug", flags)
	end
end

-- Gizmos --

--[[
	Draws each emitter's direction arrow, spread cone, spawn radius, id and (optionally) cull range.
--]]
local function drawEmitters()
	for _, emitter in api._internal.emitters do
		local spec = emitter:GetSpec()
		local origin = emitterOrigin(spec)
		local rotation = origin.Rotation * spec.DirectionRotation
		local direction = rotation.UpVector
		local length = 4

		Ceive.PushProperty("Color3", COLOR_EMITTER)
		Ceive.Arrow:Draw(origin.Position, origin.Position + direction * length, 0.25, 0.6, 8)

		-- Spread cone outline (skip near-hemispherical spreads, the outline degenerates).
		local cosSpread = spec.CosSpread
		if cosSpread > 0.2 and cosSpread < 0.9999 then
			local spreadRadius = length * math.sqrt(1 - cosSpread * cosSpread) / cosSpread
			local ringCenter = origin.Position + direction * length
			local ring = CFrame.lookAlong(ringCenter, direction)
			Ceive.Circle:Draw(ring, spreadRadius, 24, 360)
			for k = 0, 3 do
				local angle = k * math.pi * 0.5
				local edge = ring.Position
					+ ring.RightVector * (math.cos(angle) * spreadRadius)
					+ ring.UpVector * (math.sin(angle) * spreadRadius)
				Ceive.Ray:Draw(origin.Position, edge)
			end
		end

		if spec.SpawnRadius > 0 then
			Ceive.Sphere:Draw(CFrame.new(origin.Position), spec.SpawnRadius, 16, 360)
		end

		if state.cull:get() then
			Ceive.PushProperty("Color3", COLOR_CULL)
			Ceive.Sphere:Draw(CFrame.new(origin.Position), spec.CullDistance, 48, 360)
		end

		Ceive.PushProperty("Color3", COLOR_EMITTER)
		Ceive.Text:Draw(origin.Position + Vector3.yAxis * 1.5, `#{emitter.Id}`, 12)
	end
end

--[[
	Draws the collision rays, hit normals and resting particles published by the workers.
--]]
local function drawProbes()
	local debugTable = SharedTableRegistry:GetSharedTable(`{api._internal.config.STATS_TABLE}Debug`)
	local workerCount = #api._internal.workers

	for w = 1, workerCount do
		if state.rays:get() then
			local rays = debugTable[`Rays{w}`] :: any
			if rays then
				for k = 1, SharedTable.size(rays), 7 do
					Ceive.PushProperty("Color3", if rays[k + 6] == 1 then COLOR_RAY_HIT else COLOR_RAY_CLEAR)
					Ceive.Ray:Draw(
						Vector3.new(rays[k], rays[k + 1], rays[k + 2]),
						Vector3.new(rays[k + 3], rays[k + 4], rays[k + 5])
					)
				end
			end
		end

		if state.hits:get() then
			local hits = debugTable[`Hits{w}`] :: any
			if hits then
				Ceive.PushProperty("Color3", COLOR_NORMAL)
				for k = 1, SharedTable.size(hits), 6 do
					local p = Vector3.new(hits[k], hits[k + 1], hits[k + 2])
					Ceive.Ray:Draw(p, p + Vector3.new(hits[k + 3], hits[k + 4], hits[k + 5]))
				end
			end
		end

		if state.rests:get() then
			local rests = debugTable[`Rests{w}`] :: any
			if rests then
				Ceive.PushProperty("Color3", COLOR_REST)
				local size = Vector3.one * 0.3
				for k = 1, SharedTable.size(rests), 3 do
					Ceive.Box:Draw(CFrame.new(rests[k], rests[k + 1], rests[k + 2]), size, false)
				end
			end
		end
	end
end

-- Panel --

--[[
	Draws one 'label: value' line in the panel.

	@param label string
	@param value string
--]]
local function statRow(label: string, value: string)
	Iris.Text({ `{label}: {value}` })
end

--[[
	Iris frame callback: totals, plots, per-worker table, tuning, gizmo toggles, emitter controls.
--]]
local function panel()
	if not active then
		return
	end

	local stats = api.GetStats()
	pushHistory(aliveHistory, stats.Alive)
	pushHistory(simHistory, stats.SimMs)
	-- Fresh tables so Iris sees a changed value.
	state.aliveHistory:set(table.clone(aliveHistory))
	state.simHistory:set(table.clone(simHistory))

	Iris.Window({ "Particle3D Debug" }, { size = state.windowSize })

	Iris.SeparatorText({ "Totals" })
	statRow("Workers", tostring(stats.Workers))
	statRow("Container", api._internal.config.CONTAINER_CLASS)
	statRow("Alive / Visible", `{stats.Alive} / {stats.Visible}`)
	statRow("Raycasts / frame", tostring(stats.Casts))
	statRow("CFrame writes / frame", tostring(stats.Writes))
	statRow("Sim ms (sum of workers)", string.format("%.3f", stats.SimMs))
	statRow("Flush ms (serial)", string.format("%.3f", stats.FlushMs))

	Iris.PlotLines({ "Alive", 60 } :: { any }, { values = state.aliveHistory })
	Iris.PlotLines({ "Sim ms", 60, 0 } :: { any }, { values = state.simHistory })

	Iris.SeparatorText({ "Workers" })
	Iris.Table({ 6 })
	for _, header in { "#", "Alive", "Visible", "Rays", "Sim ms", "Flush ms" } do
		Iris.Text({ header })
		Iris.NextColumn()
	end
	local shared = SharedTableRegistry:GetSharedTable(api._internal.config.STATS_TABLE)
	for w = 1, stats.Workers do
		Iris.Text({ tostring(w) })
		Iris.NextColumn()
		Iris.Text({ tostring(shared[`Alive{w}`] or 0) })
		Iris.NextColumn()
		Iris.Text({ tostring(shared[`Visible{w}`] or 0) })
		Iris.NextColumn()
		Iris.Text({ tostring(shared[`Casts{w}`] or 0) })
		Iris.NextColumn()
		Iris.Text({ string.format("%.3f", (shared[`SimMs{w}`] or 0) :: number) })
		Iris.NextColumn()
		Iris.Text({ string.format("%.3f", (shared[`FlushMs{w}`] or 0) :: number) })
		Iris.NextColumn()
	end
	Iris.End()

	Iris.SeparatorText({ "Tuning" })
	-- Pull external changes first, including changes made while the panel was closed.
	local tuning = api.GetTuning()
	if tuning.LodScale ~= state.lastLodScale then
		state.lodScale:set(tuning.LodScale)
	end
	if tuning.MinScreenMovement ~= state.lastMinPixels then
		state.minPixels:set(tuning.MinScreenMovement)
	end
	Iris.SliderNum({ "LOD scale (x)", 0.25, 0.25, 20 } :: { any }, { number = state.lodScale })
	Iris.SliderNum({ "Min screen move (px)", 0.1, 0, 16 } :: { any }, { number = state.minPixels })
	state.lastLodScale = state.lodScale:get()
	state.lastMinPixels = state.minPixels:get()
	if tuning.LodScale ~= state.lastLodScale or tuning.MinScreenMovement ~= state.lastMinPixels then
		api.SetTuning({ LodScale = state.lastLodScale, MinScreenMovement = state.lastMinPixels })
	end

	Iris.SeparatorText({ "Gizmos" })
	Iris.Checkbox({ "Emitters" }, { isChecked = state.emitters })
	Iris.Checkbox({ "Cull distance" }, { isChecked = state.cull })
	Iris.Checkbox({ "Collision rays" }, { isChecked = state.rays })
	Iris.Checkbox({ "Hit normals" }, { isChecked = state.hits })
	Iris.Checkbox({ "Resting particles" }, { isChecked = state.rests })
	Iris.SliderNum({ "Max samples / worker", 16, 16, 4096 } :: { any }, { number = state.maxSamples })
	syncProbeFlags()

	Iris.SeparatorText({ "Emitters" })
	for id, emitter in api._internal.emitters do
		Iris.PushId(`Emitter{id}`)
		local spec = emitter:GetSpec()
		local entry = emitterStates[id]
		if not entry then
			entry = {
				enabled = Iris.State(spec.Enabled),
				rate = Iris.State(spec.Rate),
				burst = Iris.State(64),
			}
			emitterStates[id] = entry
		end

		if spec.Enabled ~= entry.lastEnabled then
			entry.enabled:set(spec.Enabled)
		end
		if spec.Rate ~= entry.lastRate then
			entry.rate:set(spec.Rate)
		end
		Iris.Tree({ `Emitter #{id}` })
		Iris.Checkbox({ "Enabled" }, { isChecked = entry.enabled })
		Iris.SliderNum({ "Rate", 1, 0, 2000 } :: { any }, { number = entry.rate })
		Iris.SliderNum({ "Burst size", 1, 1, 4096 } :: { any }, { number = entry.burst })
		if Iris.Button({ "Emit burst" }).clicked() then
			emitter:Emit(entry.burst:get())
		end
		Iris.Text({ `Max {spec.MaxParticles} · Cull {spec.CullDistance} · Moving parts {spec.CollideWithMovingParts}` })
		Iris.End()
		Iris.PopId()

		entry.lastEnabled = entry.enabled:get()
		entry.lastRate = entry.rate:get()
		if entry.lastEnabled ~= spec.Enabled or entry.lastRate ~= spec.Rate then
			emitter:Update({ Enabled = entry.lastEnabled, Rate = entry.lastRate })
		end
	end
	for id in emitterStates do
		if not api._internal.emitters[id] then
			emitterStates[id] = nil
		end
	end

	Iris.End()
end

--[[
	One-time setup: Iris states, Iris and ImGizmo init, gizmo render hook.
--]]
local function init()
	initialized = true

	state.emitters = Iris.State(true)
	state.cull = Iris.State(false)
	state.rays = Iris.State(false)
	state.hits = Iris.State(false)
	state.rests = Iris.State(false)
	state.maxSamples = Iris.State(512)
	state.lodScale = Iris.State(api.GetTuning().LodScale)
	state.minPixels = Iris.State(api.GetTuning().MinScreenMovement)
	state.windowSize = Iris.State(Vector2.new(420, 560))
	state.aliveHistory = Iris.State(aliveHistory)
	state.simHistory = Iris.State(simHistory)

	-- Iris/ImGizmo are shared from ReplicatedStorage; tolerate another script having initialised them.
	Iris.Init(nil, nil, true)
	Iris:Connect(panel)

	if not Ceive.__particle3dInit then
		Ceive.__particle3dInit = true
		Ceive.Init()
	end
	RunService.RenderStepped:Connect(function()
		if not active then
			return
		end
		local profiler = api._internal.profiler
		profiler.Begin("Particle3D.DebugDraw")
		if state.emitters:get() then
			drawEmitters()
		end
		drawProbes()
		profiler.End()
	end)
end

--[[
	Shows the panel and gizmos, initializing on first use.

	@param particle3D any
	@param packages Packages?
--]]
function Debug.Enable(particle3D: any, packages: Packages?)
	api = particle3D
	if not initialized then
		loadPackages(packages)
		init()
	end
	if not active then
		gizmosWereEnabled = Ceive.Enabled ~= false
		Ceive.SetEnabled(true)
	end
	active = true
	lastProbeFlags = ""
end

--[[
	Hides the panel and gizmos and turns worker capture off. Iris itself is left running, and ImGizmo
	is only switched off when Enable switched it on.
--]]
function Debug.Disable()
	if not (initialized and active) then
		return
	end
	active = false
	if not gizmosWereEnabled then
		Ceive.SetEnabled(false)
	end
	lastProbeFlags = ""
	api._internal.broadcast("SetDebug", {})
end

return Debug
