--!strict
--!native

-- The per-frame particle loop for one emitter store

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
const FAR_MASK = Config.FAR_VISIBILITY_INTERVAL - 1
const FAR_MARGIN = Config.FAR_MARGIN
const CULL_MIN = Config.EMITTER_CULL_MIN_PARTICLES
const CULL_BACKOFF = Config.EMITTER_CULL_BACKOFF
const HIDDEN, SHOWN, OUT, STALE = Store.HIDDEN, Store.SHOWN, Store.OUT, Store.STALE
const ORIENT_VELOCITY = 2
const ORIENT_SPIN = 3
const Z_AXIS = Vector3.zAxis
const ZERO = Vector3.zero
const INF = math.huge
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
	Whether the sphere bounding a box (padded by pad) can intersect the view frustum, using the same
	padded-plane test as single particles.

	@param view View
	@param bmin Vector3
	@param bmax Vector3
	@param pad number
	@param cullDistance number
	@return boolean
--]]
local function boxVisible(view: View, bmin: Vector3, bmax: Vector3, pad: number, cullDistance: number): boolean
	local c = (bmin + bmax) * 0.5
	local r = (bmax - bmin).Magnitude * 0.5 + pad
	local dx, dy, dz = c.X - view.cx, c.Y - view.cy, c.Z - view.cz
	local z = dx * view.lx + dy * view.ly + dz * view.lz
	if z <= -r or z >= cullDistance + r then
		return false
	end
	local x = dx * view.rx + dy * view.ry + dz * view.rz
	local limitX = z * view.tanH + r * view.secH
	if x >= limitX or x <= -limitX then
		return false
	end
	local y = dx * view.ux + dy * view.uy + dz * view.uz
	local limitY = z * view.tanV + r * view.secV
	return y < limitY and y > -limitY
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
	local shown, lut, lutRate, skip = s.shown, s.lut, s.lutRate, s.skip
	local clearT, hitT = s.clearT, s.hitT

	-- Hoisted constants --
	local drag, invDrag, halfAccel, accel, terminal = s.drag, s.invDrag, s.halfAccel, s.accel, s.terminal
	local collide, dynamic = s.collide, s.dynamic
	local chord = spec.ChordTime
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
	-- Spinning particles change every frame even in place, so they never skip on screen distance.
	local pixelSkip = minPixels > 0 and orientation ~= ORIENT_SPIN
	local pixelScale = view.pixelScale
	local written = s.written

	local outParts, outCFrames, outN = out.parts, out.cframes, out.n
	local sizeParts, sizeValues, sizeN = out.sizeParts, out.sizeValues, out.sizeN
	local colorParts, colorValues, colorN = out.colorParts, out.colorValues, out.colorN
	local transparencyParts, transparencyValues, transparencyN =
		out.transparencyParts, out.transparencyValues, out.transparencyN
	local visibleCount = 0

	-- Hidden particles beyond the cull distance in every frustum direction (plus slack) re-test rarely.
	local farDist = cull * view.secD + padH + padV + FAR_MARGIN
	local farSq = farDist * farDist

	-- Emitter-level culling. While the box from the last census, grown by the farthest any particle
	-- can have travelled since (speeds never grow: no moving parts, Restitution <= 1), is out of view,
	-- pass 1 only retires dead particles. A census evaluates every particle and rebuilds the box; it
	-- runs once nothing was drawn last frame. Culled stretches are capped so static collision can
	-- catch up within its per-frame cast budget.
	local culled, census = false, false
	if s.cullable then
		if s.boxValid then
			local elapsed = T - s.boxT
			if elapsed < s.cullMaxTime then
				local reach = s.boxSpeed * elapsed
				if drag <= 0 then
					reach += halfAccel.Magnitude * elapsed * elapsed
				end
				local cullDistance = if s.boxHasOut then INF else spec.CullDistance
				culled = not boxVisible(view, s.boxMin, s.boxMax, radius + reach, cullDistance)
				if not culled then
					s.nextCensus = frame + CULL_BACKOFF
				end
			end
			if not culled then
				s.boxValid = false
			end
		end
		census = not culled and s.lastVisible == 0 and s.n >= CULL_MIN and frame >= s.nextCensus
	end
	local track = census or culled
	local bmin, bmax = s.boxMin, s.boxMax
	if census then
		bmin, bmax = Vector3.one * INF, Vector3.one * -INF
	end
	local hasOut = if census then false else s.boxHasOut
	local vmax2, tracked = 0, 0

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

			-- Culled emitter: live particles are provably off screen, only new ones (pass 2) are run.
			if culled and pass == 1 then
				i += 1
				continue
			end

			local state = shown[i]

			-- Small on screen: off its LOD frames a shown particle keeps its last write and costs nothing.
			-- Motion is closed-form and static collision is predictive, so nothing is lost by skipping.
			if state == SHOWN then
				local mask = skip[i]
				if mask ~= 0 and bit32.band(frame + i, mask) ~= 0 then
					visibleCount += 1
					i += 1
					continue
				end
			end

			local pos: Vector3 = ZERO
			local moved = true
			local follow: CFrame? = nil
			local dtp, decay = 0, 1
			local visible = false
			local due = true
			local stride = 1 -- LUT step granularity, coarser when small on screen
			local settled = false -- came to rest this frame: the final CFrame must be written
			local isResting = false
			local z = 0

			-- Hidden particles are re-tested every few frames (staggered by slot, rarer when far); new
			-- ones and census frames always.
			if
				state == SHOWN
				or state == STALE
				or age <= frameDt
				or track
				or bit32.band(frame + i, skip[i]) == 0
			then
				-- Motion & collision --
				isResting = collide and resting[i]
				if isResting then
					moved = false
					pos = restPos[i]
					if dynamic then
						local entry = restInst[i]
						if entry then
							local support = entry :: BasePart
							if support.Parent == nil then
								Collision.release(s, i, T)
								isResting = false
								moved = true
							else
								local cf = support.CFrame * restLocal[i]
								follow = cf
								pos = cf.Position
								restPos[i] = pos
								moved = pos ~= written[i]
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
							-- Inline early-out: most frames the path is already verified past T.
							local impact = hitT[i]
							if impact <= T then
								Collision.static(s, i, T)
							elseif impact == INF then
								local clear = clearT[i]
								if clear < T + chord and clear < born[i] + lifespan then
									Collision.static(s, i, T)
								end
							end
						end
						if PROFILE_DETAIL then
							debug.profileend()
						end
						isResting = resting[i]
					end

					if isResting then
						pos = restPos[i]
						settled = true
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

				if not visible then
					skip[i] = if dx * dx + dy * dy + dz * dz > farSq then FAR_MASK else VISIBILITY_MASK
				end

				if track then
					bmin = bmin:Min(pos)
					bmax = bmax:Max(pos)
					tracked += 1
					if not isResting then
						local v = if drag > 0 then terminal + (v0[i] - terminal) * decay else v0[i] + accel * dtp
						local speedSq = v:Dot(v)
						if speedSq > vmax2 then
							vmax2 = speedSq
						end
					end
				end
			end

			-- Writes --
			if visible then
				visibleCount += 1
				-- Static resting particles never move: only LUT steps and death can change them.
				skip[i] = if isResting and not dynamic then 3 else stride - 1

				-- Sub-pixel movement since the last write: skip (movement accumulates until it shows).
				if due and moved and state == SHOWN and pixelSkip and not settled then
					local delta = pos - written[i]
					local scale = pixelScale / math.max(z, 0.1)
					if delta:Dot(delta) * scale * scale < minPixelsSq then
						moved = false
					end
				end

				-- A support can turn in place even when translation is below the pixel threshold.
				if follow and due and not moved then
					moved = follow.Rotation ~= rot[i]
				end
				-- Anything but SHOWN holds a parked, frozen or stale CFrame: always write.
				if state ~= SHOWN or (due and moved) or settled then
					local cf: CFrame
					if follow then
						cf = follow
						rot[i] = follow.Rotation
					elseif isResting then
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
					local old = lut[i]
					if step ~= old then
						lut[i] = step
						local p = part[i]
						-- Property writes are the costliest per-part operation: skip values that did not
						-- change between steps (flat sequence segments). old == 0: reused part, write all.
						if sizeLUT then
							local value = sizeLUT[step]
							if old == 0 or value ~= sizeLUT[old] then
								sizeN += 1
								sizeParts[sizeN] = p
								sizeValues[sizeN] = value
							end
						end
						if colorLUT then
							local value = colorLUT[step]
							if old == 0 or value ~= colorLUT[old] then
								colorN += 1
								colorParts[colorN] = p
								colorValues[colorN] = value
							end
						end
						if transparencyLUT then
							local value = transparencyLUT[step]
							if old == 0 or value ~= transparencyLUT[old] then
								transparencyN += 1
								transparencyParts[transparencyN] = p
								transparencyValues[transparencyN] = value
							end
						end
					end
				end
			elseif state ~= HIDDEN then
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

				-- A frozen OUT part is drawn at written[i]: the box must cover it too.
				if track and shown[i] == OUT then
					local w = written[i]
					bmin = bmin:Min(w)
					bmax = bmax:Max(w)
					hasOut = true
				end
			end

			i += 1
		end
	end
	debug.profileend()
	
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

	-- Emitter-level culling bookkeeping --
	if census then
		if visibleCount == 0 and tracked > 0 then
			local speed = math.max(math.sqrt(vmax2), s.spawnSpeed)
			if drag > 0 then
				speed = math.max(speed, terminal.Magnitude) -- drag: |v| stays below max(|v|, |terminal|)
			end
			s.boxMin, s.boxMax, s.boxT, s.boxSpeed, s.boxHasOut = bmin, bmax, T, speed, hasOut
			local cullDistance = if hasOut then INF else spec.CullDistance
			s.boxValid = not boxVisible(view, bmin, bmax, radius, cullDistance)
			if not s.boxValid then
				s.nextCensus = frame + CULL_BACKOFF
			end
		end
	elseif culled then
		if visibleCount > 0 then
			s.boxValid = false -- a new particle spawned in view
		else
			s.boxMin, s.boxMax = bmin, bmax -- new particles join the box
		end
	end
	s.lastVisible = visibleCount

	out.n = outN
	out.sizeN = sizeN
	out.colorN = colorN
	out.transparencyN = transparencyN
	Step.visible += visibleCount
end

return Step
