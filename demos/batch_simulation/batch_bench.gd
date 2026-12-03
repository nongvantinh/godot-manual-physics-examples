## BatchBench: real measurements of batched simulation, shared by the scene's
## benchmark panel, the tests and the headless entry point.
## Everything is wall-clock (Time.get_ticks_usec) or a real counter
## (OS.get_static_memory_usage, SimWorld live counters). Timings on a shared
## machine are noisy; callers should report them with that caveat.
class_name BatchBench
extends RefCounted


## Runs one batch: creates `worlds` worlds, steps each `ticks` ticks, frees them.
## cfg: worlds, bodies, ticks, kind, mode ("batch" = one space_step_batch per tick
## over all worlds, "safe" = one space_step_safe per world per tick), dt, seed.
static func run_batch(cfg: Dictionary) -> Dictionary:
	var n: int = cfg.get("worlds", 8)
	var bodies: int = cfg.get("bodies", 12)
	var ticks: int = cfg.get("ticks", 120)
	var kind: String = cfg.get("kind", "rain")
	var mode: String = cfg.get("mode", "batch")
	var dt: float = cfg.get("dt", SimWorld.DT)
	var seed_base: int = cfg.get("seed", 1000)
	var t_wall := Time.get_ticks_usec()
	var mem0 := OS.get_static_memory_usage()
	var worlds: Array = []
	var t0 := Time.get_ticks_usec()
	for i in n:
		worlds.append(BatchRecipes.build(kind, bodies, seed_base + i, "bench%d" % i))
	var create_usec := Time.get_ticks_usec() - t0
	var mem_built := OS.get_static_memory_usage()
	var body_total := 0
	for w in worlds:
		body_total += (w as SimWorld).bodies.size()
	t0 = Time.get_ticks_usec()
	if mode == "batch":
		for t in ticks:
			SimWorld.step_batch(worlds, dt)
	else:
		for t in ticks:
			for w in worlds:
				(w as SimWorld).step(dt)
	var step_usec := Time.get_ticks_usec() - t0
	var mem_stepped := OS.get_static_memory_usage()
	var hashes: Array[String] = []
	for w in worlds:
		hashes.append((w as SimWorld).state_hash())
	var live_during := SimWorld.lifecycle_counts()
	t0 = Time.get_ticks_usec()
	for w in worlds:
		(w as SimWorld).free_world()
	var free_usec := Time.get_ticks_usec() - t0
	var step_s := maxf(step_usec / 1.0e6, 1.0e-9)
	var total_ticks := n * ticks
	return {
		"worlds": n, "bodies_per_world": bodies, "ticks": ticks, "kind": kind, "mode": mode,
		"dt": dt, "total_ticks": total_ticks, "total_body_steps": ticks * body_total,
		"step_usec": step_usec, "wall_usec": Time.get_ticks_usec() - t_wall,
		"create_usec": create_usec, "free_usec": free_usec,
		"create_usec_per_world": create_usec / maxf(n, 1.0), "free_usec_per_world": free_usec / maxf(n, 1.0),
		"ticks_per_s_aggregate": total_ticks / step_s,
		"ticks_per_s_per_world": ticks / step_s,
		"body_steps_per_s": ticks * body_total / step_s,
		"usec_per_world_tick": step_usec / maxf(total_ticks, 1.0),
		"static_mem_before": mem0, "static_mem_built": mem_built, "static_mem_stepped": mem_stepped,
		"static_mem_peak": OS.get_static_memory_peak_usage(),
		"live_spaces_during": live_during["spaces"], "live_bodies_during": live_during["bodies"],
		"hashes": hashes, "combined_hash": StateCompare.hash_bytes(",".join(hashes).to_utf8_buffer()),
	}


## Scaling with world count: for each count, the same work is run with one
## space_step_batch per tick and with per-world space_step_safe calls. The two
## must produce identical hashes.
static func run_scaling(counts: Array, ticks: int, bodies: int, kind: String = "rain") -> Array:
	var out: Array = []
	# Discarded warm-up run: the first stepped space in a process pays one-off costs.
	run_batch({"worlds": 2, "bodies": bodies, "ticks": 10, "kind": kind, "mode": "batch"})
	for c in counts:
		var b := run_batch({"worlds": c, "bodies": bodies, "ticks": ticks, "kind": kind, "mode": "batch"})
		var s := run_batch({"worlds": c, "bodies": bodies, "ticks": ticks, "kind": kind, "mode": "safe"})
		out.append({
			"worlds": c, "ticks": ticks,
			"batch_ticks_per_s": b["ticks_per_s_aggregate"], "safe_ticks_per_s": s["ticks_per_s_aggregate"],
			"batch_body_steps_per_s": b["body_steps_per_s"], "safe_body_steps_per_s": s["body_steps_per_s"],
			"batch_step_usec": b["step_usec"], "safe_step_usec": s["step_usec"],
			"batch_usec_per_world_tick": b["usec_per_world_tick"], "safe_usec_per_world_tick": s["usec_per_world_tick"],
			"create_usec_per_world": b["create_usec_per_world"], "free_usec_per_world": b["free_usec_per_world"],
			"hashes_equal": b["combined_hash"] == s["combined_hash"],
			"combined_hash": b["combined_hash"],
		})
	return out


## Repeated create/step/destroy cycles: returns one sample per cycle with the
## engine-side live counters and OS.get_static_memory_usage().
static func run_cycles(cycles: int, worlds: int, bodies: int, kind: String = "rain", ticks_per_cycle: int = 3) -> Dictionary:
	var baseline := SimWorld.lifecycle_counts()
	var mem_baseline := OS.get_static_memory_usage()
	var samples: Array = []
	for c in cycles:
		var t0 := Time.get_ticks_usec()
		var ws: Array = []
		for i in worlds:
			ws.append(BatchRecipes.build(kind, bodies, 500 + i, "cyc"))
		var create_usec := Time.get_ticks_usec() - t0
		for t in ticks_per_cycle:
			SimWorld.step_batch(ws, SimWorld.DT)
		t0 = Time.get_ticks_usec()
		for w in ws:
			(w as SimWorld).free_world()
		var free_usec := Time.get_ticks_usec() - t0
		var live := SimWorld.lifecycle_counts()
		samples.append({
			"cycle": c + 1, "static_mem": OS.get_static_memory_usage(),
			"spaces": live["spaces"], "bodies": live["bodies"], "shapes": live["shapes"],
			"create_usec": create_usec, "free_usec": free_usec,
		})
	return {"baseline": baseline, "mem_baseline": mem_baseline, "samples": samples,
		"worlds": worlds, "bodies": bodies, "cycles": cycles}


## Average cost of creating and freeing an empty space (microseconds).
static func space_cost(samples: int = 50) -> Dictionary:
	var ws: Array = []
	var t0 := Time.get_ticks_usec()
	for i in samples:
		ws.append(SimWorld.new("empty"))
	var create_usec := Time.get_ticks_usec() - t0
	t0 = Time.get_ticks_usec()
	for w in ws:
		(w as SimWorld).free_world()
	var free_usec := Time.get_ticks_usec() - t0
	return {"samples": samples, "create_usec_avg": create_usec / float(samples), "free_usec_avg": free_usec / float(samples)}
