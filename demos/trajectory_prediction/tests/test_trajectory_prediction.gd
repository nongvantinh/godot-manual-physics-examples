## Trajectory prediction tests.
##
## Everything here uses the same TrajectorySession / TrajectorySim code as the
## scene. "Exact" always means bit-identical (Vector3 ==, byte-identical blobs),
## never "close enough", except in the dt-mismatch test, which measures a
## difference on purpose.
extends TestCase

const DT := SimWorld.DT
const STEEL_DOMINOES := [14.0, 45.0, 0.0, 1]    ## steel, topples the dominoes
const RUBBER_PAD := [10.0, 10.0, 0.0, 0]        ## rubber, bounces on the pad, meets the gate
const HEAVY_CRATES := [18.0, 10.0, 0.0, 1]      ## steel, dominoes into the crate pyramid


func _params(cfg: Array) -> Dictionary:
	return TrajectorySim.launch_params(cfg[0], cfg[1], cfg[2], cfg[3])


func _tags(events: Array) -> Array:
	var out := []
	for e in events:
		if not out.has(e["tag"]):
			out.append(e["tag"])
	return out


## Asserts bit-exact equality of a finished flight with its prediction, tick by tick.
func _check_flight_exact(f: TrajectorySession.Flight, s: TrajectorySession, label: String) -> void:
	var pred_pos := f.pred.positions()
	check_eq(f.steps, f.pred.steps, label + ": the live flight ran exactly the predicted number of ticks")
	var mismatches := 0
	for j in f.steps:
		if f.actual[j + 1] != pred_pos[j + 1]:
			mismatches += 1
	check_eq(mismatches, 0, label + ": projectile position identical at every tick")
	check_eq(f.max_err_proj, 0.0, label + ": max projectile error is exactly 0")
	check_eq(f.max_err_world, 0.0, label + ": max error over ALL dynamic bodies is exactly 0")
	# Same contacts (same collider, same tick) were observed live as predicted.
	check_eq(f.events.size(), f.pred.events.size(), label + ": same number of contact events")
	for i in mini(f.events.size(), f.pred.events.size()):
		if f.events[i]["step"] != f.pred.events[i]["step"] or f.events[i]["collider"] != f.pred.events[i]["collider"]:
			fail("%s: contact event %d differs (live %s, predicted %s)" % [label, i, str(f.events[i]["step"]), str(f.pred.events[i]["step"])])
			break
	# The whole observable world is identical at the end.
	var rep := StateCompare.compare_worlds(s.live, s.preds[f.pred.world_idx], 0.0)
	check_eq(rep["result"], StateCompare.Result.EXACT, label + ": final live world == final prediction world (" + StateCompare.summary(rep) + ")")


# (a) -------------------------------------------------------------------------

func test_a_actual_flight_equals_prediction_bit_exactly() -> void:
	var worst := 0.0
	for cfg in [STEEL_DOMINOES, RUBBER_PAD, HEAVY_CRATES]:
		var s := TrajectorySession.new()
		var f := s.fly(_params(cfg), 240)
		var label: String = str(cfg)
		_check_flight_exact(f, s, label)
		worst = maxf(worst, f.max_err_world)
		metric("a_events_" + label, _tags(f.pred.events))
		metric("a_contacts_" + label, f.pred.events.size())
		s.free_all()
	metric("a_max_error_all_flights_m", worst)


func test_a_flights_contain_bounces_and_pushed_bodies() -> void:
	# Guard against a vacuous exactness test: the shots really bounce and push things.
	var s := TrajectorySession.new()
	var f := s.fly(_params(RUBBER_PAD), 240)
	var pad_hits := 0
	for e in f.pred.events:
		if e["tag"] == "pad":
			pad_hits += 1
	check_gt(pad_hits, 1, "rubber shot bounces more than once on the bouncy pad")
	check_gt(f.pred.positions().size(), 200, "prediction recorded the whole horizon")
	s.free_all()
	var s2 := TrajectorySession.new()
	var f2 := s2.fly(_params(HEAVY_CRATES), 240)
	var tags := _tags(f2.pred.events)
	check(tags.has("domino"), "heavy shot hits a domino")
	check(tags.has("crate"), "dominoes carry the shot into the crate pyramid (a crate is hit)")
	check_gt(f2.pred.affected.size(), 5, "more than 5 dynamic bodies are moved by the shot")
	check_eq(f2.max_err_world, 0.0, "pushed bodies are predicted exactly")
	s2.free_all()


# (b) -------------------------------------------------------------------------

func test_b_prediction_does_not_modify_live_world() -> void:
	var s := TrajectorySession.new()
	for i in 37:
		s.step_live()   # mid-motion: gate moving, bodies still moving
	var blob_before := s.live.save_state()
	var hash_before := s.live.state_hash()
	var tick_before := s.live.tick
	var gs_before := s.gs.duplicate(true)
	var n := 0
	for cfg in [STEEL_DOMINOES, RUBBER_PAD, HEAVY_CRATES, [26.0, 5.0, 12.0, 2]]:
		for mult in [1, 2, 6]:
			var j := s.predict_sync(_params(cfg), 180 / mult, mult)
			check(j.verified, "every slice of the prediction left the live world byte-identical (" + str(cfg) + " x" + str(mult) + ")")
			n += 1
	# An incremental job interleaved with live ticks is also isolated.
	var inc := s.begin_job(_params(STEEL_DOMINOES), 120, 1)
	while not s.advance_job(inc, 1500):
		pass
	n += 1
	# (live ticks above were not taken by the inc job; the live world only moved by our own step_live calls: none)
	check_eq(s.live.tick, tick_before, "live tick unchanged")
	check_eq(s.live.state_hash(), hash_before, "live state hash unchanged")
	check(s.live.save_state() == blob_before, "live save blob byte-identical after %d predictions" % n)
	check_eq(s.gs, gs_before, "live gameplay state unchanged")
	check_eq(s.checks_failed, 0, "no isolation check failed")
	check_gt(s.checks_ok, 2 * n - 1, "isolation proof was evaluated on every slice")
	# And the future of the live world is unaffected: compare with a twin that never predicted.
	var twin := TrajectorySession.new()
	for i in 37:
		twin.step_live()
	var diverged := false
	for i in 300:
		s.step_live()
		twin.step_live()
		if i % 25 == 0 and s.live.state_hash() != twin.live.state_hash():
			diverged = true
			break
	check(not diverged, "live world evolved identically to a twin that never predicted (300 ticks)")
	metric("b_predictions_checked", n)
	metric("b_isolation_checks_ok", s.checks_ok)
	twin.free_all()
	s.free_all()


func test_b_prediction_runs_in_a_separate_space() -> void:
	var s := TrajectorySession.new()
	check(s.live.space != s.preds[0].space and s.preds[0].space != s.preds[1].space, "three distinct spaces")
	check_eq(s.live.bodies.size(), s.preds[0].bodies.size(), "live and prediction worlds are built by the same recipe (body count)")
	for i in s.live.bodies.size():
		if s.live.body_info[i]["mode"] != s.preds[0].body_info[i]["mode"] or s.live.body_info[i]["kind"] != s.preds[1].body_info[i]["kind"]:
			fail("body %d differs between recipes" % i)
			break
	var live_tick := s.live.tick
	var pred_tick := s.preds[0].tick
	s.predict_sync(_params(STEEL_DOMINOES), 60)
	check_eq(s.live.tick, live_tick, "prediction did not advance the live tick")
	check_gt(s.preds[0].tick + s.preds[1].tick, pred_tick, "the prediction world did the stepping")
	s.free_all()


func test_incremental_prediction_equals_synchronous() -> void:
	var s := TrajectorySession.new()
	var ref := s.predict_sync(_params(HEAVY_CRATES), 150)
	var inc := s.begin_job(_params(HEAVY_CRATES), 150, 1)
	var slices := 0
	while not s.advance_job(inc, 700):
		slices += 1
	check_gt(slices, 3, "the incremental job really ran in several slices")
	check(inc.positions() == ref.positions(), "sliced prediction == one-shot prediction, every tick")
	check_eq(inc.events.size(), ref.events.size(), "same events")
	metric("incremental_slices", slices)
	s.free_all()


# (c) -------------------------------------------------------------------------

func test_c_disturbance_after_launch_diverges_from_that_tick() -> void:
	# Shove the 3rd domino 30 ticks into the flight (the prediction did not know).
	var s := TrajectorySession.new()
	var d := 30
	var dom: int = s.ids["dominoes"][2]
	var hook := func(fl) -> void:
		if fl.steps == d:
			s.queue_nudge(dom, Vector3(0.4, 0.5, 0.3))
	var f := s.fly(_params(STEEL_DOMINOES), 240, 1, hook)
	check_eq(f.disturb_step, d, "disturbance recorded at the tick it was applied")
	check_eq(f.first_div_world, d, "the world diverges at exactly the disturbance tick")
	for j in d:
		if f.err_world[j] != 0.0:
			fail("error before the disturbance must be exactly 0 (tick %d)" % j)
			break
	check_gt(f.err_world[d], 0.0, "error is non-zero at the disturbance tick")
	check_gt(f.max_err_world, 0.05, "the divergence grows to a measurable size (m)")
	check(f.first_div_proj < 0 or f.first_div_proj >= d, "the projectile never diverges before the disturbance")
	metric("c_nudge_domino_first_div_world_tick", f.first_div_world)
	metric("c_nudge_domino_first_div_projectile_tick", f.first_div_proj)
	metric("c_nudge_domino_max_error_m", f.max_err_world)
	s.free_all()
	# Nudging the projectile itself diverges the projectile immediately.
	var s2 := TrajectorySession.new()
	var hook2 := func(fl) -> void:
		if fl.steps == 20:
			s2.queue_nudge(s2.ids["proj"], Vector3(0, 0, 3.0))
	var f2 := s2.fly(_params(STEEL_DOMINOES), 240, 1, hook2)
	check_eq(f2.first_div_proj, 20, "nudging the projectile diverges the projectile at exactly that tick")
	check_gt(f2.max_err_proj, 0.5, "and the path ends up far from the prediction")
	metric("c_nudge_projectile_max_error_m", f2.max_err_proj)
	s2.free_all()
	# Stopping the gate mid-flight changes the future of a shot that meets the gate.
	var s3 := TrajectorySession.new()
	var hook3 := func(fl) -> void:
		if fl.steps == 5:
			s3.queue_mover(false)
	var f3 := s3.fly(_params(RUBBER_PAD), 240, 1, hook3)
	check_gt(f3.max_err_proj, 0.01, "stopping the moving gate after launch changes the real path")
	check(f3.first_div_proj >= 5, "...and only from the disturbance onwards")
	metric("c_gate_stop_first_div_projectile_tick", f3.first_div_proj)
	metric("c_gate_stop_max_error_m", f3.max_err_proj)
	s3.free_all()
	# An undisturbed twin of the same shot stays exact (control).
	var s4 := TrajectorySession.new()
	var f4 := s4.fly(_params(RUBBER_PAD), 240)
	check_eq(f4.max_err_world, 0.0, "control: the same shot without a disturbance is exact")
	s4.free_all()


# (d) -------------------------------------------------------------------------

func test_d_coarser_prediction_dt_gives_bounded_nonzero_error() -> void:
	# Free flight (before the first contact) is smooth: the error is small and bounded.
	# After collisions the two computations are different trajectories of a chaotic system.
	var free_max := {}
	for mult in [2, 3, 6]:
		var s := TrajectorySession.new()
		var f := s.fly(_params(STEEL_DOMINOES), 240 / mult, mult)
		var first_event_tick := 1 << 30
		if not f.pred.events.is_empty():
			first_event_tick = int(f.pred.events[0]["step"]) * mult
		var free_err := 0.0
		for j in mini(f.err_proj.size(), first_event_tick - mult):
			free_err = maxf(free_err, f.err_proj[j])
		free_max[mult] = free_err
		check_gt(free_err, 0.0, "x%d: a coarser dt gives a NON-ZERO error even in free flight" % mult)
		check_lt(free_err, 1.0, "x%d: free-flight error stays below 1 m" % mult)
		check_gt(f.max_err_proj, 0.0, "x%d: whole-flight error is non-zero" % mult)
		check_lt(f.max_err_proj, 60.0, "x%d: whole-flight error is bounded by the size of the arena" % mult)
		metric("d_dt_x%d_free_flight_max_error_m" % mult, free_err)
		metric("d_dt_x%d_whole_flight_max_error_m" % mult, f.max_err_proj)
		metric("d_dt_x%d_whole_flight_world_error_m" % mult, f.max_err_world)
		s.free_all()
	check_lt(free_max[2], free_max[6], "free-flight error grows with the dt mismatch (1/30 s < 1/10 s)")
	# Same dt (mult 1) is the control: exactly zero.
	var s1 := TrajectorySession.new()
	var f1 := s1.fly(_params(STEEL_DOMINOES), 240, 1)
	check_eq(f1.max_err_proj, 0.0, "control: same dt gives exactly zero error")
	s1.free_all()


# (e) -------------------------------------------------------------------------

func test_e_moving_obstacle_predictions_are_exact() -> void:
	var s := TrajectorySession.new()
	check(s.gs["mover_on"], "the moving gate runs by default")
	# The gate's transform is a deterministic function of the mover clock, bit for bit.
	for i in 55:
		s.step_live()
	var expect := TrajectorySim.gate_xform(s.gs["mover_time"])
	check_eq(s.live.get_xform(s.ids["gate"]).origin, expect.origin, "gate position == f(mover_time) at tick %d" % s.live.tick)
	# Launch at an arbitrary gate phase; the shot meets the gate.
	var f := s.fly(_params(RUBBER_PAD), 240)
	check(_tags(f.pred.events).has("gate"), "the predicted shot touches the moving gate")
	_check_flight_exact(f, s, "rubber shot at gate phase t=%.2f s" % (55 * DT))
	s.free_all()
	# The gate matters: the same shot with the gate stopped has a different future.
	var a := TrajectorySession.new()
	var b := TrajectorySession.new()
	b.queue_mover(false)
	b.step_live()
	a.step_live()
	var ja := a.predict_sync(_params(RUBBER_PAD), 180)
	var jb := b.predict_sync(_params(RUBBER_PAD), 180)
	var pa: PackedVector3Array = ja.positions()
	var pb: PackedVector3Array = jb.positions()
	check(pa[pa.size() - 1] != pb[pb.size() - 1], "predicted end point depends on whether the gate moves")
	metric("e_gate_matters_end_point_distance_m", pa[pa.size() - 1].distance_to(pb[pb.size() - 1]))
	# Several launch phases, all exact.
	for phase in [0, 23, 61, 100]:
		var c := TrajectorySession.new()
		for i in phase:
			c.step_live()
		var fc := c.fly(_params(RUBBER_PAD), 150)
		check_eq(fc.max_err_world, 0.0, "gate phase %d ticks: prediction exact" % phase)
		c.free_all()
	a.free_all()
	b.free_all()


# (f) -------------------------------------------------------------------------

func test_f_pool_placement_keeps_prediction_exact() -> void:
	var s := TrajectorySession.new()
	var bodies := s.live.bodies.size()
	var shapes := SimWorld.live_shapes
	# Place two pooled crates (a stack of two) in the flat shot's path.
	s.queue_place(0, Vector3(4.5, 0.52, 0.0))
	s.queue_place(1, Vector3(4.5, 1.52, 0.0))
	for i in 180:
		s.step_live()
	check_eq(s.live.bodies.size(), bodies, "placing crates created no bodies (pool bodies were moved)")
	check_eq(SimWorld.live_shapes, shapes, "...and no shapes")
	check_eq(s.gs["pool_active"].count(true), 2, "two pool slots are in play")
	check_near(s.live.get_pos(s.ids["pool"][0]).x, 4.5, 0.05, "pooled crate 0 sits where it was placed")
	var shot := [22.0, 4.0, 0.0, 1]
	var f := s.fly(_params(shot), 240)
	var moved_pool := 0
	for b in f.pred.affected:
		if (s.ids["pool"] as Array).has(b):
			moved_pool += 1
	check(_tags(f.pred.events).has("pool"), "the shot is predicted to hit a placed crate")
	check_gt(moved_pool, 0, "the prediction includes the placed crates being pushed")
	_check_flight_exact(f, s, "with placed crates")
	s.clear_flight()
	# Remove one, settle, predict again.
	s.queue_remove(1)
	for i in 120:
		s.step_live()
	check_eq(s.gs["pool_active"].count(true), 1, "one removed")
	check_eq(s.live.bodies.size(), bodies, "removal created or freed no bodies")
	var f2 := s.fly(_params(shot), 200)
	check_eq(f2.max_err_world, 0.0, "prediction after removal is exact")
	check_eq(s.preds[0].bodies.size(), s.live.bodies.size(), "prediction worlds still have the same structure")
	metric("f_pool_crates_moved_by_prediction", moved_pool)
	s.free_all()


func test_f_placement_input_is_part_of_the_prediction() -> void:
	# A crate queued in the same tick as the launch is a KNOWN input: it is included.
	var s := TrajectorySession.new()
	s.queue_place(0, Vector3(5.0, 0.52, -3.5))
	var f := s.fly(_params(STEEL_DOMINOES), 120)
	check_eq(f.max_err_world, 0.0, "known inputs of the launch tick are predicted exactly")
	s.free_all()


# (g) -------------------------------------------------------------------------

func test_g_scene_runs_and_cleans_up() -> void:
	var scene := await open_scene("res://demos/trajectory_prediction/main.tscn", 5)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene exposes run_showcase_scenario()")
	scene.call("run_showcase_scenario")
	await frames(120)
	var s: TrajectorySession = scene.get("sess")
	check(s != null and s.flight != null, "showcase scenario fired a shot")
	if s != null and s.flight != null:
		check_eq(s.flight.max_err_world, 0.0, "showcase flight matches its prediction exactly")
		check_gt(s.flight.steps, 100, "the live flight advanced")
		check_eq(s.checks_failed, 0, "no isolation check failed in the scene")
	scene.call("run_divergence_scenario")
	await frames(60)
	s = scene.get("sess")
	if s != null and s.flight != null:
		check_gt(s.flight.max_err_world, 0.0, "divergence scenario diverges")
		check(s.flight.disturb_step >= 0, "...after a recorded disturbance")
	await close_scene(scene)


func test_g_scene_controls_work() -> void:
	var scene := await open_scene("res://demos/trajectory_prediction/main.tscn", 5)
	if scene == null:
		return
	var s: TrajectorySession = scene.get("sess")
	# pool crates through the UI path (button handler) and removal
	scene.call("_add_crate")
	scene.call("_add_crate")
	await frames(10)
	check_eq(s.gs["pool_active"].count(true), 2, "two crates were placed from the pool through the UI path")
	scene.call("_remove_crate")
	await frames(5)
	check_eq(s.gs["pool_active"].count(true), 1, "one crate was removed")
	# mouse aiming: a point up and to the right of the launcher gives a positive elevation
	var cam: OrbitCamera = scene.get("cam")
	var o := cam.camera.unproject_position(TrajectorySim.LAUNCH_POS)
	scene.call("_aim_to", o + Vector2(160, -160))
	check_near(float(scene.get("elev")), 45.0, 0.5, "dragging to the upper right sets 45 degrees of elevation")
	check_near(float(scene.get("speed")), 160.0 * sqrt(2.0) / 16.0, 0.1, "drag distance sets the speed")
	# a coarser prediction dt is honoured by the next refresh
	scene.set("dt_mult", 3)
	scene.call("_pred_params_changed")
	await frames(240)
	check(s.last_job != null and s.last_job.mult == 3, "prediction refreshed with the 1/20 s time step")
	check_eq(s.last_job.steps, 80, "4 s at 1/20 s = 80 steps")
	# launch with the mismatched dt: reality diverges from the (wrong-dt) prediction
	scene.set("_launch_requested", true)
	await frames(60)
	check(s.flight != null and s.flight.pred.mult == 3, "a flight was launched with the coarse prediction")
	await frames(240)
	check_gt(s.flight.max_err_world, 0.0, "dt mismatch shows up as error in the scene")
	check_eq(s.checks_failed, 0, "live world was never modified by predictions")
	await close_scene(scene)


# cost metrics ---------------------------------------------------------------

func test_cost_metrics_of_a_prediction() -> void:
	var s := TrajectorySession.new()
	for i in 20:
		s.step_live()
	var steps_total := 0
	var usec_total := 0
	var usec_steps := 0
	var usec_copy := 0
	var usec_rec := 0
	var runs := 8
	for i in runs:
		var j := s.predict_sync(_params(STEEL_DOMINOES), 240)
		steps_total += j.done_steps
		usec_total += j.usec_total()
		usec_steps += j.usec_step
		usec_copy += j.usec_copy
		usec_rec += j.usec_record
	metric("cost_steps_per_prediction", 240)
	metric("cost_total_usec_avg", usec_total / runs)
	metric("cost_engine_step_usec_avg", usec_steps / runs)
	metric("cost_state_copy_usec_avg", usec_copy / runs)
	metric("cost_recording_usec_avg", usec_rec / runs)
	metric("cost_per_step_usec_avg", float(usec_steps) / steps_total)
	metric("cost_steps_per_second", steps_total / (float(usec_total - usec_copy) / 1e6))
	metric("cost_state_blob_bytes", s.live.last_blob_size)
	check_gt(steps_total, 0, "measured")
	s.free_all()
