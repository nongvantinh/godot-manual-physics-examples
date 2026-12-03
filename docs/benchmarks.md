# Benchmarks

All numbers on this page are real wall-clock measurements taken with `Time.get_ticks_usec()` on the shipped binary. Nothing is estimated or synthesised. The raw results are in [`benchmarks/results/2026-12-03_i7-11800H.json`](../benchmarks/results/2026-12-03_i7-11800H.json).

## Methodology

- **Harness**: `benchmarks/run_benchmarks.gd`, run headless with `tools/run_benchmarks.sh` (writes `build/benchmarks.json` and prints these tables). `--quick` runs a reduced smoke version.
- **Worlds**: fresh `SimWorld`s from fixed recipes: a static floor plus N 0.8 m boxes on a grid, with sleeping disabled so every body is simulated each step. MANUAL spaces never sleep anyway (`docs/known_limitations.md` E13).
- **Warm-up**: 30–60 unmeasured steps per world before measuring.
- **Statistics**: every operation is timed individually. Tables report mean, p50 (median) and p95, and the JSON also includes max. "Steps/s" = 1e6 / mean µs. "× real time" = steps/s ÷ 60 (one tick = 1/60 s).
- **Environment**:

| | |
|---|---|
| Engine | Godot `4.8.dev.mono..ea3227b44`, debug/editor binary, single precision |
| Backend | Jolt Physics, physics on the main thread, Jolt velocity/position steps 10/2 |
| CPU | 11th Gen Intel(R) Core(TM) i7-11800H @ 2.30GHz, 16 hardware threads, Linux |
| Timestep | 1/60 s |
| Date | 2026-12-03T15:11:36 UTC |
| System load | load average before `4.84 5.12 8.70 7/5539 616583`, after `4.69 5.09 8.67 4/5533 616752` |

**Caveat.** The machine is shared. During development the load average was often 15–18 on 16 threads, and individual results varied by about 1.5–2× between runs at that load. This run was taken at a load average of about 4.8. Treat the numbers as representative of one machine, not as portable constants.

## Baselines and what is being compared

| Comparison | Baseline | Where |
|---|---|---|
| Accelerated vs normal-speed simulation | 60 ticks per second of real time | "× real time" column below |
| Batched vs single stepping | `space_step_safe` per space vs one `space_step_batch` | Table 2; equality of results in `test_single_vs_batched_stepping_bit_exact` |
| Original vs restored simulation | the same world stepped without restore | `test_snapshot_restore_replay_bit_exact` (bit-exact); cost in tables 3 and 5 |
| Original vs cloned simulation | source world | exact transfer: `test_cross_space_state_transfer_bit_exact`; `space_clone_state`: divergence measured in `test_clone_state_isolation_and_partial_fidelity` |

No comparison against stock Godot is made. Stock Godot cannot step a space manually or snapshot it, so there is no equivalent operation to time.

## 1. Step cost vs body count (one space, `space_step_safe`)

| bodies | mean µs | p50 | p95 | steps/s | × real time |
|---:|---:|---:|---:|---:|---:|
| 0 | 3.66 | 4.0 | 5.0 | 273224 | 4553.7 |
| 1 | 237.76 | 235.0 | 276.0 | 4206 | 70.1 |
| 10 | 302.53 | 299.0 | 380.0 | 3305 | 55.1 |
| 50 | 351.86 | 348.0 | 421.0 | 2842 | 47.4 |
| 100 | 385.11 | 375.0 | 466.0 | 2597 | 43.3 |
| 250 | 574.01 | 535.0 | 843.0 | 1742 | 29.0 |
| 500 | 850.03 | 801.0 | 1374.0 | 1176 | 19.6 |

An empty space costs a few µs. As soon as one dynamic body exists, a step has a floor of about 0.24 ms on this machine (more under load, up to about 0.45 ms at load average 17), which comes from the physics backend's multi-threaded job dispatch. Cost then grows slowly with body count. One world can therefore be simulated about 20–70× faster than real time, which is what makes the off-screen evaluations in demos 03, 04, 05 and 08 practical.

## 2. `space_step_safe` per space vs one `space_step_batch`

16 spaces × 20 bodies, 120 ticks.

| method | total ms | µs per space-step |
|---|---:|---:|
| `space_step_safe` × 16 | 604.8 | 315.0 |
| `space_step_batch` | 605.5 | 315.4 |

The two are equal within noise. `space_step_batch` saves the per-space sync handshake, which is essentially free when the physics server runs on the main thread (this project's configuration). Spaces are stepped sequentially either way (main-thread-only API), so aggregate throughput does not scale with the number of worlds. Demo 08 measures this up to 64 worlds.

## 3. Snapshot, exact transfer and clone cost vs body count

| bodies | blob bytes | save µs (p50) | restore µs (p50) | exact transfer µs (p50) | `space_clone_state` µs (p50) |
|---:|---:|---:|---:|---:|---:|
| 10 | 2419 | 7.0 | 3.0 | 10.0 | 7.0 |
| 50 | 10439 | 24.0 | 11.0 | 36.0 | 37.0 |
| 100 | 21319 | 22.0 | 12.0 | 34.0 | 52.0 |
| 250 | 50919 | 40.0 | 25.0 | 68.0 | 119.0 |
| 500 | 101139 | 93.0 | 61.0 | 150.0 | 291.0 |

Blobs are about 200 bytes per body. Saving and restoring 500 bodies costs about 0.15 ms, less than one physics step, so per-tick snapshots for rollback are affordable. **Exact transfer (save in A, restore in B) is cheaper than `space_clone_state` from 100 bodies up**, and it is bit-exact while `space_clone_state` is only partial.

## 4. Lifecycle

| operation | mean µs | p95 µs |
|---|---:|---:|
| create + free an empty space | 55.69 | 72.0 |
| create a 50-body world (incl. commit step) | 595.07 | 710.0 |
| free a 50-body world | 63.67 | 80.0 |

After all lifecycle benchmarks, the live counters were `0` spaces and `0` bodies, so nothing leaked. Memory per live space (about 13 MB with default Jolt limits) is measured by demo 08.

## 5. Restore + re-simulate (rollback window, 30-body world)

| re-simulated ticks | mean µs | p95 µs | µs per tick |
|---:|---:|---:|---:|
| 1 | 285.0 | 386.0 | 285.0 |
| 5 | 1317.3 | 1376.0 | 263.5 |
| 10 | 3026.87 | 3504.0 | 302.7 |
| 30 | 9834.8 | 11264.0 | 327.8 |
| 60 | 19771.83 | 22849.0 | 329.5 |

A rollback costs one restore plus one step per re-simulated tick. At about 0.3 ms per tick, re-simulating about 50 ticks fits in one 16.7 ms frame on an idle machine. Under heavy load the demos measured more: about 1 ms for 1 frame up to 16 ms for 15 frames in demo 02 (which adds GDScript gameplay per tick), and about 12–26 ms for 20–30 ticks in demo 01 (two prediction worlds, players and crates). Those per-demo numbers are in each demo's README.

## Demo-level measurements

Each demo records its own measured numbers in its README (section 11, "Evidence") and in the JSON test report (`tools/run_tests.sh --json=…`):

| Demo | Headline measurement (test run under load average about 15–17) |
|---|---|
| 01 Multiplayer prediction | snapshot 6.6 KiB, save about 35 µs, restore about 64 µs; reconciliation re-simulation 12–26 ms for 20–30 ticks |
| 02 Fighting game rollback | rollback avg 9.4 ms (p95 16.4 ms), max depth 10 frames; blob 1.7 KiB |
| 03 Trajectory prediction | 240-step (4 s) prediction about 86–136 ms, about 1,800–2,900 steps/s |
| 04 Spacecraft PID | about 1,180–1,480 candidate-ticks/s; 80-candidate search about 15 s |
| 05 Vehicle benchmark | 28 scripted runs (327 s of driving) in 7–15 s wall, 22–46× real time |
| 06 Time manipulation | seek = restore (about 70–150 µs) + re-execution (about 4 ms for K = 10) |
| 07 Determinism | 5,000-step extended run with periodic restore checks: 7.3 s |
| 08 Batch simulation | aggregate about 1,300–3,500 world-ticks/s, flat from 1 to 64 worlds; about 13 MB per space |
