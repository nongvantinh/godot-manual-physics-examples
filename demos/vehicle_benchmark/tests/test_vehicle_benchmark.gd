## Tests for the vehicle benchmark laboratory.
## Every test builds real worlds with VbTrack.build and steps them with the
## manual stepping API; nothing is mocked or approximated.
extends TestCase

const MAIN_SCENE := "res://demos/vehicle_benchmark/main.tscn"


func _all_configs() -> Array:
	return [VbConfig.preset(0), VbConfig.preset(1), VbConfig.preset(2), VbConfig.preset(3)]


func _run(id: String, cfg: VbConfig, opts: Dictionary = {}) -> VbRun:
	var r := VbRun.start(id, cfg, opts)
	r.run_alone()
	return r


# ---------------------------------------------------------------- model ---

func test_car_rests_on_its_suspension() -> void:
	var cfg := VbConfig.preset(1)
	var w := SimWorld.new("rest")
	var lay := VbTrack.build(w, cfg)
	w.commit()
	var veh := VbVehicle.new(cfg, lay["car"])
	VbTrack.place_car(w, lay, cfg, 0.0, 0.0, 0.0)
	for i in 120:
		veh.apply(w, Vector3.ZERO)
		w.step()
	check_eq(veh.rays_cast, 4, "every wheel casts one suspension ray on the same world per tick")
	var grounded := 0
	for g in veh.grounded:
		grounded += 1 if g else 0
	check_eq(grounded, 4, "all four wheels are on the ground at rest")
	var total_load := 0.0
	for l in veh.wheel_load:
		total_load += l
	check_near(total_load, cfg.mass * 9.8, cfg.mass * 9.8 * 0.02, "suspension carries the weight (sum of wheel loads)")
	check_lt(w.get_vel(lay["car"]).length(), 0.02, "car is at rest on its springs")
	check_near(w.get_pos(lay["car"]).y, VbVehicle.ride_height(cfg), 0.03, "ride height matches the static spring compression")
	metric("rest_load_error_N", absf(total_load - cfg.mass * 9.8))
	w.free_world()


func test_scenario_metrics_are_plausible() -> void:
	var cfg := VbConfig.preset(1)
	var accel := _run("accel", cfg)
	var brake := _run("brake", cfg)
	var top := _run("top", cfg)
	var t100: float = accel.metrics["t_0_100"]
	check(t100 > 3.0 and t100 < 9.0, "balanced car reaches 100 km/h in a plausible time (%.2f s)" % t100)
	var bd: float = brake.metrics["brake_dist"]
	check(bd > 20.0 and bd < 60.0, "braking distance from 100 km/h is plausible (%.1f m)" % bd)
	var topv: float = top.metrics["top_kmh"]
	check(topv > 100.0 and topv <= cfg.top_speed_kmh + 1.0, "top speed is below the limiter (%.1f km/h)" % topv)
	check_gt(brake.metrics["peak_long_g"], 0.7, "peak braking deceleration is a believable fraction of tyre grip")
	metric("balanced_t_0_100_s", t100)
	metric("balanced_brake_dist_m", bd)
	metric("balanced_top_kmh", topv)
	for r in [accel, brake, top]:
		r.owns_world_free()


func test_driving_through_cones_counts_hits() -> void:
	# A human-style (manual) run straight through the slalom line must knock cones over.
	var cfg := VbConfig.preset(1)
	var r := VbRun.start("slalom", cfg, {"manual": true})
	var guard := 0
	while not r.done and guard < 3000:
		var inp := Vector3(0.5, 0.0, 0.0)
		r.pre_tick(inp)
		r.world.step()
		r.post_tick()
		guard += 1
	check(r.done, "manual slalom run finished")
	check_gt(float(r.metrics["cones_hit"]), 3.0, "straight line through the cones hits several of them")
	# the automated driver weaves through them cleanly in the same world recipe
	var auto := _run("slalom", VbConfig.preset(1))
	metric("slalom_straight_cones_hit", r.metrics["cones_hit"])
	metric("slalom_auto_cones_hit", auto.metrics["cones_hit"])
	check(auto.metrics["slalom_t"] > 0.0, "automated slalom completes")
	r.owns_world_free()
	auto.owns_world_free()


func test_rollover_check_detects_a_tall_car() -> void:
	var cfg := VbConfig.preset(2)
	cfg.com_height = 0.5   # very high centre of mass, grippy tyres
	cfg.tyre_mu = 1.8
	var r := _run("corner", cfg)
	var low := _run("corner", VbConfig.preset(2))
	check(r.metrics["rolled"], "a car with a very high centre of mass rolls over in the cornering test")
	check(not low.metrics["rolled"], "the low sport car does not roll over")
	r.owns_world_free()
	low.owns_world_free()


# -------------------------------------------------- physics sanity (b) ---

func test_more_power_is_faster_and_stronger_brake_stops_shorter() -> void:
	var weak := VbConfig.preset(1)
	weak.power_kw = 70.0
	var strong := VbConfig.preset(1)
	strong.power_kw = 200.0
	var a := _run("accel", weak)
	var b := _run("accel", strong)
	check_lt(b.metrics["t_0_100"], a.metrics["t_0_100"], "more engine power gives a faster 0-100")
	var soft := VbConfig.preset(1)
	soft.brake_force = 6000.0
	var hard := VbConfig.preset(1)
	hard.brake_force = 12000.0
	var c := _run("brake", soft)
	var d := _run("brake", hard)
	check_lt(d.metrics["brake_dist"], c.metrics["brake_dist"], "stronger brakes give a shorter braking distance")
	var heavy := VbConfig.preset(1)
	heavy.mass = 1900.0
	var e := _run("accel", heavy)
	var f := _run("accel", VbConfig.preset(1))
	check_gt(e.metrics["t_0_100"], f.metrics["t_0_100"], "a heavier car accelerates more slowly")
	var slick := VbConfig.preset(1)
	slick.tyre_mu = 1.6
	var ice := VbConfig.preset(1)
	ice.tyre_mu = 0.7
	var g := _run("corner", slick)
	var h := _run("corner", ice)
	check_gt(g.metrics["lat_g"], h.metrics["lat_g"], "grippier tyres give more lateral acceleration")
	metric("power_70kw_t_0_100_s", a.metrics["t_0_100"])
	metric("power_200kw_t_0_100_s", b.metrics["t_0_100"])
	metric("brake_6000N_dist_m", c.metrics["brake_dist"])
	metric("brake_12000N_dist_m", d.metrics["brake_dist"])
	for r in [a, b, c, d, e, f, g, h]:
		r.owns_world_free()


# ------------------------------------------------ repeatability (a) ---

func test_repeated_runs_are_bit_identical() -> void:
	var cfg := VbConfig.preset(2)
	for id in ["accel", "slalom", "stability", "bump", "corner"]:
		var a := _run(id, cfg)
		var b := _run(id, cfg)
		check_eq(a.final_hash, b.final_hash, "%s: final state hash identical between repeated runs" % id)
		check(a.metrics == b.metrics, "%s: metrics identical (bit-exact floats) between repeated runs" % id)
		check(a.inputs == b.inputs, "%s: recorded scripted inputs identical" % id)
		var cmp := StateCompare.compare_captures(a.final_capture, b.final_capture, 0.0)
		check_eq(cmp["result"], StateCompare.Result.EXACT, "%s: StateCompare says EXACT (%s)" % [id, StateCompare.summary(cmp)])
		a.owns_world_free()
		b.owns_world_free()


func test_batch_stepping_equals_stand_alone_runs() -> void:
	# The whole benchmark (4 configs x 7 scenarios = 28 worlds) stepped through space_step_batch
	# must give the same metrics and final state as each run stepped alone in its own world.
	var cfgs := _all_configs()
	var bench := VbBenchmark.new()
	var t0 := Time.get_ticks_usec()
	bench.run_blocking(cfgs)
	var bench_wall := float(Time.get_ticks_usec() - t0) / 1.0e6
	check_eq(bench.finished_count, 28, "all 28 runs finished")
	check(bench.is_done(), "benchmark reports done")
	var solo_ticks := 0
	var solo_us := 0
	var mismatches := 0
	for ci in cfgs.size():
		for sid in VbRun.SCENARIOS:
			var solo := VbRun.start(sid, cfgs[ci])
			var s0 := Time.get_ticks_usec()
			solo.run_alone()
			solo_us += Time.get_ticks_usec() - s0
			solo_ticks += solo.tick
			var batch_res := bench.result(ci, sid)
			if batch_res["final_hash"] != solo.final_hash or batch_res["metrics"] != solo.metrics or batch_res["inputs"] != solo.inputs:
				mismatches += 1
				fail("config %d scenario %s differs between batched and stand-alone stepping" % [ci, sid])
			solo.owns_world_free()
	check_eq(mismatches, 0, "no batched run differs from its stand-alone run")
	var solo_tps := float(solo_ticks) / (float(solo_us) / 1.0e6)
	metric("benchmark_runs", bench.finished_count)
	metric("benchmark_world_ticks", bench.world_ticks)
	metric("benchmark_sim_seconds", snappedf(bench.total_sim_seconds(), 0.01))
	metric("benchmark_wall_s", snappedf(bench_wall, 0.01))
	metric("benchmark_throughput_ticks_per_s_batched", int(bench.throughput_ticks_per_s()))
	metric("benchmark_throughput_ticks_per_s_stand_alone", int(solo_tps))
	metric("benchmark_realtime_factor", snappedf(bench.realtime_factor(), 0.1))
	metric("benchmark_max_concurrent_worlds", bench.max_concurrent)
	metric("benchmark_batch_calls", bench.batch_calls)
	var bm := bench.config_metrics(1)
	metric("config_B_t_0_100_s", bm["t_0_100"])
	metric("config_B_brake_dist_m", bm["brake_dist"])
	metric("config_B_top_kmh", bm["top_kmh"])
	metric("config_B_lat_g", bm["lat_g"])
	check_gt(bench.throughput_ticks_per_s(), 100.0, "throughput is a positive measured number")
	# faster car is faster in the benchmark table too (cross-config sanity)
	check_lt(bench.config_metrics(2)["t_0_100"], bench.config_metrics(0)["t_0_100"], "Sport (C) beats Economy (A) in 0-100")
	check_lt(bench.config_metrics(2)["brake_dist"], bench.config_metrics(0)["brake_dist"], "Sport (C) brakes shorter than Economy (A)")


func test_run_order_and_companions_do_not_matter() -> void:
	# The same configuration benchmarked alone, and as the LAST of three, gives identical results.
	var cfg := VbConfig.preset(2)
	var a := VbBenchmark.new()
	a.batch_size = 1
	a.run_blocking([cfg], ["accel", "slalom", "bump"])
	var b := VbBenchmark.new()
	b.batch_size = 28
	b.run_blocking([VbConfig.preset(0), VbConfig.preset(1), cfg], ["bump", "accel", "slalom"])
	for sid in ["accel", "slalom", "bump"]:
		check_eq(a.result(0, sid)["final_hash"], b.result(2, sid)["final_hash"], "%s: same final hash with different neighbours, order and batch chunk size (1 vs 28 worlds per call)" % sid)
		check(a.result(0, sid)["metrics"] == b.result(2, sid)["metrics"], "%s: same metrics" % sid)


# ------------------------------------------ live world not disturbed (c) ---

func test_benchmark_does_not_disturb_live_world() -> void:
	var cfg := VbConfig.preset(1)
	var live := SimWorld.new("live")
	var lay := VbTrack.build(live, cfg)
	live.commit()
	var ref := SimWorld.new("ref")
	var ref_lay := VbTrack.build(ref, cfg)
	ref.commit()
	var live_veh := VbVehicle.new(cfg, lay["car"])
	var ref_veh := VbVehicle.new(cfg, ref_lay["car"])
	var bench := VbBenchmark.new()
	bench.start(_all_configs(), ["accel", "slalom", "stability"])
	var worlds_during := SimWorld.live_spaces
	var diverged := 0
	for i in 400:
		var inp := Vector3(1.0 if i < 250 else 0.0, 0.0 if i < 250 else 0.6, 0.3 * sin(i * 0.05))
		live_veh.apply(live, inp)
		ref_veh.apply(ref, inp)
		live.step()
		ref.step()
		bench.pump(1500)   # a slice of the benchmark every live tick
		if i % 40 == 0 and live.state_hash() != ref.state_hash():
			diverged += 1
	check_eq(diverged, 0, "live world hash equals the undisturbed reference at every checkpoint")
	check_eq(live.state_hash(), ref.state_hash(), "final live state identical to the reference run")
	var cmp := StateCompare.compare_worlds(live, ref, 0.0)
	check_eq(cmp["result"], StateCompare.Result.EXACT, "live vs reference EXACT (%s)" % StateCompare.summary(cmp))
	check_gt(float(bench.world_ticks), 100.0, "the benchmark really advanced while the live world was driven")
	check_gt(float(worlds_during), 10.0, "benchmark worlds coexisted with the live world")
	metric("live_world_ticks_with_benchmark_running", live.tick)
	metric("benchmark_world_ticks_during_live_run", bench.world_ticks)
	bench.cancel()
	live.free_world()
	ref.free_world()


# ------------------------------------------------------- cleanup (d) ---

func test_all_benchmark_worlds_are_freed() -> void:
	var before := SimWorld.lifecycle_counts()
	var bench := VbBenchmark.new()
	bench.start(_all_configs())
	var during := SimWorld.lifecycle_counts()
	check_eq(int(during["spaces"]) - int(before["spaces"]), 28, "28 benchmark worlds exist while it runs")
	for i in 5:
		bench.pump(2000)
	bench.cancel()
	var after_cancel := SimWorld.lifecycle_counts()
	check_eq(after_cancel["spaces"], before["spaces"], "cancelling frees every benchmark space")
	check_eq(after_cancel["bodies"], before["bodies"], "cancelling frees every benchmark body")
	check_eq(after_cancel["shapes"], before["shapes"], "cancelling frees every benchmark shape")
	bench.run_blocking(_all_configs(), ["accel", "brake"])
	var after_done := SimWorld.lifecycle_counts()
	check_eq(after_done["spaces"], before["spaces"], "a finished benchmark has freed all its worlds already")
	check_eq(after_done["bodies"], before["bodies"], "no bodies left after completion")
	check_eq(int(after_done["spaces_created_total"]) - int(after_done["spaces_freed_total"]),
		int(before["spaces_created_total"]) - int(before["spaces_freed_total"]), "created minus freed unchanged")


# ------------------------------------------------------ replay (e) ---

func test_scripted_inputs_replay_the_same_trajectory() -> void:
	var cfg := VbConfig.preset(1)
	for id in ["accel", "slalom", "stability"]:
		var original := VbRun.start(id, cfg, {"record_traj": true})
		original.run_alone()
		var rep := VbRun.start(id, cfg, {"record_traj": true, "replay": original.inputs})
		rep.run_alone()
		check_eq(original.traj.size(), rep.traj.size(), "%s: replay has the same number of ticks" % id)
		check(original.traj == rep.traj, "%s: replayed chassis trajectory is bit-identical (%d positions)" % [id, original.traj.size()])
		check_eq(original.final_hash, rep.final_hash, "%s: replay final state hash identical" % id)
		check(original.metrics == rep.metrics, "%s: replay produces identical metrics" % id)
		metric("replay_%s_ticks" % id, original.traj.size())
		original.owns_world_free()
		rep.owns_world_free()


func test_manual_run_on_a_used_live_world_matches_automated_result() -> void:
	# The live world has been driven around and has toppled cones; a manual run resets the car
	# and the cones to the scenario start and then behaves like the automated run.
	var cfg := VbConfig.preset(1)
	var auto := _run("accel", cfg)
	var live := SimWorld.new("live_used")
	var lay := VbTrack.build(live, cfg)
	live.commit()
	var veh := VbVehicle.new(cfg, lay["car"])
	VbTrack.place_car(live, lay, cfg, VbTrack.SLALOM_X, 20.0, 0.0)
	for i in 200:
		veh.apply(live, Vector3(1.0, 0.0, 0.1))
		live.step()
	var run := VbRun.start("accel", cfg, {"world": live, "lay": lay, "manual": true})
	var i := 0
	while not run.done and i < 3000:
		run.pre_tick(auto.inputs[run.tick] if run.tick < auto.inputs.size() else Vector3.ZERO)
		live.step()
		run.post_tick()
		i += 1
	check(run.done, "manual run finished")
	check_near(run.metrics["t_0_100"], auto.metrics["t_0_100"], 0.02, "manual 0-100 on a used world matches the automated time")
	if run.final_hash == auto.final_hash:
		note("manual run on a used world was even bit-identical to the automated run")
	else:
		note("manual run on a used world differed in the last bits (Jolt contact cache history), within tolerance")
	metric("used_world_t_0_100_error_s", absf(run.metrics["t_0_100"] - auto.metrics["t_0_100"]))
	live.free_world()
	auto.owns_world_free()


# ------------------------------------------------------------ scene (f) ---

func test_scene_opens_runs_showcase_and_closes() -> void:
	var scene := await open_scene(MAIN_SCENE, 3)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "main.gd implements run_showcase_scenario()")
	scene.call("run_showcase_scenario")
	await frames(120)
	var verdict: String = scene.call("finish_manual_run_for_test")
	check(verdict.begins_with("manual ") and verdict.contains("scripted"), "manual run finished and was compared with the scripted ghost: '%s'" % verdict)
	await frames(5)
	await close_scene(scene)
