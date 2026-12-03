# tests

- `run_tests.gd`: the headless runner. It discovers `tests/**/test_*.gd` and `demos/*/tests/test_*.gd`, checks for physics-resource leaks after every test, writes an optional JSON report and exits non-zero on failure. Run it with `tools/run_tests.sh [--filter=...] [--json=...]`.
- `framework/test_case.gd` (`TestCase`): assertions, metrics, notes, known engine issues, and scene helpers.
- `engine/`: contract tests for every engine API behaviour the demos rely on.
- `integration/`: launcher, scene start-up and cleanup, repeated demo/launcher transitions.
- `visual/shell_preview.tscn`: the smallest complete demo, used as a visual fixture.

Graphical validation: `tools/visual_tour.sh`.
