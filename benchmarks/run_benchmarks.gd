## Reproducible engine-level benchmarks for the manual physics API.
##   godot --headless --path . -s res://benchmarks/run_benchmarks.gd -- [--out=path.json] [--quick]
## (normally via tools/run_benchmarks.sh)
##
## Methodology: every measurement uses fresh worlds built from fixed recipes,
## runs a warm-up phase that is not measured, then records each operation
## individually with Time.get_ticks_usec() and reports mean / p50 / p95 / max.
## The system load average is recorded before and after, because the numbers are
## wall-clock times on a possibly shared machine.
extends SceneTree

var quick := false
var out_path := ""
var results := {}


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--quick":
			quick = true
		elif a.begins_with("--out="):
			out_path = a.substr(6)
	_run.call_deferred()


func _loadavg() -> String:
	# /proc files report size 0, so read through a process instead of FileAccess.
	var out := []
	if OS.execute("cat", ["/proc/loadavg"], out) == 0 and out.size() > 0:
		return str(out[0]).strip_edges()
	return "n/a"


func _stats(samples: PackedFloat64Array) -> Dictionary:
	var s := samples.duplicate()
	s.sort()
	var total := 0.0
	for v in s:
		total += v
	var n := s.size()
	return {
		"n": n, "mean_us": snappedf(total / max(n, 1), 0.01),
		"p50_us": s[int(n * 0.5)] if n > 0 else 0.0,
		"p95_us": s[min(n - 1, int(n * 0.95))] if n > 0 else 0.0,
		"max_us": s[n - 1] if n > 0 else 0.0,
	}


## A floor plus `n` boxes on a grid, all awake and colliding.
func _grid_world(n: int, label: String = "bench") -> SimWorld:
	var w := SimWorld.new(label)
	Scenarios.ground(w, 80.0)
	var side := int(ceil(sqrt(float(max(n, 1)))))
	for i in n:
		w.add_body("box", Vector3.ONE * 0.8, Vector3((i % side) * 1.6 - side * 0.8, 1.0 + (i / side % 3) * 0.9, (i / side) * 1.6 - side * 0.8),
			PhysicsServer3D.BODY_MODE_RIGID, {"can_sleep": false})
	w.commit()
	return w


func _bench_step_vs_bodies() -> void:
	var counts := [0, 1, 10, 50, 100, 250, 500] if not quick else [0, 10, 100]
	var warm := 60
	var meas := 300 if not quick else 60
	var rows := []
	for n in counts:
		var w := _grid_world(n)
		for i in warm:
			w.step()
		var samples := PackedFloat64Array()
		for i in meas:
			var t0 := Time.get_ticks_usec()
			PhysicsServer3D.space_step_safe(w.space, SimWorld.DT)
			samples.append(Time.get_ticks_usec() - t0)
		var st := _stats(samples)
		st["bodies"] = n
		st["steps_per_s"] = snappedf(1e6 / max(st["mean_us"], 0.001), 1)
		st["realtime_factor"] = snappedf(st["steps_per_s"] / 60.0, 0.1)
		rows.append(st)
		w.free_world()
	results["step_cost_vs_bodies"] = rows


func _bench_safe_vs_batch() -> void:
	var spaces := 16
	var bodies := 20
	var ticks := 120 if not quick else 30
	var worlds_a: Array = []
	var worlds_b: Array = []
	for i in spaces:
		worlds_a.append(_grid_world(bodies, "a"))
		worlds_b.append(_grid_world(bodies, "b"))
	for i in 30:
		for w in worlds_a:
			w.step()
		SimWorld.step_batch(worlds_b)
	var t0 := Time.get_ticks_usec()
	for t in ticks:
		for w in worlds_a:
			PhysicsServer3D.space_step_safe((w as SimWorld).space, SimWorld.DT)
	var safe_us := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for t in ticks:
		SimWorld.step_batch(worlds_b)
	var batch_us := Time.get_ticks_usec() - t0
	results["safe_vs_batch"] = {
		"spaces": spaces, "bodies_per_space": bodies, "ticks": ticks,
		"space_step_safe_total_ms": safe_us / 1000.0,
		"space_step_batch_total_ms": batch_us / 1000.0,
		"per_space_step_safe_us": snappedf(float(safe_us) / (spaces * ticks), 0.1),
		"per_space_step_batch_us": snappedf(float(batch_us) / (spaces * ticks), 0.1),
		"aggregate_space_steps_per_s_batch": snappedf(spaces * ticks / (batch_us / 1e6), 1),
	}
	for w in worlds_a + worlds_b:
		w.free_world()


func _bench_snapshot_vs_bodies() -> void:
	var counts := [10, 50, 100, 250, 500] if not quick else [10, 100]
	var reps := 100 if not quick else 20
	var rows := []
	for n in counts:
		var w := _grid_world(n)
		var twin := _grid_world(n, "twin")
		for i in 30:
			w.step()
			twin.step()
		var save := PackedFloat64Array()
		var restore := PackedFloat64Array()
		var transfer := PackedFloat64Array()
		var clone := PackedFloat64Array()
		var blob := PackedByteArray()
		for i in reps:
			var t0 := Time.get_ticks_usec()
			blob = PhysicsServer3D.space_save_state(w.space)
			save.append(Time.get_ticks_usec() - t0)
			t0 = Time.get_ticks_usec()
			PhysicsServer3D.space_restore_state(w.space, blob)
			restore.append(Time.get_ticks_usec() - t0)
			t0 = Time.get_ticks_usec()
			PhysicsServer3D.space_restore_state(twin.space, PhysicsServer3D.space_save_state(w.space))
			transfer.append(Time.get_ticks_usec() - t0)
			t0 = Time.get_ticks_usec()
			PhysicsServer3D.space_clone_state(w.space, twin.space)
			clone.append(Time.get_ticks_usec() - t0)
		rows.append({
			"bodies": n, "blob_bytes": blob.size(), "bytes_per_body": snappedf(float(blob.size()) / (n + 1), 0.1),
			"save": _stats(save), "restore": _stats(restore),
			"exact_transfer_save_plus_restore": _stats(transfer), "space_clone_state": _stats(clone),
		})
		w.free_world()
		twin.free_world()
	results["snapshot_vs_bodies"] = rows


func _bench_lifecycle() -> void:
	var reps := 100 if not quick else 20
	var empty := PackedFloat64Array()
	var populated_create := PackedFloat64Array()
	var populated_free := PackedFloat64Array()
	for i in reps:
		var t0 := Time.get_ticks_usec()
		var w := SimWorld.new("empty")
		w.free_world()
		empty.append(Time.get_ticks_usec() - t0)
	for i in reps:
		var t0 := Time.get_ticks_usec()
		var w := _grid_world(50)
		populated_create.append(Time.get_ticks_usec() - t0)
		t0 = Time.get_ticks_usec()
		w.free_world()
		populated_free.append(Time.get_ticks_usec() - t0)
	results["lifecycle"] = {
		"empty_space_create_free": _stats(empty),
		"create_50_body_world_incl_commit": _stats(populated_create),
		"free_50_body_world": _stats(populated_free),
		"live_after": SimWorld.lifecycle_counts(),
	}


## Rollback-style workload: restore a snapshot, then re-simulate k ticks.
func _bench_resimulation() -> void:
	var windows := [1, 5, 10, 30, 60] if not quick else [5, 30]
	var reps := 30 if not quick else 5
	var rows := []
	var w := _grid_world(30)
	for i in 30:
		w.step()
	var blob := w.save_state()
	for k in windows:
		var samples := PackedFloat64Array()
		for r in reps:
			var t0 := Time.get_ticks_usec()
			PhysicsServer3D.space_restore_state(w.space, blob)
			for i in k:
				PhysicsServer3D.space_step_safe(w.space, SimWorld.DT)
			samples.append(Time.get_ticks_usec() - t0)
		var st := _stats(samples)
		st["resim_ticks"] = k
		st["us_per_tick"] = snappedf(st["mean_us"] / k, 0.1)
		rows.append(st)
	w.free_world()
	results["restore_plus_resimulate_30_bodies"] = rows


func _run() -> void:
	var t_start := Time.get_ticks_msec()
	results["meta"] = {
		"engine": Engine.get_version_info(),
		"backend": ProjectSettings.get_setting("physics/3d/physics_engine"),
		"physics_thread": "separate" if ProjectSettings.get_setting("physics/3d/run_on_separate_thread") else "main",
		"cpu": OS.get_processor_name(), "threads": OS.get_processor_count(), "os": OS.get_name(),
		"debug_build": OS.is_debug_build(), "precision": "single",
		"jolt_velocity_steps": ProjectSettings.get_setting("physics/jolt_physics_3d/simulation/velocity_steps"),
		"jolt_position_steps": ProjectSettings.get_setting("physics/jolt_physics_3d/simulation/position_steps"),
		"dt": SimWorld.DT, "quick": quick,
		"loadavg_before": _loadavg(),
		"timestamp": Time.get_datetime_string_from_system(true),
	}
	print("benchmark: step cost vs bodies")
	_bench_step_vs_bodies()
	print("benchmark: space_step_safe vs space_step_batch")
	_bench_safe_vs_batch()
	print("benchmark: snapshot / transfer / clone vs bodies")
	_bench_snapshot_vs_bodies()
	print("benchmark: lifecycle")
	_bench_lifecycle()
	print("benchmark: restore + re-simulate")
	_bench_resimulation()
	results["meta"]["loadavg_after"] = _loadavg()
	results["meta"]["duration_s"] = (Time.get_ticks_msec() - t_start) / 1000.0
	var text := JSON.stringify(results, "  ")
	if out_path != "":
		var f := FileAccess.open(out_path, FileAccess.WRITE)
		f.store_string(text)
		f.close()
		print("written: ", out_path)
	print(_markdown())
	var leaks := SimWorld.lifecycle_counts()
	quit(0 if leaks["spaces"] == 0 and leaks["bodies"] == 0 else 1)


func _markdown() -> String:
	var m := "\n### Step cost vs body count (one space, space_step_safe)\n\n| bodies | mean µs | p50 | p95 | steps/s | × real time |\n|---:|---:|---:|---:|---:|---:|\n"
	for r in results["step_cost_vs_bodies"]:
		m += "| %d | %.1f | %d | %d | %d | %.1f |\n" % [r["bodies"], r["mean_us"], r["p50_us"], r["p95_us"], r["steps_per_s"], r["realtime_factor"]]
	var sb: Dictionary = results["safe_vs_batch"]
	m += "\n### space_step_safe per space vs one space_step_batch (%d spaces × %d bodies, %d ticks)\n\n| method | total ms | µs per space-step |\n|---|---:|---:|\n" % [sb["spaces"], sb["bodies_per_space"], sb["ticks"]]
	m += "| space_step_safe ×%d | %.1f | %.1f |\n| space_step_batch | %.1f | %.1f |\n" % [sb["spaces"], sb["space_step_safe_total_ms"], sb["per_space_step_safe_us"], sb["space_step_batch_total_ms"], sb["per_space_step_batch_us"]]
	m += "\n### Snapshot, exact transfer and clone cost vs body count\n\n| bodies | blob bytes | save µs (p50) | restore µs (p50) | exact transfer µs (p50) | space_clone_state µs (p50) |\n|---:|---:|---:|---:|---:|---:|\n"
	for r in results["snapshot_vs_bodies"]:
		m += "| %d | %d | %d | %d | %d | %d |\n" % [r["bodies"], r["blob_bytes"], r["save"]["p50_us"], r["restore"]["p50_us"], r["exact_transfer_save_plus_restore"]["p50_us"], r["space_clone_state"]["p50_us"]]
	var lc: Dictionary = results["lifecycle"]
	m += "\n### Lifecycle\n\n| operation | mean µs | p95 µs |\n|---|---:|---:|\n"
	for k in ["empty_space_create_free", "create_50_body_world_incl_commit", "free_50_body_world"]:
		m += "| %s | %.1f | %d |\n" % [k, lc[k]["mean_us"], lc[k]["p95_us"]]
	m += "\n### Restore + re-simulate (30-body world)\n\n| re-simulated ticks | mean µs | p95 µs | µs per tick |\n|---:|---:|---:|---:|\n"
	for r in results["restore_plus_resimulate_30_bodies"]:
		m += "| %d | %.1f | %d | %.1f |\n" % [r["resim_ticks"], r["mean_us"], r["p95_us"], r["us_per_tick"]]
	m += "\nload average before: %s · after: %s\n" % [results["meta"]["loadavg_before"], results["meta"]["loadavg_after"]]
	return m
