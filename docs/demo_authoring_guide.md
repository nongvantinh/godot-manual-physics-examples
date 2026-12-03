# Demo authoring guide

How every demo in this repository is built, and the verified engine facts it relies on. Read it before changing or adding a demo. It is also a short guide to the patterns you can copy into your own project.

## 1. Verified engine facts (custom build `v4.8.dev.mono..ea3227b44`, Jolt)

Every item below is pinned by `tests/engine/test_engine_api.gd`. Do not rely on anything that is not listed here or tested.

| Fact | Consequence for demos |
|---|---|
| `PhysicsServer3D.space_set_stepping_mode(space, SPACE_STEPPING_MODE_MANUAL)` stops the engine loop from advancing a space | Every simulation world is MANUAL; the demo decides when it advances |
| `space_step_safe`, `space_step_batch`, `space_step` give **bit-identical** results | Batch freely; order of spaces in a batch does not matter |
| `space_save_state` → step → `space_restore_state` → identical steps is **bit-exact** | Rollback and replay can be exact, not approximate |
| A blob saved from space A restores into space B **if B was built by the same recipe** (same bodies, same order); B then evolves bit-identically | This is the exact prediction pattern (`SimWorld.copy_state_from`). Verified, but not a documented engine contract, so guard it with a test |
| `space_clone_state` copies transforms, velocities and sleep flags only (PARTIAL); clone diverges on later steps (≈10 m after 120 steps on a chaotic pile) | Use it only where "close" is acceptable, and say so. Use `copy_state_from` for exact |
| Restoring into a structurally different space returns `false` **but may partially mutate it** | Never restore blindly; only restore blobs from the same recipe |
| Freeing a space that still contains bodies **crashes** (SIGSEGV) | Free bodies/joints, then shapes, then the space (`SimWorld.free_world`) |
| New bodies join Jolt on the next step | Call `world.commit()` (a zero-dt step) after building, before the first `save_state` |
| All `space_*` calls are main-thread only; a worker-thread call is rejected | No concurrent stepping. Batch simulations run sequentially/scheduled on the main thread |
| Manual steps do not advance `Engine.get_physics_frames()` or consume input edges | Keep your own tick counter (`SimWorld.tick`) |
| MANUAL spaces never sleep (`test_manual_mode_disables_sleeping`) | Do not expect or claim sleeping; every dynamic body costs every step |
| Area monitor callbacks of a MANUAL space are delivered at the end of each step; body state-sync callbacks are delivered on `space_flush_queries` (`space_step_safe` flushes *before* it steps) | Node transforms lag one step; area events do not |
| `RigidBody3D` nodes in a manual space show the previous step until the next flush | Demos use server-level bodies (`SimWorld`) and draw them with `WorldView` |
| `CharacterBody3D.move_and_slide(delta)` takes an explicit delta in this build | (Only relevant if you use nodes) |
| Per-step cost has a fixed overhead of about 0.4 ms once a space has awake dynamic bodies (Jolt job-system wake-up; measured on a loaded 16-core machine) | Throughput numbers must be measured, never assumed |
| Stepping many spaces can log "Jolt Physics job system exceeded the maximum number of jobs … Waiting" | Known engine warning; it is not fatal. Document it if your demo triggers it |
| GDScript `%` formatting has no `%e`/`%g` | Use `StateCompare.sci(v)` |

## 2. Architecture rules

1. **Authoritative world**: one `SimWorld` in MANUAL mode holds the committed simulation.
2. **Speculative worlds**: prediction, rollback re-simulation and experiments run in *other* `SimWorld`s built by the *same recipe function*. State moves in with `copy_state_from` (exact) or `restore_state(blob)`. Never step the authoritative world just to compute a hypothetical result.
3. **One gameplay code path**: gameplay is a function `simulate_tick(world, game_state, inputs)` that is called identically by live play, the authoritative server, prediction, rollback, replay, reference runs and tests. Only the world, the inputs, the initial state and what is done with the result differ.
4. **Physics state ≠ gameplay state**: a snapshot is `{tick, physics_blob, game_state}`, where `game_state` is a plain Dictionary or a small class with `duplicate()` holding health, timers, RNG state (`rng.state`), scores, spawn records, controller integrators and so on. Restoring one without the other is a bug.
5. **Deterministic inputs**: inputs are data (a Dictionary or packed ints) keyed by tick. Sample the keyboard once per tick and store the result; never read `Input` inside `simulate_tick`.
6. **Object lifecycle under rollback**: restore needs the same bodies to exist. Use a fixed pool created by the recipe, where spawning or destroying means moving a pooled body in or out of play and recording that in `game_state`. Document this.
7. **Side effects**: sounds, particles and log lines are keyed by a stable event id (e.g. `"hit:%d:%d" % [tick, attacker]`) and fired once. Rollback can confirm or cancel speculative events, but never duplicate them.
8. **Cleanup**: every demo frees all its worlds in `_exit_tree()` and leaves no global state changed. Tests fail if the live RID counters do not return to baseline.

## 3. Shared infrastructure (do not hide the engine API behind it)

| File | Purpose |
|---|---|
| `shared/physics/sim_world.gd` (`SimWorld`) | One MANUAL space and its bodies in creation order, with step/save/restore/copy/clone, body helpers, queries, `capture()`, `state_hash()`, `free_world()`, lifecycle counters |
| `shared/physics/scenarios.gd` (`Scenarios`) | Example recipes: `ground`, `box_stack`, `rain` |
| `shared/diagnostics/state_compare.gd` (`StateCompare`) | EXACT / TOLERANCE / MISMATCH / UNSUPPORTED comparison, first divergent body/property, hashes, `sci()` |
| `shared/diagnostics/rolling_stat.gd` (`RollingStat`) | last/avg/p50/p95 of real measurements, `fmt_usec`, `fmt_bytes` |
| `shared/networking/lossy_channel.gd` (`LossyChannel`) | Seeded latency/jitter/loss/reorder/duplicate link in simulated time |
| `shared/visualization/world_view.gd` (`WorldView`) | Draws a SimWorld (solid or ghost overlay, offset) |
| `shared/visualization/trail.gd` (`Trail`) | Lines, markers and box outlines (trajectories, hitboxes) |
| `shared/visualization/line_graph.gd` (`LineGraph`) | Multi-series chart Control |
| `shared/visualization/scene_kit.gd`, `orbit_camera.gd`, `palette.gd` | Stage, camera and the shared colour language (authoritative = amber, predicted = cyan, corrected = green, divergence = red) |
| `shared/ui/demo_shell.gd` (`DemoShell`) | Title bar, config panel, diagnostics panel, status/event log, help (F1), reset (R), launcher (Esc), Tab hides panels |
| `tests/framework/test_case.gd` (`TestCase`) | `check*`, `metric`, `note`, `known_issue`, `open_scene`/`close_scene` |

`tests/visual/shell_preview.gd` is the smallest complete example of the pattern.

## 4. Required layout of a demo

```
demos/<id>/
  main.tscn            root Node3D, script main.gd (F6-runnable)
  main.gd              scene/UI/input glue only; calls into the simulation core
  <id>_sim.gd …        simulation core: RefCounted, no scene tree required, used by main.gd AND tests
  README.md            educational guide (section 6)
  tests/test_<id>.gd   extends TestCase; real correctness assertions
```

`main.gd` must:
- build the stage with `SceneKit`, create `DemoShell`, connect `reset_requested`;
- step simulation worlds in `_physics_process` (fixed 60 Hz); never let Godot's own loop step them;
- show real diagnostics through `shell.metric(...)`, labelled as last/avg/p95 where relevant;
- implement `run_showcase_scenario()`, which puts the demo into its most explanatory state for screenshots (`tools/capture.sh res://demos/<id>/main.tscn out.png 240 run_showcase_scenario`);
- free everything in `_exit_tree()`.

Keyboard: Esc, F1, R and Tab belong to the shell. Pick demo keys that avoid them and list them in the help text.

## 5. Tests

`tools/run_tests.sh [--filter=<id>] [--json=build/results.json]` imports the project, runs every `test_*` method, checks for RID leaks after each test and exits non-zero on failure. Tests must assert behaviour (exact equality with a reference, isolation of the authoritative world, absence of duplicated events, and so on), not just "the scene loaded". Include one scene test that opens `main.tscn`, runs `run_showcase_scenario()`, waits some frames, closes it, and lets the leak check confirm cleanup. Put measured values in `metric()` so they appear in the JSON report and can be quoted in the README.

## 6. Demo README sections

1. The capability being demonstrated
2. Why automatically stepped physics makes it hard
3. How this engine build solves it
4. Custom APIs used (exact calls, with short code excerpts from this demo)
5. Physics state vs gameplay state
6. Resource ownership and cleanup
7. Limitations (only verified ones)
8. Reproducing it (controls, seeds, scenario)
9. Automated tests (command plus what each test proves)
10. Using the approach in your own project
11. Evidence: numbers from an actual test run (date and machine) and a screenshot (`docs/screenshots/<id>.png`)
