--!strict
--!native

-- One simulation worker (Actor). Owns 1/WORKER_COUNT of every emitter's particles.
-- Frame: PreRender in parallel (emit, closed-form motion, collision, culling) → synchronize →
-- one BulkMoveTo for every CFrame this worker changed.

const RunService = game:GetService("RunService")
const SharedTableRegistry = game:GetService("SharedTableRegistry")

const actor = script:GetActor() :: Actor
const stats = SharedTableRegistry:GetSharedTable("Particle3DV3Stats")

const PARK_POSITION = Vector3.new(0, 1e5, 0)
const PARK = CFrame.new(PARK_POSITION)
const FRUSTUM_MARGIN = 1.1 -- widens the frustum to hide the one-frame camera lag
-- A bounce off a floor-like surface comes to rest when both outgoing speeds are below these.
const REST_NORMAL_SPEED = 3
const REST_TANGENT_SPEED = 6

type Emitter = {
	spec: { [string]: any },
	folder: Folder,
	rotation: CFrame, -- template rotation
	radius: number,
	offset: number, -- distance kept from a surface after a hit
	pending: number,
	rateAcc: number,
	free: { BasePart },
	n: number,
	part: { BasePart },
	born: { number },
	life: { number },
	p0: { Vector3 }, -- motion segment start position / velocity / time
	v0: { Vector3 },
	t0: { number },
	last: { Vector3 }, -- position last frame (start of the swept ray), or the rest position
	resting: { boolean },
	shown: { boolean }, -- part is at a real position, not parked
}

local index, workerCount = 1, 1
local world: WorldModel = nil :: any
const emitters: { [number]: Emitter } = {}
const doomed: { Folder } = {} -- destroyed in the serial phase, after this frame's BulkMoveTo
const rng = Random.new()
const parts: { BasePart } = {}
const cframes: { CFrame } = {}
local T = 0
local lastFlushMs = 0

const params = RaycastParams.new()
params.FilterType = Enum.RaycastFilterType.Exclude
params.RespectCanCollide = true
params.IgnoreWater = true

-- Messages (serial) --

actor:BindToMessage("Init", function(i: number, count: number, root: WorldModel)
	index, workerCount, world = i, count, root
end)

actor:BindToMessage("Register", function(id: number, spec: { [string]: any })
	local template: BasePart = spec.Template
	local cap = math.ceil(spec.MaxParticles / workerCount)
	-- shortcut: the whole pool is cloned up front and kept until Destroy; grow on demand if creation hitches or idle pools cost too much.
	local folder = Instance.new("Folder")
	folder.Name = `Emitter{id}`
	local free = table.create(cap)
	for k = 1, cap do
		local p = template:Clone()
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.CastShadow = false
		p.CFrame = template.CFrame.Rotation + PARK_POSITION
		p.Parent = folder
		free[k] = p
	end
	folder.Parent = world

	local size = template.Size
	emitters[id] = {
		spec = spec,
		folder = folder,
		rotation = template.CFrame.Rotation,
		radius = size.Magnitude / 2,
		offset = math.min(size.X, size.Y, size.Z) / 2,
		pending = 0,
		rateAcc = 0,
		free = free,
		n = 0,
		part = {},
		born = {},
		life = {},
		p0 = {},
		v0 = {},
		t0 = {},
		last = {},
		resting = {},
		shown = {},
	}
end)

actor:BindToMessage("Update", function(id: number, spec: { [string]: any })
	local e = emitters[id]
	if e then
		e.spec = spec
	end
end)

actor:BindToMessage("Unregister", function(id: number)
	local e = emitters[id]
	if e then
		emitters[id] = nil
		table.insert(doomed, e.folder)
	end
end)

actor:BindToMessage("Emit", function(id: number, count: number)
	local e = emitters[id]
	if e then
		e.pending += count
	end
end)

actor:BindToMessage("SetIgnore", function(list: { Instance })
	params.FilterDescendantsInstances = list
end)

-- Simulation (parallel) --

local function spawn(e: Emitter, count: number, window: number)
	local spec = e.spec
	local origin: CFrame = spec.Origin
	local basis = origin.Rotation * spec.Basis
	local position = origin.Position
	for _ = 1, math.min(count, #e.free) do
		local n = e.n + 1
		e.n = n
		e.part[n] = table.remove(e.free) :: BasePart

		-- Uniform direction inside the cone around basis.LookVector (-Z).
		local cosTheta = 1 - rng:NextNumber() * (1 - spec.CosSpread)
		local sinTheta = math.sqrt(1 - cosTheta * cosTheta)
		local phi = rng:NextNumber(0, 2 * math.pi)
		local direction =
			basis:VectorToWorldSpace(Vector3.new(sinTheta * math.cos(phi), sinTheta * math.sin(phi), -cosTheta))

		-- Rate spawns are spread over the past frame so they don't come out in bands.
		local birth = T - rng:NextNumber() * window
		e.born[n] = birth
		e.life[n] = rng:NextNumber(spec.LifeMin, spec.LifeMax)
		e.p0[n] = position
		e.v0[n] = direction * rng:NextNumber(spec.SpeedMin, spec.SpeedMax) + spec.InitialVelocity
		e.t0[n] = birth
		e.last[n] = position
		e.resting[n] = false
		e.shown[n] = false
	end
end

local function kill(e: Emitter, i: number)
	local n = e.n
	table.insert(e.free, e.part[i])
	e.part[i], e.born[i], e.life[i] = e.part[n], e.born[n], e.life[n]
	e.p0[i], e.v0[i], e.t0[i] = e.p0[n], e.v0[n], e.t0[n]
	e.last[i], e.resting[i], e.shown[i] = e.last[n], e.resting[n], e.shown[n]
	e.n = n - 1
end

RunService.PreRender:ConnectParallel(function(dt: number)
	if next(emitters) == nil and #doomed == 0 then
		return
	end
	local simStart = os.clock()
	T += dt
	table.clear(parts)
	table.clear(cframes)

	local camera = workspace.CurrentCamera
	local view = camera.CFrame
	local camPos, look, right, up = view.Position, view.LookVector, view.RightVector, view.UpVector
	local viewport = camera.ViewportSize
	local tanV = math.tan(math.rad(camera.FieldOfView) / 2) * FRUSTUM_MARGIN
	local tanH = tanV * viewport.X / math.max(viewport.Y, 1)
	local secV, secH = math.sqrt(1 + tanV * tanV), math.sqrt(1 + tanH * tanH)

	local alive, visibleCount, casts = 0, 0, 0
	for _, e in emitters do
		local spec = e.spec
		if spec.Enabled then
			e.rateAcc += spec.Rate / workerCount * dt
			local continuous = e.rateAcc // 1
			e.rateAcc -= continuous
			spawn(e, e.pending, 0)
			spawn(e, continuous, dt)
		end
		e.pending = 0

		local part, born, life, p0, v0, t0 = e.part, e.born, e.life, e.p0, e.v0, e.t0
		local last, resting, shown = e.last, e.resting, e.shown
		local accel: Vector3 = spec.Acceleration
		local halfAccel = accel / 2
		local collide, velocityOrient = spec.CanCollide, spec.Velocity
		local restitution, friction = spec.Restitution, spec.Friction
		local radius, rotation, offset = e.radius, e.rotation, e.offset
		local cullSq = (spec.CullDistance + radius) ^ 2

		local i = 1
		while i <= e.n do
			if T - born[i] >= life[i] then
				if shown[i] then
					table.insert(parts, part[i])
					table.insert(cframes, PARK)
				end
				kill(e, i)
				continue -- slot i now holds the former last particle
			end

			-- Motion & collision --
			local wasResting = resting[i]
			local pos = last[i]
			if not wasResting then
				local t = T - t0[i]
				pos = p0[i] + v0[i] * t + halfAccel * (t * t)
				if collide then
					-- shortcut: one swept ray per moving particle per frame, hidden ones included; cast ahead in chords if rays/frame gets too high.
					casts += 1
					local hit = workspace:Raycast(last[i], pos - last[i], params)
					if hit then
						local normal = hit.Normal
						local v = v0[i] + accel * t
						local vn = v:Dot(normal)
						local tangent = (v - normal * vn) * (1 - friction)
						pos = hit.Position + normal * offset
						p0[i], t0[i] = pos, T
						v0[i] = if vn < 0 then tangent - normal * (vn * restitution) else v
						if
							vn < 0
							and normal.Y > 0.6
							and -vn * restitution < REST_NORMAL_SPEED
							and tangent.Magnitude < REST_TANGENT_SPEED
						then
							resting[i] = true
						end
					end
				end
				last[i] = pos
			end

			-- Visibility: bounding sphere against the frustum and the cull distance --
			local d = pos - camPos
			local z = d:Dot(look)
			local visible = z > -radius
				and d:Dot(d) < cullSq
				and math.abs(d:Dot(right)) < z * tanH + radius * secH
				and math.abs(d:Dot(up)) < z * tanV + radius * secV

			if visible then
				visibleCount += 1
				-- A resting particle was written when it landed and never moves again.
				if not (wasResting and shown[i]) then
					local cf = rotation + pos
					if velocityOrient then
						-- At rest, keep facing along the last bounce instead of along gravity.
						local v = if resting[i] then v0[i] else v0[i] + accel * (T - t0[i])
						if v:Dot(v) > 1e-6 then
							-- lookAlong needs an up axis that isn't parallel to v.
							cf = CFrame.lookAlong(
								pos,
								v,
								if v.X * v.X + v.Z * v.Z > 1e-4 * v.Y * v.Y then Vector3.yAxis else Vector3.zAxis
							)
						end
					end
					table.insert(parts, part[i])
					table.insert(cframes, cf)
					shown[i] = true
				end
			elseif shown[i] then
				-- Left the view: park it so a stale CFrame is never seen.
				table.insert(parts, part[i])
				table.insert(cframes, PARK)
				shown[i] = false
			end

			i += 1
		end
		alive += e.n
	end

	stats[`Alive{index}`] = alive
	stats[`Visible{index}`] = visibleCount
	stats[`Casts{index}`] = casts
	stats[`Writes{index}`] = #parts
	stats[`SimMs{index}`] = (os.clock() - simStart) * 1000
	stats[`FlushMs{index}`] = lastFlushMs

	if #parts == 0 and #doomed == 0 then
		lastFlushMs = 0
		return
	end

	task.synchronize()
	local flushStart = os.clock()
	if #parts > 0 then
		world:BulkMoveTo(parts, cframes, Enum.BulkMoveMode.FireCFrameChanged)
	end
	for _, folder in doomed do
		folder:Destroy()
	end
	table.clear(doomed)
	lastFlushMs = (os.clock() - flushStart) * 1000
end)

actor:SetAttribute("Ready", true)
