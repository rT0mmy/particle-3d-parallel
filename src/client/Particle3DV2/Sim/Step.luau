--!strict
--!native

-- The per-frame particle loop for one emitter store. Runs in parallel.
--
-- Per particle: lifetime → collision (mode-specific) → closed-form position → frustum/distance test →
-- LOD-staggered CFrame write (visible only) → quantized over-lifetime writes (visible, on step change).
-- Hidden particles re-test every HIDDEN_VISIBILITY_INTERVAL frames; resting static ones never write.
-- Emission runs after the death sweep, so a dying shown part is handed straight to a new particle
-- instead of being parked and moved again next frame. A part that leaves the view is only parked
-- if where it was last written could be seen; otherwise it stays put (no write) until it returns.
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
const VISIBILITY_MASK = Config.HIDDEN_VISIBILITY_INTERVAL - 1
const HIDDEN, SHOWN, OUT, STALE = Store.HIDDEN, Store.SHOWN, Store.OUT, Store.STALE
const ORIENT_VELOCITY = 2
const ORIENT_SPIN = 3
const Z_AXIS = Vector3.zAxis
const ZERO = Vector3.zero
const PROFILE_DETAIL = Config.PROFILE_DETAIL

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
	Simulates one store for one frame (parallel): death sweep, emission, collision, culling, LOD
	and batched writes into out.

	@param s Store
	@param view View
	@param out Output
	@param dt number
	@param frame number
	@param rng Random
--]]
function Step.run(s: Store, view: View, out: Output, dt: number, frame: number, rng: Random)
	local spec = s.spec
	local frameDt = dt * spec.TimeScale
	local T = s.clock + frameDt
	s.clock = T

	-- Hoisted columns --
	local part, born, life = s.part, s.born, s.life
	local p0, v0, t0 = s.p0, s.v0, s.t0
	local rot, spinAxis, spinRate = s.rot, s.spinAxis, s.spinRate
	local resting, restPos, restInst, restLocal = s.resting, s.restPos, s.restInst, s.restLocal
	local shown, lut, lutRate = s.shown, s.lut, s.lutRate

	-- Hoisted constants --
	local drag, invDrag, halfAccel, accel, terminal = s.drag, s.invDrag, s.halfAccel, s.accel, s.terminal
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
	local hasLUT = s.hasLUT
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

	-- Pass 1 sweeps the live particles; pass 2 spawns, then runs the same loop over the new tail.
	local i, n = 1, s.n
	debug.profilebegin("Particle3D.Particles")
	for pass = 1, 2 do
		if pass == 2 then
			debug.profileend()
			debug.profilebegin("Particle3D.Emit")
			emit(s, view, dt, T, rng)
			debug.profileend()
			debug.profilebegin("Particle3D.Spawned")
			n = s.n
		end

		while i <= n do
			local age = T - born[i]
			local lifespan = life[i]

			-- Lifetime (a shown part goes to the stale stack: reused by emit or parked below) --
			if age >= lifespan then
				Store.kill(s, i)
				n -= 1
				continue -- slot i now holds the former last particle
			end

			local state = shown[i]
			local pos: Vector3 = ZERO
			local moved = true
			local follow: CFrame? = nil
			local dtp, decay = 0, 1
			local visible = false
			local due = true
			local stride = 1 -- LUT step granularity, coarser when small on screen
			local z = 0

			-- Hidden particles are re-tested every few frames (staggered by slot); new ones always.
			if
				state == SHOWN
				or state == STALE
				or age <= frameDt
				or bit32.band(frame + i, VISIBILITY_MASK) == 0
			then
				-- Motion & collision --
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
						if PROFILE_DETAIL then
							debug.profilebegin("Particle3D.Collision")
						end
						if dynamic then
							if state == SHOWN or bit32.band(frame + i, HIDDEN_MASK) == 0 then
								Collision.dynamic(s, i, T)
							end
						else
							Collision.static(s, i, T)
						end
						if PROFILE_DETAIL then
							debug.profileend()
						end
					end

					if resting[i] then
						pos = restPos[i]
					else
						dtp = T - t0[i]
						if drag > 0 then
							decay = math.exp(-drag * dtp)
							pos = p0[i] + terminal * dtp + (v0[i] - terminal) * ((1 - decay) * invDrag)
						else
							pos = p0[i] + v0[i] * dtp + halfAccel * (dtp * dtp)
						end
					end
				end

				-- Visibility (camera space, padded by the bounding radius) --
				local dx, dy, dz = pos.X - cx, pos.Y - cy, pos.Z - cz
				z = dx * lx + dy * ly + dz * lz

				if z > -radius and z < cull then
					local x = dx * rx + dy * ry + dz * rz
					local limitX = z * tanH + padH
					if x < limitX and x > -limitX then
						local y = dx * ux + dy * uy + dz * uz
						local limitY = z * tanV + padV
						if y < limitY and y > -limitY then
							visible = true
							-- Small on screen → write every 2nd/4th frame (staggered by slot), coarser LUT.
							if z > 0 then
								local projected = lodScale / z
								if projected < lodFull then
									if projected < lodHalf then
										due = bit32.band(frame + i, 3) == 0
										stride = 4
									else
										due = bit32.band(frame + i, 1) == 0
										stride = 2
									end
								end
							end
						end
					end
				end
			end

			-- Writes --
			if visible then
				visibleCount += 1

				-- Sub-pixel movement since the last write: skip (movement accumulates until it shows).
				if due and moved and state == SHOWN and minPixels > 0 then
					local delta = pos - written[i]
					local scale = pixelScale / math.max(z, 0.1)
					if delta:Dot(delta) * scale * scale < minPixelsSq then
						moved = false
					end
				end

				-- Anything but SHOWN holds a parked, frozen or stale CFrame: always write.
				if state ~= SHOWN or (due and moved) then
					local cf: CFrame
					if follow then
						cf = follow
					elseif resting[i] then
						cf = rot[i] + pos
					elseif orientation == ORIENT_VELOCITY then
						-- dtp/decay come from this frame's position (0/1 right after a release).
						local v = if drag > 0 then terminal + (v0[i] - terminal) * decay else v0[i] + accel * dtp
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
					shown[i] = SHOWN
				end

				if hasLUT and (due or state ~= SHOWN) then
					local raw = age * lutRate[i]
					local step = if stride == 1
						then math.floor(raw + 0.5) + 1
						else math.min(math.floor(raw / stride + 0.5) * stride, lutSteps) + 1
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
			elseif state ~= HIDDEN then
				-- Not in view. A stale part must be parked; a shown or frozen one may stay where it
				-- was last written as long as that spot is off screen (at any distance: the engine
				-- would still draw it beyond CullDistance).
				local park = state == STALE
				if not park then
					local w = written[i]
					local dx, dy, dz = w.X - cx, w.Y - cy, w.Z - cz
					local wz = dx * lx + dy * ly + dz * lz
					if wz > -radius then
						local x = dx * rx + dy * ry + dz * rz
						local limitX = wz * tanH + padH
						if x < limitX and x > -limitX then
							local y = dx * ux + dy * uy + dz * uz
							local limitY = wz * tanV + padV
							park = y < limitY and y > -limitY
						end
					end
				end

				if park then
					outN += 1
					outParts[outN] = part[i]
					outCFrames[outN] = PARK
					shown[i] = HIDDEN
				elseif state == SHOWN then
					shown[i] = OUT
				end
			end

			i += 1
		end
	end
	debug.profileend()

	-- Parts of particles that died while shown and were not reused this frame: park them.
	local staleN = s.staleN
	if staleN > 0 then
		debug.profilebegin("Particle3D.ParkStale")
		local stale, free, freeN = s.stale, s.free, s.freeN
		for k = 1, staleN do
			local p = stale[k]
			outN += 1
			outParts[outN] = p
			outCFrames[outN] = PARK
			freeN += 1
			free[freeN] = p
			stale[k] = nil
		end
		s.freeN = freeN
		s.staleN = 0
		debug.profileend()
	end

	out.n = outN
	out.sizeN = sizeN
	out.colorN = colorN
	out.transparencyN = transparencyN
	Step.visible += visibleCount
end

return Step
