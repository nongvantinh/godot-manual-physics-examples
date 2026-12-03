# Time manipulation: pause, step, rewind, replay and branch a physics world

A playable level (ball, crates, a stack, falling spheres, a kinematic sweeper, an elevator and a destroy pit) whose time you control. Every tick's input is recorded, a physics snapshot is stored every K ticks, and seeking to any tick means "restore the nearest snapshot, then re-execute the recorded inputs". Resuming from the past with a different input forks a new branch, and the old future is kept.

![time_manipulation](../../docs/screenshots/time_manipulation.png)

Open `main.tscn` (F6) or use the launcher.

## 1. What this demonstrates

A game can let players pause, step, rewind and explore alternative outcomes by controlling its simulation timeline. This example restores earlier physics and gameplay state and replays recorded inputs to reproduce or branch the timeline.

## 2. Why automatically stepped physics makes it hard

With the engine's own loop, physics advances once per physics frame and you cannot say "go to tick 120". Pausing is easy, but stepping a single tick, going back, or re-running a segment needs two things the loop does not give you: control over when a step happens, and a way to put the simulation back into an earlier state. Node-level state (transforms, velocities) is not enough: contact caches, sleeping flags and solver warm-start data influence the future.

## 3. How this engine build solves it

* `space_set_stepping_mode(..., MANUAL)` and `space_step_safe` make time an application decision.
* `space_save_state` / `space_restore_state` capture and restore the whole Jolt space (bodies, contact cache, constraints, sleep state) in one blob.

That is all the engine does. The rest is ordinary application code in this demo:

* committed inputs per tick, per branch
* a snapshot store (blob plus a copy of the game state) every K ticks, with a memory budget
* `seek(T)`: restore the nearest snapshot at or before T, then **re-execute** the recorded inputs through the same gameplay function. Nothing is played back from stored transforms.
* branching, switching, and a ghost world for the other branch

## 4. Custom APIs used

```gdscript
# time_sim.gd / sim_world.gd: the world is advanced only by us
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
PhysicsServer3D.space_step_safe(space, dt)

# timeline_engine.gd: snapshot every K ticks
snap.blob = sim.world.save_state()          # PhysicsServer3D.space_save_state(space)
snap.gs   = sim.gs.duplicate()              # game state is NOT in the blob

# seeking = restore + re-execute
s.restore(snap.blob, snap.gs)               # space_restore_state + game state + pool config
while s.gs.tick < target:
    s.tick_once(b.inputs[s.gs.tick])        # the same function live play uses

# ghost world: same recipe, exact copy at the fork tick
ghost.copy_from(sim)                        # SimWorld.copy_state_from: save here, restore there
```

`space_get_feature` is reported by the shared engine tests (snapshot FULL, manual step FULL). `space_clone_state` is not used because it is a partial copy and this demo needs exactness.

## 5. Physics state vs gameplay state

Restored directly by one `space_restore_state` call (everything in the Jolt snapshot): position, rotation, linear and angular velocity and sleeping state of all 30 bodies, including the parked pool bodies, the kinematic sweeper and elevator poses, contact cache and constraints.

Rebuilt by application code after every restore:

| Item | How it is restored |
|---|---|
| Tick counter | stored in the game state, copied back into `world.tick` |
| Score, collected coins, countdown timer, cooldowns, deaths, facing | `TimeGameState` copy stored with each snapshot |
| RNG state | `RandomNumberGenerator.seed` + `.state` stored in the game state (falling spheres use it) |
| Pool membership | `pool_active` / `pool_born` in the game state; `apply_pool_config()` re-derives per-body gravity scale (not part of the blob) |
| Spawn / destroy / pickup records | append-only event arrays in the game state, truncated by restoring the older copy |
| Kinematic mechanisms | pure functions of the tick (`sweeper_basis(t)`, `elevator_y(t)`), set before each step. Their pose is also in the blob. |
| Inputs, branches | `TimelineEngine` (not game state) |
| Visuals: meshes, coin nodes, trail, 3D labels, UI | derived from the restored state each frame; never saved |

Restoring only one half is a bug. The tests compare both (`state_hash()` is physics hash plus game-state digest).

## 6. Resource ownership and cleanup

* The live `SimWorld` and the optional ghost `SimWorld` are owned by `TimelineEngine`. `main.gd` frees them in `_exit_tree()`; tests call `free_engine()`.
* Object creation and destruction never create or free a body. A pool of 24 bodies (16 crates, 8 spheres) is created by the recipe. Spawning moves a parked body into play (position, wake, gravity scale 1), destroying parks it (far away, sleeping, gravity scale 0) and records the event. This keeps the body set identical, which restore requires.
* The runner's RID leak check passes for every test, and `tools/capture.sh` prints a `LIFECYCLE` line with zero spaces and bodies after the scene closes.
* No global state is changed.

## 7. Limitations (only verified ones)

* Restoring a blob into a structurally different space returns false and may partly change it. This demo avoids it by always building worlds with the same recipe (`TimeSim.create`), and the tests guard the transfer.
* Exactness is shown for the same binary on this machine. No cross-platform determinism is claimed.
* The pool's parked bodies still cost a little per step (they are sleeping, 24 extra bodies in the snapshot). A real game would keep the pool small.
* Snapshots hold only physics and game state. Anything you add (animation, audio positions) must be rebuilt from game state.
* The memory budget evicts the oldest snapshots first (never tick 0). Seeks into evicted history stay exact but re-execute more ticks (tested).
* Per-seek cost grows with K: at most K-1 re-executed ticks, so the cost is dominated by the gameplay tick, not by `space_restore_state`.
* Fast-forward as a speed multiplier is not implemented; scrubbing, replay and rewind do run many ticks per frame.
* Contacts reported to bodies during the last step are not part of what is restored. This demo avoids using them (ground detection uses a ray cast, which depends only on the restored positions).

## 8. Reproducing it

Controls (also in the in-app help, F1):

| Key | Action |
|---|---|
| W A S D, Space, E | move, jump, kick/push crates in front |
| F | spawn a crate at the mouse cursor (pooled body) |
| X | destroy the nearest crate (park it) |
| P | pause / resume |
| `.` / `,` | step forward / step back one tick (back = seek T-1) |
| hold Backspace or Q | rewind (seeks `rewind speed` ticks per frame, default 2) |
| T | take control (live) or switch to replaying recorded inputs |
| B / G | next branch / toggle ghost of the other branch |
| click or drag the timeline | scrub; click a branch bar to switch |
| R, Esc, F1, Tab | shell: reset, launcher, help, hide panels |

Try it: play a few seconds, hold Backspace to go back, release, press T and move differently. A red fork marker appears and a second branch bar is drawn; the cyan ghost shows the abandoned future. Change K (1/5/10/30) in the left panel and watch "Replay ticks" and the restore cost change.

Screenshot scenario: `run_showcase_scenario()` plays 330 ticks of a scripted input (`time_script.gd`, variant 0), rewinds to tick 150, resumes with variant 1 (forks branch 1), then seeks back to tick 205 and shows the ghost. Seeds: RNG seed `20261203`.

Step costs on a loaded machine are noisy; the numbers below are real measurements.

## 9. Automated tests

```
tools/run_tests.sh --filter=time_manipulation
```

| Test | What it proves |
|---|---|
| `test_restore_and_replay_reproduces_original_future_exactly` | For K = 1, 5, 10, 30: restore from several earlier ticks and re-execute the recorded inputs to tick 300: StateCompare EXACT (zero tolerance) against the original end state, identical game-state digest, and equal to an independent reference run. Each seek restores a snapshot at or before T and re-executes fewer than K ticks. |
| `test_seek_backward_then_forward_is_identical` | Back to 0, forward again, 25 single-tick step-backs (each a snapshot restore + re-execution) and 25 forward steps all land on bit-identical states. |
| `test_different_input_creates_branch_and_switching_back_is_exact` | Same inputs after a rewind do not fork. A different input forks exactly one branch (parent, fork tick, shared input prefix, old inputs untouched); the new future MISMATCHes the old one; switching back reproduces the original end state exactly (physics and game state), and switching forward reproduces the branch's end state. Seeking inside the child before its fork uses the parent's snapshots. |
| `test_pool_spawn_destroy_survive_rewind` | A crate spawned at the cursor falls into the pit and is destroyed. Seeking to just before the destroy brings it back (pool membership, body above the kill height, matches a reference run); seeking before the spawn parks it again; replaying to the end reproduces the same event ids with no duplicates, and the body count never changes. |
| `test_pool_exhaustion_expiry_and_destroy_key_roundtrip` | Pool exhaustion, sphere expiry and the destroy key are deterministic recorded events and survive back/forward seeking. |
| `test_snapshot_memory_accounting_and_budget` | Tracked snapshot bytes and count equal the sum of stored blob sizes across branches. A small budget evicts old snapshots (never tick 0), accounting stays exact, and seeks into evicted history stay exact. |
| `test_ghost_world_is_isolated_and_exact` | The ghost world reproduces the abandoned branch exactly (EXACT at its end tick and at arbitrary cursors), `ghost_sync` never changes the live state hash, creates no bodies, and `copy_state_from` yields an exact copy at the fork tick. |
| `test_input_encoding_roundtrip` | Input packing. |
| `test_timeline_cost_metrics` | Records restore / replay / save costs per K. |
| `test_scene_runs_showcase_scenario` | Opens `main.tscn`, runs the scenario, waits 120 frames, verifies the live world against a replay from tick 0, closes it (leak check). |

## 10. Using the approach in your own project

1. Make your gameplay a function `tick_once(world, game_state, input)` with no keyboard, clock or hidden global state.
2. Keep a pool for anything that appears and disappears, and put membership in the game state.
3. Store `{blob, game_state.duplicate()}` every K ticks and the input of every tick.
4. `seek(T)` = restore + `tick_once` over recorded inputs. Re-derive everything that is not in the blob (here `apply_pool_config`).
5. A branch is just a copied input prefix plus a new tail. Keep old branches' inputs and snapshots.
6. Pick K by measuring: snapshot memory scales with 1/K, seek cost with K.

## 11. Evidence

Run on 2026-12-03, 11th Gen Intel i7-11800H, 16 threads, shared/loaded machine (timings are noisy), engine `v4.8.dev.mono..ea3227b44`, Jolt Physics.

Command: `tools/run_tests.sh --json=...` (full suite: 26 passed, 0 failed; the 10 time_manipulation tests all pass). Screenshot: `docs/screenshots/time_manipulation.png`.

Snapshot size (30 bodies, 6 crates stacked plus loose crates, from the test run): 5981 to 6140 B per blob on average (min 4205 B, max 6353 B). A 300-tick run stores 301 snapshots / 1,848,235 B at K=1, 61 / 373,161 B at K=5, 31 / 188,725 B at K=10 and 11 / 65,799 B at K=30.

Measured costs (wall clock, microseconds, averages over 40 seeks to different ticks in a 300-tick run):

| K | `space_restore_state` avg | re-executed ticks avg | re-execution avg | `space_save_state` avg | one live tick avg |
|---|---|---|---|---|---|
| 1 | 70.7 µs | 0.0 | 9.4 µs | 34.9 µs | 884.2 µs |
| 10 | 148.7 µs | 4.5 | 3795.1 µs | 53.5 µs | 885.9 µs |
| 30 | 125.8 µs | 14.8 | 11457.8 µs | 64.2 µs | 796.4 µs |

(The same test measured about 550 µs per tick when the machine was less busy. Re-execution cost is the gameplay tick times the ticks re-run; the restore itself stays well under 0.2 ms.) Single-tick step back (restore + re-execute, K=10): about 115 µs restore plus 3881 µs re-execution on average in the run above. Branch divergence: the forked future differs from the original by up to 17.47 m at tick 300. The showcase scenario's own readout (K=10): "tick 120 -> 205: restored snapshot @200, re-simulated 5 ticks in 2959 µs".
