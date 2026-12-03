extends TestCase
## Tests for the batch simulation demo. Every comparison is against an
## independently built reference world (same recipe, solo stepping), by state hash.

const KIND := "rain"
const BODIES := 10


func _ref_hash(seed_value: int, ticks: int, kind: String = KIND, bodies: int = BODIES) -> String:
	var w := BatchRecipes.build(kind, bodies, seed_value, "ref")
	for i in ticks:
		w.step()
	var h := w.state_hash()
	w.free_world()
	return h


# (a) worlds are independent ---------------------------------------------------

func test_worlds_are_independent() -> void:
	var sim := BatchSim.new()
	sim.build(4, KIND, BODIES, 0, 2000)
	# A: runs at 1x. B: paused. C: reset in the middle. D: runs at 4x.
	var rates := [1.0, 1.0, 1.0, 4.0]
	for i in 4:
		sim.worlds[i].rate = rates[i]
	sim.worlds[1].paused = true
	for f in 20:
		sim.frame()
	check_eq(sim.worlds[2].world.tick, 20, "C ran 20 ticks before its reset")
	sim.worlds[2].reset()
	for f in 20:
		sim.frame()
	check_eq(sim.worlds[0].world.tick, 40, "A took 40 ticks")
	check_eq(sim.worlds[1].world.tick, 0, "B (paused) took no ticks")
	check_eq(sim.worlds[2].world.tick, 20, "C restarted from tick 0 and took 20")
	check_eq(sim.worlds[3].world.tick, 160, "D at 4x took 160 ticks")
	check_eq(sim.worlds[0].world.state_hash(), _ref_hash(2000, 40), "A equals a solo reference run (40 ticks)")
	check_eq(sim.worlds[1].world.state_hash(), _ref_hash(2001, 0), "B (paused) equals a fresh world")
	check_eq(sim.worlds[2].world.state_hash(), _ref_hash(2002, 20), "C after reset equals a solo reference run (20 ticks)")
	check_eq(sim.worlds[3].world.state_hash(), _ref_hash(2003, 160), "D equals a solo reference run (160 ticks)")
	check(sim.worlds[0].world.state_hash() != sim.worlds[1].world.state_hash(), "worlds with different seeds are different")
	sim.clear()


# (b) different rates ----------------------------------------------------------

func test_rate_multipliers_match_reference_ticks() -> void:
	var sim := BatchSim.new()
	sim.build(5, KIND, BODIES, 0, 3000)
	var rates := [0.0, 0.5, 1.0, 4.0, 16.0]
	var expected := [0, 15, 30, 120, 480]
	for i in 5:
		sim.worlds[i].rate = rates[i]
	var frames_run := 30
	for f in frames_run:
		sim.frame()
	for i in 5:
		check_eq(sim.worlds[i].world.tick, expected[i], "rate %sx after %d frames" % [rates[i], frames_run])
		check_eq(sim.worlds[i].world.state_hash(), _ref_hash(3000 + i, expected[i]), "world at %sx equals a reference stepped %d ticks" % [rates[i], expected[i]])
	metric("ticks_after_30_frames", expected)
	sim.clear()


func test_horizon_finishes_worlds() -> void:
	var sim := BatchSim.new()
	sim.build(3, KIND, BODIES, 50, 3100)
	sim.worlds[0].rate = 16.0
	sim.worlds[1].rate = 4.0
	sim.worlds[2].rate = 1.0
	for f in 20:
		sim.frame()
	check_eq(sim.worlds[0].state_name(), "finished", "16x world finished by frame 4")
	check_eq(sim.worlds[0].world.tick, 50, "finished world stops exactly at the horizon")
	check_eq(sim.worlds[1].world.tick, 50, "4x world clamped to the horizon")
	check_eq(sim.worlds[2].state_name(), "running", "1x world still running at tick 20")
	check_eq(sim.worlds[0].world.state_hash(), _ref_hash(3100, 50), "finished world equals reference at the horizon")
	sim.clear()


func test_step_budget_leaves_debt_without_losing_ticks() -> void:
	var sim := BatchSim.new()
	sim.build(4, KIND, BODIES, 0, 3200)
	sim.budget_mode = BatchSim.Budget.TICK_CAP
	sim.tick_cap = 2
	for f in 40:
		var r := sim.frame()
		check(r["ticks"] <= 2, "frame %d respects the cap" % f)
	check_eq(sim.total_ticks, 80, "40 frames x cap 2 world-ticks")
	var counts: Array[int] = []
	for bw in sim.worlds:
		counts.append(bw.world.tick)
	check_eq(counts.reduce(func(a, b): return a + b, 0), 80, "executed ticks are accounted per world")
	var mx: int = counts.max()
	var mn: int = counts.min()
	check(mx - mn <= 2, "round-robin keeps starvation fair (ticks %s)" % str(counts))
	check(sim.worlds[0].behind() > 0, "unmet ticks are kept as debt")
	# Each world still equals a reference stepped the number of ticks it actually got.
	for i in 4:
		check_eq(sim.worlds[i].world.state_hash(), _ref_hash(3200 + i, counts[i]), "budget-limited world %d equals reference at %d ticks" % [i, counts[i]])
	metric("starved_ticks_per_world", counts)
	sim.clear()


# (c) forks --------------------------------------------------------------------

func test_forks_start_identical_and_leave_source_unchanged() -> void:
	var sim := BatchSim.new()
	sim.build(1, KIND, BODIES, 0, 4000)
	var src := sim.worlds[0]
	for i in 45:
		sim.frame()
	var src_hash := src.world.state_hash()
	var src_tick := src.world.tick
	var forks := sim.fork(src, 5, 7.0, 60, 4.0)
	check_eq(forks.size(), 5, "five forks created")
	for f in forks:
		check_eq(f.start_hash, src_hash, "fork %d starts bit-identical to the source" % f.id)
		check_eq(f.world.tick, src_tick, "fork %d inherits the tick" % f.id)
	check_eq(src.world.state_hash(), src_hash, "the source is unchanged by forking")
	# Advance only the forks (pause the source) and run them to their horizon.
	src.paused = true
	for fr in 30:
		sim.frame()
	for f in forks:
		check_eq(f.state_name(), "finished", "fork %d reached its horizon" % f.id)
		check_eq(f.world.tick, src_tick + 60, "fork %d advanced exactly 60 ticks" % f.id)
	check_eq(src.world.state_hash(), src_hash, "the source is unchanged after the forks advanced")
	check_eq(src.world.tick, src_tick, "the source tick is unchanged")
	# Each fork equals what the source would have done had it taken that action.
	var hashes := {}
	for f in forks:
		var ref := BatchRecipes.build(KIND, BODIES, 4000, "ref")
		for i in src_tick:
			ref.step()
		ref.wake(f.action["body"])
		ref.apply_impulse(f.action["body"], f.action["impulse"])
		for i in 60:
			ref.step()
		check_eq(f.world.state_hash(), ref.state_hash(), "fork %d equals the source continued with the same impulse" % f.id)
		hashes[f.world.state_hash()] = true
		ref.free_world()
	check_eq(hashes.size(), 5, "five different actions give five different outcomes")
	metric("fork_outcome_displacements_m", forks.map(func(f): return snappedf(f.probe_displacement(), 0.01)))
	sim.clear()


func test_fork_reset_restores_start_and_action() -> void:
	var sim := BatchSim.new()
	sim.build(1, "stack", 12, 0, 4100)
	for i in 30:
		sim.frame()
	var forks := sim.fork(sim.worlds[0], 3, 5.0, 40, 1.0)
	sim.worlds[0].paused = true
	for i in 40:
		sim.frame()
	var h1 := forks[1].world.state_hash()
	forks[1].reset()
	check_eq(forks[1].world.tick, forks[1].start_tick, "fork reset returns to the fork tick")
	for i in 40:
		sim.frame()
	check_eq(forks[1].world.state_hash(), h1, "re-running a reset fork reproduces its outcome exactly")
	sim.clear()


# (d) agent --------------------------------------------------------------------

func test_agent_live_shot_matches_prediction() -> void:
	var target_x := 11.0
	var live := CannonAgent.build_world(target_x, "live")
	for i in 30:
		live.step()
	var before := live.state_hash()
	var agent := CannonAgent.new()
	var best := agent.plan(live, target_x, 32, 150)
	check(not best.is_empty(), "the agent chose a candidate")
	check_eq(agent.candidates.size(), 32, "32 candidates were evaluated")
	check_eq(live.state_hash(), before, "planning does not touch the live world")
	check_eq(SimWorld.live_spaces, 1, "all speculative worlds were freed after planning (only the live space remains)")
	var best_score: float = best["score"]
	var mean := 0.0
	for c in agent.candidates:
		check(c["score"] <= best_score, "chosen candidate has the highest score")
		mean += c["score"]
	mean /= agent.candidates.size()
	check_gt(best_score, mean, "the chosen shot beats the average candidate")
	check_gt(best_score, 0.0, "the chosen shot actually knocks the target blocks (positive score)")
	# Fire in the live world and compare against the prediction, tick by tick.
	agent.fire(live)
	var proj := CannonAgent.projectile(live)
	var traj := PackedVector3Array([live.get_pos(proj)])
	for i in 150:
		live.step()
		traj.append(live.get_pos(proj))
	var pred: PackedVector3Array = best["traj"]
	check_eq(traj.size(), pred.size(), "same number of trajectory samples")
	var first_diff := -1
	for i in mini(traj.size(), pred.size()):
		if traj[i] != pred[i]:
			first_diff = i
			break
	check_eq(first_diff, -1, "every live trajectory sample is bit-identical to the prediction")
	check_eq(live.state_hash(), best["hash"], "live final state hash equals the predicted hash")
	metric("agent_best_angle_deg", snappedf(best["angle"], 0.01))
	metric("agent_best_power", snappedf(best["power"], 0.01))
	metric("agent_best_score", snappedf(best_score, 0.01))
	metric("agent_mean_score", snappedf(mean, 0.01))
	metric("agent_plan_ms_32x150", snappedf(agent.plan_usec / 1000.0, 0.1))
	live.free_world()


func test_agent_planning_can_be_time_sliced() -> void:
	var live := CannonAgent.build_world(11.0, "live")
	for i in 30:
		live.step()
	var a1 := CannonAgent.new()
	var b1 := a1.plan(live, 11.0, 12, 60)
	var a2 := CannonAgent.new()
	a2.begin_plan(live, 11.0, 12, 60)
	var slices := 0
	while not a2.advance(1):
		slices += 1
		check(slices < 1000, "sliced planning terminates")
		if slices >= 1000:
			break
	check_gt(slices, 1.0, "a 1 us budget forces many slices")
	check_eq(a2.best["hash"], b1["hash"], "time-sliced planning chooses the same shot with the same final state")
	check_eq(a2.best["angle"], b1["angle"], "same chosen angle")
	live.free_world()


# (e) lifecycle ----------------------------------------------------------------

func test_create_destroy_cycles_return_to_baseline() -> void:
	var base := SimWorld.lifecycle_counts()
	var r := BatchBench.run_cycles(12, 8, 10, KIND)
	for s in r["samples"]:
		check_eq(s["spaces"], base["spaces"], "live spaces back to baseline after cycle %d" % s["cycle"])
		check_eq(s["bodies"], base["bodies"], "live bodies back to baseline after cycle %d" % s["cycle"])
		check_eq(s["shapes"], base["shapes"], "live shapes back to baseline after cycle %d" % s["cycle"])
	var samples: Array = r["samples"]
	var mem_first: int = samples[0]["static_mem"]
	var mem_last: int = samples[samples.size() - 1]["static_mem"]
	var per_cycle := (mem_last - mem_first) / float(samples.size() - 1)
	var create_us: Array = samples.map(func(s): return s["create_usec"])
	var free_us: Array = samples.map(func(s): return s["free_usec"])
	metric("cycles", samples.size())
	metric("static_mem_growth_bytes_per_cycle", snappedf(per_cycle, 0.1))
	metric("static_mem_growth_total_bytes", mem_last - int(r["mem_baseline"]))
	metric("create_usec_per_8_worlds_avg", snappedf(create_us.reduce(func(a, b): return a + b, 0) / float(create_us.size()), 1.0))
	metric("free_usec_per_8_worlds_avg", snappedf(free_us.reduce(func(a, b): return a + b, 0) / float(free_us.size()), 1.0))
	note("static memory growth is reported, not asserted: %.0f bytes per cycle over %d cycles" % [per_cycle, samples.size()])
	var sc := BatchBench.space_cost(30)
	metric("empty_space_create_usec", snappedf(sc["create_usec_avg"], 0.1))
	metric("empty_space_free_usec", snappedf(sc["free_usec_avg"], 0.1))


# (f) batched equals per-world -------------------------------------------------

func test_batched_equals_per_world_stepping() -> void:
	var a := BatchSim.new()
	var b := BatchSim.new()
	a.build(6, "stack", 12, 0, 5000)
	b.build(6, "stack", 12, 0, 5000)
	a.use_batch = true
	b.use_batch = false
	var rates := [1.0, 4.0, 0.5, 16.0, 1.0, 2.0]
	a.set_rates(rates)
	b.set_rates(rates)
	for f in 40:
		a.frame()
		b.frame()
	for i in 6:
		check_eq(a.worlds[i].world.tick, b.worlds[i].world.tick, "world %d took the same number of ticks" % i)
		check_eq(a.worlds[i].world.state_hash(), b.worlds[i].world.state_hash(), "world %d: space_step_batch == space_step_safe (hash)" % i)
	a.clear()
	b.clear()


# (g) scaling ------------------------------------------------------------------

func test_scaling_run_records_throughput() -> void:
	var counts := [1, 4, 16]
	var res := BatchBench.run_scaling(counts, 30, 8, KIND)
	var batch_tps := []
	var safe_tps := []
	for r in res:
		check(r["hashes_equal"], "%d worlds: batch and per-world stepping give identical hashes" % r["worlds"])
		check_gt(r["batch_ticks_per_s"], 0.0, "%d worlds: batch throughput measured" % r["worlds"])
		check_gt(r["safe_ticks_per_s"], 0.0, "%d worlds: per-world throughput measured" % r["worlds"])
		batch_tps.append(snappedf(r["batch_ticks_per_s"], 1.0))
		safe_tps.append(snappedf(r["safe_ticks_per_s"], 1.0))
	metric("worlds", counts)
	metric("batch_aggregate_ticks_per_s", batch_tps)
	metric("safe_aggregate_ticks_per_s", safe_tps)
	metric("batch_body_steps_per_s_16_worlds", snappedf(res[2]["batch_body_steps_per_s"], 1.0))
	metric("batch_usec_per_world_tick", res.map(func(r): return snappedf(r["batch_usec_per_world_tick"], 0.1)))
	metric("safe_usec_per_world_tick", res.map(func(r): return snappedf(r["safe_usec_per_world_tick"], 0.1)))
	note("timings are wall-clock on a shared, loaded machine and are noisy")


func test_memory_per_space_is_measured() -> void:
	var m0 := OS.get_static_memory_usage()
	var ws: Array = []
	for i in 8:
		ws.append(BatchRecipes.build(KIND, BODIES, 6000 + i, "mem"))
	for t in 3:
		SimWorld.step_batch(ws, SimWorld.DT)
	var m1 := OS.get_static_memory_usage()
	for w in ws:
		(w as SimWorld).free_world()
	var m2 := OS.get_static_memory_usage()
	metric("static_mem_per_live_space_bytes", (m1 - m0) / 8)
	metric("static_mem_after_free_minus_before_bytes", m2 - m0)
	check_gt(float(m1 - m0), 0.0, "live spaces consume measurable static memory")


# threading --------------------------------------------------------------------

func test_batch_step_from_worker_thread_is_rejected() -> void:
	var w := SimWorld.new("thread")
	var b := w.add_body("sphere", Vector3.ONE * 0.5, Vector3(0, 10, 0))
	w.commit()
	note("an engine error about the main thread is expected below")
	var rids: Array[RID] = [w.space]
	var id := WorkerThreadPool.add_task(func(): PhysicsServer3D.space_step_batch(rids, SimWorld.DT))
	WorkerThreadPool.wait_for_task_completion(id)
	check_eq(w.get_pos(b).y, 10.0, "space_step_batch from a worker thread does not step (main-thread only)")
	SimWorld.step_batch([w])
	check(w.get_pos(b).y < 10.0, "the same call on the main thread steps")
	w.free_world()


# (h) headless entry point -----------------------------------------------------

func test_headless_entry_point_prints_valid_json() -> void:
	var args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", "res://demos/batch_simulation/headless_batch.gd",
		"--", "--worlds=4", "--bodies=10", "--ticks=60", "--recipe=rain", "--mode=batch", "--seed=7000"]
	var out := []
	var code := OS.execute(OS.get_executable_path(), args, out, true)
	check_eq(code, 0, "headless runner exited cleanly")
	var json_line := ""
	for line in "\n".join(out).split("\n"):
		if line.begins_with("{"):
			json_line = line
	check(json_line != "", "a JSON line was printed")
	var data: Variant = JSON.parse_string(json_line)
	check(data is Dictionary, "the output parses as a JSON object")
	if not (data is Dictionary):
		return
	var d: Dictionary = data
	var res: Dictionary = d.get("result", {})
	check_eq(int(res.get("total_ticks", -1)), 4 * 60, "total simulated ticks = worlds x ticks")
	check_eq(int(res.get("worlds", -1)), 4, "worlds echoed")
	check_gt(float(res.get("ticks_per_s_aggregate", 0.0)), 0.0, "aggregate throughput reported")
	check_gt(float(res.get("body_steps_per_s", 0.0)), 0.0, "body-step throughput reported")
	check_eq(int(d["live_final"]["spaces"]), 0, "the headless run freed every space")
	check_eq(int(d["live_final"]["bodies"]), 0, "the headless run freed every body")
	# The same batch run in-process must give the same hashes.
	var local := BatchBench.run_batch({"worlds": 4, "bodies": 10, "ticks": 60, "kind": "rain", "mode": "batch", "seed": 7000})
	check_eq(res.get("combined_hash", ""), local["combined_hash"], "child process and this process produce identical world hashes")
	var text := "\n".join(out)
	metric("headless_ticks_per_s_aggregate", snappedf(float(res.get("ticks_per_s_aggregate", 0.0)), 1.0))
	metric("headless_job_system_warning_count_4_worlds", text.count("job system exceeded"))


func test_jolt_job_system_warning_at_many_spaces() -> void:
	# Observation, not an assertion: record whether the known non-fatal warning
	# appears when 64 spaces are stepped by one space_step_batch call. It is
	# intermittent, so the count is a metric and never fails the test.
	var args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", "res://demos/batch_simulation/headless_batch.gd",
		"--", "--worlds=64", "--bodies=12", "--ticks=30", "--mode=batch"]
	var out := []
	var code := OS.execute(OS.get_executable_path(), args, out, true)
	check_eq(code, 0, "64-world headless batch exits cleanly even if Jolt warns")
	var text := "\n".join(out)
	var warned := text.count("job system exceeded the maximum number of jobs")
	metric("job_system_warning_count_64_worlds_batch", warned)
	if warned > 0:
		known_issue("Jolt logged 'job system exceeded the maximum number of jobs ... Waiting' during a 64-space space_step_batch run (non-fatal; the run still exits 0 and hashes are unaffected). It is intermittent and also seen with fewer spaces under machine load.")


# (i) scene --------------------------------------------------------------------

func test_scene_runs_showcase_and_cleans_up() -> void:
	var scene := await open_scene("res://demos/batch_simulation/main.tscn", 3)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene script loaded and exposes run_showcase_scenario")
	if not scene.has_method("run_showcase_scenario"):
		await close_scene(scene)
		return
	scene.run_showcase_scenario()
	await frames(120)
	check_gt(float(SimWorld.live_spaces), 6.0, "the scene holds main worlds plus forks while open")
	check(scene.sim.forks.size() == 6, "six fork worlds are shown")
	await close_scene(scene)


func test_scene_cannon_workload_plans_fires_and_verifies() -> void:
	var scene := await open_scene("res://demos/batch_simulation/main.tscn", 3)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene script loaded")
	if not scene.has_method("run_showcase_scenario"):
		await close_scene(scene)
		return
	scene.cfg_cannon_m = 12
	scene.cfg_cannon_h = 60
	scene.cfg_time_ms = 30.0
	scene._on_workload(1)
	scene._cannon_plan()
	var n := 0
	while scene.cannon_state != "verified" and n < 900:
		await frames(1)
		n += 1
	check_eq(scene.cannon_state, "verified", "agent planned, fired and verified within %d frames" % n)
	check(scene.verdict_ok, "live shot equals the prediction in the scene: " + scene.verdict)
	await close_scene(scene)
