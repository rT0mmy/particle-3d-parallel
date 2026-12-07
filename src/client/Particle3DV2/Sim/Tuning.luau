--!strict

return {
	-- Multiplies LOD_FULL_RATE / LOD_HALF_RATE (higher = more particles on reduced update rates)
	LodScale = 1.0,
	-- Skip a CFrame write while the particle has moved less than this many pixels on screen since its last write.
	-- Around 1 px is invisible; larger values save writes but make slow particles visibly step.
	MinScreenMovement = 1.0,
}
