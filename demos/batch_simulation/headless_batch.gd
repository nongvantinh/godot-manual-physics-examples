## Headless batch runner: simulates many independent worlds with no window and
## no rendering, prints one JSON object, exits.
##
##   godot --headless --path . -s res://demos/batch_simulation/headless_batch.gd -- \
##       --worlds=16 --bodies=12 --ticks=300 --recipe=rain --mode=batch
##
## Options (all optional):
##   --worlds=N      independent worlds, 1..64              (default 8)
##   --bodies=N      bodies per world (recipe dependent)    (default 12)
##   --ticks=N       simulation horizon per world           (default 300)
##   --recipe=NAME   rain | stack | ramp                    (default rain)
##   --mode=M        batch (one space_step_batch per tick over all worlds)
##                   | safe (one space_step_safe per world) (default batch)
##   --dt=SECONDS    fixed timestep                         (default 1/60)
##   --seed=N        base seed, world i uses seed+i         (default 1000)
##   --scaling       also run the 1,2,4,...,64 worlds scaling sweep (batch vs safe)
##   --cycles=N      also run N create/step/destroy cycles and report memory
##
## The last stdout line that starts with "{" is the JSON summary. Worlds are
## stepped sequentially on the main thread; this is not a multi-threaded run.
extends SceneTree


func _initialize() -> void:
	var cfg := {"worlds": 8, "bodies": 12, "ticks": 300, "kind": "rain", "mode": "batch", "dt": SimWorld.DT, "seed": 1000}
	var do_scaling := false
	var cycles := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--worlds="):
			cfg["worlds"] = clampi(int(a.substr(9)), 1, 64)
		elif a.begins_with("--bodies="):
			cfg["bodies"] = maxi(1, int(a.substr(9)))
		elif a.begins_with("--ticks="):
			cfg["ticks"] = maxi(1, int(a.substr(8)))
		elif a.begins_with("--recipe="):
			cfg["kind"] = a.substr(9)
		elif a.begins_with("--mode="):
			cfg["mode"] = a.substr(7)
		elif a.begins_with("--dt="):
			cfg["dt"] = float(a.substr(5))
		elif a.begins_with("--seed="):
			cfg["seed"] = int(a.substr(7))
		elif a == "--scaling":
			do_scaling = true
		elif a.begins_with("--cycles="):
			cycles = int(a.substr(9))
	var counts_before := SimWorld.lifecycle_counts()
	var summary := BatchBench.run_batch(cfg)
	var out := {
		"tool": "headless_batch", "engine": Engine.get_version_info()["string"],
		"backend": ProjectSettings.get_setting("physics/3d/physics_engine"),
		"threading": "sequential on the main thread (space_* calls are main-thread only)",
		"config": cfg, "result": summary,
		"live_after": SimWorld.lifecycle_counts(), "live_before": counts_before,
		"cpu": OS.get_processor_name(), "cores": OS.get_processor_count(),
	}
	if do_scaling:
		out["scaling"] = BatchBench.run_scaling([1, 2, 4, 8, 16, 32, 64], mini(int(cfg["ticks"]), 120), int(cfg["bodies"]), cfg["kind"])
	if cycles > 0:
		out["cycles"] = BatchBench.run_cycles(cycles, mini(int(cfg["worlds"]), 16), int(cfg["bodies"]), cfg["kind"])
	out["space_cost"] = BatchBench.space_cost(50)
	out["live_final"] = SimWorld.lifecycle_counts()
	print(JSON.stringify(out))
	quit(0)
