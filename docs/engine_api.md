# Engine API audit

This document describes the manual-physics API of the engine binary that ships with this showcase. Every statement rests on one of two kinds of evidence:

- **Reference**: the engine's built-in class reference, i.e. the documentation embedded in the binary (open it in the editor's help, or dump it with `--dump-extension-api-with-docs`).
- **Verified**: a probe or an automated test run against the binary. Contract tests live in `tests/engine/test_engine_api.gd` and are named next to each claim.

Where the two disagree, the measured behaviour is documented and the disagreement is called out.

## 0. Build

| Item | Value |
|---|---|
| Binary | `Godot_v4.8.dev_mono_linux.x86_64` (Linux x86_64, mono, single precision) |
| `--version` | `4.8.dev.mono..ea3227b44` |
| 3D backend used | Jolt Physics (`physics/3d/physics_engine="Jolt Physics"`) |
| Physics thread | `physics/3d/run_on_separate_thread=false` (project default; all tests run this way) |
| Verified on | 11th Gen Intel i7-11800H (16 threads), Linux 6.17, 2026-12-03 |

To re-verify on your machine:

```bash
"$GODOT_BIN" --headless --dump-extension-api-with-docs   # signatures and reference text
tools/run_tests.sh --filter=engine                        # behavioural contract
```

## 1. Engine-provided vs application-provided

| Capability | Provided by the engine | Built at application level in this repo |
|---|---|---|
| Stop the automatic loop from advancing a space | `space_set_stepping_mode(MANUAL)` | N/A |
| Advance one space / many spaces by an explicit dt | `space_step`, `space_step_safe`, `space_step_batch` | Tick counters, fixed-timestep scheduling, per-world budgets |
| Capture/restore the complete simulation state of a space | `space_save_state`, `space_restore_state` | Snapshot ring buffers, timelines, gameplay-state snapshots, memory budgets |
| Copy state between spaces | `space_clone_state` (PARTIAL); save → restore between identically built spaces (exact, see §4.3) | World "recipes" that guarantee identical structure (`Scenarios`, each demo's recipe) |
| Independent queries per space | `space_get_direct_state` (works on MANUAL spaces) | N/A |
| Capability discovery | `space_get_feature` | N/A |
| Step the whole engine one tick | `Engine.physics_iteration(delta, dry_run)` | Not used by the demos (they own their spaces) |
| Prediction, reconciliation, rollback, replay, branching, input buffering, event confirmation, RNG state, object pools | N/A | Demos 01, 02, 03, 06 |
| Optimisation, benchmarking, scheduling of many worlds | N/A | Demos 04, 05, 08 |
| State comparison and hashing | N/A | `StateCompare`, `SimWorld.capture()` |

## 2. Stepping mode

### `PhysicsServer3D.space_set_stepping_mode(space: RID, mode: SpaceSteppingMode) -> void`
### `PhysicsServer3D.space_get_stepping_mode(space: RID) -> SpaceSteppingMode`
- **Enum** `SpaceSteppingMode`: `SPACE_STEPPING_MODE_AUTO = 0` (default for every new space), `SPACE_STEPPING_MODE_MANUAL = 1`. The same API exists on `PhysicsServer2D`.
- **Reference**: a MANUAL space is skipped by the engine's automatic physics loop and by `Engine.physics_iteration`, and advances only through explicit `space_step*` calls. Stepping mode is independent of `space_set_active`: a MANUAL space stays active and queryable. The change takes effect at the next physics tick, so set it right after `space_create()`, as `SimWorld._init` does.
- **Verified**: `test_manual_space_not_advanced_by_engine_loop`: a MANUAL body stays put while an AUTO body falls during 20 engine frames.
- **Verified: MANUAL spaces never sleep.** A resting body in a MANUAL space stays awake indefinitely. The same body in an AUTO space stepped by hand falls asleep (`test_manual_mode_disables_sleeping`). Consequences: there are no idle savings from sleeping (every dynamic body is simulated every step), and the `SLEEPING` flag stays `false` for dynamic bodies unless you set it explicitly.
- **Works on scene worlds too** (probe): `get_viewport().find_world_3d().space` can be set to MANUAL, and `RigidBody3D`/`CharacterBody3D` nodes then advance only when you step. With `own_world_3d = true`, use `find_world_3d()`, not `world_3d`.
- **No project setting** is involved: per-space stepping mode is the single switch.

## 3. Stepping

### `PhysicsServer3D.space_step(space: RID, delta: float) -> void`
- **Reference**: a low-level primitive that steps exactly one space. The caller must ensure the command queue is drained and the physics thread is idle, which is trivially true with `run_on_separate_thread=false`. Main thread only. It does not flush physics interpolation.
- **Verified**: does **not** advance `Engine.get_physics_frames()` and consumes no input edges (`test_manual_step_does_not_touch_engine_counters`). Stepping an AUTO space manually advances it in addition to the engine loop, so keep manually stepped spaces in MANUAL mode.

### `PhysicsServer3D.space_step_safe(space: RID, delta: float) -> void`
- **Reference**: the recommended entry point. It runs server sync → `space_flush_queries(space)` → `space_step(space, delta)` → end sync. Under `run_on_separate_thread=true`, the sync performs the cross-thread handshake.
- **Note**: the flush runs **before** the step, so body callbacks produced by step N are delivered at the start of step N+1, or by an explicit `space_flush_queries`.
- **Verified, main-thread only**: a call from a `WorkerThreadPool` task logs `space_step_safe must be called from the main thread` and does nothing (`test_step_from_worker_thread_is_rejected`).
- **Used by**: `SimWorld.step()`; every demo.

### `PhysicsServer3D.space_step_batch(spaces: Array[RID], delta: float) -> void`
- **Reference**: steps N spaces serially, in array order, inside one sync/end-sync bracket. An empty array is a no-op. Duplicates are stepped twice. Invalid RIDs are skipped with an error. Does not advance `Engine.get_physics_frames()`.
- **Verified**: bit-identical to `space_step_safe` and `space_step`, and independent of the order of spaces in the batch (`test_single_vs_batched_stepping_bit_exact`, `test_batch_order_independence`).
- It is not concurrent: it saves handshake overhead, not compute time. With the physics server on the main thread, the measured saving is within noise (`docs/benchmarks.md`).
- **Used by**: `SimWorld.step_batch()`; demos 04, 05, 07, 08.

### `PhysicsServer3D.space_flush_queries(space: RID) -> void`
- **Reference**: delivers the space's deferred query callbacks, i.e. one iteration of the per-space flush the automatic loop performs.
- **Node synchronisation (probe)**: after `space_step_safe`, a `RigidBody3D` node shows the *previous* tick until the next flush (node y = 0.333 while the server reports y = 0.178). The demos therefore read body state from the server (`body_get_state`) and draw it with `WorldView`.
- **Areas in MANUAL spaces (verified)**: area monitor callbacks arrive at the end of every step, even with raw `space_step` and no flush (2 events after 3 raw steps). `test_area_events_delivered_on_flush` covers delivery.

## 4. State capture, restoration and transfer

### `PhysicsServer3D.space_save_state(space: RID) -> PackedByteArray`
- **Reference**: serialises the space into an opaque blob. On Jolt it captures the complete simulation state (`FEATURE_STATE_SNAPSHOT = FULL`); on GodotPhysics3D only transforms and velocities (`PARTIAL`). Returns an empty array on failure. Main thread only.
- The blob is opaque and tied to the producing build. It is not a network or save-game format.
- **Precondition (verified)**: newly created bodies join the simulation on the next step, so call `SimWorld.commit()` (a zero-dt `space_step_safe`) after building a world and before its first snapshot.
- **Cost (measured)**: about 40 µs and about 5 KB for a 23-body world (`test_snapshot_restore_replay_bit_exact`). It scales with body and contact count; see `docs/benchmarks.md`.

### `PhysicsServer3D.space_restore_state(space: RID, state: PackedByteArray) -> bool`
- **Reference**: restores a blob; returns `false` for malformed blobs, blobs from another backend or dimension, or an internal failure. It is described as transactional: validated before anything is mutated. Bodies and areas must already exist.
- **Verified exact**: save → step 90 → restore → identical 90 steps gives bit-identical observable state (`test_snapshot_restore_replay_bit_exact`). Joints are covered too (`test_joints_restored_by_snapshot`).
- **Verified deviation from the reference**: restoring into a space with a *different body set* returns `false` (logging `Jolt RestoreState returned false (internal inconsistency)`), **after partially applying body state** (a measured position change of 0.16 m). This is recorded as a known engine issue by `test_restore_rejects_structurally_different_space`. Only format-level failures are fully transactional.
- Godot nodes pick up restored transforms on the next flush. Server reads (`body_get_state`) see them immediately.

### 4.3 Exact transfer between identically built spaces (save in A, restore in B)
- **Verified**: if space B was built by the same recipe as space A (same bodies, shapes and parameters, created in the same order, both committed), restoring A's blob into B succeeds, and B then evolves **bit-identically** to A (`test_cross_space_state_transfer_bit_exact`: 200 steps, 23 bodies, all values identical).
- The reference describes save/restore per space and does not promise cross-space use. Treat this as verified behaviour of this binary, not a documented contract. The showcase depends on it for exact prediction, rollback and speculative worlds (`SimWorld.copy_state_from`), and pins it with a contract test so a change fails loudly.
- Cost: about 76–110 µs for 23 bodies (save + restore).

### `PhysicsServer3D.space_clone_state(src_space: RID, dst_space: RID) -> bool`
- **Reference**: copies transform, linear velocity, angular velocity and sleep state of every body, matched by registration order. The destination must hold the same number of bodies in the same creation order. No bodies, areas or joints are created. All-or-nothing on count mismatch. Fidelity is `PARTIAL` on all backends: warm-start and contact-cache state are not preserved, so later steps can diverge.
- **Verified**: a count mismatch writes nothing (`test_clone_count_mismatch_is_all_or_nothing`). The immediate copy is accurate to about 1e-9. Divergence after 120 steps on a chaotic 23-body pile reached about 10 m (`test_clone_state_isolation_and_partial_fidelity`).
- **Isolation verified**: stepping the clone 120 ticks leaves the source's state hash and `space_save_state` blob byte-identical.

### `PhysicsServer3D.space_reset(space: RID) -> void`
- **Reference**: detaches all bodies, areas and soft bodies; their RIDs stay valid, and joints are not removed. Not used by the demos, which free whole worlds instead.

## 5. Capability discovery

### `PhysicsServer3D.space_get_feature(space: RID, feature: SpaceFeature) -> int`
- `SpaceFeature`: `FEATURE_STATE_SNAPSHOT=0`, `FEATURE_STATE_CLONE=1`, `FEATURE_MANUAL_STEP=2`. Returns a `SpaceFeatureSupport`: `NONE=0`, `PARTIAL=1`, `FULL=2`.
- **Verified (Jolt 3D)**: MANUAL_STEP=FULL, SNAPSHOT=FULL, CLONE=PARTIAL (`test_feature_levels_jolt`). **Reference**: GodotPhysics3D SNAPSHOT=PARTIAL, CLONE=PARTIAL; Dummy = all NONE. The 2D server has the same API surface backed by GodotPhysics2D (SNAPSHOT=PARTIAL), so the demos use Jolt 3D, including the side-view fighting game.

## 6. Engine-level stepping

### `Engine.physics_iteration(delta: float, dry_run: bool = false) -> bool`
- **Reference**: advances the whole engine by one physics tick: `_physics_process`, `SceneTree.physics_frame`, navigation, message queue, and stepping of **AUTO** spaces. MANUAL spaces are skipped. A normal tick advances `get_physics_frames()` and consumes input edges. Returns `true` only if the main loop requested quit.
- **Reference**: `dry_run = true` advances the solver only, with no `_physics_process`, frame counting or input-edge consumption. AUTO spaces are still stepped, so their state changes.
- **Not used by the demos**: they own MANUAL spaces and step them per space, which avoids side effects on the rest of the scene.

### `Input.get_action_edge_fingerprint() -> int`
- **Reference**: changes whenever an input action edge is consumed by a physics tick. Used here to prove that manual steps consume no input (`test_manual_step_does_not_touch_engine_counters`).

### `CharacterBody3D.move_and_slide(delta: float) -> bool`
- In this build the delta is an explicit argument, so the method can be driven from manual-step code without depending on the scene tree's physics time. The demos use velocity-driven rigid characters instead, so the character is part of the snapshot.

## 7. Queries, contacts and areas on independent spaces

- `PhysicsServer3D.space_get_direct_state(space)` works on MANUAL spaces from the main thread outside a step. Queries are confined to that space (`test_queries_run_against_independent_space`: the default world does not see the body).
- **Contacts (probe)**: `body_set_max_contacts_reported(body, n)` plus `body_get_direct_state(body).get_contact_count()` / `get_contact_collider_position(i)` / `get_contact_impulse(i)` work after manual steps.
- **Gravity of a new space (probe)**: `area_set_param(space_rid, AREA_PARAM_GRAVITY / AREA_PARAM_GRAVITY_VECTOR, value)`. `SimWorld` uses it for the zero-g world in demo 04.
- `space_get_contact_count` / `space_set_debug_contacts` work in debug builds only (always 0 in release templates, per the reference).

## 8. Lifecycle and ownership

- Each `space_create()` allocates a complete Jolt physics system. **Create plus free costs about 0.1–0.8 ms**, and **each live space holds about 13 MB** of static memory with the default Jolt limits (demo 08 measurement). Reuse worlds where possible.
- **Free order (verified)**: joints and bodies, then areas and shapes, then the space. Freeing a space that still contains bodies **crashed** the engine (SIGSEGV). `SimWorld.free_world()` encodes the safe order, and every test checks that the live RID counters return to baseline.
- Stress: 120 create/copy/clone/restore/free cycles leave no live RIDs (`test_space_lifecycle_stress`).

## 9. Threading and concurrency

- All `space_*` calls are main-thread only (reference text, and verified by `test_step_from_worker_thread_is_rejected`). Independent spaces therefore cannot be stepped concurrently from scripts. The showcase schedules them sequentially (demo 08) and does not claim concurrent stepping.
- Each step still uses the physics backend's internal worker threads. With awake dynamic bodies, a step costs **about 0.4–0.6 ms minimum** on the test machine (empty space: 6 µs; 500 boxes: 1.8 ms). Measured by `tools/run_benchmarks.sh`.
- Stepping many spaces can log `Jolt Physics job system exceeded the maximum number of jobs … Waiting for jobs to become available`. The step completes, and results are unaffected (demo 08 test).

## 10. Determinism

Verified: on the **same binary, same machine, same physics settings and same dt**, identical inputs produce bit-identical observable state:
- across single, batched and raw stepping, and across batch orders;
- across save → restore → replay;
- across identically built spaces (exact transfer);
- across **separate processes** (`test_cross_process_reproducibility` compares state hashes from a child engine process).

Not verified, and **not claimed**: other binaries, other CPU models or architectures, other operating systems, different physics project settings, GodotPhysics backends, or `run_on_separate_thread=true`. Assume cross-platform determinism does **not** hold. Demo 07 and `demos/determinism/GUARANTEES.md` hold the full matrix.

## 11. Where each API is used

| API | Demos | Contract test |
|---|---|---|
| `space_set_stepping_mode` | all (via `SimWorld`) | `test_manual_space_not_advanced_by_engine_loop`, `test_manual_mode_disables_sleeping` |
| `space_step_safe` | all | `test_single_vs_batched_stepping_bit_exact` |
| `space_step_batch` | 04, 05, 07, 08 | `test_single_vs_batched_stepping_bit_exact`, `test_batch_order_independence` |
| `space_save_state` / `space_restore_state` | 01, 02, 03, 04, 05, 06, 07, 08 | `test_snapshot_restore_replay_bit_exact`, `test_cross_space_state_transfer_bit_exact`, `test_restore_rejects_structurally_different_space` |
| `space_clone_state` | 07 (compared against exact transfer) | `test_clone_state_isolation_and_partial_fidelity`, `test_clone_count_mismatch_is_all_or_nothing` |
| `space_get_feature` | launcher, 07 | `test_feature_levels_jolt` |
| `space_flush_queries` | 07 (areas), `SimWorld.flush_queries` | `test_area_events_delivered_on_flush` |
| `space_get_direct_state` queries | 01, 02, 05, 07 | `test_queries_run_against_independent_space` |
