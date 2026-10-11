--!strict

-- Runtime-adjustable knobs (per worker VM), set via Particle3D.SetTuning. Read once per store per
-- frame, so changing them costs nothing in the per-particle loop. These are also the defaults the
-- main thread starts from (tuned in the demo arena on 2026-10-10).

return {
	-- Multiplies LOD_FULL_RATE / LOD_HALF_RATE. >1 drops more particles to 1/2 and 1/4 rate writes.
	LodScale = 0.2,
	-- Skip a CFrame write while the particle has moved less than this many pixels on screen since
	-- its last write (movement accumulates, so it can't drift). 0 disables the check.
	MinScreenMovement = 12.0,
}
