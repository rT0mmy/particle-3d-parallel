--!strict

-- Global tuning. Per-emitter behaviour lives in emitter/particle props (see Types.luau).

return table.freeze({

	-- PARALLEL --

	-- Size of the global worker pool. Every emitter's particles are spread across all workers.
	WORKER_COUNT = 16,

	-- CONTAINER --

	-- "Folder": all particle parts live in one Folder; writes go through workspace:BulkMoveTo.
	-- "WorldModel": each worker gets its own WorldModel and writes through WorldModel:BulkMoveTo,
	-- keeping particle parts out of the Workspace world. Measured (2026-10-10, ~14k particles):
	-- ~3.8x cheaper main-thread flush per write and ~1.7x cheaper raycasts than "Folder".
	CONTAINER_CLASS = "WorldModel" :: "Folder" | "WorldModel",
	-- POOLING --

	-- Max part clones (or trims) a single worker performs per frame; growth/trimming is amortized.
	GROW_PER_FRAME = 256,

	-- Pools grow on demand. Once a store has had no live particles for POOL_TRIM_DELAY seconds, its
	-- free parts are destroyed down to POOL_IDLE_RESERVE (per emitter, per worker), so idle emitters
	-- don't leave thousands of parked parts for the engine to carry. Prewarm = true keeps the full pool.
	POOL_TRIM_DELAY = 10,
	POOL_IDLE_RESERVE = 32,

	-- Where dead and hidden particles are parked. Far outside any render distance.
	PARK_POSITION = Vector3.new(0, 1e5, 0),

	-- CULLING / LOD --

	-- Frustum tangents are widened by this factor to hide the one-frame camera lag.
	FRUSTUM_MARGIN = 1.1,

	-- Projected particle radius (fraction of half the screen height).
	-- Above LOD_FULL_RATE: CFrame written every frame; above LOD_HALF_RATE: every 2nd; else every 4th.
	LOD_FULL_RATE = 0.004,
	LOD_HALF_RATE = 0.0015,

	-- Off-screen particles run dynamic collision checks every N frames (power of two).
	HIDDEN_CHECK_INTERVAL = 4,

	-- Off-screen particles re-test visibility (and advance motion/collision) every N frames (power of
	-- two, <= HIDDEN_CHECK_INTERVAL), staggered by slot. Particles spawned this frame are always tested.
	-- Higher is cheaper but lets particles entering the view appear up to N - 1 frames late.
	HIDDEN_VISIBILITY_INTERVAL = 2,

	-- COLLISION --

	-- Static mode casts the trajectory ahead in straight chords. A chord's duration is chosen so
	-- the parabola never deviates from it by more than this many studs.
	CHORD_TOLERANCE = 0.2,
	CHORD_MIN_TIME = 1 / 60,
	CHORD_MAX_TIME = 0.5,

	-- Per particle per frame caps, keeps a pathological frame bounded.
	MAX_CASTS_PER_FRAME = 4,
	MAX_BOUNCES_PER_FRAME = 4,

	-- A bounce comes to rest when the outgoing normal speed and tangential speed are below these
	-- and the surface is floor-like (normal.Y above REST_MIN_NORMAL_Y).
	REST_NORMAL_SPEED = 3,
	REST_TANGENT_SPEED = 6,
	REST_MIN_NORMAL_Y = 0.6,

	-- OVER-LIFETIME --

	-- Sequences are baked into lookup tables of this many steps. A property is only written when a
	-- particle crosses into a new step, so this is also the max writes per property per lifetime.
	OVERLIFE_RESOLUTION = 32,

	-- PROFILING --

	-- Microprofiler labels are always emitted per stage (Particle3D.*). This adds per-particle labels
	-- around collision and every raycast: precise attribution, but the labels' own overhead inflates
	-- the simulate time, so leave it off except while investigating collision cost.
	PROFILE_DETAIL = false,

	-- STATS --

	STATS_TABLE = "Particle3DV2Stats",
})
