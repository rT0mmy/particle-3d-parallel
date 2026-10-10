--!strict
--!native

-- The per-frame particle loop for one emitter store. Runs in parallel.
--
-- Per particle: lifetime → collision (mode-specific) → closed-form position → frustum/distance test →
-- LOD-staggered CFrame write (visible only) → quantized over-lifetime writes (visible, on step change).
-- Hidden particles cost a visibility test (plus collision upkeep); resting static ones never write.
-- Motion is inlined here on purpose: cross-module calls can't be inlined by the compiler.

const Config = require("../Config")
const Store = require("./Store")
const View = require("./View")
const Collision = require("./Collision")
const Probe = require("./Probe")
const Tuning = require("./Tuning")
const Output = require("../Render/Output")

type Store = Store.Store
type View = View.View
type Output = Output.Output

const PARK = CFrame.new(Config.PARK_POSITION)
const LOD_FULL = Config.LOD_FULL_RATE
const LOD_HALF = Config.LOD_HALF_RATE
const HIDDEN_MASK = Config.HIDDEN_CHECK_INTERVAL - 1
const ORIENT_VELOCITY = 2
const ORIENT_SPIN = 3
const Z_AXIS = Vector3.zAxis

const Step = {
	visible = 0, -- particles drawn this frame, reset by the worker
}

--[[
	CFrame at position facing along v, with a fallback up axis for vertical and zero velocities.

	@param position Vector3
	@param v Vector3
	@return CFrame
--]]
local function lookAlong(position: Vector3, v: Vector3): CFrame
	local horizontal = v.X * v.X + v.Z * v.Z
	if horizontal > 1e-4 * v.Y * v.Y then
		return CFrame.lookAlong(position, v)
	elseif v.Y ~= 0 then
		return CFrame.lookAlong(position, v, Z_AXIS)
	end
	return CFrame.new(position)
end

--[[
	Refreshes the store's origin from its Adornee (BasePart CFrame or Attachment WorldCFrame).

	@param s Store
--]]
local function updateOrigin(s: Store)
	local spec = s.spec
	local adornee = spec.Adornee
	if adornee and adornee.Parent then
		s.origin = if spec.AdorneeIsAttachment
			then (adornee :: Attachment).WorldCFrame
			else (adornee :: BasePart).CFrame
	end
end

--[[
	Spawns this frame's bursts and rate emission. Nothing is spawned while disabled or (with
	SkipWhenFar) while the origin is beyond CullDistance; pool shortfalls are deferred.

	@param s Store
	@param view View
	@param dt number
	@param T number
	@param rng Random
--]]
local function emit(s: Store, view: View, dt: number, T: number, rng: Random)
	local spec = s.spec

	local burst = s.pending
	s.pending = 0

	-- Disabled emitters emit nothing; bursts already in flight (or deferred) are dropped.
	if not spec.Enabled then
		return
	end

	local continuous = 0
	if s.ratePerWorker > 0 then
		local acc = s.rateAcc + s.ratePerWorker * dt
		continuous = acc // 1
		s.rateAcc = acc - continuous
	end

	if burst + continuous <= 0 then
		return
	end

	updateOrigin(s)

	if spec.SkipWhenFar then
		local o = s.origin.Position
		local dx, dy, dz = o.X - view.cx, o.Y - view.cy, o.Z - view.cz
		local cull = spec.CullDistance
		if dx * dx + dy * dy + dz * dz > cull * cull then
			return
		end
	end

	local missing = Store.spawn(s, burst, T, 0, rng)
	missing += Store.spawn(s, continuous, T, dt * spec.TimeScale, rng)

	-- Out of pooled parts: carry the spawns over and ask the serial phase to clone more.
	if missing > 0 then
		local room = s.cap - s.total
		if room > 0 then
			local carry = math.min(missing, room)
			s.pending += carry
			s.growWanted = math.max(s.growWanted, carry)
		end
	end
end

--[[
	Simulates one store for one frame (parallel): emission, lifetime, collision, culling, LOD and
	batched writes into out.

	@param s Store
	@param view View
	@param out Output
	@param dt number
	@param frame number
	@param rng Random
--]]
function Step.run(s: Store, view: View, out: Output, dt: number, frame: number, rng: Random)
	local spec = s.spec
	local T = s.clock + dt * spec.TimeScale
	s.clock = T

	emit(s, view, dt, T, rng)

	local n = s.n
	if n == 0 then
		return
	end

	-- Hoisted columns --
	local part, born, life = s.part, s.born, s.life
	local p0, v0, t0 = s.p0, s.v0, s.t0
	local rot, spinAxis, spinRate = s.rot, s.spinAxis, s.spinRate
	local resting, restPos, restInst, restLocal = s.resting, s.restPos, s.restInst, s.restLocal
	local shown, lut = s.shown, s.lut

	-- Hoisted constants --
	local drag, halfAccel, accel, terminal = s.drag, s.halfAccel, s.accel, s.terminal
	local collide, dynamic = s.collide, s.dynamic
	local orientation = spec.Orientation
	local radius = spec.Radius
	local cull = spec.CullDistance + radius

	local cx, cy, cz = view.cx, view.cy, view.cz
	local lx, ly, lz = view.lx, view.ly, view.lz
	local rx, ry, rz = view.rx, view.ry, view.rz
	local ux, uy, uz = view.ux, view.uy, view.uz
	local tanV, tanH = view.tanV, view.tanH
	local padH, padV = radius * view.secH, radius * view.secV
	local lodScale = radius / tanV

	local sizeLUT, colorLUT, transparencyLUT = spec.SizeLUT, spec.ColorLUT, spec.TransparencyLUT
	local hasLUT = sizeLUT ~= nil or colorLUT ~= nil or transparencyLUT ~= nil
	local lutSteps = spec.LUTSize - 1

	local probeRests = Probe.enabled and Probe.captureRests

	local lodFull, lodHalf = LOD_FULL * Tuning.LodScale, LOD_HALF * Tuning.LodScale
	local minPixels = Tuning.MinScreenMovement
	local minPixelsSq = minPixels * minPixels
	local pixelScale = view.pixelScale
	local written = s.written

	local outParts, outCFrames, outN = out.parts, out.cframes, out.n
	local sizeParts, sizeValues, sizeN = out.sizeParts, out.sizeValues, out.sizeN
	local colorParts, colorValues, colorN = out.colorParts, out.colorValues, out.colorN
	local transparencyParts, transparencyValues, transparencyN =
		out.transparencyParts, out.transparencyValues, out.transparencyN
	local visibleCount = 0

	local i = 1
	while i <= n do
		local age = T - born[i]
		local lifespan = life[i]

		-- Lifetime --
		if age >= lifespan then
			if shown[i] then
				outN += 1
				outParts[outN] = part[i]
				outCFrames[outN] = PARK
			end
			Store.kill(s, i)
			n -= 1
			continue -- slot i now holds the former last particle
		end

		-- Motion & collision --
		local pos: Vector3
		local moved = true
		local follow: CFrame? = nil

		if resting[i] then
			moved = false
			pos = restPos[i]
			if dynamic then
				local entry = restInst[i]
				if entry then
					local support = entry :: BasePart
					if support.Parent == nil then
						Collision.release(s, i, T)
						moved = true
					else
						local cf = support.CFrame * restLocal[i]
						follow = cf
						local p = cf.Position
						if p ~= pos then
							restPos[i] = p
							pos = p
							moved = true
						end
					end
				end
			end
			if probeRests then
				Probe.rest(pos)
			end
		else
			if collide then
				if dynamic then
					if shown[i] or bit32.band(frame + i, HIDDEN_MASK) == 0 then
						Collision.dynamic(s, i, T)
					end
				else
					Collision.static(s, i, T)
				end
			end

			if resting[i] then
				pos = restPos[i]
			else
				local dtp = T - t0[i]
				if drag > 0 then
					pos = p0[i] + terminal * dtp + (v0[i] - terminal) * ((1 - math.exp(-drag * dtp)) / drag)
				else
					pos = p0[i] + v0[i] * dtp + halfAccel * (dtp * dtp)
				end
			end
		end

		-- Visibility (camera space, padded by the bounding radius) --
		local dx, dy, dz = pos.X - cx, pos.Y - cy, pos.Z - cz
		local z = dx * lx + dy * ly + dz * lz
		local visible = false
		local due = true

		if z > -radius and z < cull then
			local x = dx * rx + dy * ry + dz * rz
			local limitX = z * tanH + padH
			if x < limitX and x > -limitX then
				local y = dx * ux + dy * uy + dz * uz
				local limitY = z * tanV + padV
				if y < limitY and y > -limitY then
					visible = true
					-- Small on screen → write every 2nd/4th frame, staggered by slot.
					if z > 0 then
						local projected = lodScale / z
						if projected < lodFull then
							due = bit32.band(frame + i, if projected < lodHalf then 3 else 1) == 0
						end
					end
				end
			end
		end

		-- Writes --
		if visible then
			visibleCount += 1
			local wasShown = shown[i]

			-- Sub-pixel movement since the last write: skip (movement accumulates until it shows).
			if due and moved and wasShown and minPixels > 0 then
				local delta = pos - written[i]
				local scale = pixelScale / math.max(z, 0.1)
				if delta:Dot(delta) * scale * scale < minPixelsSq then
					moved = false
				end
			end

			if not wasShown or (due and moved) then
				local cf: CFrame
				if follow then
					cf = follow
				elseif resting[i] then
					cf = rot[i] + pos
				elseif orientation == ORIENT_VELOCITY then
					local dtp = T - t0[i]
					local v = if drag > 0
						then terminal + (v0[i] - terminal) * math.exp(-drag * dtp)
						else v0[i] + accel * dtp
					cf = lookAlong(pos, v)
				elseif orientation == ORIENT_SPIN then
					cf = CFrame.fromAxisAngle(spinAxis[i], spinRate[i] * age) + pos
				else
					cf = rot[i] + pos
				end

				outN += 1
				outParts[outN] = part[i]
				outCFrames[outN] = cf
				written[i] = pos
				shown[i] = true
			end

			if hasLUT and (due or not wasShown) then
				local step = math.floor(age / lifespan * lutSteps + 0.5) + 1
				if step ~= lut[i] then
					lut[i] = step
					local p = part[i]
					if sizeLUT then
						sizeN += 1
						sizeParts[sizeN] = p
						sizeValues[sizeN] = sizeLUT[step]
					end
					if colorLUT then
						colorN += 1
						colorParts[colorN] = p
						colorValues[colorN] = colorLUT[step]
					end
					if transparencyLUT then
						transparencyN += 1
						transparencyParts[transparencyN] = p
						transparencyValues[transparencyN] = transparencyLUT[step]
					end
				end
			end
		elseif shown[i] then
			-- Left the view: park it so a stale CFrame can never be seen.
			outN += 1
			outParts[outN] = part[i]
			outCFrames[outN] = PARK
			shown[i] = false
		end

		i += 1
	end

	out.n = outN
	out.sizeN = sizeN
	out.colorN = colorN
	out.transparencyN = transparencyN
	Step.visible += visibleCount
end

return Step
