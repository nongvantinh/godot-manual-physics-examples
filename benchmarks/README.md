# benchmarks

- `run_benchmarks.gd`: the engine-level benchmark harness (step cost, batch vs single, snapshot/transfer/clone cost, lifecycle, restore + re-simulate). Run it with `tools/run_benchmarks.sh [--quick]`.
- `results/`: recorded results, one JSON file per machine and date.

Methodology and the latest tables are in [docs/benchmarks.md](../docs/benchmarks.md).
