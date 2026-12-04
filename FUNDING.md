# Funding the Godot manual physics implementation

**Engineering funding target: $5,940 USD**

I developed this manual physics implementation independently to support explicit physics stepping, state restoration and independent simulations in Godot. The implementation already exists. The funding target covers the work I have completed and a final round of cleanup and fixes.

**[Support the project through GitHub Sponsors](https://github.com/sponsors/nongvantinh).**

This is an independent funding campaign, not a Godot Foundation campaign. All sponsorship tiers are one-time contributions toward the same target.

## Engineering cost

The total funding target is $5,940. Of that amount, $4,320 covers the existing implementation and $1,620 covers the remaining work. I reduced the original price to make the implementation more accessible to the community.

The work involved far more than exposing a physics stepping function. It required changes across several parts of the engine, followed by months of debugging and validation.

| Work area | Scope | Price allocation (USD) |
|---|---|---:|
| Manual physics stepping | Per-space stepping, timestep control and API behavior | $570 |
| Main loop integration | Engine scheduling, synchronization and callbacks | $580 |
| Physics state serialization | State capture, restoration and validation | $690 |
| Physics space cloning | Independent spaces, state transfer and ownership | $360 |
| Isolated physics stepping | Independent execution, queries and speculative simulation | $440 |
| Jolt physics correctness | Backend behavior, solver state and regression investigation | $560 |
| Integration and validation | Refactoring, testing, documentation and upstream preparation | $1,120 |
| **Subtotal** | **Completed implementation** | **$4,320** |

The completed implementation and remaining work make up the following total:

| Allocation | Amount (USD) | Share |
|---|---:|---:|
| Existing implementation | $4,320 | 72.73% |
| Final polishing and implementation-related fixes | $1,620 | 27.27% |
| **Total** | **$5,940** | **100%** |

The first portion covers work already completed. The second covers final cleanup and fixes directly related to my changes. The demonstrated features do not need to be developed from scratch.

Milestones are based on net funds received after applicable platform fees and deductions.

## Work behind the existing implementation

Manual stepping alone is a relatively small feature compared with making an engine support reliable simulation replay and independent worlds. Once the application controls when physics advances, assumptions throughout the engine about time, synchronization, contacts, and state become important. A simulation can look correct in a short demonstration but still diverge during rollback.

The development effort included investigation, failed approaches, regression reproduction, debugging, implementation, review, builds and validation. Much of the work involved finding the first point at which two apparently identical simulations began to behave differently. That meant instrumenting the engine, replaying recorded gameplay, inspecting collision results and rebuilding the engine repeatedly. The following breakdown explains what each part of the price covers.

### 1. Manual physics stepping: $570

- Design the stepping controls around individual physics spaces, rather than requiring one global simulation policy for the entire process.
- Integrate explicit stepping with the existing physics server interfaces, including compatibility with the normal automatic stepping path.
- Account for synchronization, query delivery, invalid inputs and unsupported backend capabilities.
- Validate that a manually controlled world advances only when requested, while other worlds can continue independently.

The cost comes from preserving the existing engine behavior while adding a second way to drive simulation, not merely exposing a step function.

### 2. Main loop and timestep integration: $580

- Investigate the relationship between engine ticks, physics callbacks, input processing and simulation time.
- Separate manual advancement from assumptions made by the normal engine loop.
- Investigate character movement that depends on the implicit engine timestep rather than the timestep supplied by the simulation caller.
- Reproduce and investigate differences when identical inputs are executed at normal and accelerated simulation speeds.
- Check that changes do not introduce unintended extra ticks, input consumption or regressions in ordinary gameplay.

The difficulty is making time an explicit and consistent part of the simulation without breaking existing applications.

### 3. Physics state serialization and restoration: $690

- Establish whether Jolt can restore enough internal state to reproduce a simulation exactly under controlled conditions before committing to a public API.
- Design and validate state capture and restoration across the supported physics server interfaces.
- Investigate state completeness, incompatible snapshots, invalid data and the limitations of different backends.
- Test restoration followed by re-execution, rather than merely checking whether positions and velocities appear correct immediately after loading.

A physics world contains more than object transforms. Contact and solver history can affect future motion. Restoring visible state alone is not sufficient evidence that replay will remain consistent.

### 4. Physics space cloning and state transfer: $360

- Investigate how to transfer state between independent worlds without changing the source world.
- Account for object identity, compatible world structure, lifecycle and resource ownership.
- Test whether the copied world continues to behave like the source under identical inputs.
- Distinguish partial native cloning from exact state transfer under the verified matching-world conditions.

This work is necessary for trajectory prediction, rollback and speculative simulations. Native cloning limitations are explicitly documented rather than presented as full-fidelity support.

### 5. Isolated and batch stepping: $440

- Establish a safe execution boundary for simulations running independently of the live gameplay world.
- Investigate synchronization and threading restrictions, including whether separate worlds can be advanced concurrently.
- Support and validate batched stepping, different stepping schedules and off-screen execution.
- Check that speculative work does not unintentionally advance unrelated worlds or leak physics resources.

Batch stepping is supported, but simultaneous worker-thread stepping is not claimed. The cost includes investigating and validating those boundaries, not promising unsupported parallel execution.

### 6. Jolt physics correctness: $560

- Investigate collision failures involving sleeping and waking bodies.
- Reproduce incorrect area collision signal delivery and kinematic synchronization.
- Trace differences in collision and motion-query results through the physics pipeline when identical gameplay inputs produce different outcomes.
- Investigate broadphase, narrowphase and contact generation where necessary to locate the first divergence.
- Build and repeat targeted regressions before accepting a change as correct.

In one investigation, identical character movement inputs at normal and accelerated simulation speeds produced different motion-test results. Finding where the results first diverged required engine instrumentation and repeated replay comparisons. Changing a public API alone could not resolve this class of problem.

These investigations are separate from the general timestep integration work above: the focus here is backend collision correctness and the evidence needed to isolate its failures.

### 7. Integration and validation: $1,120

- Integrate the related changes into a coherent engine build and carry them across development versions.
- Build and test the custom engine, including its ordinary automatic physics path.
- Validate behavior using recorded gameplay inputs and real gameplay replay, not only minimal test scenes.
- Investigate regressions, repeat tests after changes and distinguish verified behavior from known limitations.
- Prepare reproducible examples, correctness tests, performance measurements and documentation.

A broad engine change requires validation across its boundaries. A passing isolated test is not enough to establish that networking, replay, collision queries and resource cleanup work together.

## Development record

The work took place over several months, with countless iterations of implementation, debugging, testing and validation. Each stage required repeated engine builds, regression investigations and gameplay replay comparisons. Issues discovered during testing often required revisiting earlier changes before the implementation could be trusted.

These costs are part of the same funding target. There are no separate charges for individual examples, tests or investigations.

## What is available today

The [showcase](README.md) runs on a custom Godot 4.8 build and contains eight interactive examples. [Watch the recorded demonstrations](README.md#interactive-demonstrations) or [download all eight MP4s](https://github.com/nongvantinh/godot-manual-physics-examples/releases/tag/demo-recordings).

| Example | Capability |
|---|---|
| [Multiplayer prediction](demos/multiplayer_prediction/README.md) | Client prediction and server reconciliation |
| [Fighting game rollback](demos/fighting_game_rollback/README.md) | Historical hit detection and gameplay replay |
| [Trajectory prediction](demos/trajectory_prediction/README.md) | Simulating future collisions without changing the live world |
| [Spacecraft PID](demos/spacecraft_pid/README.md) | Controller optimization in independent physics spaces |
| [Vehicle benchmarking](demos/vehicle_benchmark/README.md) | Automated off-screen vehicle evaluation |
| [Time manipulation](demos/time_manipulation/README.md) | Rewind, replay and timeline branching |
| [Determinism laboratory](demos/determinism/README.md) | State comparison and divergence detection |
| [Batch simulation](demos/batch_simulation/README.md) | Independent stepping and speculative simulations |

The documented full test run on December 3, 2026 recorded **138 passing tests, zero failed tests and seven known engine issues**. These results apply to the tested Jolt build and environment.

See the [implementation report](docs/implementation_report.md), [engine API](docs/engine_api.md), [benchmarks](docs/benchmarks.md) and [known limitations](docs/known_limitations.md). Native state cloning is partial; stepping is main-thread only; cross-platform determinism is not claimed.

## Funding milestones

The thresholds are cumulative. Contributions from all sponsors count toward the same target.

| Confirmed net funding (USD) | Milestone | Commitment |
|---|---|---|
| Below $4,320 | Partial funding | No upstream pull request for the consolidated implementation will be published. The public example project remains available. No additional engineering work is promised. |
| $4,320 or more (publication threshold) | Publish the existing implementation | Submit the existing engine changes as a public pull request to Godot. The implementation is provided as is, with its documented limitations. |
| $5,940 or more (full target) | Final polishing and fixes | Carry out a limited round of polishing and address issues directly related to the implementation. |

At the first milestone, publication is the commitment, not completion of the final stabilization work. The remaining $1,620 funds that stabilization work.

## Scope of final work

The changes affect several parts of the engine, including physics stepping, the main loop, synchronization, state handling and the Jolt backend. A change of this scope may expose issues in configurations or use cases beyond the current tests.

Once the full target is reached, I will investigate and address the implementation-related issues listed below, clean up the code and run regression tests. This budget also covers directly related issues reported during review, within the same limited scope. The issue identifiers refer to the [documented limitations](docs/known_limitations.md).

| Remaining work | Planned hours | Cost (USD) |
|---|---:|---:|
| Snapshot restoration failure and partial mutation (E1) | 8 | $240 |
| Invalid values when cloning kinematic bodies (E15) | 6 | $180 |
| Physics space cleanup crashes (E4) | 5 | $150 |
| Area overlap and event inconsistencies after restoration (E16) | 10 | $300 |
| Contact state and query synchronization (E6, E17) | 6 | $180 |
| Jolt job system warnings (E9) | 4 | $120 |
| API documentation and final code cleanup | 5 | $150 |
| Regression testing, engine builds and final validation | 10 | $300 |
| **Total** | **54** | **$1,620** |

The remaining work is budgeted at $30 per engineering hour, for a total of 54 planned hours. This is a limited stabilization budget, not a guarantee that every defect can be resolved.

No new features, additional backend support, unrelated engine fixes, ongoing maintenance, indefinite technical support or future-version compatibility work are included. Sponsorship does not purchase a service contract or guarantee that every possible issue can be resolved.

Godot maintainers retain control of upstream review and acceptance. Publication of a pull request does not guarantee its merger, a release date or acceptance of its design.

## Funding progress

All figures are in USD. This is a manually maintained record, not a live payment feed. Milestones are measured against confirmed net funds received, after applicable platform fees and deductions.

| Item | Amount or status |
|---|---:|
| Engineering target | $5,940 |
| Source publication threshold | $4,320 |
| Final polishing threshold | $5,940 |
| Confirmed contributions | Not yet reported |
| Platform fees and deductions | Not yet reported |
| Net funds received | Not yet reported |
| Funds allocated to engineering | Not yet reported |
| Last updated | December 6, 2026 |

Future updates will distinguish confirmed contributions, fees, net receipts and engineering allocations. Pledges and pending payments will not be counted as received funds. Sponsor identities will not be disclosed without permission.

## How to support

[Choose a one-time sponsorship tier on GitHub](https://github.com/sponsors/nongvantinh).

| Tier | One-time contribution (USD) |
|---|---:|
| Supporter | $10 |
| Individual contributor | $50 |
| Project supporter | $100 |
| Project sponsor | $250 |
| Bronze sponsor | $500 |
| Silver sponsor | $1,000 |
| Final polishing sponsor | $1,620 |
| Gold sponsor | $2,500 |
| Major sponsor | $4,320 |
| Principal sponsor | $5,940 |

Every contribution counts toward the same cumulative funding target. Tier names indicate contribution amounts, not separate purchases or exclusive benefits. No individual tier triggers publication or final polishing unless the corresponding net funding threshold has been reached.

**Contributions are non-refundable**, including if either funding threshold is not reached, except where a refund is required by applicable law or the payment platform's mandatory rules. This is not an all-or-nothing escrow campaign. Partial funding does not entitle sponsors to an upstream pull request, additional source publication or additional work.

The existing implementation is offered as is. Once the publication threshold is reached, the engine changes will be made available through a public pull request. Only the full funding target triggers the limited final polishing and fixes described above. There is no commitment to further development beyond that scope.

Please review the funding milestones, technical limitations and these terms before contributing.

Funding and engineering updates will be recorded on this page.

[Return to the showcase](README.md).
