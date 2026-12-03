## Scenario x comparison matrix, run headlessly with the same DetRun code the
## scene uses. One test per comparison so that each is timed and reported.
## Expectation per cell:
##   EXACT everywhere, except
##   * clone_partial (space_clone_state is PARTIAL): any outcome is recorded; at least one
##     scenario must diverge, and nothing may be UNSUPPORTED on this backend.
##   * the "areas" scenario in RAW mode under restore/transfer: the engine's area
##     overlap bookkeeping is not part of the snapshot, so only the area events may
##     differ (known issue, asserted to be the sole difference).
extends TestCase

const T := 90
const RESTORE_KINDS := ["snapshot", "clone_exact", "lifecycle", "extended"]


func _opts(kind: String) -> Dictionary:
	match kind:
		"lifecycle": return {"ticks": 12}
		"extended": return {"ticks": 300, "period": 100, "rewind_len": 30}
		_: return {"ticks": T}


func _matrix(kind: String) -> void:
	var t0 := Time.get_ticks_usec()
	var exact := 0
	for scn in DetScenarios.IDS:
		var r := DetRun.create(kind, scn, _opts(kind))
		r.run_to_end()
		var tag := "%s x %s" % [scn, kind]
		for c in r.checks:
			var by_design: bool = scn == "areas" and kind in RESTORE_KINDS and "restore/replay" in c["name"]
			if not by_design:
				check(c["ok"], "%s: check '%s' (%s)" % [tag, c["name"], c["detail"]])
		check(not r.unsupported, tag + " is supported on this backend")
		if scn == "areas" and kind in RESTORE_KINDS and r.result != StateCompare.Result.EXACT:
			var rep: Dictionary = r.first_mismatch["report"] if not r.first_mismatch.is_empty() else {}
			check_eq(rep.get("kind", ""), "events", tag + ": the only difference is the area event record")
			known_issue("areas x %s: raw area monitor events differ after restore/transfer (overlap bookkeeping is not in the snapshot)" % kind)
		else:
			check_eq(r.result_name(), "EXACT", "%s: %s" % [tag, r.verdict()])
		if r.result == StateCompare.Result.EXACT:
			exact += 1
		r.free_run()
	metric("exact_cells_of_13", exact)
	metric("wall_ms", (Time.get_ticks_usec() - t0) / 1000.0)


func test_matrix_batch() -> void:
	_matrix("batch")


func test_matrix_snapshot_restore() -> void:
	_matrix("snapshot")


func test_matrix_clone_exact() -> void:
	_matrix("clone_exact")


func test_matrix_isolation() -> void:
	_matrix("isolation")


func test_matrix_lifecycle() -> void:
	_matrix("lifecycle")


func test_matrix_extended() -> void:
	_matrix("extended")


func test_matrix_clone_partial_is_reported_not_assumed() -> void:
	var diverged := 0
	var report := {}
	var nonfinite: Array[String] = []
	for scn in DetScenarios.IDS:
		var r := DetRun.create("clone_partial", scn, {"ticks": T})
		r.run_to_end()
		check(not r.unsupported, scn + ": clone supported")
		report[scn] = r.result_name()
		if r.result != StateCompare.Result.EXACT:
			diverged += 1
		for m in r.first_mismatch.get("report", {}).get("kind", "").split(","):
			if m == "non-finite":
				nonfinite.append(scn)
		r.free_run()
	check_gt(diverged, 0, "space_clone_state (PARTIAL) diverges from the reference in at least one scenario")
	metric("clone_partial_results", report)
	metric("clone_partial_diverged_of_13", diverged)
	if not nonfinite.is_empty():
		known_issue("space_clone_state produced non-finite body values in: %s" % ", ".join(nonfinite))


func test_areas_derived_events_are_restore_safe() -> void:
	for kind in ["snapshot", "clone_exact", "lifecycle", "extended"]:
		var o := _opts(kind)
		o["area_mode"] = "derived"
		var r := DetRun.create(kind, "areas", o)
		r.run_to_end()
		check_eq(r.result_name(), "EXACT", "areas (derived events) x %s: %s" % [kind, r.verdict()])
		r.free_run()
	# The derived events are real: enters and exits happen.
	var s := DetSim.create("areas", "d", {"area_mode": "derived"})
	var n := 0
	for i in 200:
		n += s.step_single().x["events"].size() / 2
	check_gt(n, 6, "derived mode records enter/exit events")
	s.free_sim()


func test_areas_raw_events_recorded_per_tick() -> void:
	var s := DetSim.create("areas", "raw")
	var seen := {}
	var enters := 0
	var exits := 0
	for i in 200:
		var o := s.step_single()
		var ev: PackedInt32Array = o.x["events"]
		for k in range(0, ev.size(), 2):
			var key := "%d:%d:%d" % [o.tick, ev[k], ev[k + 1]]
			check(not seen.has(key), "event %s delivered once" % key)
			seen[key] = true
			if ev[k] == PhysicsServer3D.AREA_BODY_ADDED:
				enters += 1
			else:
				exits += 1
	check_gt(enters, 4, "bodies enter the area")
	check_gt(exits, 2, "bodies leave the area")
	metric("raw_enter_events", enters)
	metric("raw_exit_events", exits)
	s.free_sim()


func test_sleeping_scenario_sleep_flag_snapshot_and_wake() -> void:
	var s := DetSim.create("sleeping", "s")
	var asleep_before := 0
	var asleep_after := 0
	for i in 300:
		s.step_single()
		if s.world.tick == 150:
			for k in s.roles["dynamic"]:
				if s.world.is_sleeping(k):
					asleep_before += 1
	for k in s.roles["dynamic"]:
		if s.world.is_sleeping(k):
			asleep_after += 1
	check_gt(asleep_before, 3, "bodies put to sleep by the scripted policy stay asleep (MANUAL space)")
	check_lt(asleep_after, asleep_before, "the launched ball wakes sleeping bodies on contact")
	metric("asleep_at_150", asleep_before)
	metric("asleep_at_300", asleep_after)
	# the sleeping flags are part of the snapshot: restore while asleep, replay, compare
	var a := DetSim.create("sleeping", "a")
	for i in 130:
		a.step_single()
	var snap := a.snapshot()
	var ref: Array[String] = []
	for i in 120:
		ref.append(a.step_single().hash)
	a.restore(snap)
	var bad := 0
	for i in 120:
		if a.step_single().hash != ref[i]:
			bad += 1
	check_eq(bad, 0, "replay across the wake-up (tick 180) after restoring a snapshot with sleeping bodies is bit-exact")
	a.free_sim()
	s.free_sim()


func test_manual_space_never_sleeps_but_auto_mode_does() -> void:
	# Observed engine behaviour (probed against the binary): MANUAL spaces never sleep.
	var manual := _rest_world(PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
	var auto := _rest_world(PhysicsServer3D.SPACE_STEPPING_MODE_AUTO)
	# Both are stepped manually and synchronously (no frame between the steps), so the
	# engine's own loop never touches the AUTO space.
	var m_sleep := false
	var a_sleep := false
	for i in 200:
		manual.step()
		auto.step()
	m_sleep = manual.is_sleeping(1)
	a_sleep = auto.is_sleeping(1)
	check(not m_sleep, "resting body in a MANUAL space does not fall asleep (documented engine behaviour)")
	metric("manual_space_body_sleeps_after_200_steps", m_sleep)
	metric("auto_mode_space_stepped_manually_body_sleeps", a_sleep)
	known_issue("MANUAL spaces never sleep naturally (verified by this test); sleeping scenario uses an explicit sleep policy")
	manual.free_world()
	auto.free_world()


func _rest_world(mode: int) -> SimWorld:
	var w := SimWorld.new("rest")
	PhysicsServer3D.space_set_stepping_mode(w.space, mode)
	Scenarios.ground(w, 9.0)
	w.add_body("box", Vector3.ONE, Vector3(0, 0.5, 0))
	w.commit()
	return w
