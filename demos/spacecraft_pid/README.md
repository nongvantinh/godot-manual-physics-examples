# 04 Spacecraft PID Laboratory

Auto-tune a spacecraft's PID flight controller by stepping many extra physics worlds, while the live ship keeps flying untouched. Run it from the launcher or open `main.tscn` and press F6.

## 1. What this demonstrates

Changing a spacecraft’s mass, thrusters or geometry changes its flight response. This example evaluates PID controller candidates in independent physics worlds, measures their performance and applies selected gains without interrupting the live spacecraft.

## 2. Why automatically stepped physics makes it hard

Godot advances every physics space once per physics frame, at the engine's pace. A tuner needs the opposite: a throw-away world built from the *modified* ship, stepped hundreds of times *immediately*, with no rendering, many candidates at once, and the live world left alone. With only the automatic loop, a candidate can only be evaluated in real time, in the same world as the player's ship, or by an analytical approximation that no longer matches the ship the player built.

## 3. How this engine build solves it

* `space_set_stepping_mode(MANUAL)` makes a space advance only when the application steps it, so extra worlds can be created at runtime and stepped as fast as the CPU allows.
* `space_step_batch` advances many spaces in one call; results are bit-identical to stepping them one by one (pinned by `tests/engine/test_engine_api.gd`).
* `space_save_state` / `space_restore_state` let the initial conditions (ship pose and tumble) be built once and restored into every candidate world.

## 4. Custom APIs used

| Call | Where | Purpose |
|---|---|---|
| `space_set_stepping_mode(MANUAL)` | `SimWorld._init` | every world, live and candidate, is stepped by the demo |
| `space_step_safe` | `SimWorld.step` (live ship, reference twin) | one tick |
| `space_step_batch` | `PidOptimizer._tick` via `SimWorld.step_batch` | one call per tick for all unfinished candidates |
| `space_save_state` | `SpacecraftSim.make_initial_blob` | the initial tumble, saved once (319 bytes) |
| `space_restore_state` | `PidCandidate.begin` | every candidate world restores the same blob |

```gdscript
# pid_optimizer.gd: one batched tick for every unfinished candidate
for c in cands:
    if c.finished: continue
    c.pre_step(model)          # PID + thruster allocation + body_apply_force
    if not c.finished:
        active.append(c.world)
physics_usec += SimWorld.step_batch(active)   # PhysicsServer3D.space_step_batch
```

Ordinary server calls used by the ship: `body_set_param` (`BODY_PARAM_MASS`, `BODY_PARAM_INERTIA`, `BODY_PARAM_CENTER_OF_MASS`), `body_add_shape` (compound body), `body_apply_force(body, force, offset)` once per thruster, `body_apply_impulse` for the disturbance. Verified in the tests: the force offset is measured from the body origin in world orientation, and applied forces are consumed by each step.

## 5. Physics state vs gameplay state

A snapshot of a ship is `{physics blob, SpacecraftState}`. `SpacecraftState` holds the attitude integrator, the previous error and filtered derivative, the position-hold integrator, the target attitude, the controller mode and the 16 spooled thruster thrusts. `test_snapshot_needs_physics_blob_and_controller_state` shows that restoring both replays bit-exactly, and restoring only the physics blob diverges.

## 6. Resource ownership and cleanup

Each `PidOptimizer` owns its candidate worlds (one per candidate slot, reused for every generation by restoring the blob) and frees them with `free_worlds()` as soon as the search ends or is cancelled. The scene owns the live ship, a reference twin, a never-stepped target ghost and three never-stepped preview worlds (their transforms are only set for drawing) and frees all of them in `_exit_tree()`. Tests check that live space, body and shape counters return to baseline.

## 7. Limitations (only verified ones)

* Cost per world-step is dominated by a roughly fixed engine overhead: measured 0.4 to 0.8 ms per world-step on this loaded machine, so tuning takes seconds, not milliseconds (see Evidence). Batching does not amortise it across worlds.
* Stepping many spaces at once can log "Jolt Physics job system exceeded the maximum number of jobs ... Waiting". It was seen with 24 worlds; it is non-fatal.
* Inertia is set as a diagonal vector (`BODY_PARAM_INERTIA` is a `Vector3`); products of inertia from asymmetric ballast are ignored. Inertia and centre of mass of each module are uniform-density AABB estimates. The tests verify that the engine reports exactly these values.
* The allocator and PID scaling use the stock ship's centre of mass and inertia (as a shipped controller would). A modified ship therefore has dynamics the controller does not know about. This is the point of the demo, but it is a modelling choice, not an engine property.
* The search is coarse: with 36 candidates (the test budget) the best gains were slightly *worse* than hand-picked gains (J 1.42 against 1.21). The default of 80 candidates reaches J 1.24.
* In the configuration test the stock ship's best gains did about as well on the modified ship (J 1.98) as that ship's own best gains found with 36 candidates (J 2.01), so "different optimum" is shown for the gains found, not as a proven global optimum.
* Results are specific to this build and machine; nothing here claims cross-platform determinism. The tests ran on an editor (debug) build.

## 8. Reproducing it

Start the scene: the optimiser runs automatically after a moment, starting from deliberately poor gains (Kp 1.2, Ki 0, Kd 0.15) which keep the live ship wobbling.

| Control | Action |
|---|---|
| Yaw / pitch / roll sliders, Preset | commanded orientation (the cyan ghost) |
| Space | disturbance impulse at an offset (seeded, so repeatable) |
| V | stabilise: damp the rotation, then hold the attitude reached |
| T | random tumble |
| O | run optimisation (button also in the left panel) |
| A | apply the selected candidate's gains to the live ship |
| P | toggle candidate replays |
| Ship configuration sliders, failed thruster, left-side degradation | change the ship; results turn stale, press O again |
| R, F1, Tab, Esc | shell keys: reset, help, hide panels, launcher |

Seed 20260603. Settings: 16 candidates per generation, 5 generations (80 evaluations), adjustable in the left panel.

**Ship.** One compound body of seven shapes (hull, cockpit, engine, nose, two wings, a ballast pod). Mass, ballast, ballast position and a wing imbalance set the mass distribution; the centre of mass (yellow dot, grey ring for the position the controller assumes) and the diagonal inertia are computed from the modules and set with `BODY_PARAM_CENTER_OF_MASS` and `BODY_PARAM_INERTIA`. 16 thrusters (position, direction, max thrust) can be scaled, one can be failed (known to the allocator), and thrusters on the left side can be degraded (unknown to the controller).

**Controller.** Attitude error is the quaternion difference `q_current^-1 * q_target` as a rotation vector in the body frame. `acc = Kp e + Ki integral(e) + Kd d(e)/dt` (filtered, no kick on target steps, integrator clamped and only active below 0.5 rad), scaled by the stock ship's inertia to a torque. A weighted least-squares allocator (pseudo-inverse, clamp, two sweeps of projected coordinate descent) maps the torque, plus a force when position hold is on, onto the one-directional thrusters. Thrust spools up with a 60 ms time constant, so high gains can excite oscillation.

**Test scenario for every candidate.** Level start, tumble of (0.30, -0.45, 0.35) rad/s, commanded attitude yaw 60, pitch 25, roll -35 (1.37 rad), 7 s horizon at 60 Hz. The target sliders do not change it, so results stay comparable.

**Objective** (lower is better), also shown in the help overlay:

```
J = ITAE / (theta0 * 1 s^2) + 10 * overshoot + 25 * sse / theta0 + 0.25 * effort / 3000 N*s
    + 20 if it never settles   + 500 if unstable
```

* ITAE: integral of t times the error angle. theta0: the step size. overshoot: peak error after first entering the 2 % band, as a fraction of theta0 (0 if the excursion stays inside the band). sse: mean error over the last 0.5 s. effort: sum of thrust times dt (N*s). Settling time: last time outside the 2 % band; "settled" needs the last 0.5 s inside the band. IAE, rise time, peak rate, simulated ticks and stability are also recorded.
* A run stops early when it has converged (error under 0.5 % of theta0 and rate under 0.005 rad/s for 0.75 s), is unstable (rate above 15 rad/s), or is stalled (still above 30 % of the step after 4 s). Early stops extrapolate the remaining time at the last error and thrust ("frozen tail"), which keeps ITAE comparable across runs.

**Search.** Cross-entropy method in log10(Kp, Ki, Kd) with a fixed seed. Generation 0 is uniform over Kp 0.3 to 30, Ki 0.001 to 10, Kd 0.2 to 30, and candidate 0 is the live gains (the baseline). Each later generation is drawn from a Gaussian fitted to the 6 best of the previous generation (smoothing 0.7/0.3, standard deviation floor 0.04 decades). Each generation is one batch of candidate worlds; every tick is one `space_step_batch`. `advance(budget)` takes as many ticks as fit in 6 ms per rendered frame, so the UI stays responsive and shows progress.

## 9. Automated tests

```
tools/run_tests.sh --filter=spacecraft_pid
```

| Test | Proves |
|---|---|
| `test_ship_mass_properties_reach_the_engine` | engine-reported mass, centre of mass and inertia equal the configured values; the saved blob restores the tumble exactly |
| `test_force_at_offset_produces_the_analytic_motion` | `body_apply_force` at an offset gives `dv = F/m dt` and `dw = I^-1 (r x F) dt`; forces do not persist across steps |
| `test_thruster_allocation_tracks_clamps_and_respects_failure` | torque requests are realised, saturation is clamped, a failed thruster is never commanded |
| (a) `test_candidate_evaluation_is_bit_exact_when_repeated` | same gains, same metrics, curve and trajectory bit for bit; different gains give different metrics |
| (a) `test_candidate_evaluation_is_independent_of_world_and_batch` | same metrics as batch member #3 of 6, stepped per world instead of batched, and from an independently built model |
| (b) `test_evaluation_does_not_affect_the_live_world` | a live ship flown 360 ticks with an optimiser run interleaved (before and after every step) has an identical physics hash and controller-state hash at every tick |
| (c) `test_optimiser_improves_a_bad_controller_and_the_best_settles` | best objective at least 10x better than the bad controller, stable, settles under 5 s, overshoot under 25 %, never worse across generations, and reproducible by a fresh evaluation |
| `test_optimiser_is_deterministic_and_independent_of_time_slicing` | same seed gives identical candidates and objectives whether run in one go or in 2.5 ms slices; another seed differs |
| (d) `test_configuration_changes_metrics_and_optimal_gains` | the same gains give a different objective on a ship with shifted centre of mass, and the search finds different best gains |
| (e) `test_all_candidate_worlds_are_freed` | spaces, bodies and shapes return to baseline after a finished and after a cancelled run |
| `test_snapshot_needs_physics_blob_and_controller_state` | gameplay state is part of the snapshot |
| `test_stabilise_kills_rotation_then_holds_attitude`, `test_position_hold_returns_the_ship` | the controller features work |
| (f) `test_scene_runs_showcase_and_cleans_up` | the scene runs its showcase, the live ship and its reference twin stay bit-identical, nothing leaks |

## 10. Using the approach in your own project

1. Write one function that builds your ship from its configuration (`SpacecraftSim.build_ship`), and one function that runs a controller tick (`pre_step`). Use them for the live ship and for tests.
2. To tune after the player edits the ship: build the initial conditions once, `space_save_state`, create N extra spaces with the same function, `space_restore_state` the blob into each, run `pre_step` for each and one `space_step_batch`, repeat.
3. Slice the work: step for a few milliseconds per frame and report progress.
4. Keep controller state in your own object and snapshot it with the physics blob.
5. Free the extra worlds when the search finishes or is cancelled.

## 11. Evidence

Run on 2026-12-03, `11th Gen Intel i7-11800H, 16 threads, shared/loaded` (load average about 12 to 17 during the runs; the numbers are noisy), editor (debug) build, Jolt. Command: `tools/run_tests.sh --json=build/results.json` (full suite: 30 passed, 0 failed; the 14 spacecraft tests passed).

| Measurement (from `test_*` metrics) | Value |
|---|---|
| Live ship vs reference, ticks compared bit-identically | 360 (physics hash and controller hash at every tick) |
| Optimiser slices interleaved with live ticks / candidate ticks simulated meanwhile | 632 / 4218 |
| Bad controller (Kp 1.2, Ki 0, Kd 0.15): objective, settles | 72.5, no |
| Best of 36 candidates (12 x 3): gains | Kp 6.61, Ki 0.146, Kd 4.61 |
| Best of 36: objective, settling, overshoot, steady-state error, ITAE, effort | 1.42, 2.55 s, 0.0 %, 0.26 deg, 1.17, 5801 N*s |
| Default search (16 x 5 = 80 candidates, run in a separate probe) | best J 1.24, Kp 10.7, Ki 0.085, Kd 5.43, settles in 1.80 s; 25292 candidate-ticks in 15.5 s |
| 36-candidate run: candidate-ticks, batch calls | 12125, 1257 |
| Throughput, end to end (controller in GDScript + physics) | about 1180 candidate-ticks/s |
| Throughput, inside `space_step_batch` only | about 1480 candidate-ticks/s (0.68 ms per world-step) |
| Wall-clock per evaluation / total for 36 | 285 ms / 10.2 s |
| One stand-alone evaluation | 179 ms for 208 ticks (860 us per tick) |
| Initial-state blob | 319 bytes |
| Configuration effect: same gains (8, 0.05, 4.4), objective stock / modified ship | 1.21 / 3.02 |
| Modified ship centre of mass shift | 0.73 m |
| Best gains stock / modified | (6.61, 0.146, 4.61) / (10.08, 0.106, 7.33) |

Screenshot (showcase: modified ship with ballast pod, finished optimisation, best gains applied, ship swinging to a new target): `docs/screenshots/spacecraft_pid.png`.

![showcase](../../docs/screenshots/spacecraft_pid.png)

What is engine functionality and what is application logic: manual stepping, batched stepping, save/restore, mass properties and force application are engine calls. The PID, thruster allocation, thruster lag, the objective, the metrics, the cross-entropy search and the time slicing are application code written for this demo.
