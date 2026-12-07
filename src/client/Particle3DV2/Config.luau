--!strict

return table.freeze({

	-- PARALLEL --

	-- Size of the global worker pool
	WORKER_COUNT = 16,

	-- An emitter is split across ceil(MaxParticles / PARTICLES_PER_WORKER) workers (at most
	-- WORKER_COUNT), picked least-loaded first. Small emitters stay on few workers, so they don't
	-- pay per-store overhead and wake-ups on every worker.
	PARTICLES_PER_WORKER = 256,

	-- CONTAINER --
	CONTAINER_CLASS = "WorldModel" :: "Folder" | "WorldModel",

	-- POOLING --

	-- Max part clones / destroys per frame across ALL workers and emitters (split evenly between
	-- workers). Bounds the hitch of a cold burst; use Prewarm on emitters that must burst instantly.
	GROW_PER_FRAME = 1024,
	TRIM_PER_FRAME = 128,
	-- Per-worker floor of the clone budget, so a single-worker emitter still fills quickly
	GROW_MIN_PER_WORKER = 128,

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

	-- Off-screen particles run dynamic collision checks every N frames (power of 2: used as a bitmask)
	HIDDEN_CHECK_INTERVAL = 4,

	-- Off-screen particles re-test visibility every N frames (power of 2: used as a bitmask)
	HIDDEN_VISIBILITY_INTERVAL = 2,

	-- Off-screen particles so far away that no camera rotation can reveal them (beyond the cull
	-- distance of every frustum direction, plus FAR_MARGIN studs of slack for motion) re-test every
	-- FAR_VISIBILITY_INTERVAL frames instead (power of 2)
	FAR_VISIBILITY_INTERVAL = 8,
	FAR_MARGIN = 64,

	-- Emitter-level culling: once every particle of a store is off screen, a census frame boxes them
	-- all; while that box (grown by how far particles can travel) stays out of view, frames skip the
	-- per-particle pass, for at most EMITTER_CULL_MAX_TIME seconds of emitter time per census.
	EMITTER_CULL_MAX_TIME = 0.25,
	EMITTER_CULL_MIN_PARTICLES = 16,
	-- Frames to wait before another census when a fresh box turned out to be in view
	EMITTER_CULL_BACKOFF = 15,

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
