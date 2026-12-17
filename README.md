<div align="center">

# Particle3D

**Parallel 3D part particles for Roblox.**

Thousands of real `BasePart` particles with gravity, drag, bouncing and resting physics,
simulated across a pool of Actors with Parallel Luau.

</div>

---

- **Parallel**: every emitter is split across worker Actors and simulated in `ConnectParallel`.
  The main thread does one `BulkMoveTo` per worker, and only on frames with something to write.
- **Closed-form motion**: particle position is computed exactly from gravity, acceleration and linear drag,
  not stepped frame by frame, so skipped frames lose nothing.
- **Real collision**: predictive raycasting against static geometry, or swept casts that pick up
  surface velocity and let particles ride moving parts. Particles bounce, slide and come to rest.
- **Built to stay smooth**:
  - Frustum and distance culling.
  - Screen-size LOD and sub-pixel write skipping.
  - Whole off-screen emitters skipped behind a guaranteed (not estimated) bound.
  - Pooled parts with a per-frame clone budget, so a large burst doesn't hitch the frame.
- **Over-lifetime visuals**: `SizeOverLife`, `ColorOverLife`, `TransparencyOverLife`, which cost nothing when unused.
- **Debug tooling**: an Iris panel with live stats, plots and tuning, plus ImGizmo overlays for rays, hits and resting particles.

## Installation

### As a Git submodule (Rojo)

```bash
git submodule add https://github.com/rT0mmy/particle-3d-parallel.git modules/Particle3D
```

The repository's `default.project.json` exposes **only the library**, so you can point a Rojo `$path` straight at the submodule:

```json
{
  "name": "my-game",
  "tree": {
    "$className": "DataModel",
    "ReplicatedStorage": {
      "Particle3D": { "$path": "modules/Particle3D" }
    }
  }
}
```

If you clone a project that already uses it, fetch the submodule with:

```bash
git submodule update --init
```

### Manually

Copy `src/Particle3D` into your project, or build a model file and insert it into your place:

```bash
rojo build default.project.json -o Particle3D.rbxmx
```

### Where to put it

Particle3D is **client-only**. Put the module anywhere the client can require it; `ReplicatedStorage` is the usual choice. The worker scripts use `RunContext = Client`, so they run from `ReplicatedStorage` as well as from `PlayerScripts`.

## Quick start

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Particle3D = require(ReplicatedStorage.Particle3D)

local emitter = Particle3D.new(workspace.Debris, {
	-- Emitter
	Position = Vector3.new(0, 10, 0),
	Direction = Vector3.yAxis,
	SpreadAngle = 35,
	Speed = NumberRange.new(20, 40),
	Rate = 50,
	MaxParticles = 2048,
}, {
	-- Particles
	Lifespan = NumberRange.new(3, 5),
	Restitution = 0.4,
	Orientation = "Velocity",
	TransparencyOverLife = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.8, 0),
		NumberSequenceKeypoint.new(1, 1),
	}),
})

emitter:Emit(256)                       -- one-off burst
emitter:SetPosition(Vector3.new(0, 20, 0))
emitter:SetEnabled(false)               -- stop emitting; live particles finish their life
emitter:Destroy()
```

The template part is cloned once and prepared: anchored, non-collidable, non-queryable, and with shadows off unless you set `CastShadow`. Your original part is never modified.

## API

### Module

| Function | Description |
|---|---|
| `Particle3D.new(template, emitterProps?, particleProps?)` | Creates an emitter from a `BasePart` template. |
| `Particle3D.Configure({ WorkerCount })` | Sets the worker pool size. Call it **before** the first emitter is created. Default 16. |
| `Particle3D.Configure({ Profiler })` | `{ Begin = fn(label), End = fn() }` brackets the main-thread work (`SendMessages`, `NewEmitter`, `DebugDraw`) instead of `debug.profilebegin`/`profileend`. Any time. The workers run in Actors and always label with `debug.profilebegin`; their totals are in `GetStats()` (`SimMs`, `FlushMs`). |
| `Particle3D.SetCollisionIgnoreList(instances)` | Instances particles never collide with. The local character is always ignored. |
| `Particle3D.SetTuning({ LodScale?, MinScreenMovement? })` | Runtime quality knobs; see [Tuning](#tuning). |
| `Particle3D.GetTuning()` | Returns a copy of the current tuning values. |
| `Particle3D.GetStats()` | `Alive`, `Visible`, `Casts`, `Writes`, `SimMs`, `FlushMs`, `Workers`. Updated every few frames. |
| `Particle3D.EnableDebug(packages?)` | Opens the debug panel and gizmos; see [Debugging](#debugging). |
| `Particle3D.DisableDebug()` | Hides them and stops worker debug capture. |

### Emitter

| Method | Description |
|---|---|
| `emitter:Emit(count?)` | Queues a burst (default 1). Batched and sent once per frame. Ignored while disabled. |
| `emitter:Update(props)` | Changes emitter props in place. Calls that only move the emitter take a fast path. |
| `emitter:SetEnabled(enabled)` | Turns all emission (rate and bursts) on or off. |
| `emitter:SetRate(rate)` | Continuous emission in particles per second. |
| `emitter:SetPosition(position)` / `emitter:SetCFrame(cframe)` | Moves the emitter. |
| `emitter:GetSpec()` | The normalized spec the workers simulate (read-only). |
| `emitter:Destroy()` | Removes the emitter and all its particles. Safe to call twice. |

### Emitter props

| Prop | Default | Description |
|---|---|---|
| `Position` / `CFrame` | origin | Placement. Setting one clears the other. |
| `Adornee` | – | A `BasePart` or `Attachment` to follow every frame. Overrides `Position`/`CFrame`. |
| `Direction` | `+Y` | Emission direction, in the emitter's local space. |
| `SpreadAngle` | `15` | Cone half-angle in degrees (`180` = full sphere). |
| `Speed` | `10` | `number` or `NumberRange`. |
| `SpawnRadius` | `0` | Spawn uniformly inside a sphere of this radius. |
| `Rate` | `0` | Particles per second. |
| `Enabled` | `true` | `false` stops both rate emission and bursts. |
| `MaxParticles` | `256` | Total capacity across all workers, rounded down with a minimum of 1. *Creation only.* |
| `Prewarm` | `false` | Clone the whole pool up front instead of growing on demand. Use it for emitters that must burst instantly. *Creation only.* |
| `CullDistance` | `512` | Particles farther than this from the camera are hidden. |
| `SkipWhenFar` | `true` | Don't spawn while the emitter is beyond `CullDistance`. |

### Particle props

All of these are set at creation.

| Prop | Default | Description |
|---|---|---|
| `Lifespan` | `1` | Seconds; `number` or `NumberRange`. |
| `TimeScale` | `1` | Simulation speed multiplier. |
| `GravityScale` | `1` | Multiplier of `workspace.Gravity`. `AffectedByGravity = false` sets it to 0. |
| `Acceleration` | `0` | Extra constant acceleration (`Vector3`). |
| `Drag` | `0` | Linear drag coefficient. |
| `InitialVelocity` | `0` | Added to every spawn velocity. |
| `CanCollide` | `true` | Raycast collision against the world. |
| `CollideWithMovingParts` | `false` | Swept per-frame casts, surface velocity, and resting particles ride moving parts. Costs more. |
| `Restitution` | `0.333` | Bounciness. |
| `Friction` | `0.2` | Tangential speed lost per bounce (0–1). |
| `RestOnSurfaces` | `true` | Slow bounces on walkable surfaces come to rest. |
| `CollisionGroup` | – | Collision group used for the raycasts. |
| `EnablePhysics` | `true` | `false` disables gravity, acceleration, drag and collision. |
| `Orientation` | `"Template"` | `"Template"`, `"Random"`, `"Velocity"` (faces its motion) or `"Spin"`. |
| `SpinSpeed` | `180` | Degrees per second for `"Spin"`; `number` or `NumberRange`. |
| `Size` | `1` | Uniform scale of the template. |
| `Color` / `Transparency` | template | Baked into the template, so they have no runtime cost. |
| `CastShadow` | `false` | Particle shadows. |
| `SizeOverLife` | – | `NumberSequence` multiplier of the size. **The most expensive** over-lifetime prop, because every write rebuilds the part's geometry. |
| `ColorOverLife` | – | `ColorSequence`. |
| `TransparencyOverLife` | – | `NumberSequence`. |
| `ParkOnDeath` | `true` | Move a dead particle's part out of sight. Set it to `false` to save that write when particles are already invisible at the end of their life, for example when they fade to 1. |

## Performance

### How it stays fast

- Each emitter is split across `ceil(MaxParticles / 256)` workers, picked least-loaded first. Small effects stay on one or two workers instead of waking the whole pool.
- Each frame, every worker simulates its particles in parallel, gathers all CFrame and property writes, and synchronizes only if it has something to write, grow or trim. A worker with nothing alive disconnects until new work arrives.
- **Culling**:
  - Particles are tested against the camera frustum, padded by their size.
  - Hidden particles re-check every 2 frames.
  - Particles too far away to be revealed by any camera turn re-check every 8 frames.
  - Once a whole emitter is off screen, its particles are boxed. While that box, grown by the farthest any particle could have travelled, stays out of view, the per-particle pass is skipped.
- **LOD**:
  - Particles that are small on screen update every 2nd or 4th frame, and skip their calculations entirely on the other frames.
  - A CFrame write is skipped while the particle has moved less than `MinScreenMovement` pixels since its last write.
  - Particles resting in static mode update at quarter rate.
- **Collision**: static mode raycasts the predicted path ahead in short straight pieces and stores the impact time, so most frames cast nothing.
- **Writes**: over-lifetime properties are written only when the value actually changes, and part clones are capped per frame across all workers.

### Tips

- Prefer `TransparencyOverLife` / `ColorOverLife` over `SizeOverLife`.
- With a fade-out that ends fully transparent, set `ParkOnDeath = false`.
- Use `Prewarm = true` on emitters that fire large bursts.
- Leave `CollideWithMovingParts` off unless particles really need to land on moving things.
- Set `CanCollide = false` for effects that pass through geometry. This skips raycasts and all per-particle collision arrays. Static and moving-part modes each allocate only the six arrays they use.
- Profile `WorkerCount` on your target devices with `Particle3D.Configure`. The best value depends on the core count.
- Everything is labelled in the MicroProfiler under `Particle3D.*`.

### Tuning

Runtime knobs, set through `Particle3D.SetTuning`:

| Key | Default | Description |
|---|---|---|
| `LodScale` | `1.0` | Scales the screen-size thresholds for reduced update rates. Higher puts more particles on the reduced rates. |
| `MinScreenMovement` | `1.0` | Pixels a particle must move on screen before its CFrame is rewritten. About 1 is invisible; larger values save writes but make slow particles step visibly. |

Engine-level constants live in [`Config.luau`](src/Particle3D/Config.luau). They cover pool budgets, LOD thresholds, culling intervals, collision caps and the over-lifetime resolution, and each one is documented inline.

## Debugging

`Particle3D.EnableDebug()` opens an [Iris](https://github.com/SirMallard/Iris) panel with live totals, plots, a per-worker table, tuning sliders and per-emitter controls. It also draws [ImGizmo](https://github.com/JakeyWasTaken/CeiveImGizmo) overlays: emitter cones, cull spheres, collision rays, hit normals and resting particles.

The debug module and its packages are loaded only on first use. Either pass them in:

```lua
Particle3D.EnableDebug({ Iris = path.to.Iris, ImGizmo = path.to.ImGizmo })
```

or install them to `ReplicatedStorage.Packages` (`sirmallard/iris`, `jakeywastaken/imgizmo` through Wally), where they're found automatically.

## Development

The repository also contains a demo place:

```bash
aftman install          # rojo, wally, luau-lsp
wally install           # Iris + ImGizmo for the debug panel
rojo serve dev.project.json
```

| Path | Contents |
|---|---|
| `src/Particle3D/` | The library: everything a consumer needs. |
| `demo/Demo.client.luau` | Uses each part in `workspace.Particle3DEmitters` with a `Particle` child as an emitter. If the folder is missing after two seconds, a sample emitter runs at (0, 12, 0). Press **F3** for the debug panel. |
| `default.project.json` | Library only. This is what a parent project mounts. |
| `dev.project.json` | The full demo place: library, packages and demo script. |

Run `lune run tests/distribution.luau` with Lune to check pool sizing and burst distribution without Studio.
Run `lune run tests/collisionStorage.luau` from the repository root to check collision storage, bouncing, resting and slot reuse against a simulated floor.

### Source layout

| Module | Role |
|---|---|
| `init.luau` | Public API and scheduler: worker pool, emitter-to-worker assignment, batched messages. |
| `Distribution.luau` | Splits pool capacity and bursts across workers, including uneven splits. |
| `Defaults.luau` | Turns user props into the flat spec the workers simulate, and prepares the template. |
| `Worker/` | The Actor template; its script runs the per-frame loop in parallel. |
| `Sim/Store.luau` | Particle data stored one table per field, the part pool, spawning and removal. |
| `Sim/Step.luau` | The per-frame particle loop: lifetime, motion, culling, LOD and batched writes. |
| `Sim/Collision.luau` | Static (predictive) and dynamic (swept) collision, bounces and resting. |
| `Sim/View.luau` | Camera basis and frustum constants. |
| `Render/Output.luau` | Write batching: one `BulkMoveTo`, then the property writes. |
| `Debug.luau`, `Sim/Probe.luau` | Debug panel, gizmos, and the per-worker data they display. |
