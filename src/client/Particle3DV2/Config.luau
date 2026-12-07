--!strict

return table.freeze({

	-- PARALLEL --

	-- Size of the global worker pool
	WORKER_COUNT = 16,

	-- CONTAINER --
	CONTAINER_CLASS = "WorldModel" :: "Folder" | "WorldModel",

	-- POOLING --

	-- Max part clones a single worker performs per frame
	GROW_PER_FRAME = 256,

	-- Pools grow on demand
	POOL_TRIM_DELAY = 10,
	POOL_IDLE_RESERVE = 32,

	-- Where dead and hidden particles are parked
	PARK_POSITION = Vector3.new(0, 1e5, 0),

	-- CULLING / LOD --

	-- Frustum tangents scalar
	FRUSTUM_MARGIN = 1.1,

	-- Projected particle radius 
	-- Above LOD_FULL_RATE: CFrame written every frame; above LOD_HALF_RATE: every 2nd; else every 4th.
	LOD_FULL_RATE = 0.004,
	LOD_HALF_RATE = 0.0015,

	-- Off-screen particles run dynamic collision checks every N frames
	HIDDEN_CHECK_INTERVAL = 4,

	-- Off-screen particles re-test visibility every N frames
	HIDDEN_VISIBILITY_INTERVAL = 2,

	-- COLLISION --

	-- Static mode casts the trajectory ahead in straight chords
	CHORD_TOLERANCE = 0.2,
	CHORD_MIN_TIME = 1 / 60,
	CHORD_MAX_TIME = 0.5,

	-- Per particle per frame caps, keeps a pathological frame bounded
	MAX_CASTS_PER_FRAME = 4,
	MAX_BOUNCES_PER_FRAME = 4,

	-- A bounce comes to rest when the outgoing normal speed and tangential speed are below these
	REST_NORMAL_SPEED = 3,
	REST_TANGENT_SPEED = 6,
	REST_MIN_NORMAL_Y = 0.6,

	-- OVER-LIFETIME --

	-- Sequences are baked into lookup tables of this many steps
	OVERLIFE_RESOLUTION = 32,

	-- PROFILING --

	PROFILE_DETAIL = false,

	-- STATS --

	STATS_TABLE = "Particle3DV2Stats",
})
