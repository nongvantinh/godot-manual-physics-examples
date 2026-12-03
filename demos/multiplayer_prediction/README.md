# 01 Multiplayer prediction and reconciliation

An interactive 3D physics arena with an authoritative server, client-side prediction, redundant inputs, snapshot reconciliation by re-simulation, and a lossy link, all running in one process on manually stepped physics spaces. The same simulation core also runs as a real dedicated server and clients over UDP in separate processes.

![screenshot](../../docs/screenshots/multiplayer_prediction.png)

Open `main.tscn` (F6) or use the launcher. You drive the green capsule with **WASD**, **Space** (jump) and **F** (fire a pooled projectile). The purple capsule is a scripted bot client with seeded inputs. Press the "Run showcase scenario (Bad)" button to watch player 1 push a crate into another crate under the Bad network preset.

## 1. What this demonstrates

A responsive multiplayer game predicts local movement and interactions before authoritative server updates arrive. This example reconciles the prediction by restoring a server snapshot into an independent space and replaying pending inputs, including interactions with shared rigid bodies.

## 2. Why automatically stepped physics makes it hard

With the engine's own loop, a rigid-body world advances once per physics frame and nothing else can move it. To reconcile, a client needs to (a) put the world back into the server's state at an older tick, (b) advance it N more ticks right now, with the right input at each tick, and (c) do that without disturbing the world that is being rendered or any other world. None of that can be expressed against a space that the engine steps on its own. Character-only workarounds exist (repeated `move_and_slide`), but they do not cover pushable rigid bodies, which is what this demo is about.

## 3. How this engine build solves it

Every world is a `SimWorld`: one `PhysicsServer3D` space in `SPACE_STEPPING_MODE_MANUAL`, advanced only by `space_step_safe`, built by one recipe function (`MpGame.build`). The server, each client's prediction world and each client's "last confirmed server state" world are all structurally identical. A server snapshot is `{tick, physics blob, game state}`, where the blob is `space_save_state` of the server space. The client restores it into its prediction world with `space_restore_state`, re-runs the unacknowledged inputs through `simulate_tick`, and is back at the predicted present within the same frame. The server world is never touched.

Pipeline, as implemented in `mp_session.gd` (one frame = one 60 Hz tick, simulated clock shared by all parties):

1. Each client samples an input for predicted tick `n + lead`, predicts it immediately and, at the input send rate, sends the newest N unacknowledged inputs (redundancy).
2. The server receives whatever the link delivers, applies each input at its own tick (a small buffer, `buffer_ticks = 2`), replaces a missing input with "hold the previous move", discards inputs that arrive after their tick, steps once, and at the snapshot rate sends a snapshot to each client. It acknowledges the last processed sequence number per player inside the game state.
3. A client acts on the newest snapshot delivered this frame (older ones that were reordered are counted as stale). It restores the blob into its confirmed-state world and compares it, bit for bit, with what its prediction history said the world looked like at that tick. If they differ it restores the blob and game state into the prediction world, re-simulates ticks `T .. predicted tick` (local inputs from the input log, remote players = last known move) and carries on.
4. The visible jump between the old and the new predicted pose becomes a render-only offset that decays exponentially. Physics is never smoothed.

`lead` (how many ticks the client runs ahead) is derived from the configured link: `ceil((latency + jitter + reorder delay + input-send wait + one lost packet) / 16.7 ms) + buffer`. A real client would measure RTT and jitter and adapt it. A slider ("Extra client lead") lets you make it too small and watch inputs arrive late.

## 4. Custom APIs used

| API | Where | Purpose |
|---|---|---|
| `PhysicsServer3D.space_set_stepping_mode(space, MANUAL)` | `SimWorld._init` | the engine loop never advances any of the five spaces |
| `space_step_safe(space, dt)` | `SimWorld.step`, called only from `MpGame.simulate_tick` | one tick of server, prediction, re-simulation, reference |
| `space_step_safe(space, 0.0)` | `SimWorld.commit` in `MpGame.make_world` | joins freshly created bodies before the first save |
| `space_save_state(space)` | `MpSnapshot.take` (server), `_blob_hash` in tests | the snapshot's physics blob |
| `space_restore_state(space, blob)` | `MpClient.on_snapshot` (confirmed world), `MpClient.reconcile` (prediction world), `MpClient.bootstrap` | install authoritative state |
| `space_get_feature` | `SimWorld.features()` (engine tests) | MANUAL_STEP and STATE_SNAPSHOT are FULL on Jolt |

`space_clone_state` and `space_step_batch` are not used here: clone is partial (it would not reproduce contact caches), so the exact pattern `restore_state` is used, and the worlds are stepped on demand (a re-simulation is a sequence of dependent steps of one space).

```gdscript
# mp_client.gd: steps (2)-(5) of the reconciliation
var ok := world.restore_state(snap.blob)          # authoritative physics state
world.tick = snap.tick
gs = snap.gs.duplicate()                          # authoritative game state
for t in range(snap.tick, predicted_tick):        # re-execute the unacknowledged inputs
    _sim_tick(t)                                  # = MpGame.simulate_tick(world, gs, inputs)
```

Other engine calls used inside `simulate_tick`: `body_set_state` for velocity, pose and kinematic target, and a `PhysicsDirectSpaceState3D.intersect_ray` ground check (`SimWorld.raycast`) against the same world the player lives in.

## 5. Physics state vs gameplay state

| Physics state (in the blob) | Gameplay state (`MpGameState`, in the snapshot next to the blob) |
|---|---|
| positions, rotations, velocities, sleep flags, contact caches of all 27 bodies | acknowledged input sequence per player, last applied move (the "hold" input), facing |
| the kinematic sweeper's pose (also re-derived from the tick every step) | fire cooldowns, shot counts, scores |
| | projectile pool: active flag, remaining lifetime, owner |
| | per-object "entered the goal at tick" latch |

Restoring one without the other is a bug: after restoring the blob the client also does `gs = snap.gs.duplicate()`. The physics blob does not contain the tick; `SimWorld.tick` is set explicitly after restore.

## 6. Resource ownership and cleanup

`MpSession` owns one `MpServer` (one `SimWorld`) and two `MpClient`s (two `SimWorld`s each: prediction and confirmed state). `main.gd` frees the session in `_exit_tree` (and on reset); every `SimWorld` frees bodies, shapes and then the space. The projectile "spawn" is a fixed pool of six bodies created by the recipe: spawning takes a pooled body into play, expiry parks it again at a far-away position, both recorded in `MpGameState`, so the body set never changes and any blob restores into any client world. The test runner's leak check and the capture tool's `LIFECYCLE` line both show zero spaces/bodies after the scene closes.

## 7. Limitations (only verified ones)

- The snapshot is the engine's opaque physics blob: 6.6 KiB for this 27-body arena, i.e. about 265 KiB/s downlink for two clients at 20 Hz (measured, see Evidence). A production game would normally send a compact, versioned state (positions, quantised rotations, velocities, only for dynamic or changed bodies), because the blob is tied to the engine build and contains contact caches. The blob is used here because it makes exact reconciliation possible and is what the engine provides.
- The transport is in-process (and, in the optional mode, localhost UDP with the same emulated latency/loss applied on top). Nothing here demonstrates behaviour on a real WAN.
- Re-simulation cost is proportional to (client lead + snapshot age) in ticks. Under "Bad" a rewind replays about 30 ticks, which measured about 18 to 26 ms per reconciliation on a loaded machine (about 0.6 to 0.9 ms per tick, dominated by the Jolt step itself). That is more than one 16.7 ms frame, so a reconciliation under Bad can cause a visible frame hitch. Reconciliations are infrequent when predictions are right (6 for the local player in a 620-tick Bad run), but under "Hostile" the computed lead is 30 ticks (Bad: 20), so rewinds are longer and hitches should be expected (not measured).
- Determinism is claimed only for same binary and same machine (see the guide). The tests compare client and server worlds produced by one process; nothing claims cross-platform equality.
- Remote players are predicted by holding their last known move. Any change of the bot's input therefore causes a misprediction and a reconciliation; that is expected and shown.
- Restoring the server's snapshot into the client's world relies on both worlds being built by the same recipe. Cross-space restore is verified on this binary but is not a documented engine contract; the zero-latency test guards it (see `docs/engine_api.md` §4.3).
- Late input policy: an input that reaches the server after its tick has been simulated is discarded (the server never rewinds). The "Extra client lead" slider and `test_late_inputs_are_corrected` show this path.
- The separate-process mode synchronises its tick clock from snapshot arrival with a smoothed offset and the configured one-way latency; it is a working proof, not a production time-sync. It is checked by a manual smoke run (see Evidence), not by an automated test, because it needs three processes and wall-clock time.

## 8. Reproducing it

Controls: WASD move (camera relative: W is away from the camera), Space jump (only when the ray query sees ground), F fire (pooled projectiles, 14-tick cooldown), R reset, F1 help, Tab hides panels, Esc launcher, right-drag orbit, wheel zoom.

Left panel: preset (LAN 20 ms, Typical 80 ms ±15 and 1% loss, Bad 180 ms ±40, 8% loss and 10% reorder, Hostile 300 ms ±80, 20% loss and 20% reorder; all latencies are one way), sliders for latency, jitter, loss, reordering, snapshot rate (10 to 60 Hz), input send rate (20 to 60 Hz), inputs per packet (redundancy) and extra client lead; toggles for reconciliation, always-re-simulate, bot and bot prediction; render smoothing time; ghost layers; "Server shoves a crate" (an event only the server knows, so every client mispredicts the crate); "Run showcase scenario (Bad)".

What is drawn: solid = the corrected render; amber ghost = latest authoritative snapshot as received (stale by design, shown where it differs from the render); cyan ghost = raw predicted pose where it differs from the smoothed render; violet ghost (optional) = the true server world now; red markers = where the last reconciliation moved bodies. Crates and heavy objects are included, not just players.

Scenario and seeds: `run_showcase_scenario()` selects Bad, seed 1, resets, and plays `MpGame.scenario_input` for player 1 (walk right for about 2.4 s, pushing crate A into crate B and on into the goal zone, fire, jump, keep walking). The first 118 ticks run immediately so a screenshot catches the action. Capture:

```
tools/capture.sh res://demos/multiplayer_prediction/main.tscn docs/screenshots/multiplayer_prediction.png 240 run_showcase_scenario
```

### Separate processes (UDP, localhost)

```
demos/multiplayer_prediction/run_udp_demo.sh [Typical|Bad|Hostile|LAN] [seconds] [port]
```

or by hand (three terminals; user args go after `--`):

```
godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --server --preset=Bad --seconds=25
godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --client --player=0 --scripted --preset=Bad --seconds=20
godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --client --player=1 --preset=Bad --seconds=20
```

`MpUdpNode` runs the same `MpServer`, `MpClient` and `MpGame.simulate_tick` over `PacketPeerUDP`. The preset is applied on top of loopback by the same `LossyChannel` (sender side, both directions). Each process prints a `SERVER_SUMMARY` or `CLIENT_SUMMARY` line.

## 9. Automated tests

```
tools/run_tests.sh --filter=multiplayer_prediction
```

All use fixed seeds and the simulated clock. "EXACT" is `StateCompare` with tolerance 0 over position, rotation, linear and angular velocity and sleep flag of all 27 bodies; where noted the engine's `space_save_state` blob hashes are compared as well.

| Test | What it proves |
|---|---|
| `test_a_zero_latency_prediction_equals_server_every_tick` | With 0 ms latency, no loss and lead 0, both client worlds equal the server world EXACT after every one of 480 ticks (bot active; reconciliations happen only when the bot changes its input). Without the bot, prediction alone equals the server at every tick and **no reconciliation is ever needed**. |
| `test_b_bad_preset_converges_bit_exactly` | Under Bad (seed 11), crates pushed more than 10 m, 19 reconciliations, then after inputs stop and the ack of the last real input has arrived, both client worlds are EXACT vs the server at the same tick (and the engine blob hashes are equal). |
| `test_c_reference_simulation_equals_server` | A network-free reference run fed the clients' recorded inputs at their ticks equals the server EXACT, with equal game state and equal engine blob; every one of 1200 inputs was applied by the server at exactly its tick; zero late inputs. |
| `test_d_reconciliation_never_mutates_the_server` | Server blob hash, observable state hash, game state and tick are identical before and after forced reconciliations; the whole-run server blob is identical with reconciliation on and off. |
| `test_e_same_seed_same_result` | Two runs with the same seed produce identical blobs, counters and channel statistics; a different seed changes the schedule. |
| `test_f_redundancy_survives_twenty_percent_loss` | With 20% packet loss and 8 inputs per packet no input of either player is lost (172 of 900 packets dropped); the control with 1 input per packet loses 156. |
| `test_late_inputs_are_corrected` | A deliberately too-small lead makes inputs arrive late; the server holds, the client mispredicts, reconciliation still converges EXACT. |
| `test_server_only_event_moves_crates_and_is_reconciled` | Server-only shoves cause crate prediction errors (up to 0.46 m measured) that reconciliation removes (EXACT). |
| `test_without_reconciliation_the_client_stays_wrong` | Control: without reconciliation the client does not match the server. |
| `test_pool_lifecycle_and_hold_input` | Firing never changes the body count; every projectile expires back into the pool; hold input keeps the move and carries no sequence number. |
| `test_ground_ray_gates_jumping` | The ray query gates jumping: no double jump in the air. |
| `test_snapshot_metrics` | Snapshot size, save/restore cost and bandwidth are measured and recorded. |
| `test_g_scene_showcase` | Opens `main.tscn`, runs `run_showcase_scenario()`, waits 120 frames, closes; the runner's leak check verifies cleanup. |

## 10. Using the approach in your own project

- Put gameplay in one function, `simulate_tick(world, game_state, inputs)`, that does inputs, rules and the physics step, and call it from the server, the prediction, the replay and the tests. Never read the keyboard or the clock inside it.
- Build every world from one recipe function; use fixed pools for anything that spawns.
- Give inputs a tick and a sequence number; send the last N unacknowledged inputs in every packet; let the server hold the previous move for a missing input and drop late ones.
- Keep a short history of predicted state per tick. On a snapshot, compare it with the history entry for the same tick first; most of the time they are equal and you do not need to rewind at all (here: 277 of 291 snapshots in the UDP smoke run).
- Smooth only what is drawn.
- Replace the blob with a compact state if you ship it: positions, quantised rotations and velocities of dynamic bodies, restored with `body_set_state`. Be aware that this gives up exact restoration of contact caches, so expect small, corrected differences.

## 11. Evidence

Run on 2026-12-03, 11th Gen Intel i7-11800H, 16 threads, shared/loaded machine (timings are noisy), Godot `v4.8.dev.mono..ea3227b44`, Jolt.

Command: `tools/run_tests.sh --filter=multiplayer_prediction` gives **13 passed, 0 failed** (about 46 s). Metrics copied from that run (`--json` report):

| Quantity | Value |
|---|---|
| Bad preset, client lead | 20 ticks (333 ms) |
| Bad run (seed 11, 620 ticks): reconciliations, local player / bot | 6 / 13 |
| Re-simulated ticks (local player): total, last | 182, 29 |
| Re-simulation cost per reconciliation (local player) | avg 25.6 ms, p95 29.3 ms (noisy; about 18 ms in another run of the same test) |
| Prediction error detected (max) | players 0.308 m, crates 0.000 m (Bad); crates 0.239 m and 0.462 m (client 1 and 2) with server-only shoves; players 0.705 m with lead 4 |
| Late inputs at the server | 0 with the computed lead; 1544 with lead 4 |
| Crates displaced by the player in the Bad run | up to 10.72 m |
| Final client-vs-server comparison after settling | EXACT for both clients; engine blob hashes equal |
| Redundancy at 20% loss, 900 frames | 8 inputs/packet: 0 lost (172 of 900 packets dropped, 5 inputs late); 1 input/packet: 156 lost |
| Snapshot | 6797 B last, 6699 B avg (27 bodies); `space_save_state` avg 35 µs, restore into the confirmed world avg 64 µs |
| Downlink | 265148 B/s for two clients at 20 Hz |
| Whole frame (server + 2 prediction worlds + 2 confirmed worlds, with reconciliation) | avg 4.6 ms |
| Repeat-run fingerprint (seed 11, 500 ticks) | server blob hash `b8f3e20e8216bd24` in both runs |

Separate-process smoke run (not an automated test; `run_udp_demo.sh Typical 15`, same machine): server reached tick 1080, 0 late inputs, 360 snapshots sent; client 0 applied 291 snapshots, 277 exactly predicted, 14 reconciliations (184 re-simulated ticks); client 1 applied 289, 276 exact, 13 reconciliations.

Screenshot: `docs/screenshots/multiplayer_prediction.png` (captured with `run_showcase_scenario`, 240 frames).
