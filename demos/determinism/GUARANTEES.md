# What the Determinism Laboratory verifies, and what it does not

Everything below is backed by a test in `demos/determinism/tests/` or `tests/engine/`, run against the custom engine binary. Nothing here is taken from documentation alone.

## Verified (bit-exact)

Given **the same binary, on the same machine, with the same Jolt settings, the same time step (`dt`) and the same build configuration**, the manually stepped Jolt 3D backend produced bit-identical observable state in every check:

| Claim | Evidence |
|---|---|
| `space_step_safe` each tick, `space_step_batch` (any group size, any order, interleaved with other worlds) and mixed schedules give identical results | `test_matrix_batch` (13 scenarios) |
| `space_save_state`, advancing, `space_restore_state` and re-executing reproduces the original timeline exactly (also with gameplay state restored alongside) | `test_matrix_snapshot_restore`, `test_extended_5000_steps_periodic_restore_replay_exact` |
| A blob saved from one world restores into an identically built world, which then evolves identically | `test_matrix_clone_exact` |
| Mutating and advancing clones does not change the source world (state hash and blob bytes) | `test_matrix_isolation` |
| Creating, cloning, restoring and destroying worlds returns every live counter to baseline; memory growth stays bounded | `test_matrix_lifecycle`, `test_lifecycle_cycles_return_to_baseline_and_memory_is_bounded`, `test_create_and_free_whole_worlds_for_every_scenario` |
| 5000 consecutive steps with periodic restore/replay checks: no NaN, no blow-up, every replay exact | `test_extended_5000_steps_periodic_restore_replay_exact` |
| The same scenario in a **separate process** gives the same state hash | `test_cross_process_hash_of_every_scenario_matches` |
| An injected 1e-6 perturbation is reported at exactly the injected tick, with the right body and property | `test_first_divergence.gd` |

"Observable state" means everything the lab compares: position, rotation, linear and angular velocity, sleeping flag, contact counts (once a step has produced them), ray/shape/point query results, shape-cast fractions, area enter/exit events and pool membership.

## Verified, with limits (reported honestly, not hidden)

* **`space_clone_state` is PARTIAL** (as `space_get_feature` says). It copies transforms, velocities and sleep flags. Later steps diverge from the source, in every scenario tried. On the kinematic-platform scenario the destination body read back with a zero position and non-finite velocity immediately after the clone. The lab reports this as MISMATCH; it never claims clone equivalence. Use the exact transfer (`save_state` into `restore_state`) when equivalence matters.
* **Contact counts are not part of a snapshot.** Read straight after a restore or transfer they are stale; the next step rebuilds them and replays are exact. The lab excludes them from the immediate post-restore comparison and counts how often they were stale.
* **Area monitor events are not restored.** The engine's overlap bookkeeping is not in the snapshot, so after a restore the raw enter/exit events of the replay can be missing or spurious. The lab shows this as MISMATCH confined to the event record (physics state stays exact). The "restore-safe derived events" switch computes the events from a shape query instead; with it every comparison is EXACT.
* **MANUAL spaces never sleep on their own.** A resting body in a MANUAL space was still awake after 300 steps, while the same world in AUTO mode stepped manually did sleep (`test_manual_space_never_sleeps_but_auto_mode_does`). Setting the sleeping state explicitly works, is captured by snapshots, and sleeping bodies wake on contact. The sleeping scenario therefore applies a scripted sleep policy at tick 100.

## Not verified, not claimed

* Different binaries, compilers, CPU architectures or operating systems. Cross-platform determinism is neither claimed nor tested.
* Different Jolt project settings, or a different `dt` between runs.
* Single- versus double-precision builds.
* The GodotPhysics backend (2D or 3D); there the snapshot support level is PARTIAL.
* Anything unobservable through the public API: contact manifold internals, warm-start impulses, broadphase layout. A matching hash says nothing about them.
* Multi-threaded use: all `space_*` calls are main-thread only.

A different machine, build or setting may well give different bits. The lab can only tell you what happened on yours.
