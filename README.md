# Godot Manual Physics Showcase

This project contains eight interactive examples of manual physics stepping in a custom Godot 4.8 build. The examples show how to save and restore physics state, run independent simulations, and replay gameplay under the tested conditions.

[![Sponsor on GitHub](https://img.shields.io/badge/Sponsor-GitHub-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/nongvantinh)

**[Sponsor this work on GitHub](https://github.com/sponsors/nongvantinh)** | [Funding breakdown and terms](FUNDING.md)

The funding target is $5,940. At $4,320 in net contributions, I will submit the existing implementation as an upstream pull request. At the full target, I will carry out the final cleanup and implementation-related fixes.

![Launcher](docs/screenshots/launcher.png)

| # | Demo | Capability demonstrated |
|---|---|---|
| 01 | [Multiplayer Prediction & Reconciliation](demos/multiplayer_prediction/README.md) | Client prediction with server reconciliation when players push shared rigid bodies under latency, jitter, loss and reordering |
| 02 | [Fighting Game Rollback](demos/fighting_game_rollback/README.md) | GGPO-style rollback of hits, damage and knockback without duplicated effects |
| 03 | [Future Trajectory Prediction](demos/trajectory_prediction/README.md) | The real future path of a projectile, including bounces, moving obstacles and pushed bodies, simulated ahead in an independent world |
| 04 | [Spacecraft PID Laboratory](demos/spacecraft_pid/README.md) | Auto-tuning a thruster PID controller in accelerated, isolated simulations while the live ship keeps flying |
| 05 | [Vehicle Benchmark Laboratory](demos/vehicle_benchmark/README.md) | Off-screen benchmarks of customised vehicles (0–100, braking, slalom, cornering, suspension) |
| 06 | [Time Manipulation & Branching](demos/time_manipulation/README.md) | Pause, rewind, scrub, replay and branch a physics timeline with snapshots and re-executed inputs |
| 07 | [Determinism & Correctness Laboratory](demos/determinism/README.md) | State comparison across 13 scenarios × 7 comparisons, with first-divergence detection |
| 08 | [Independent Worlds & Batch Simulation](demos/batch_simulation/README.md) | Many worlds at independent rates, speculative forks, automated shot selection in independent worlds, measured scaling |

## What the engine build provides

```gdscript
var space := PhysicsServer3D.space_create()
PhysicsServer3D.space_set_active(space, true)
PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)  # the engine loop never steps it

PhysicsServer3D.space_step_safe(space, 1.0 / 60.0)          # advance exactly one tick, when you decide
var blob := PhysicsServer3D.space_save_state(space)          # save supported physics state
PhysicsServer3D.space_restore_state(space, blob)             # restore a compatible snapshot
PhysicsServer3D.space_step_batch(spaces, 1.0 / 60.0)         # many independent worlds under one handshake
```

Verified on the shipped binary (see [docs/engine_api.md](docs/engine_api.md) and `tests/engine/`):

- **Exact replay**: save → step → restore → identical steps gives bit-identical state.
- **Exact speculative worlds**: a snapshot restored into a second world built by the same recipe evolves bit-identically, which is the basis of prediction, rollback and "what-if" simulation in every demo. The authoritative world is never touched.
- **Batched and single stepping** give identical results, independent of order.
- **Reproducibility** holds across separate processes on the same binary and machine.
- **Limitations**: `space_clone_state` is partial; stepping is main-thread only, so there is no concurrent stepping; MANUAL spaces never sleep; a failed restore into a mismatched world can partially modify it. Cross-platform determinism is **not** claimed. See [docs/known_limitations.md](docs/known_limitations.md).

## Requirements

- The custom engine binary supplied with this showcase: `Godot_v4.8.dev_mono_linux.x86_64`, version `4.8.dev.mono..ea3227b44`. **Stock Godot does not have these APIs.** The launcher shows "Custom manual-physics API: MISSING" if you open the project with another build.
- Linux x86_64 (the platform the evidence was produced on), Jolt Physics (preconfigured in `project.godot`).

## Running

```bash
cp tools/local.env.example tools/local.env
# Set GODOT_BIN in tools/local.env, then load it before opening the editor.
source tools/godot_env.sh
"$GODOT_BIN" --path . --editor
```

In every demo: **Esc** returns to the launcher · **F1** help · **R** reset · **Tab** hides the panels · right-drag orbits the camera, wheel zooms. Each demo lists its own keys in its help panel and README.

## Record demo videos

With FFmpeg installed and a graphical session available, record the examples as individual MP4 files:

```bash
tools/record_demos.sh all
tools/record_demos.sh trajectory_prediction
```

The recordings use the actual demo scenes, scripted inputs and short captions. Each file is encoded as H.264 at 1600 × 900, 24 FPS, with a size limit of 10 MB. Videos and logs are saved in `build/videos/`, which is excluded from Git. See [recording guide](docs/recording.md) for options and notes on timing.

## Automated validation

```bash
tools/run_tests.sh                               # all tests; non-zero exit code on failure
tools/run_tests.sh --filter=determinism          # one area
tools/run_tests.sh --json=build/test-results.json
tools/run_benchmarks.sh                          # engine-level benchmarks → build/benchmarks.json
tools/visual_tour.sh                             # graphical run: launcher → every demo → launcher, twice, with screenshots
```

Latest full run: **138 passed, 0 failed, 7 documented known engine issues** (2026-12-03). The suite covers the engine contract, every demo's correctness claims (exact reference comparisons, isolation of authoritative worlds, no duplicated events, object lifecycle under rollback), scene start-up and cleanup, launcher navigation and repeated transitions, and resource-leak checks after every test. Results: [docs/implementation_report.md](docs/implementation_report.md). Benchmarks: [docs/benchmarks.md](docs/benchmarks.md).

## Repository layout

```
launcher/         showcase launcher and demo catalog
demos/<id>/       one directory per demo: main.tscn (F6), simulation core, README, tests/
shared/physics/   SimWorld (one MANUAL space, explicit API usage), Scenarios
shared/diagnostics StateCompare (exact / tolerance / mismatch / unobservable), RollingStat
shared/networking LossyChannel (seeded latency / jitter / loss / reorder)
shared/visualization, shared/ui   WorldView, Trail, LineGraph, DemoShell, theme
tests/            engine contract tests, launcher/integration tests, runner
benchmarks/       benchmark harness
tools/            run_tests.sh, run_benchmarks.sh, visual_tour.sh, capture.sh, record_demos.sh
docs/             engine API audit, limitations, benchmarks, report, authoring guide
```

New to the code? Start with [docs/demo_authoring_guide.md](docs/demo_authoring_guide.md) and `tests/visual/shell_preview.gd` (the smallest complete demo), then `shared/physics/sim_world.gd`.
