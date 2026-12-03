# 05 Vehicle Benchmark Laboratory

![Vehicle benchmark laboratory](../../docs/screenshots/vehicle_benchmark.png)

A configurable raycast car, a test pad, and a laboratory that benchmarks the car **off-screen**: seven scripted tests for four configurations (28 runs), each in its own physics world, stepped in batches under a per-frame time budget, without anyone driving. You can also drive the same tests by hand and race a ghost of the scripted run.

## 1. What this demonstrates

A configurable vehicle can be evaluated through scripted acceleration, braking, handling and suspension tests. This example measures the performance of several configurations in independent worlds while the player continues driving.

## 2. Why automatically stepped physics makes it hard

With the engine's own loop a space advances at the physics tick rate, in real time, together with everything else in the scene. A 20 second top-speed run takes 20 seconds; seven tests for four configurations take about five and a half minutes of game time, and the world that is simulated is the one the player sees. Running the test in a second world needs a second scene tree and a second set of nodes. `VehicleBody3D` makes it worse: it is a scene node, so in a manually stepped space its transform reaches the node one step late (nodes sync when the space flushes its queries), it needs a `World3D` per simulation, and it hides the force model, which is what a benchmark has to be able to state.

## 3. How this engine build solves it

* Every simulation world is a space in `SPACE_STEPPING_MODE_MANUAL`. Nothing advances unless the demo calls `space_step_safe` or `space_step_batch`.
* A **recipe** (`VbTrack.build`) creates the same bodies in the same order every time. The live pad, each benchmark world, the ghost world and the test worlds are all built by it, so they are structurally identical and "equivalent initial conditions" is a property of the code path, not of care.
* The vehicle is plain GDScript on top of `PhysicsServer3D` (server-level bodies, no nodes). Each tick it casts four suspension rays **on the world the chassis lives in** (`SimWorld.raycast` -> `space_get_direct_state(space)`), applies forces with `body_apply_force`, and the world is stepped. It runs identically live and off-screen.
* `VbBenchmark` creates one world per (configuration, test) and advances them in chunks with `SimWorld.step_batch` (`space_step_batch`) until a per-frame wall-clock budget is spent, then returns so the UI can draw a progress bar and the live car can keep driving.
* Results are bit-reproducible: the same configuration and scripted inputs give the same final state hash and the same metrics, whatever else is running.

What is engine functionality and what is application logic:

| Engine (custom build) | Application (this demo, GDScript) |
|---|---|
| manual stepping, `space_step_safe`, `space_step_batch` | the vehicle: spring-damper, tyre friction circle, engine curve, steering, drag |
| independent spaces, ray queries on a specific space | scripted drivers (controllers), finish conditions, metric extraction |
| `body_apply_force`, body parameters, state read-back | the benchmark scheduler, budgeting, progress, throughput accounting |
| bit-identical results between single and batched stepping (verified by `tests/engine`) | replay of recorded inputs, ghost, comparison with the manual run |

## 4. Custom APIs used

Through `SimWorld` (all calls are visible there):

```gdscript
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
PhysicsServer3D.space_step_safe(space, dt)          # live world, ghost, stand-alone runs
PhysicsServer3D.space_step_batch(rids, dt)          # the off-screen benchmark (SimWorld.step_batch)
PhysicsServer3D.space_get_direct_state(space)       # suspension rays on the SAME world
```

The benchmark loop (`vb_benchmark.gd`, abbreviated):

```gdscript
var chunk := active.slice(_cursor, _cursor + batch_size)
for r in chunk: r.pre_tick()                 # rays + forces + scripted driver
var us := SimWorld.step_batch(worlds_of(chunk))   # ONE space_step_batch call
for r in chunk: r.post_tick()                # observe, finish, free the world when done
```

The vehicle (`vb_vehicle.gd`): per wheel `world.raycast(mount, mount - up * (rest + radius), [], RAY_MASK)`, spring force `k*x + c*v` along the ground normal (never pulling), tyre force clamped by a friction circle `hypot(F_long, F_lat) <= mu * load`, applied at the contact point with `world.apply_force(body, F, contact - origin)`; aerodynamic drag with `body_apply_central_force`. Chassis mass and centre of mass are `body_set_param(MASS / CENTER_OF_MASS)`; the wheels are visual only.

Vehicle model summary: 4 wheels, all-wheel drive; steering angle follows the target at a rate limit (`steer_speed_deg`) and a speed-dependent lock; engine force `P(v)/v` with a power curve (peak about 45 % of the limiter speed) and a top-speed limiter; brake force split 60/40 front/rear and clamped by tyre grip; lateral grip `-mu*N*tanh(7*slip)`.

## 5. Physics state vs gameplay state

* **Physics state** (inside the engine): chassis transform, linear and angular velocity, the cones, contact caches. Captured with `SimWorld.capture()` / `state_hash()`.
* **Gameplay state** (outside, saved with it if you ever snapshot): `VbVehicle.steer_deg` and `wheel_spin[4]` (`save_state()` / `restore_state()`), the scripted driver's speed integrator and the observers inside `VbRun`.
* **Inputs are data.** Every tick's `(throttle, brake, steer)` is recorded into `VbRun.inputs`. A run created with `{"replay": inputs}` reproduces the recorded run exactly; the ghost uses the same machinery. Nothing in a tick reads the keyboard or the clock. The keyboard is sampled once per tick in `main.gd`.
* Everything else (wheel loads, compression, slip) is recomputed from the world every tick, so there is nothing else to keep consistent.

## 6. Resource ownership and cleanup

* Each `VbRun` owns its `SimWorld` and frees it as soon as it has finished (`VbBenchmark._complete`), after storing the final hash, capture and metrics. `cancel()` frees whatever is still alive. A finished benchmark therefore holds no worlds at all.
* `main.gd` owns the live world and the ghost world and frees both in `_exit_tree()`. Order inside `SimWorld.free_world()`: bodies, shapes, then the space (freeing a space that still holds bodies crashes this build).
* Verified by `test_all_benchmark_worlds_are_freed`, by the runner's per-test leak check, and by the capture tool's `LIFECYCLE` line (`spaces: 0, bodies: 0, shapes: 0` after the scene closes).

## 7. Limitations (verified)

* `space_step_batch` steps spaces **serially** on the main thread. Batching shares one sync handshake; it does not parallelise. In our runs batched throughput was similar to stand-alone stepping (see section 11), with noise from the loaded machine. We do not claim a speed-up from batching.
* Stepping many spaces can log `Jolt Physics job system exceeded the maximum number of jobs ... Waiting`. This showed up in the test run and in the showcase capture. It is a known engine warning, not an error.
* A manual run on a used live world (the car was driven around and cones toppled before) is not bit-identical to the scripted run, because the engine's contact history differs; the 0-100 time differed by 3.8e-5 s in our test. Runs in freshly built worlds are bit-identical.
* Determinism is verified on this machine and binary only. No cross-platform or cross-build claim is made.
* The vehicle is a model: wheels have no rotational degree of freedom (spin is visual; traction is limited by the friction circle, like a perfect traction control), the ray is a point sensor, the tyre model is a simple slip-based one. Numbers are comparisons between configurations of this model, not predictions for a real car.
* Time resolution is the 60 Hz tick; 0-100 time and gate times are linearly interpolated inside the tick.
* Throughput is dominated by two costs that were measured here: the engine's per-step overhead (about 0.35 to 0.7 ms per space step on this loaded machine) and the GDScript vehicle model (about 0.1 ms per tick).

## 8. Reproducing it

Open `demos/vehicle_benchmark/main.tscn` (F6) or start it from the launcher. There are no random numbers; everything is deterministic.

| Key | Action |
|---|---|
| W / S (or arrows) | throttle / brake (reverse when stopped) |
| A / D | steer |
| B | run the off-screen benchmark (A, B, C and Yours) |
| M | start a manual run of the selected test, with the scripted ghost beside you |
| C | chase camera / orbit camera |
| R | reset the car to the start line (also cancels a benchmark) |
| Esc, F1, Tab | launcher, help, hide panels |

Left panel: benchmark controls and the per-frame budget, the manual test selector, the jump ramp, preset loader and eleven sliders for **Yours** (mass, centre-of-mass shift and height, power, top-speed limiter, brake strength, spring stiffness, damping, tyre friction, steering angle and speed). Right panel: speed and acceleration graphs per configuration (from the 20 s top-speed run), diagnostics (throughput, real-time factor, per-configuration simulated vs wall time) and a configuration comparison. The table above the 3D view shows 0-100, braking distance, top speed, lateral acceleration, slalom time with cones hit, step-steer yaw overshoot and bump response, plus a "Yours vs B" row (green = better).

The seven scripted tests (each starts after a 1 s settle phase at rest, from the same start pose in every world):

| Test | Driver | Metrics |
|---|---|---|
| 0-100 km/h | full throttle | time, distance |
| Brake 100-0 | 100 km/h, full brake | braking distance, time, peak deceleration |
| Top speed | full throttle for 20 s | top speed, distance, speed and acceleration curves |
| Constant radius | pure pursuit on a 30 m circle, speed ramp 0.8 m/s per s | max lateral acceleration, limit speed, slid or rolled |
| Slalom | pure pursuit between 8 dynamic cones, 20 m apart | time, cones hit |
| Step steer | 80 km/h, 4 degree step | yaw-rate overshoot, rise time, rollover check |
| Bump strip | constant 10 m/s (36 km/h) over 4 humps | peak vertical acceleration, settle time |

## 9. Automated tests

```
tools/run_tests.sh --filter=vehicle_benchmark
```

| Test | Proves |
|---|---|
| `test_car_rests_on_its_suspension` | 4 rays per tick on the same world; wheel loads sum to the weight; ride height matches the spring |
| `test_scenario_metrics_are_plausible` | 0-100, braking and top speed land in believable ranges |
| `test_driving_through_cones_counts_hits` | the cone-hit metric works (straight line hits 8 of 8, scripted weave hits 0) |
| `test_rollover_check_detects_a_tall_car` | a very high centre of mass rolls over in the circle test, the sport car does not |
| `test_more_power_is_faster_and_stronger_brake_stops_shorter` | physics sanity: more power, stronger brake, lighter car, more grip move the metrics the right way |
| `test_repeated_runs_are_bit_identical` | repeated runs: identical final state hash, identical metrics (bit-exact floats), identical recorded inputs, `StateCompare` EXACT |
| `test_batch_stepping_equals_stand_alone_runs` | all 28 benchmark runs through `space_step_batch` equal their stand-alone runs (hash, metrics, inputs); records throughput |
| `test_run_order_and_companions_do_not_matter` | the same configuration gives the same results with different neighbours, order and batch chunk size (1 vs 28) |
| `test_benchmark_does_not_disturb_live_world` | a live world driven while 28 benchmark worlds run stays bit-identical (hash and `StateCompare`) to an undisturbed reference |
| `test_all_benchmark_worlds_are_freed` | spaces, bodies and shapes return to baseline after cancel and after completion |
| `test_scripted_inputs_replay_the_same_trajectory` | replaying recorded inputs reproduces the chassis trajectory (every tick), final hash and metrics exactly |
| `test_manual_run_on_a_used_live_world_matches_automated_result` | a manual run in the used live world matches the scripted time within 0.02 s |
| `test_scene_opens_runs_showcase_and_closes` | the scene opens, runs the showcase, completes a manual-vs-ghost comparison, closes without leaks |

## 10. Using the approach in your own project

1. Write the vehicle as a function `apply(world, input)` that reads the chassis from the server, casts rays on **that** world and applies forces. Keep its few state variables (steering angle, wheel spin) in a small object you can save.
2. Build the track and the car in a recipe function that takes the configuration. Never build a world any other way.
3. For a benchmark, create one world per test, place the car at the test start pose, drive it with a script that returns an input per tick, and record the inputs. Step several worlds with `space_step_batch` inside a time budget per frame; read back transforms and velocities from the server and compute metrics (time, distance, peak acceleration) from them.
4. Keep the live world out of it: it never needs to be touched while benchmarks run.
5. To show a result ("with this engine your 0-100 is 4.6 s"), the replay of recorded inputs in a normal world is the ghost.

## 11. Evidence

Run on 2026-12-03, 11th Gen Intel i7-11800H, 16 threads, **shared and heavily loaded** (load average 16 to 30 during the runs, so timings are noisy and slow). Engine `v4.8.dev.mono..ea3227b44`, Jolt.

Command: `tools/run_tests.sh --json=build/full.json` (full suite: 29 passed, 0 failed, 1 known engine issue that belongs to the engine tests; the 13 vehicle benchmark tests all passed).

Benchmark results (deterministic, identical in every run; screenshot shows them):

| Config | 0-100 | Brake 100-0 | Top speed (20 s) | Lateral | Slalom | Step steer | Bump (peak, settle) |
|---|---|---|---|---|---|---|---|
| A Economy | 7.25 s | 45.1 m | 146 km/h | 0.83 g | 10.70 s, 0 cones | 33 % overshoot | 0.49 g, 0.50 s |
| B Balanced | 5.06 s | 38.5 m | 171 km/h | 0.94 g | 9.90 s, 0 cones | 26 % overshoot | 0.53 g, 0.48 s |
| C Sport | 2.95 s | 29.9 m | 189 km/h | 1.11 g | 9.07 s, 3 cones | 17 % overshoot | 0.65 g, 0.33 s |
| Yours (start value) | 4.64 s | 41.5 m | 176 km/h | 0.97 g | 9.67 s, 0 cones | 24 % overshoot | 0.52 g, 0.52 s |

Metrics recorded in the JSON report (`build/full.json`):

| Metric | Value |
|---|---|
| Balanced 0-100 | 5.0596 s |
| Balanced braking distance from 100 km/h | 38.52 m |
| Balanced top speed over 20 s | 170.54 km/h |
| 70 kW vs 200 kW 0-100 | 7.89 s vs 3.29 s |
| 6000 N vs 12000 N brake distance | 72.95 m vs 40.14 m |
| Full benchmark: 28 runs, world-ticks stepped | 19604 (326.7 s of driving) |
| Full benchmark wall time, stepped in batches (28 worlds alive at the start) | 14.94 s, a real-time factor of about 22 |
| Throughput, batched (`space_step_batch`, chunks of 8, includes the vehicle model) | 1319 world-ticks/s |
| Throughput, the same 28 runs stand-alone (`space_step_safe`) | 1036 world-ticks/s |
| Live world ticks while 28 benchmark worlds ran (hash identical to the reference) | 400 ticks, 2412 benchmark world-ticks |
| Replayed runs, bit-identical trajectories | accel 364, slalom 873, stability 360 ticks |
| Manual run on a used world vs scripted 0-100 | 3.8e-5 s apart |

An earlier, less loaded run of the filtered suite measured 1990 batched vs 1533 stand-alone world-ticks/s, so the order of the two throughput figures is not stable on this machine. Wall time per tick is split roughly into 0.35 to 0.7 ms engine step and 0.1 ms model.

Screenshot: `docs/screenshots/vehicle_benchmark.png` (slalom manual run in progress beside its scripted ghost after a finished benchmark; the red cone was knocked down by the amber car).
