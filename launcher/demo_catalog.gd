## DemoCatalog: single source of truth for the eight demos (used by the
## launcher, the launcher navigation tests and the screenshot tool).
class_name DemoCatalog
extends RefCounted

const DEMOS := [
	{
		"id": "multiplayer_prediction", "number": "01",
		"title": "Multiplayer Prediction & Reconciliation",
		"problem": "Client-side prediction with server reconciliation when players push shared rigid bodies under latency, jitter and loss.",
		"apis": "space_set_stepping_mode · space_step_safe · space_save_state → space_restore_state",
	},
	{
		"id": "fighting_game_rollback", "number": "02",
		"title": "Fighting Game Rollback",
		"problem": "Roll back and re-execute fights when late remote inputs arrive: hits, damage and knockback without duplicated effects.",
		"apis": "space_save_state ring buffer · space_restore_state · shape queries on the rollback space",
	},
	{
		"id": "trajectory_prediction", "number": "03",
		"title": "Future Trajectory Prediction",
		"problem": "Predict a projectile's real future path, including bounces, moving obstacles and dynamic bodies, by simulating ahead in an independent space.",
		"apis": "save_state → restore_state into a prediction space · space_step_safe × N",
	},
	{
		"id": "spacecraft_pid", "number": "04",
		"title": "Spacecraft PID Laboratory",
		"problem": "Tune a thruster PID controller by evaluating candidates in accelerated, isolated simulations while the live craft keeps flying.",
		"apis": "independent spaces · space_step_batch · restore of a shared initial state",
	},
	{
		"id": "vehicle_benchmark", "number": "05",
		"title": "Vehicle Benchmark Laboratory",
		"problem": "Benchmark custom vehicle configurations off-screen (acceleration, braking and slalom) without driving every test by hand.",
		"apis": "off-screen spaces · ray queries per space · space_step_batch",
	},
	{
		"id": "time_manipulation", "number": "06",
		"title": "Time Manipulation & Branching",
		"problem": "Pause, rewind, scrub and branch a physics timeline using periodic snapshots and re-executed inputs.",
		"apis": "periodic space_save_state · space_restore_state · deterministic re-execution",
	},
	{
		"id": "determinism", "number": "07",
		"title": "Determinism & Correctness Laboratory",
		"problem": "Compare simulation behavior: batched vs single steps, snapshot replay, clone equivalence and isolation, lifecycle stress.",
		"apis": "every state API + StateCompare (exact / tolerance / mismatch / unobservable)",
	},
	{
		"id": "batch_simulation", "number": "08",
		"title": "Independent Worlds & Batch Simulation",
		"problem": "Many independent worlds at different rates (paused, reset, accelerated or headless), with measured throughput and scaling.",
		"apis": "space_create × N · space_step_batch · per-world budgets",
	},
]


static func scene_path(id: String) -> String:
	return "res://demos/%s/main.tscn" % id


static func readme_path(id: String) -> String:
	return "res://demos/%s/README.md" % id


static func preview_path(id: String) -> String:
	return "res://assets/previews/%s.png" % id
