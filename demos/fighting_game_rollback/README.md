# Fighting Game Rollback

A small, genuinely playable 1v1 fighting game with GGPO-style rollback netcode, built on the custom engine's manual physics stepping and exact space snapshots. The fighters, the stage and a crate are rigid bodies in a Jolt `PhysicsServer3D` space; hits are shape queries against that same space; and a late remote input makes the game restore tick T (physics blob **and** game state) and re-simulate to the present.

![Scenario A frozen at the speculative hit](../../docs/screenshots/fighting_game_rollback.png)

*Scenario A, paused at the moment the hit is still speculative: the cyan `-7 ?`, the cyan segment of P2's health bar, the amber ghost showing where P2 truly is (0.303 m away), and the timeline strip with the confirmed frontier six ticks behind "now".*

**Why 3D physics for a 2D-looking game.** The complete custom implementation (`FEATURE_MANUAL_STEP`, `FEATURE_STATE_SNAPSHOT`) is verified for Jolt 3D; 2D snapshots are only PARTIAL on GodotPhysics2D. So the fight is 3D physics constrained to a side-view plane: the fighters have linear Z and all three angular axes locked (`body_set_axis_lock`), the crate can only tumble about Z, and the camera is orthographic and looks straight down the Z axis. Nothing in the demo needs a perspective view.

## 1. What this demonstrates

A fighting game can predict missing remote inputs to keep controls responsive. When the actual inputs arrive, it must restore the relevant historical state, replay the fight and resolve hit detection without applying damage or presentation effects twice.

## 2. Why automatically stepped physics makes it hard

Rollback needs three things the engine's automatic loop does not give you:

1. **Control of time.** To correct a mispredicted frame you must run the physics step N times inside one rendered frame, with corrected inputs. An automatic loop steps once per physics tick, on its own schedule.
2. **A way to go back.** Rewinding gameplay is easy (copy a struct). Rewinding the *physics* needs every body's transform, velocity, contacts and constraints to return to bit-exact values. Hand-copying transforms and velocities loses contact caches and warm-starting, and the replay drifts.
3. **Hit detection that is consistent with the rolled-back state.** A hitbox query has to run against the world as it was at tick T, not the world as it is now.

## 3. How this engine build solves it

### What the engine provides

| Engine feature | Used for |
|---|---|
| `space_set_stepping_mode(MANUAL)` + `space_step_safe` | the fight world only advances when `simulate_tick` says so, N times per frame during a rollback |
| `space_save_state` / `space_restore_state` | **exact** snapshot and restore of the whole space (bodies, contacts, constraints); a restored replay is bit-identical |
| Independent worlds (`space_create`) | live world, oracle world and test worlds do not influence each other |
| Per-world queries (`space_get_direct_state`, `intersect_shape`, `intersect_ray`) | hitbox vs hurtbox and the ground check run against *that* space, i.e. against the rolled-back state |
| `body_apply_impulse`, axis locks, collision layers | knockback, the side-view constraint, who can hit what |

### What the rollback layer provides (ordinary game code, in this demo)

| Rollback-layer feature | File |
|---|---|
| per-tick ring buffer of `{tick, physics blob, FightState copy}` | `rollback_session.gd` |
| remote input prediction (= latest confirmed remote input) | `RollbackSession.predict` |
| detecting that a late input differs from what was simulated, choosing the earliest such tick | `RollbackSession.receive` |
| restore snapshot + re-run `simulate_tick` to the present with corrected inputs | `RollbackSession._rollback` |
| game-state snapshot (health, attack state machines, stun, RNG state, timer, events) | `fight_state.gd` |
| speculative / confirmed / rolled-back event tracking, one effect per event id | `effect_ledger.gd` |
| the game rules themselves (frame data, damage, block, round timer) | `fight_sim.gd` |

The engine knows nothing about prediction, input delay, confirmation or fighting games. Everything in the second table would be needed on any engine; what the custom build removes is the need to re-implement the physics rewind.

## 4. Custom APIs used

The world is created by `SimWorld` (`shared/physics/sim_world.gd`), which keeps the engine calls visible:

```gdscript
space = PhysicsServer3D.space_create()
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
...
PhysicsServer3D.space_step_safe(space, dt)            # one tick, only when we say so
```

**One tick function** (`fight_sim.gd`) used by live play, re-simulation, the oracle and the tests:

```gdscript
static func simulate_tick(fw: FightWorld, st: FightState, inputs: Array) -> void:
    ...                                   # inputs -> state machines (reads/writes st and body velocities)
    var h := _detect_hit(fw, st, i, pos)  # intersect_shape on THIS world's space
    ...
    w.step()                              # space_step_safe
```

**Hit detection against the same (possibly rolled-back) world:**

```gdscript
var q := PhysicsShapeQueryParameters3D.new()
q.shape_rid = fw.hit_shapes[st.move[a]]                       # box shape owned by this world
q.transform = Transform3D(Basis(), pos[a] + Vector3(off.x * st.facing[a], off.y, 0))
q.collision_mask = (L_P2 if a == 0 else L_P1) | L_CRATE
var res := w.space_state().intersect_shape(q, 8)              # PhysicsServer3D.space_get_direct_state(space)
```

The hurtbox is the opponent's capsule collider itself, so there is no separate hurtbox copy to keep in sync. The ground check is `w.raycast(...)` on the same space, excluding the fighter.

**Snapshot and rollback** (`rollback_session.gd`):

```gdscript
# every tick, before simulating it:
ring[t % RING] = {"tick": t, "blob": fw.world.save_state(), "state": st.duplicate()}   # space_save_state

# when a late input for tick m differs from the one that was simulated:
fw.world.restore_state(snap["blob"])                         # space_restore_state
st = (snap["state"] as FightState).duplicate()
for t in range(m, now):
    _sim_tick(t)                                             # same simulate_tick, corrected inputs
```

**The remote link** is the shared `LossyChannel` (latency = delay frames, plus seeded jitter), driven by simulated time derived from the tick so a fixed seed gives a reproducible delivery schedule.

## 5. Physics state vs gameplay state

A restore point is **both** halves. Restoring one without the other is a bug (the tests would catch it: the RNG state alone changes every later damage roll).

| Physics state (engine blob, `space_save_state`) | Gameplay state (`FightState.duplicate()`) |
|---|---|
| fighter and crate transforms, velocities, sleep flags | health, round timer, `over` / `winner` |
| contact cache and constraints (opaque to us) | attack state machine per fighter (`mode`, `move`, `frame`, `landed_hit`, `landed_crate`) |
| | hit/block stun counters, facing, grounded/blocking flags |
| | previous buttons (for press-edge detection) |
| | RNG state (damage variance, a 64-bit LCG) |
| | the event list (ids, damage, blocked, position) |

The snapshot is about 1.5-1.7 KiB of physics blob per tick plus a few dozen scalars.

Inputs are plain integers (bit mask) keyed by tick; the keyboard is sampled once per tick in `main.gd`, never inside `simulate_tick`.

## 6. Resource ownership and cleanup

- Worlds are `FightWorld`s built by one recipe (`FightSim.build_world`): floor, two walls, ceiling, P1, P2, crate, then two hitbox query shapes. Bodies keep their creation order, which is what lets a blob restore into any other world built the same way.
- No bodies are spawned or destroyed at run time (the crate is part of the recipe), so a restore never needs to create or delete a body. Anything spawnable would have to be a pooled body moved in or out of play and recorded in `FightState`.
- A `FightMatch` owns two worlds: the live world and the oracle world. `main.gd` frees them in `_exit_tree()`; `SimWorld.free_world()` frees bodies, then shapes, then the space (freeing a space that still contains bodies crashes this engine build). Hitbox shapes created through the world are tracked and freed with it.
- The tests assert that the live-RID counters return to baseline after every test, including the scene test, and `tools/capture.sh` prints a `LIFECYCLE` line with all counters at 0 after the scene closes.

## 7. Limitations

Only those verified here or in the engine API tests.

- **3D only.** The demo uses 3D physics constrained to a plane because 2D snapshots are only PARTIAL on GodotPhysics2D (the task's premise; this demo did not test 2D).
- **A blob restores only into a structurally identical world** (same bodies, same creation order). The demo builds every world with one recipe and the ring-buffer test restores a ring blob into two other worlds; this is verified here but is not a documented engine contract (see `docs/demo_authoring_guide.md`, section 1).
- **Ring buffer depth is 256 ticks.** A late input older than that cannot be applied (the session logs an error). The UI allows at most 15 frames of delay plus up to 50 ms jitter.
- **No packet loss.** The link models latency, jitter and reordering; it never drops an input, and there is no retransmission or time-out logic. A lost input would leave the confirmed frontier stuck forever, so loss is held at 0.
- **Re-simulation cost is GDScript-bound.** Each re-simulated tick costs a snapshot save, queries and a space step (measured below). At the largest delays on this loaded machine the average rollback cost approaches a 16.7 ms frame. The engine's own per-step fixed cost (about 0.4 ms once a space has awake dynamic bodies, see the guide) is part of that.
- **Audio blips cannot be un-played.** A speculative hit plays its blip once; if it is rolled back the visual effect is cancelled and marked, the sound is not retracted.
- **Trades and ties are defined by this demo's rules**, not by the engine: hits are evaluated for both fighters before either is applied, so simultaneous hits both land.
- The "Jolt Physics job system exceeded the maximum number of jobs" warning appears in the test log when many `space_step_safe` calls happen back to back (it is the known engine warning in the guide, not fatal).
- No claim is made about determinism across machines or builds. Every comparison here is between runs on the same machine and build.

## 8. Reproducing it

Open `demos/fighting_game_rollback/main.tscn` (F6) or use the launcher.

| Keys | |
|---|---|
| P1 (local) | **A / D** move, **W** jump, **J** light, **K** heavy, **S** block (hold) |
| P2 (second keyboard player) | **Left / Right** move, **Up** jump, **Down** block, **,** light, **.** heavy |
| Shell | **Esc** launcher, **F1** help, **R** reset, **Tab** hide panels |

Panels: **P2 is** = scripted bot (seeded, default seed 3) or the second keyboard player; **Input delay** 0-15 frames and **Jitter** 0-50 ms configure the `LossyChannel` between P2 and your machine; **Auto-play P1** lets the bot drive P1 too. Toggles show hitboxes/hurtboxes, the oracle ghost and the timeline; **Time scale** slows the game to 1/2 or 1/4.

What to look at:

- **Red box** = hitbox (dim during startup, bright and filled while active). **Green / blue outline** = P1 / P2 hurtbox.
- **Amber ghost** = the *oracle*: a second world fed P2's true input with no delay. It is drawn only where it differs from the live (predicted) world.
- **Cyan ghost** + red line = where a fighter was just before a rollback.
- **Cyan number** speculative hit, **green** confirmed, **red** rolled back. The P2 label above the fighter is cyan while P2's input is predicted.
- The **timeline strip** (last 120 ticks): green = confirmed tick, cyan = speculative tick, red row = re-simulated tick, diamonds = hit events (cyan speculative, green confirmed, red with an x rolled back), red brackets = a rollback (from the restored tick to "now"), white line = confirmed frontier, amber line = now.
- Health bars show the confirmed health with a cyan segment for damage that is still speculative.

**Scripted scenarios** (buttons in the left panel; `run_showcase_scenario()` loops A then B, which is what the screenshot uses). Both use delay 6 and zero jitter, P1 presses light at tick 20 (active at tick 26), and the remote key change is at tick 22, so the local machine learns it at tick 28:

- **A: hit -> miss.** P2 really stepped back, but the prediction was "stand still". The hit at tick 26 first appears speculatively, then the rollback removes it: the confirmed event list is empty.
- **B: miss -> hit.** P2 really stepped in. The attack first whiffs; at tick 28 the correction makes it connect and it is confirmed.

The scenes pause (presentation only, nothing is simulated) at the speculative hit in A and right after the correction in B so the state can be read. A third case, hit -> blocked, is covered by a test.

## 9. Automated tests

```bash
tools/run_tests.sh --filter=fighting_game_rollback
```

| Test | What it proves |
|---|---|
| `test_fight_is_deterministic_and_non_trivial` | two reference runs are identical in physics hash and game state; the bots land several hits including blocks, so later comparisons are not vacuous |
| `test_side_view_constraints_hold` | after 600 ticks every body is still on z = 0 with no angular x/y, and fighters have no angular z and stay upright |
| `test_ground_check_and_jump_use_world_queries` | the ray-query ground check, a jump and the landing |
| `test_hit_queries_are_per_world` | the same attack at the same tick connects in one world and whiffs in another that differs only in distance: queries use each world's own space |
| `test_knockback_impulse_moves_victim_and_prop` | a heavy hit throws the victim, who then pushes the crate |
| `test_block_reduces_damage_and_gives_blockstun` | block gives chip damage only and a `blocked` event |
| `test_rollback_final_state_equals_reference` | (a) 900 ticks, delay 8 frames, 25 ms jitter, dozens of rollbacks; final positions/velocities of all 7 bodies bit-exact (`StateCompare`, tolerance 0), physics hash, health, event ids and the full `FightState` (timers, RNG, stun, events) equal an independent reference that had correct inputs from tick 0 |
| `test_no_duplicate_damage_events_or_effects` | (b) 1800 ticks, delay 10, 40 ms jitter, over a hundred rollbacks; every event id spawned its effect exactly once, ids are unique in the event list, health equals 100 minus the summed event damage, every final event is CONFIRMED, no confirmed event ever vanished, at least one speculative event was rolled back |
| `test_scripted_hit_becomes_miss` | (c) the hit appears speculatively at tick 26, is rolled back exactly once, the confirmed event list is empty, health untouched, depth = delay = 6, final state equals the reference |
| `test_scripted_miss_becomes_hit` | (c, opposite) the hit appears only when the late input arrives (tick 28), is confirmed, damage applied once, final state equals the reference |
| `test_scripted_hit_becomes_block` | the same event id is amended from full damage to chip damage; one effect spawn |
| `test_rollback_depth_0_to_15_converges_exactly` | (d) for every delay 0..15 the live world equals the reference bit-exactly; max observed depth equals the delay; delay 0 never rolls back |
| `test_ring_restore_does_not_leak_or_mutate_other_worlds` | (e) bystander worlds' hash, engine blob bytes and tick are unchanged by another world's rollbacks; a ring blob restores into two further worlds which then evolve identically; resources return to baseline |
| `test_oracle_prediction_error_is_visible_then_converges` | the live P2 is measurably wrong while the input is late, and exactly equal to the oracle after confirmation |
| `test_scene_runs_showcase_scenario` | (f) opens `main.tscn`, runs `run_showcase_scenario()`, waits at least 120 frames (and until the scripted input has arrived), checks that a rollback happened and no confirmed effect was removed, closes it; the runner's leak check verifies cleanup |

## 10. Using the approach in your own project

1. Make gameplay one function, `simulate_tick(world, state, inputs)`, with no `Input`, clock or scene-tree access. Hit detection should be a shape query on the world you are simulating.
2. Build every world from one recipe so a blob taken from one restores into another. Keep a fixed body set; represent spawn/despawn as pooled bodies plus a flag in your game state.
3. Each tick, before simulating it: `{tick, space_save_state, game_state.duplicate()}` into a ring buffer.
4. Predict the remote input (the last confirmed one is a good default). When a late input differs from what you simulated for that tick, restore the snapshot of that tick (blob **and** state) and run `simulate_tick` forward with the corrected inputs.
5. Give every side effect (sound, particle, UI number) a stable id, spawn it once per id, mark it speculative until all inputs up to its tick are confirmed, and cancel it if a rollback removes the event. Keep damage and knockback only in the simulated state.
6. Keep an "oracle" world fed the true input in tests (and in a debug overlay); the final-state equality test is the best bug detector you have.

## 11. Evidence

Numbers from an actual run of `tools/run_tests.sh` (full suite, 31 passed, 0 failed) on **2026-12-03**, machine **11th Gen Intel i7-11800H, 16 threads, shared/loaded**, custom Godot `v4.8.dev.mono..ea3227b44`, Jolt Physics. Timings are wall-clock `Time.get_ticks_usec` on a heavily shared machine and varied by roughly 1.5x between runs (the same test reported 5.3 to 9.4 ms average rollback cost across four runs); treat them as order-of-magnitude.

```bash
tools/run_tests.sh --filter=fighting_game_rollback        # this demo
tools/run_tests.sh                                        # full suite
tools/capture.sh res://demos/fighting_game_rollback/main.tscn docs/screenshots/fighting_game_rollback.png 240 run_showcase_scenario
```

| Measurement | Value |
|---|---|
| Test (a): 900 ticks, delay 8 frames, 25 ms jitter | 79 rollbacks, max depth 10 frames, 656 re-simulated ticks; final state **bit-exact** vs reference |
| Rollback cost (restore + re-simulation), test (a) | avg 9.4 ms, p95 16.4 ms, max 29.9 ms (an earlier run of the same test: avg 5.3 ms, p95 7.4 ms, max 12.0 ms) |
| Forward tick cost (snapshot + simulate), test (a) | avg 1.1 ms (earlier run 0.66 ms) |
| Snapshot save, test (a) | avg 86 µs; physics blob 1715 bytes |
| Test (b): 1800 ticks, delay 10 frames, 40 ms jitter | 163 rollbacks, 18 unique event ids ever spawned, 18 effect spawns, every id spawned exactly once, 17 events in the final list (the 18th was speculative and rolled back) |
| Scripted A (hit -> miss) | rolled back once at depth 6, rollback cost 3.8 ms |
| Scripted B (miss -> hit) | one rollback; max prediction error before correction 0.299 m |
| Test (d): delays 0..15 | all 16 converge bit-exactly; 36 rollbacks per delay 1..15 (0 at delay 0); average rollback cost grows from 0.99 ms at 1 frame to 16.1 ms at 15 frames |
| Reference fight | 10 hit events in 900 ticks (2 blocked), final health 38 / 61 |
| Scene test | passes; the live scene performed a rollback during the scripted scenario; capture `LIFECYCLE` shows spaces/bodies/shapes back to 0 |

Screenshot: [`docs/screenshots/fighting_game_rollback.png`](../../docs/screenshots/fighting_game_rollback.png) (1600x900, scenario A paused at the speculative hit).
