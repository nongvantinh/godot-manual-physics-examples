## Lifecycle stress and extended re-simulation.
extends TestCase


func test_lifecycle_cycles_return_to_baseline_and_memory_is_bounded() -> void:
	var before := SimWorld.lifecycle_counts()
	var r := DetRun.create("lifecycle", "pendulum", {"ticks": 60})
	r.run_to_end()
	check_eq(r.result_name(), "EXACT", r.verdict())
	for c in r.checks:
		check(c["ok"], c["name"] + " " + c["detail"])
	r.free_run()
	var after := SimWorld.lifecycle_counts()
	for k in ["spaces", "bodies", "shapes", "joints", "areas"]:
		check_eq(after[k], before[k], "live %s back at baseline after 60 cycles (3 transient worlds each)" % k)
	check_gt(after["spaces_created_total"] - before["spaces_created_total"], 180, "at least 180 spaces were created")
	check_eq(after["spaces_created_total"] - before["spaces_created_total"], after["spaces_freed_total"] - before["spaces_freed_total"], "created == freed")
	metric("cycles", 60)
	metric("memory_growth_bytes_per_cycle_2nd_half", snappedf(r.growth_per_cycle, 1.0))
	metric("cycle_usec_avg", snappedf(_avg(r.cycle_usec), 1.0))
	check_lt(r.growth_per_cycle, DetRun.MEM_GROWTH_LIMIT_B, "static memory growth per cycle is bounded")


func _avg(a: PackedFloat64Array) -> float:
	var s := 0.0
	for v in a:
		s += v
	return s / maxf(1.0, a.size())


func test_create_and_free_whole_worlds_for_every_scenario() -> void:
	var before := SimWorld.lifecycle_counts()
	var mem0 := OS.get_static_memory_usage()
	var mems := PackedFloat64Array()
	var n := 0
	for round in 6:
		for scn in DetScenarios.IDS:
			var s := DetSim.create(scn, "w")
			for i in 3:
				s.step_single()
			s.free_sim()
			n += 1
		mems.append(float(OS.get_static_memory_usage()))
	var after := SimWorld.lifecycle_counts()
	for k in ["spaces", "bodies", "shapes", "joints", "areas"]:
		check_eq(after[k], before[k], "live %s at baseline after %d whole-world create/free cycles" % [k, n])
	var slope := (mems[mems.size() - 1] - mems[1]) / float((mems.size() - 2) * DetScenarios.IDS.size())
	metric("worlds_created_freed", n)
	metric("memory_slope_bytes_per_world_after_warmup", snappedf(slope, 1.0))
	metric("memory_total_growth_bytes", int(mems[mems.size() - 1] - mem0))
	check_lt(slope, DetRun.MEM_GROWTH_LIMIT_B, "no unbounded memory growth when creating and freeing worlds")


func test_extended_5000_steps_periodic_restore_replay_exact() -> void:
	var t0 := Time.get_ticks_usec()
	var r := DetRun.create("extended", "balls_box", {"ticks": 5000, "period": 250, "rewind_len": 40})
	r.run_to_end()
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	check_eq(r.result_name(), "EXACT", r.verdict())
	for c in r.checks:
		check(c["ok"], c["name"] + " (" + c["detail"] + ")")
	check_gt(r.restores, 15, "at least 15 restore/replay checks happened")
	check_lt(r.max_speed, DetRun.SPEED_LIMIT, "no energy blow-up")
	check_gt(r.max_speed, 1.0, "the agitated world stays in motion (the test is not trivially at rest)")
	check_eq(r.nonfinite_tick, -1, "no NaN/infinity")
	check_gt(r.compared, 5000, "every tick compared")
	var d := r.step_drift()
	metric("steps", 5000)
	metric("restores", r.restores)
	metric("wall_ms", snappedf(ms, 1.0))
	metric("max_speed_mps", snappedf(r.max_speed, 0.1))
	metric("max_abs_pos_m", snappedf(r.max_abs_pos, 0.1))
	metric("step_median_us_first_quarter", d.x)
	metric("step_median_us_last_quarter", d.y)
	metric("sleeping_max", r.sleeping_max)
	if r.mem_series.size() > 2:
		metric("static_memory_growth_bytes", int(r.mem_series[r.mem_series.size() - 1] - r.mem_series[0]))
	r.free_run()


func test_extended_second_scenario_with_joints_and_kinematic() -> void:
	for scn in ["pendulum", "platform"]:
		var r := DetRun.create("extended", scn, {"ticks": 1500, "period": 200, "rewind_len": 40})
		r.run_to_end()
		check_eq(r.result_name(), "EXACT", "%s: %s" % [scn, r.verdict()])
		check_gt(r.restores, 5, scn + ": restore/replay checks happened")
		r.free_run()


func test_cross_process_hash_of_every_scenario_matches() -> void:
	# Same scenario, same inputs, in a separate engine process: identical hash of the full
	# observation after 150 ticks. (Same binary and machine only; see GUARANTEES.md.)
	var args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", "res://demos/determinism/tests/hash_child.gd"]
	var out := []
	var code := OS.execute(OS.get_executable_path(), args, out, true)
	check_eq(code, 0, "child process exited cleanly")
	var remote := {}
	for line in "\n".join(out).split("\n"):
		if line.begins_with("DET "):
			var p := line.substr(4).split("=")
			remote[p[0]] = p[1].strip_edges()
	var same := 0
	for scn in DetScenarios.IDS:
		var s := DetSim.create(scn, "x")
		var last: DetObs
		for i in 150:
			last = s.step_single()
		if remote.get(scn, "") == last.hash:
			same += 1
		else:
			fail("%s: hash differs in a separate process (%s vs %s)" % [scn, remote.get(scn, "-"), last.hash])
		s.free_sim()
	metric("scenarios_identical_in_separate_process", same)
