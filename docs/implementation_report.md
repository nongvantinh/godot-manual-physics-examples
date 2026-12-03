# Implementation report

Status as of 2026-12-03, engine binary `4.8.dev.mono..ea3227b44` (Jolt, Linux x86_64).

## 1. What was implemented

| Area | Deliverable |
|---|---|
| Launcher | `launcher/`: eight demo cards (capability, APIs, preview), live `space_get_feature` report, validated / partial / unsupported capability legend, documentation links |
| Demos | Eight complete, interactive demos under `demos/<id>/`, each F6-runnable, reachable from the launcher, with its own simulation core, scene, README (11 sections), tests and screenshot |
| Shared infrastructure | `SimWorld` (one MANUAL space with explicit API usage, exact transfer, lifecycle accounting), `Scenarios`, `StateCompare`, `RollingStat`, `LossyChannel`, `WorldView`, `Trail`, `LineGraph`, `DemoShell`, theme and palette |
| Validation | Headless runner with leak checks and JSON output (`tools/run_tests.sh`), engine contract tests, integration and navigation tests, graphical tour (`tools/visual_tour.sh`), screenshot tool, benchmark harness, opt-in self-hosted CI workflow |
| Documentation | `README.md`, `docs/engine_api.md`, `docs/known_limitations.md`, `docs/benchmarks.md`, `docs/demo_authoring_guide.md`, `demos/determinism/GUARANTEES.md`, per-demo READMEs |

## 2. Verified results

### Automated tests (latest full run)

`tools/run_tests.sh --json=build/test-results.json`: **138 passed, 0 failed, 7 known engine issues**, 232 s.

| Area | Tests | Failed |
|---|---:|---:|
| Engine contract (`tests/engine`) | 17 | 0 |
| Launcher and integration (`tests/integration`) | 4 | 0 |
| 01 multiplayer_prediction | 13 | 0 |
| 02 fighting_game_rollback | 15 | 0 |
| 03 trajectory_prediction | 13 | 0 |
| 04 spacecraft_pid | 14 | 0 |
| 05 vehicle_benchmark | 13 | 0 |
| 06 time_manipulation | 10 | 0 |
| 07 determinism | 22 | 0 |
| 08 batch_simulation | 17 | 0 |

After every test the runner checks that live spaces, bodies, shapes, joints and areas returned to their pre-test values, so every passing test is also a resource-cleanup test. "Known engine issues" are verified engine limitations that are reported rather than hidden (see §4); they do not fail the run.

### Graphical validation

`tools/visual_tour.sh --rounds=2` drives the real launcher in a rendered window. It opens every demo through the launcher, runs its showcase scenario, returns via the same code path as Esc, and repeats. Result: **0 failures over 16 transitions; 2,002 physics spaces created and 2,002 freed.** Screenshots in `docs/screenshots/` come from this tour or the demo's scripted scenario (`tools/capture.sh`).

### Correctness evidence (highlights)

- Bit-exact: single vs batched vs raw stepping; save → restore → replay; exact transfer into identically built worlds; separate-process reproducibility (`tests/engine`).
- Demo 01: under 180 ms ± 40 ms, 8 % loss and 10 % reordering, clients converge **bit-exactly** to the server after pushing crates. The server equals a network-free reference and is never mutated by reconciliation.
- Demo 02: rollback with 8-frame-delayed remote input ends bit-identical to a perfect-input reference. Each hit effect fires once across 163 rollbacks, and rollback flips hit ↔ miss ↔ block.
- Demo 03: the real flight equals the predicted flight bit-exactly every tick (bounces, moving gate, pushed bodies). Prediction leaves the live world byte-identical.
- Demo 04: the live ship is bit-identical with or without the optimiser running, and the optimiser improves a bad controller about 51×.
- Demo 05: off-screen benchmark runs are bit-repeatable, and batched runs match stand-alone runs. The drivable live world is untouched.
- Demo 06: rewinding and replaying reproduces the original future bit-exactly for snapshot intervals 1/5/10/30. Branches are exact on switch-back.
- Demo 07: 13 scenarios × 7 comparisons. Injected 1e-6 errors are located at the exact tick and body. `space_clone_state` divergence is reported, not hidden.
- Demo 08: worlds at independent rates equal solo references. Forks start bit-identical, and the AI agent's live shot equals its prediction.

### Performance (see `docs/benchmarks.md`)

Snapshot of 500 bodies: about 93 µs save, about 61 µs restore, about 100 KB. One world simulates 20–70× faster than real time. Rollback costs about 0.3 ms per re-simulated tick on an idle machine. Space create + free: about 56 µs (empty). Each space holds about 13 MB with default Jolt limits. `space_step_batch` gives no measurable speed-up over per-space stepping in this configuration.

## 3. Capability coverage

The following table links each demonstration to its engine APIs, automated tests and observed results.

| Capability | Demo | Engine API | Automated test(s) | Measured / observed evidence |
|---|---|---|---|---|
| Client-side prediction and server reconciliation | 01 | `space_set_stepping_mode`, `space_step_safe`, `space_save_state` → `space_restore_state` into the client's prediction world | `test_b_bad_preset_converges_bit_exactly`, `test_a_zero_latency_prediction_equals_server_every_tick`, `test_c_reference_simulation_equals_server`, `test_d_reconciliation_never_mutates_the_server`, `test_f_redundancy_survives_twenty_percent_loss` | EXACT convergence after 19 reconciliations under "Bad"; re-simulation 12–26 ms; snapshot 6.6 KiB |
| Fighting-game rollback and historical hit detection | 02 | `space_save_state` ring buffer, `space_restore_state`, `intersect_shape` on the rolled-back space | `test_rollback_final_state_equals_reference`, `test_no_duplicate_damage_events_or_effects`, `test_scripted_hit_becomes_miss`, `test_scripted_miss_becomes_hit`, `test_rollback_depth_0_to_15_converges_exactly` | Bit-identical to reference; 18 events, each spawned once over 163 rollbacks; rollback avg 9.4 ms |
| Future trajectory prediction with bouncing rigid bodies | 03 | save → restore into a prediction space, `space_step_safe` × N, contact reporting | `test_a_actual_flight_equals_prediction_bit_exactly`, `test_b_prediction_does_not_modify_live_world`, `test_c_disturbance_after_launch_diverges_from_that_tick`, `test_e_moving_obstacle_predictions_are_exact` | 0.0 m error over 240 ticks; 4 s prediction in about 86–136 ms |
| PID controller auto-tuning in extra physics worlds | 04 | independent spaces, `space_restore_state` of a shared initial state, `space_step_batch` | `test_optimiser_improves_a_bad_controller_and_the_best_settles`, `test_evaluation_does_not_affect_the_live_world`, `test_candidate_evaluation_is_independent_of_world_and_batch`, `test_configuration_changes_metrics_and_optimal_gains` | J 72.5 → 1.42 (≈51×), settling 2.55 s; about 1,200–1,500 candidate-ticks/s |
| Off-screen benchmarking of customised vehicles | 05 | off-screen spaces, per-space ray queries, `space_step_batch` | `test_repeated_runs_are_bit_identical`, `test_batch_stepping_equals_stand_alone_runs`, `test_benchmark_does_not_disturb_live_world`, `test_more_power_is_faster_and_stronger_brake_stops_shorter` | 28 runs (327 s of driving) in 7–15 s; 22–46× real time |
| Time control, rewind and replay | 06 | periodic `space_save_state`, `space_restore_state`, deterministic re-execution | `test_restore_and_replay_reproduces_original_future_exactly`, `test_different_input_creates_branch_and_switching_back_is_exact`, `test_pool_spawn_destroy_survive_rewind`, `test_seek_backward_then_forward_is_identical` | EXACT at tick 300 for K = 1/5/10/30; seek about 0.1 ms restore + re-execution |
| Multiple independent / accelerated / off-screen worlds | 08 | `space_create` × N, `space_step_batch`, save → restore forks | `test_worlds_are_independent`, `test_rate_multipliers_match_reference_ticks`, `test_forks_start_identical_and_leave_source_unchanged`, `test_agent_live_shot_matches_prediction`, `test_headless_entry_point_prints_valid_json` | Flat about 1.3–3.5k world-ticks/s from 1 to 64 worlds; about 13 MB per space |
| Determinism and state comparison | 07 | all state APIs | `test_matrix_*`, `test_injected_perturbation_detected_at_exact_tick_in_every_scenario`, `test_cross_process_hash_of_every_scenario_matches`, `test_extended_5000_steps_periodic_restore_replay_exact` | 74 exact cells; clone_state diverges as documented; same-binary cross-process hashes equal |

## 4. Remaining limitations

Full list with evidence: `docs/known_limitations.md`. The most important:

1. `space_restore_state` into a mismatched space returns `false` but can partially mutate it (contradicts the class reference).
2. Exact cross-space transfer is verified behaviour, not a documented contract (pinned by a test).
3. `space_clone_state` is partial: later steps diverge, and non-finite values were seen with a kinematic body.
4. Area overlap bookkeeping, contact counts and query result order are not reproduced by a restore.
5. MANUAL spaces never sleep.
6. Stepping is main-thread only, so there is no concurrent stepping of independent worlds.
7. Per-step overhead of about 0.24–0.45 ms limits acceleration; about 13 MB per space.
8. Determinism is verified only for the same binary, machine, settings and dt; it is not claimed across platforms or builds.
9. Re-simulation of 15+ frames in GDScript gameplay can approach one frame budget (demos 01 and 02 under load).

## 5. Implementation choices

| Area | Implementation | Reason |
|---|---|---|
| Physics nodes (`RigidBody3D`, `CharacterBody3D`, `VehicleBody3D`) | Simulation worlds use server-level bodies drawn by `WorldView`; players are velocity-driven rigid capsules; the vehicle is a custom raycast vehicle | Node transforms lag one manual step behind the server; exact transfer requires explicit creation order; server-level code shows the APIs directly and runs identically off-screen |
| Fighting game "2D" | 3D Jolt constrained to a side-view plane | 2D snapshots are only PARTIAL (GodotPhysics2D); the complete implementation is Jolt 3D |
| Object creation/destruction under rollback | Fixed pools: bodies are moved in and out of play | Restore requires an identical body set (limitations E1, E2) |
| "Clone" for speculative worlds | Exact transfer (save in A → restore in B) instead of `space_clone_state` | `space_clone_state` is partial; exact transfer is bit-exact and cheaper from 100 bodies up |
| Separate server/client processes (demo 01) | Implemented over localhost UDP (`run_udp_demo.sh`) but validated by a manual smoke run, not an automated test; the interactive demo uses an in-process seeded link | Reproducible adverse conditions in tests |
| Concurrent batch simulation | Sequential scheduling on the main thread | The API is main-thread only (verified) |
| Sleeping/waking scenario (demo 07) | Uses an explicit sleep policy | MANUAL spaces never sleep |

## 6. How to reproduce everything

```bash
cp tools/local.env.example tools/local.env   # set GODOT_BIN to the shipped binary
tools/run_tests.sh --json=build/test-results.json
tools/run_benchmarks.sh
tools/visual_tour.sh --rounds=2
```
