# Determinism Laboratory

An interactive laboratory that checks the correctness of the custom manual-stepping physics instead of trusting it. 13 scenarios x 7 comparisons, per-tick state hashes, a first-divergence report that names the object, two worlds side by side with divergent bodies in red, and a results grid. Read [GUARANTEES.md](GUARANTEES.md) for exactly what is and is not claimed.

![Determinism Laboratory](../../docs/screenshots/determinism.png)

## 1. What this demonstrates

Repeatable simulation is essential for rollback, replay and reliable testing. This laboratory compares observable state at each tick across stepping schedules, state restoration and independent worlds. It reports divergences and distinguishes exact matches from tolerance matches.

## 2. Why automatically stepped physics makes it hard

When the engine advances physics on its own schedule you cannot re-run a span of ticks, cannot compare two runs tick by tick, and cannot say which tick, which body and which property diverged first. There is no controlled way to ask "does restoring and replaying reproduce the same world?".

## 3. How this engine build solves it

Each world is a physics space in MANUAL stepping mode that only advances when the demo says so. The same recipe builds as many identical worlds as needed; they can be stepped one by one or in batches, saved, restored, transferred and cloned, and every tick can be fingerprinted and compared.

## 4. Custom APIs used

| Call | Where |
|---|---|
| `space_set_stepping_mode(MANUAL)` | `SimWorld._init` (every lab world) |
| `space_step_safe` | reference world A, single-step schedule |
| `space_step_batch` | comparison "Batch": groups of 1 to 3 worlds in six rotating patterns |
| `space_save_state` / `space_restore_state` | "Restore", "Xfer", "Isolation", "Life", "Long" (`DetSim.snapshot/restore/copy_exact_from`) |
| `space_clone_state` | "Clone" (`DetSim.clone_partial_from`) |
| `space_get_feature` | a comparison reports UNSUPPORTED when the backend says NONE (`DetRun._setup`) |
| `space_flush_queries` | `DetSim.post_tick` (area callbacks and body state callbacks) |

```gdscript
# DetSim: the one gameplay code path used by reference, replay, clones and tests
func step_single() -> DetObs:
    pre_tick()               # scripted inputs, a pure function of the tick
    world.step()             # space_step_safe
    return post_tick()       # flush callbacks, record the observation
```

## 5. Physics state vs gameplay state

A snapshot is `{tick, blob, game}`. The blob (engine) holds bodies, velocities, sleeping flags, joints. `game` (a Dictionary) holds what the engine does not: pool membership and spawn times, character controller flags, area `inside` set, the agitation switch. `DetSim.restore` restores both and then re-applies gameplay-side body configuration (collision layer, mask and gravity scale of pooled bodies are not in the blob). Restoring only one of the two is a bug the lab would show as a mismatch.

## 6. Resource ownership and cleanup

Every `DetSim` owns one `SimWorld`; `DetRun.free_run()` frees A, B, batch mates; the scene frees the run in `_exit_tree()`. Bodies, joints and areas are freed before shapes and the space (freeing a space that still contains bodies crashes this build). `SimWorld` live counters must return to baseline: the test runner checks it after every test, and the Life comparison checks it per run.

## 7. Limitations (verified)

* `space_clone_state` is PARTIAL and diverges in all 13 scenarios; on the kinematic platform it produced a zero position and non-finite velocity on the destination body right after the clone.
* Contact counts and the sleeping bodies' contact counts are not part of the snapshot. Counts of sleeping bodies are recorded as "not meaningful" (-1); counts read right after a restore are excluded from that one comparison.
* Raw area monitor events are not restored: after a restore the enter/exit events of the replay can be missing or spurious (comparisons of the Areas scenario show MISMATCH confined to the event record). The "restore-safe derived events" switch computes them from a shape query and is EXACT.
* Query result order depends on the broadphase layout, which a snapshot does not restore; queries are compared as sets.
* MANUAL spaces never sleep on their own (verified, `test_manual_space_never_sleeps_but_auto_mode_does`). The Sleeping scenario puts bodies to sleep with a scripted policy at tick 100; sleeping state is snapshotted and bodies wake on contact.
* Not verified: other binaries, compilers, CPU architectures, operating systems, Jolt settings, `dt`, precision builds, the GodotPhysics backend. See GUARANTEES.md.
* "Long" in the grid uses 600 ticks; the 5000-step run is a dedicated test.

## 8. Reproducing it

Open `demos/determinism/main.tscn` (F6) or use the launcher. Pick a scenario and a comparison; the run animates (speed slider). Controls: Space pause, N step, I inject the 1e-6 perturbation now, G run all checks, Tab hide panels, right-drag orbit, wheel zoom. Everything is deterministic: scenarios use fixed seeds inside their recipes and tick-keyed scripted inputs. Tolerance slider: 1e-9 .. 1e-2. "Inject 1e-6 perturbation" shows first-divergence detection; "Areas: restore-safe derived events" switches the area workaround on.

Scenarios: falling bodies, stacks (tower and pyramid hit by balls), balls in a box, friction ramp, restitution 0..1, pin-joint chains, sleeping/waking, kinematic platform, velocity-driven character pushing crates, physics queries (6 rays, shape, point, shape cast per tick), contact counts, area events, pool spawn/despawn.

## 9. Automated tests

```
tools/run_tests.sh --filter=determinism
```

| Test | Proves |
|---|---|
| `test_matrix_batch` | single step vs `space_step_batch` mixed schedule: 13/13 EXACT, batch mates equal their own references |
| `test_matrix_snapshot_restore`, `_clone_exact`, `_lifecycle`, `_extended` | restore, exact transfer, create/clone/restore/destroy cycles and periodic restore/replay: EXACT in 12/13 (Areas raw: events only, known issue) |
| `test_matrix_isolation` | mutated clones leave the source bit-identical (state hash, blob bytes, tick) and an untouched reference still matches: 13/13 |
| `test_matrix_clone_partial_is_reported_not_assumed` | `space_clone_state` diverges (13/13) and is reported, never claimed equal |
| `test_areas_derived_events_are_restore_safe`, `test_areas_raw_events_recorded_per_tick` | derived events EXACT under restore/transfer; raw events delivered once per tick |
| `test_sleeping_scenario_sleep_flag_snapshot_and_wake` | sleeping flags in snapshots, wake on contact, replay across the wake-up exact |
| `test_manual_space_never_sleeps_but_auto_mode_does` | the engine behaviour the sleeping scenario works around |
| `test_first_divergence.gd` (5 tests) | injected 1e-6 perturbation: first divergent tick == injection tick, correct body ordinal, tag, property and error size in all 13 scenarios and 5 comparison kinds; restore repairs it; no false positives |
| `test_lifecycle_cycles_return_to_baseline_and_memory_is_bounded`, `test_create_and_free_whole_worlds_for_every_scenario` | counters at baseline, bounded memory growth |
| `test_extended_5000_steps_periodic_restore_replay_exact`, `_second_scenario_...` | 5000 steps, 19 restores, no NaN, no blow-up, replays exact; joints and kinematic bodies too |
| `test_cross_process_hash_of_every_scenario_matches` | identical hash in a separate engine process, all 13 scenarios |
| `test_scene_runs_and_cleans_up` | the scene opens, runs the showcase, frees every world |

## 10. Using the approach in your own project

Write the gameplay as one `simulate_tick(world, game, inputs)` function with tick-keyed inputs. Build worlds from a recipe function. Keep `{tick, blob, game}` as your snapshot unit. Before trusting a replay, run your own version of the matrix: reference vs batch, restore and replay, exact transfer, and a long run, and fingerprint every tick. Copy `det_obs.gd`, `det_compare.gd` and `det_run.gd` as a starting point.

## 11. Evidence

Run on 2026-12-03, machine 11th Gen Intel i7-11800H, 16 threads, shared and heavily loaded (timings are noisy). Command: `tools/run_tests.sh --filter=determinism --json=build/det.json`. Result: 22 passed, 0 failed, 6 known engine issues, 57.2 s total.

* Matrix (90 ticks per cell; Life 12 cycles; Long 300 ticks): Batch 13/13 EXACT (4.1 s), Restore 12/13 (1.5 s), Xfer 12/13 (1.3 s), Isolation 13/13 (2.7 s), Life 12/13 (1.4 s), Long 12/13 (5.5 s); the one non-exact cell in each is Areas in raw mode (events only). Clone: 13/13 diverge.
* First divergence: injected at tick 40, reported at tick 40 with the correct body in 13/13 scenarios.
* 5000-step run (balls in a box, 19 restore/replay checks, all exact): 7.3 s wall, max speed 8.4 m/s, median step 376 us (first quarter) vs 437 us (last quarter), max |position| 7.0 m.
* Lifecycle: 60 cycles (3 transient worlds each, 180 created and freed): counters back at baseline, memory growth 386 B per cycle in the second half (bounded, below the 4096 B limit). 78 whole-world create/free cycles: total growth 104 B.
* Cross-process: 13/13 scenarios give identical hashes in a separate process.
* Snapshot size of the stacks scene (21 bodies): about 7.6 KiB; save about 53 us, restore about 30 us (single samples from the screenshot session).
* Scene test: 161 ticks compared, no leak.

Screenshot: `docs/screenshots/determinism.png` (stacks x space_clone_state; the grid was filled by a quick matrix of 60 ticks / 8 cycles).
