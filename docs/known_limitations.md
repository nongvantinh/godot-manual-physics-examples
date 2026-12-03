# Known limitations

Every item below was observed on the showcase's engine build (`4.8.dev.mono..ea3227b44`, Jolt, Linux x86_64) and has evidence attached. Items marked **engine** would need changes in the engine. Items marked **design** are deliberate showcase choices.

## Engine

| # | Limitation | Evidence | Impact / workaround |
|---|---|---|---|
| E1 | `space_restore_state` into a structurally different space returns `false` but **partially mutates** the space (the docs say it is transactional) | `test_restore_rejects_structurally_different_space` records it as a KNOWN ENGINE ISSUE (0.16 m position change) | Only restore blobs into the space that produced them, or into a space built by the same recipe. Never use failed restores as "no-ops" |
| E2 | Exact save-in-A / restore-in-B transfer between identically built spaces is verified behaviour, not a documented contract (the class reference describes save/restore per space) | `test_cross_space_state_transfer_bit_exact` (passes) | Works and is pinned by a test. A dedicated "copy space state" API would make this official |
| E3 | `space_clone_state` is PARTIAL: no contact cache, warm start or joints; later steps diverge | `test_clone_state_isolation_and_partial_fidelity`: about 10 m after 120 steps on a chaotic pile | Use exact transfer (E2) for prediction and rollback; demo 07 shows both |
| E4 | Freeing a space that still contains bodies crashes (SIGSEGV) | Probe (engine crash dump) | Free bodies and joints, then shapes, then the space (`SimWorld.free_world`) |
| E5 | All `space_*` calls are main-thread only, so independent spaces cannot be stepped concurrently from scripts | `test_step_from_worker_thread_is_rejected`; class reference | Batch and schedule sequentially (demo 08) |
| E6 | `space_step_safe` flushes queries *before* stepping, so node transforms lag one step | Probe (node y 0.333 vs server 0.178); class reference | Read server state directly, or call `space_flush_queries` after stepping |
| E7 | New bodies are not part of a snapshot until the next step | Engine contract tests build every world with `SimWorld.commit()` before saving | Commit with a zero-dt step after building a world |
| E8 | Fixed per-step cost of about 0.4–0.6 ms when a space has awake dynamic bodies (empty space: 6 µs) | `tools/run_benchmarks.sh` (step cost vs bodies); demo 08 scaling benchmark | Limits accelerated throughput to roughly 1,500–2,500 steps/s per space on the (heavily loaded) test machine |
| E9 | Stepping many spaces can log "Jolt Physics job system exceeded the maximum number of jobs … Waiting" | Probes `spaces` (64 spaces) and `probe9` | Non-fatal, and the steps complete. Worth reporting upstream |
| E10 | Determinism is verified only for the same binary, machine, physics settings and dt | `test_cross_process_reproducibility`; demo 07 | Do not use lockstep across platforms or builds; snapshot/state-sync networking (demo 01) does not need it |
| E11 | Snapshot blobs are opaque and build-specific | Class reference: blobs are opaque and backend-specific | Not a save-game or wire format across builds; demo 01 notes that production netcode would send compact state |
| E12 | 2D snapshot support is PARTIAL (GodotPhysics2D: transforms and velocities only) | `space_get_feature` class reference | The fighting game uses Jolt 3D constrained to a plane |
| E13 | MANUAL spaces never sleep | `test_manual_mode_disables_sleeping`: a resting box sleeps in an AUTO space and stays awake in a MANUAL one | No sleep-based savings in long-running manual worlds |
| E14 | Each live space holds about 13 MB of static memory with the default `physics/jolt_physics_3d/limits/*` settings | Demo 08 measurement: 64 worlds took static memory from about 59 MB to about 901 MB | Lower the Jolt limit settings for many-world workloads (not measured here), or reuse worlds |
| E15 | `space_clone_state` can write non-finite values: on a scene with a kinematic platform, the destination body got position (0,0,0) and NaN/inf velocity right after the clone | `demos/determinism` tests record it as a KNOWN ENGINE ISSUE (scenario `platform`) | Do not use `space_clone_state` with kinematic bodies; use exact transfer (save → restore) |
| E16 | Area overlap bookkeeping is not part of the snapshot: after a restore or transfer, raw area monitor events go missing or turn spurious during replay | `demos/determinism` known issue "areas × snapshot/clone_exact/lifecycle/extended" | Derive overlap events from shape queries each tick (demo 07's "restore-safe derived events" mode makes every comparison exact) |
| E17 | Reported contact counts are not restored by a snapshot (stale until the next step) | `demos/determinism` (contact counts excluded only from the first post-restore comparison) | Read contacts after stepping, not directly after a restore |
| E18 | Query result *order* (ray/shape query lists) can differ after a restore, because the broadphase layout is not reproduced | `demos/determinism` compares query results as sets | Treat multi-result queries as unordered |

## Design choices

| # | Choice | Reason |
|---|---|---|
| D1 | Simulation worlds use server-level bodies (`SimWorld`) instead of `RigidBody3D` nodes | Explicit creation order (needed for exact transfer and clone pairing), no node-sync lag (E6), explicit cleanup |
| D2 | Object lifecycle under rollback uses fixed pools | Restore requires the same body set (E1, E2) |
| D3 | Network transport in demo 01 is an in-process simulated link (seeded `LossyChannel`) | Reproducible adverse conditions in tests; see the demo README for the separate-process status |
| D4 | Timings are wall-clock measurements on a shared, heavily loaded machine (load average about 16–18 during development) | All numbers are real but noisy; `docs/benchmarks.md` records methodology and load |
