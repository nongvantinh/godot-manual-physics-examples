# .github

`workflows/tests.yml` runs `tools/run_tests.sh` and `tools/run_benchmarks.sh --quick` on a **self-hosted** Linux runner (manual trigger). The custom engine build is required and is not available on GitHub-hosted runners. Point the repository variable `GODOT_BIN` at the binary on the runner.
