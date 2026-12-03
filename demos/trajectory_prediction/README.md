# Trajectory Prediction

Aim a projectile and see its real future before you fire it: bounces, a moving gate, toppled dominoes, shoved crates. The prediction is not a formula. It is the physics engine, run ahead in a copy of the world.

![Showcase](../../docs/screenshots/trajectory_prediction.png)

New to this? No rollback-networking knowledge is needed. Think of it as "save game, fire the shot, fast-forward, look at what happened, load the save", except the player never sees the save and load, and the real world is never touched.

## 1. What this demonstrates

A projectile may bounce, hit moving obstacles or push other bodies before coming to rest. This example simulates those interactions in a separate physics space and compares the predicted path with the actual flight.

## 2. Why automatically stepped physics makes it hard

The engine advances the one default physics space once per physics frame. There is no way to ask it "what would happen in the next 240 ticks?" without actually living through those 240 ticks. The usual workarounds all fall short:

* Analytic parabolas ignore bounces, friction, restitution, moving obstacles and bodies that get pushed.
* Re-implementing collision response by hand can differ from the engine’s actual behavior.
* Ray casts along a guessed path only find the first surface.
* A duplicate scene stepped by the normal loop runs at real time, so it cannot answer within one frame.

## 3. How this engine build solves it

* Every simulation world is a separate physics space set to manual stepping, so it advances only when the demo calls a step function.
* `space_save_state` / `space_restore_state` copy the complete state of one space into another space built by the same recipe, exactly.
* Stepping the copy with the same time step and the same inputs produces the same future as the live world would, bit for bit.

The demo has three spaces: `live` (authoritative, amber), and two prediction spaces used alternately so that the last finished prediction stays on screen while the next one is computed in small slices of about 7 ms per rendered frame.

## 4. Custom APIs used

Through `SimWorld` (`shared/physics/sim_world.gd`), which keeps the calls visible:

```gdscript
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
PhysicsServer3D.space_step_safe(space, dt)          # live world and prediction worlds
var blob := PhysicsServer3D.space_save_state(live)  # inside SimWorld.copy_state_from
PhysicsServer3D.space_restore_state(pred, blob)     # exact transfer into the prediction world
```

Directly in this demo (`trajectory_sim.gd`): real contact data for the predicted collision points.

```gdscript
PhysicsServer3D.body_set_max_contacts_reported(proj, 8)    # via the recipe's "contacts" option
var ds := PhysicsServer3D.body_get_direct_state(proj)
for i in ds.get_contact_count():
    ds.get_contact_collider(i); ds.get_contact_impulse(i); ds.get_contact_collider_position(i)
```

Also used: `body_set_state(TRANSFORM / LINEAR_VELOCITY)` for the launch, `body_set_param(BOUNCE / FRICTION / MASS)` for the material presets, `body_set_state(TRANSFORM)` on a kinematic body for the moving gate, `PhysicsDirectSpaceState3D.intersect_shape` to check that a crate fits before placing it.

**Engine functionality** is the manual stepping, save/restore and contact reporting. **Application logic** is everything else: the recipe, the one-tick function, the incremental scheduler, the isolation checks, the error comparison, the drawing. There is no ballistic formula and no ray cast in the prediction.

## 5. Physics state vs gameplay state

A snapshot is `{physics blob, gameplay state}` (`TrajectorySim.new_state()`):

| Physics blob (engine) | Gameplay state (a plain Dictionary) |
|---|---|
| positions, rotations, velocities of every body, contacts, constraints | `tick`, `mover_on`, `mover_time` (the clock that drives the gate), `pool_active[]` (which pooled crates are in play), `launches` |

The gate's transform is a pure function of `mover_time` (`gate_xform`), set on the kinematic body before each step. Material parameters (bounce, friction, mass) are not in the blob, so `apply_launch` sets them in both the live and the prediction world. Inputs are data (`launch`, `place`, `remove`, `mover`, `nudge`) applied by the same `simulate_tick` function everywhere; the keyboard is never read inside it.

## 6. Resource ownership and cleanup

* The recipe `TrajectorySim.build` always creates the same 31 bodies in the same order. The projectile (parked on a hidden pedestal in a "storage yard" far from the camera) and six placeable crates are part of the recipe. Placing or removing a crate, or launching, moves a pooled body; no body is ever created or destroyed during play. This is what keeps the copy exact.
* `TrajectorySession.free_all()` frees all three worlds (bodies, shapes, then the space). `main.gd` calls it from `_exit_tree()`. The tests' leak check and the capture tool's `LIFECYCLE` line confirm that spaces, bodies and shapes return to 0.

## 7. Limitations (verified)

* The prediction is only valid for the inputs it assumed (none in the future). Disturbing the world after launch makes reality diverge; that is shown on purpose.
* A coarser prediction time step is a different computation: free-flight error is small (below 0.8 m at 1/10 s), but after collisions the trajectories differ by metres (table below).
* Cost scales with horizon. A 240-step prediction took about 0.12 to 0.25 s on this loaded machine (about 0.5 to 1 ms per step), so the scene computes it in slices over several frames; continuous refresh is therefore about 3 to 5 per second, not per frame.
* While the moving gate runs, the live aiming preview is for "fire at the tick the prediction started", so it can be a few ticks stale. Pressing Space always recomputes the prediction for the exact tick of the launch.
* Bodies in manual worlds do not sleep in this build, so every refresh pays full step cost.
* Bit-exactness is demonstrated on one machine with one binary. Nothing here claims identical results across platforms or builds.
* Stepping several spaces can log the engine warning "job system exceeded the maximum number of jobs. Waiting..."; it is not fatal.

## 8. Reproducing it

Open `demos/trajectory_prediction/main.tscn` (F6) or use the launcher.

* Left-drag: aim (direction from the launcher = elevation, distance = speed). Arrow keys: elevation (Up/Down), azimuth (Left/Right). Sliders on the left.
* **Space** or the LAUNCH button: fire. The prediction for that tick is computed first, frozen, then the shot is applied to the live world.
* **Disturb the world after launch**: shoves the body the shot will hit and flips the gate while the shot is in flight.
* Prediction panel: horizon, max steps, prediction time step (1/60 exact, 1/30, 1/20, 1/10 mismatched), continuous prediction, Predict now.
* World panel: moving gate on/off, Edit mode (click places or removes crates) or Shift+click, Add/Remove crate buttons (pool of 6).
* F1 help, R reset, Tab hide panels, right-drag orbit, wheel zoom.

Screenshots: `tools/capture.sh res://demos/trajectory_prediction/main.tscn out.png 240 run_showcase_scenario` (also `run_divergence_scenario`, `run_aiming_scenario`). No random numbers are used; the whole demo is deterministic.

How to read the screen: cyan dots are the prediction, one dot per physics tick, larger dots every half second; white rings with `t=0.82 s` are predicted collisions; the list under the legend names them with their impulse; translucent cyan bodies are where affected bodies will end up; amber is reality; red is where reality left the prediction. The graph shows the distance between predicted and real positions per tick.

![Aiming](images/aiming.png)
![Divergence](images/divergence.png)

## 9. Automated tests

`tools/run_tests.sh --filter=trajectory_prediction` (`tests/test_trajectory_prediction.gd`):

| Test | Proves |
|---|---|
| `test_a_actual_flight_equals_prediction_bit_exactly` | For three shots (rubber bouncing on the pad and meeting the gate; steel toppling dominoes into crates; a heavy shot), the live flight equals the prediction in every tick (`Vector3 ==`), for all dynamic bodies, with the same contact events at the same ticks, and the final live world equals the final prediction world (`StateCompare`, tolerance 0) |
| `test_a_flights_contain_bounces_and_pushed_bodies` | The exactness test is not vacuous: multiple pad bounces, dominoes and crates really are hit and moved |
| `test_b_prediction_does_not_modify_live_world` | After 13 predictions (several aims and time steps, sliced and one-shot) the live save blob is byte-identical, the state hash, tick and gameplay state are unchanged; a twin world that never predicted evolves identically for 300 ticks |
| `test_b_prediction_runs_in_a_separate_space` | Three distinct spaces with the same recipe; live tick unchanged |
| `test_incremental_prediction_equals_synchronous` | Computing in small slices gives the identical result to one shot |
| `test_c_disturbance_after_launch_diverges_from_that_tick` | A nudge at tick 30 makes the world diverge at exactly tick 30 (error exactly 0 before); nudging the projectile diverges it at that tick; stopping the gate changes a shot that meets the gate; an undisturbed control stays exact |
| `test_d_coarser_prediction_dt_gives_bounded_nonzero_error` | A coarser dt gives non-zero, bounded error (below) and the same dt gives exactly 0 |
| `test_e_moving_obstacle_predictions_are_exact` | Gate position equals its function of the clock; shots meeting the gate at several phases are exact; the gate matters (stopped gate changes the end point) |
| `test_f_pool_placement_keeps_prediction_exact` / `test_f_placement_input_is_part_of_the_prediction` | Placing and removing pooled crates creates no bodies or shapes; the prediction includes pushed placed crates and stays exact |
| `test_g_scene_runs_and_cleans_up` / `test_g_scene_controls_work` | The scene runs the showcase and divergence scenarios; UI paths (add/remove crate, mouse aim, coarse dt, launch) work; the leak check passes |
| `test_cost_metrics_of_a_prediction` | Records costs |

## 10. Using the approach in your own project

1. Write one function that builds your level (`build(world)`), and one `simulate_tick(world, state, inputs, dt)`. Use them for the live world and the prediction world.
2. Keep every object that can appear or vanish (projectiles, spawned crates) as a pooled body that you move in and out.
3. To predict: `copy_state_from(live)`, copy your gameplay state, apply the launch as an input, step N times, record what you need (`body_get_state`, contacts), draw it.
4. Never step the live world for a prediction, and compare a save blob before/after while you develop.
5. Use the same time step for prediction as for the live world.
6. Spread long predictions over several frames, and keep two prediction worlds so you can keep drawing the last result.

## 11. Evidence

Run on 2026-12-03, machine `11th Gen Intel i7-11800H, 16 threads, shared/loaded` (timings are noisy). Command: `tools/run_tests.sh --json=build/results.json` (full suite: 29 passed, 0 failed, 1 known engine issue from another demo's tests). Trajectory tests: `tools/run_tests.sh --filter=trajectory_prediction`.

| Measurement | Value |
|---|---|
| Max error over all three exactness flights (240 ticks each, all bodies) | 0.0 m (bit-identical) |
| Contacts per flight (predicted = live, same ticks) | 5 (rubber/pad), 15 (domino/crate), 6 (heavy) |
| Isolation: predictions checked / slice checks passed / failed (test b) | 13 / 61 / 0 |
| Disturbance (nudge domino at tick 30): first world divergence | tick 30, projectile diverges at tick 120, max error 2.78 m |
| Nudge projectile at tick 20: max error | 5.40 m (diverges at tick 20) |
| Stop gate after launch: projectile diverges at tick 65, max error | 17.2 m |
| dt 1/30 (x2): free-flight / whole-flight max error | 0.168 m / 4.95 m |
| dt 1/20 (x3) | 0.324 m / 4.28 m |
| dt 1/10 (x6) | 0.767 m / 4.97 m (worst body 29.6 m) |
| 240-step prediction, total | about 136 ms average (copy 91 µs, engine steps 119 ms, recording 12 ms) |
| Per step | about 495 µs; about 1770 steps/s |
| State blob | 8541 bytes |

The dt-mismatch numbers are for the dominoes/crates shot; free-flight error is the maximum before the first predicted contact, whole-flight error includes chaotic post-collision motion. Both are bounded by the arena but not small.

Screenshot: `docs/screenshots/trajectory_prediction.png`.
