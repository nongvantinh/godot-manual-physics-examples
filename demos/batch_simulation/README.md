# Batch simulation: independent, accelerated and off-screen worlds

![Batch simulation](../../docs/screenshots/batch_simulation.png)

Six independent worlds at mixed rates (1x, 4x, 0.5x, 16x, 1x, stopped) on one stage, six speculative forks of W0 below them, and a measured throughput graph. Everything on screen is a separate `PhysicsServer3D` space in MANUAL stepping mode.

**Important, stated up front: the worlds run sequentially on the main thread, they do NOT run concurrently.** Every `space_*` call is main-thread only in this engine build (a call from a worker thread is rejected; see `tests/engine` and `test_batch_step_from_worker_thread_is_rejected`). `space_step_batch` steps its spaces one after another under a single sync/end_sync handshake. It saves handshakes, not CPU cores. "Accelerated" in this demo means *scheduled stepping faster than real time*, not parallel execution.

## 1. What this demonstrates

Independent simulations let a game evaluate many possible outcomes without advancing its live world. This example shows per-world scheduling, speculative state transfer, off-screen execution, automated shot selection and measured scaling.

## 2. Why automatically stepped physics makes it hard

Godot steps the default physics world once per physics frame and gives you no way to ask "what happens in 300 ticks, in 40 copies of this scene?". The usual workarounds are a second engine in C#, or a custom physics "env" that does not match the real one. Each candidate or experiment needs its own world, and the engine's own loop must not advance it.

## 3. How this engine build solves it

- `space_set_stepping_mode(space, MANUAL)` makes the engine's loop skip a space, so each world advances only when the application says so.
- `space_step_safe` and `space_step_batch` give bit-identical results (verified in `tests/engine`, and again here by hash, test f).
- `space_save_state` / `space_restore_state` between two spaces built by the same recipe gives exact copies. That is what makes forks, exact per-world reset and speculative candidates cheap to create.
- Spaces can be created and freed at runtime, and queries and stepping are per space.

## 4. Custom APIs used

All through `SimWorld` (`shared/physics/sim_world.gd`), which keeps the calls visible:

```gdscript
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
PhysicsServer3D.space_step_safe(space, dt)           # one world, full handshake
PhysicsServer3D.space_step_batch(rids, dt)           # many worlds, one handshake, serial
PhysicsServer3D.space_save_state(space)              # blob
PhysicsServer3D.space_restore_state(other_space, blob)  # same recipe => exact
```

Excerpts from this demo. The scheduler (`batch_sim.gd`) earns each world `rate` ticks per frame and runs the due ticks in rounds, one `step_batch` per round:

```gdscript
bw.acc += bw.rate                 # 0, 0.5, 1, 4, 16 ticks per frame
var d := int(floor(bw.acc))       # whole ticks due this frame
...
SimWorld.step_batch(batch, dt)    # round r: every world that still owes > r ticks
```

Fork (`BatchSim.fork`): one `save_state`, then K worlds built by the same recipe, each restored from the blob and given a different impulse:

```gdscript
var blob := src.world.save_state()
f.world = BatchRecipes.build(src.kind, src.bodies_n, src.seed_value, "fork%d" % j)
f.world.restore_state(blob)       # bit-identical start (start_hash == source hash)
f.world.apply_impulse(probe, dir * magnitude)
```

Cannon agent (`cannon_agent.gd`): M candidate worlds, state copied from the live world, one shot applied to each, all stepped off-screen with one `space_step_batch` per tick, best chosen, then fired in the live world.

**Engine functionality** here is: manual stepping, `space_step_batch`, state save/restore, the main-thread restriction. **Application-level logic** is: the per-world rate accumulator, the step budget and debt, the fork action, the cannon agent and its scoring, the grid layout, the benchmark harness.

## 5. Physics state vs gameplay state

A world's snapshot here is `{tick, physics blob}` plus the scheduling state kept in `BatchWorld`: rate, pause flag, fractional accumulator, horizon, and for a fork the action (probe body and impulse). `restore_state` restores physics only, so `BatchWorld.reset()` also restores `tick`, clears the accumulator and re-applies the fork action. The agent's gameplay state is its candidate list and the chosen shot.

## 6. Resource ownership and cleanup

- Every world is a `SimWorld`; `BatchSim` owns the main and fork worlds and frees them in `clear()`. The cannon agent frees all candidate worlds as soon as planning finishes (it keeps only trajectories and final hashes). `main.gd` frees everything in `_exit_tree()`.
- Free order is bodies, shapes, then the space (`SimWorld.free_world`). Freeing a space with bodies still in it crashes this build.
- Spaces are not cheap in memory: see the evidence below (about 13 MiB of static memory per live space measured with 12 to 14 bodies).
- The test runner fails any test whose live counters do not return to baseline, and `tools/capture.sh` prints a LIFECYCLE line (all zeros after the scene closes).

## 7. Limitations (only verified ones)

- **No concurrency.** All `space_*` calls are main-thread only; stepping is sequential. Aggregate throughput does not grow with the number of worlds (measured below: it stays flat, around 1.3k to 2.5k world-ticks/s here).
- Per-step cost has a fixed overhead of roughly 0.4 to 0.6 ms per awake world on this machine, so small worlds are dominated by it.
- **Jolt warning (non-fatal, intermittent).** "Jolt Physics job system exceeded the maximum number of jobs. This should not happen. Please report this. Waiting for jobs to become available..." was reproduced with `space_step_batch`: once per process, at 48 and 64 worlds in the first runs; 0 at 16 and 32 worlds and 0 in per-world `space_step_safe` runs with 32 and 64 worlds; then also once with only 4 worlds during a test run on the loaded machine, and 0 at 64 worlds in the final test run. It is therefore timing dependent, not a fixed threshold. Results were unaffected (hashes equal to the per-world run).
- A blob only restores into a space built by the same recipe (verified in `tests/engine`; this demo relies on it and tests it).
- Static memory per live space is large (below). 64 worlds with 12 bodies raised static memory from 59,177,758 to 901,054,666 bytes (about 840 MB) in one headless measurement.
- A very large grid is limited by rendering and by node count (64 worlds x 40 bodies is 2560 meshes), not by this demo's scheduler.
- Numbers are from a shared, loaded machine and are noisy. No cross-platform or cross-build determinism claim is made; the child-process test only shows identical hashes on this machine.

## 8. Reproducing it

Run `demos/batch_simulation/main.tscn` (F6) or use the launcher.

| Control | Action |
|---|---|
| left click | select a world cell (grid mode) |
| Space | pause / resume the selected world |
| Q / E | lower / raise the selected world's rate (0x, 0.5x, 1x, 4x, 16x) |
| X | reset the selected world (exact restore from its own initial blob) |
| F | fork K worlds from the selected world |
| P | cannon agent: plan M candidates and fire the best |
| R | rebuild everything, Tab hide panels, F1 help, Esc launcher |

Left panel: independent worlds (1 to 64), bodies per world, scenario (`rain`, `stack`, `ramp`), horizon in ticks, fixed timestep (30/60/120 Hz), rate preset, visualisation (grid / focus selected / off-screen stats only), step call (`space_step_batch` vs `space_step_safe` per world), step budget (unlimited, world-tick cap, time budget per frame), fork count and horizon, cannon candidates and horizon, benchmark buttons. Seeds: world `i` uses seed `1000 + i`.

Showcase scenario (screenshot): `tools/capture.sh res://demos/batch_simulation/main.tscn out.png 240 run_showcase_scenario`. Cannon scenario: `... 100 run_cannon_scenario`.

Headless batch (no window, prints one JSON object, exits):

```
godot --headless --path . -s res://demos/batch_simulation/headless_batch.gd -- \
    --worlds=16 --bodies=12 --ticks=300 --recipe=rain --mode=batch [--scaling] [--cycles=20]
```

Options: `--worlds` 1..64, `--bodies`, `--ticks`, `--recipe=rain|stack|ramp`, `--mode=batch|safe`, `--dt`, `--seed`, `--scaling` (1,2,4,...,64 worlds, batch vs per-world), `--cycles=N` (create/destroy memory). The last stdout line starting with `{` is the JSON: config, total ticks, wall time, aggregate and per-world ticks/s, body-steps/s, create and free cost per world, static memory before/built/after, final hashes, live counters.

## 9. Automated tests

`tools/run_tests.sh --filter=batch_simulation` (full suite: `tools/run_tests.sh`).

| Test | Proves |
|---|---|
| `test_worlds_are_independent` (a) | A steps at 1x, B paused, C reset mid-run, D at 4x: each world's hash equals a standalone reference world stepped the same number of ticks |
| `test_rate_multipliers_match_reference_ticks` (b) | After 30 frames the 0x/0.5x/1x/4x/16x worlds took 0/15/30/120/480 ticks and equal reference worlds stepped that many ticks |
| `test_horizon_finishes_worlds`, `test_step_budget_leaves_debt_without_losing_ticks` | Worlds stop exactly at the horizon; a tick cap is respected, starvation is fair, debt is tracked, and each world still equals a reference at the ticks it actually received |
| `test_forks_start_identical_and_leave_source_unchanged` (c) | Forks start with the source's hash, the source's hash and tick are unchanged after the forks advanced, each fork equals the source continued with the same impulse, five actions give five different outcomes |
| `test_fork_reset_restores_start_and_action` | A reset fork reproduces its outcome exactly |
| `test_agent_live_shot_matches_prediction` (d) | The chosen live shot reproduces the prediction: every one of 151 trajectory samples is bit-identical and the final hash equals; planning leaves the live world untouched; all speculative worlds are freed |
| `test_agent_planning_can_be_time_sliced` | Time-sliced planning (1 µs budget per slice) picks the same shot and final state as one-shot planning |
| `test_create_destroy_cycles_return_to_baseline` (e) | Live spaces, bodies and shapes return to baseline after each of 12 cycles; memory growth per cycle is reported as a metric |
| `test_batched_equals_per_world_stepping` (f) | `space_step_batch` and per-world `space_step_safe` under the scheduler give identical hashes with mixed rates |
| `test_scaling_run_records_throughput` (g), `test_memory_per_space_is_measured` | Throughput and memory are recorded as metrics; batch and per-world hashes are equal at every world count |
| `test_batch_step_from_worker_thread_is_rejected` | `space_step_batch` from a worker thread does not step (main-thread only) |
| `test_headless_entry_point_prints_valid_json` (h) | `headless_batch.gd`, run via `OS.execute`, exits 0, prints valid JSON with the right totals, frees every space, and its combined hash equals the in-process run |
| `test_jolt_job_system_warning_at_many_spaces` | Records (does not assert) whether the Jolt warning appears with 64 worlds; the run must still exit 0 |
| `test_scene_runs_showcase_and_cleans_up` (i), `test_scene_cannon_workload_plans_fires_and_verifies` | The scene loads, runs the showcase, shows 6 forks, closes with no leak; the cannon workload plans, fires and its own verdict is EXACT |

## 10. Using the approach in your own project

1. Write each world as a recipe function (same bodies, same order, seeded).
2. Create worlds with `space_set_stepping_mode(MANUAL)` and call `space_step_batch` from your own scheduler. Keep a per-world fractional accumulator for different speeds, and a budget so a frame cannot run away.
3. For "what if" questions, build a speculative world with the recipe, `save_state` the live world once, `restore_state` it into the speculative worlds, apply the action, step, read the outcome, free the world.
4. Budget memory: measure `OS.get_static_memory_usage()` for your own scene before creating 64 spaces.
5. Do not expect parallelism from this API: it is a way to schedule, not a thread pool.

## 11. Evidence

Date 2026-12-03, machine `11th Gen Intel i7-11800H, 16 threads, shared/loaded`, custom engine `v4.8.dev.mono..ea3227b44`, Jolt Physics. Command: `tools/run_tests.sh --filter=batch_simulation --json=build/batch.json` (17 passed, 0 failed; full suite `tools/run_tests.sh` 33 passed, 0 failed). Screenshot: `docs/screenshots/batch_simulation.png`.

Timings are wall-clock on a loaded machine and noisy; treat them as orders of magnitude.

| Measurement | Value (from the run) |
|---|---|
| Ticks after 30 frames at 0x / 0.5x / 1x / 4x / 16x | 0 / 15 / 30 / 120 / 480, each hash equal to a solo reference |
| Fork outcome probe displacement (5 forks, m) | 11.39, 11.39, 11.39, 6.93, 7.90 (5 distinct final hashes) |
| Cannon agent, 32 candidates x 150 ticks (4800 world-ticks) | best 42.5 deg @ 17.0 m/s, score 8.37 (mean candidate score -4.80); planning 3680 ms in that run (about 1300 world-ticks/s); live shot equals prediction, all 151 samples bit-identical |
| Scaling test (30 ticks, 8 bodies/world), aggregate world-ticks/s, `space_step_batch`, 1/4/16 worlds | 10854 / 2007 / 2071 (the 1-world figure is a noisy outlier: 92 µs per tick versus about 500 µs for the others) |
| Same, per-world `space_step_safe` | 1483 / 1915 / 2209 |
| Body-steps/s, 16 worlds, batch | 26919 (counts all bodies incl. ground and walls) |
| Larger headless sweep, 120 ticks, 12 bodies, worlds 1/2/4/8/16/32/64, batch world-ticks/s | 1452 / 1287 / 1940 / 1877 / 1801 / 2458 / 2047 |
| Same sweep, per-world `space_step_safe` | 1578 / 1394 / 1670 / 1582 / 2119 / 2165 / 1870 |
| Handshake saving of `space_step_batch` | no consistent saving: the two modes are within noise of each other in the sweeps above (batch faster at 4, 8, 32, 64 worlds, slower at 1, 2, 16). The handshake is cheap when the physics server is not threaded |
| Static memory per live space (8 worlds x 10 bodies, after 3 steps) | 13,137,832 bytes (about 12.5 MiB) |
| Static memory after free vs before | +203,328 bytes (8 worlds) |
| 12 create/step/destroy cycles x 8 worlds | live spaces/bodies/shapes back to baseline every cycle; static memory growth 881 bytes per cycle (213,936 bytes total) |
| Create cost | empty space 801 µs create, 113 µs free (average of 30); 8 populated worlds 6.9 ms create, 0.9 ms free |
| Jolt job-system warning | 0 at 64 worlds in the final test run, 1 in earlier runs (see section 7) |

Headless sweep command (same day): `godot --headless --path . -s res://demos/batch_simulation/headless_batch.gd -- --worlds=64 --bodies=12 --ticks=120 --scaling --cycles=10`; its 10 cycles x 16 worlds ended with 0 live spaces and static memory 60,988,790 to 60,996,778 bytes over cycles 1 to 10 (about 900 bytes per cycle).
