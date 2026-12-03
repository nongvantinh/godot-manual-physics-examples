# Showcase acceptance contract

> Validation criteria for the showcase. Results: [implementation_report.md](implementation_report.md).

Every demo must deliver real interactive physics behavior, readable direct API usage and reproducible correctness and performance evidence. Placeholder scenes are not acceptance evidence.

## Multiplayer Prediction
Inject latency and replay pending inputs while players push rigid bodies.

Verify: Compare corrected state with reference; verify clone isolation.

## Fighting Game Rollback
Delay remote input; roll back attacks, hitboxes and knockback.

Verify: Compare health and hit events with no-delay reference; no duplicate events.

## Trajectory Prediction
Aim a projectile; predict bounces and dynamic collisions in a clone; then launch.

Verify: Compare predicted and actual trajectories at matching ticks.

## Spacecraft PID Laboratory
Evaluate thruster PID candidates in isolated simulations.

Verify: Measure settling time, overshoot, error and throughput; live craft unchanged.

## Vehicle Benchmark
Configure mass, power and suspension; run off-screen driving tests.

Verify: Measure acceleration, braking and handling repeatability.

## Time Manipulation
Rewind, replay inputs and branch an interactive world.

Verify: Compare restored/replayed state and verify gameplay event handling.

## Determinism Laboratory
Compare batched steps, snapshots, clones, contacts and sleeping bodies.

Verify: Report exact versus tolerance comparisons; test lifecycle and resource cleanup.

## Batch Simulation
Run independent worlds with configurable step budgets.

Verify: Measure ticks/s, resource growth and isolation; do not assume thread safety.

## Shared requirements

- Fixed explicit ticks; separate rendering and simulation.
- Verify source world isolation for speculative stepping, cleanup, lifecycle, contact callbacks and sleep/wake behavior.
- Record exact engine revision, backend, platform, compiler, build settings and seed.
- Separate gameplay state (inputs, RNG, timers, events, lifecycle) from physics snapshots.
- Do not claim cross-platform determinism without evidence; distinguish exact and tolerance matches.
- Publish measured results and reproduction commands, including failures; no fabricated metrics.
