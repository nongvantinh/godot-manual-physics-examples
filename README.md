# Godot Manual Physics Showcase

This project demonstrates a custom Godot 4.8 physics implementation that gives the application control over when and how individual physics worlds advance. It provides manual per-space stepping, physics snapshots and restoration, independent simulation spaces, and batched stepping.

These capabilities are useful for multiplayer client prediction, rollback networking, replay, trajectory prediction, controller tuning, automated benchmarks and other applications that need to simulate a world without advancing the live gameplay world.

The showcase is a single Godot project with eight independently runnable demos. Each demo exposes its configuration, simulation state, measurements and validation results. The custom engine build is required; these APIs are not available in stock Godot.

[![Sponsor on GitHub](https://img.shields.io/badge/Sponsor-GitHub-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/nongvantinh)

**[Sponsor this work](https://github.com/sponsors/nongvantinh)** · [Funding breakdown and terms](FUNDING.md) · [Download the demo project](https://github.com/nongvantinh/godot-manual-physics-examples/archive/refs/heads/development.zip) · [All demo recordings](https://github.com/nongvantinh/godot-manual-physics-examples/releases/tag/demo-recordings)

The funding target is $5,940. At $4,320 in net contributions, I will submit the existing implementation as an upstream pull request. At the full target, I will carry out the final cleanup and implementation-related fixes.

## Interactive demonstrations

The animated previews below are short excerpts from the actual recorded demos. Click a preview or full recording link to access the captioned 1600 × 900 MP4 (24 FPS). Each demo can also be run directly from the project launcher.

### 01. Multiplayer Prediction & Reconciliation

Predict local movement, shared rigid-body interactions and projectiles while authoritative snapshots arrive over a simulated network. The recording changes latency from 20 to 180 and 300 ms, adds packet loss and shows reconciliation and prediction errors.

[![Multiplayer Prediction & Reconciliation animated preview](docs/previews/multiplayer_prediction.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/multiplayer_prediction.mp4)

[Full recording (45 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/multiplayer_prediction.mp4) · [Demo documentation](demos/multiplayer_prediction/README.md)

### 02. Fighting Game Rollback

Replay late remote inputs to correct speculative hits. A predicted hit becomes a miss and a predicted miss becomes a confirmed hit, with an event ledger and rollback timeline.

[![Fighting Game Rollback animated preview](docs/previews/fighting_game_rollback.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/fighting_game_rollback.mp4)

[Full recording (41 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/fighting_game_rollback.mp4) · [Demo documentation](demos/fighting_game_rollback/README.md)

### 03. Future Trajectory Prediction

Advance a separate physics world to predict collisions before firing. The actual projectile matches the prediction, then a deliberate change after launch causes measurable divergence.

[![Future Trajectory Prediction animated preview](docs/previews/trajectory_prediction.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/trajectory_prediction.mp4)

[Full recording (41 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/trajectory_prediction.mp4) · [Demo documentation](demos/trajectory_prediction/README.md)

### 04. Spacecraft PID Laboratory

Evaluate PID controller gains in independent worlds after changing the spacecraft mass distribution. Compare candidate objective scores and apply selected gains to the live ship.

[![Spacecraft PID Laboratory animated preview](docs/previews/spacecraft_pid.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/spacecraft_pid.mp4)

[Full recording (43 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/spacecraft_pid.mp4) · [Demo documentation](demos/spacecraft_pid/README.md)

### 05. Vehicle Benchmark Laboratory

Run 28 off-screen tests across four vehicle configurations, compare acceleration, braking, handling and suspension metrics, and drive alongside a separately simulated benchmark ghost.

[![Vehicle Benchmark Laboratory animated preview](docs/previews/vehicle_benchmark.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/vehicle_benchmark.mp4)

[Full recording (44 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/vehicle_benchmark.mp4) · [Demo documentation](demos/vehicle_benchmark/README.md)

### 06. Time Manipulation & Branching

Restore snapshots and replay recorded inputs to rewind gameplay, create an alternative timeline, switch between branches and verify the restored game state.

[![Time Manipulation & Branching animated preview](docs/previews/time_manipulation.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/time_manipulation.mp4)

[Full recording (45 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/time_manipulation.mp4) · [Demo documentation](demos/time_manipulation/README.md)

### 07. Determinism & Correctness Laboratory

Compare reference and subject worlds for single versus batched stepping, snapshot replay and exact cross-space transfer. The recording also shows divergence after partial native cloning.

[![Determinism & Correctness Laboratory animated preview](docs/previews/determinism.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/determinism.mp4)

[Full recording (43 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/determinism.mp4) · [Demo documentation](demos/determinism/README.md)

### 08. Independent Worlds & Batch Simulation

Advance worlds at independent rates, pause or reset one world, fork alternative futures, and evaluate candidate cannon shots before executing the selected action. Stepping is sequential on the main thread.

[![Independent Worlds & Batch Simulation animated preview](docs/previews/batch_simulation.gif)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/batch_simulation.mp4)

[Full recording (43 seconds, MP4)](https://github.com/nongvantinh/godot-manual-physics-examples/releases/download/demo-recordings/batch_simulation.mp4) · [Demo documentation](demos/batch_simulation/README.md)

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

Verified on the tested custom binary (see [docs/engine_api.md](docs/engine_api.md) and `tests/engine/`):

- **Exact replay**: save → step → restore → identical steps gives bit-identical state.
- **Exact speculative worlds**: a snapshot restored into a second world built by the same recipe evolves bit-identically, which is the basis of prediction, rollback and "what-if" simulation in every demo. The authoritative world is never touched.
- **Batched and single stepping** give identical results, independent of order.
- **Reproducibility** holds across separate processes on the same binary and machine.
- **Limitations**: `space_clone_state` is partial; stepping is main-thread only, so there is no concurrent stepping; MANUAL spaces never sleep; a failed restore into a mismatched world can partially modify it. Cross-platform determinism is **not** claimed. See [docs/known_limitations.md](docs/known_limitations.md).

## Requirements

- The custom engine binary used to validate this showcase: `Godot_v4.8.dev_mono_linux.x86_64`, version `4.8.dev.mono..ea3227b44`. **Stock Godot does not have these APIs.** The launcher shows "Custom manual-physics API: MISSING" if you open the project with another build.
- Linux x86_64 (the platform the evidence was produced on), Jolt Physics (preconfigured in `project.godot`).

## Download and run

Download the [demo project](https://github.com/nongvantinh/godot-manual-physics-examples/archive/refs/heads/development.zip) and a custom engine build:

- [Linux x86_64 (Mono)](https://github.com/nongvantinh/godot-build-scripts/releases/download/4.8.dev/Godot_v4.8.dev_mono_linux_x86_64.zip)
- [Windows x86_64 (Mono)](https://github.com/nongvantinh/godot-build-scripts/releases/download/4.8.dev/Godot_v4.8.dev_mono_winx86_64.zip)

Extract both archives, then open the project's `project.godot` with the custom editor. The published validation results are for Linux x86_64 with Jolt; the Windows download is not a claim of equivalent test coverage.

For command-line use on Linux:

```bash
cp tools/local.env.example tools/local.env
# Set GODOT_BIN in tools/local.env, then load it before opening the editor.
source tools/godot_env.sh
"$GODOT_BIN" --path . --editor
```

In every demo: **Esc** returns to the launcher · **F1** help · **R** reset · **Tab** hides the panels · right-drag orbits the camera, wheel zooms. Each demo lists its own keys in its help panel and README.
