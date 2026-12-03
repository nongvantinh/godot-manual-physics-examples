## First-divergence detection: a deliberate 1e-6 perturbation is injected into B at
## tick T. The laboratory must report first divergent tick == T and name the right
## body (ordinal + tag) and property. Without injection nothing may be reported.
extends TestCase

const T := 40


func _inject(kind: String, scn: String, tol: float, extra: Dictionary = {}) -> DetRun:
	var o := {"ticks": 100, "perturb": true, "perturb_tick": T, "tol": tol}
	o.merge(extra, true)
	var r := DetRun.create(kind, scn, o)
	r.run_to_end()
	return r


func test_injected_perturbation_detected_at_exact_tick_in_every_scenario() -> void:
	var ok_n := 0
	for scn in DetScenarios.IDS:
		var r := _inject("batch", scn, 1e-4)
		check(r.perturb_applied != Vector3.ZERO, scn + ": the perturbation actually reached the physics server")
		check(not r.first_div.is_empty(), scn + ": a divergence is reported")
		if r.first_div.is_empty():
			r.free_run()
			continue
		var rep: Dictionary = r.first_div["report"]
		check_eq(r.first_div["tick"], T, scn + ": first divergent tick equals the injection tick")
		check_eq(rep["body"], r.perturb_body, scn + ": the perturbed body is identified")
		check_eq(rep["tag"], r.a.tags[r.perturb_body], scn + ": its tag is reported")
		check_eq(rep["property"], "position", scn + ": the property is position")
		check_lt(absf(rep["max_error"] - absf(r.perturb_applied.x)), 1e-6, scn + ": the numerical error equals the injected size")
		check_eq(rep["result"], StateCompare.Result.TOLERANCE, scn + ": a 1e-6 error is within the 1e-4 tolerance")
		if r.first_div["tick"] == T and rep["body"] == r.perturb_body:
			ok_n += 1
		r.free_run()
	metric("scenarios_detected_exactly", ok_n)


func test_zero_tolerance_turns_the_same_perturbation_into_a_mismatch() -> void:
	var r := _inject("batch", "stacks", 0.0)
	check_eq(r.first_mismatch["tick"], T, "with tolerance 0 the first MISMATCH is at the injection tick")
	check_eq(r.result_name(), "MISMATCH", "overall MISMATCH")
	r.free_run()


func test_detection_in_other_comparison_kinds() -> void:
	for kind in ["snapshot", "clone_exact", "isolation", "extended"]:
		var extra := {}
		if kind == "clone_exact":
			extra = {"ticks": 150}  # B joins at 1/3 = tick 50, so inject later
		var r := _inject(kind, "falling", 1e-4, extra)
		var inj := T if kind != "clone_exact" else T
		if kind == "clone_exact":
			r.free_run()
			r = DetRun.create(kind, "falling", {"ticks": 150, "perturb": true, "perturb_tick": 70, "tol": 1e-4})
			r.run_to_end()
			inj = 70
		check(not r.first_div.is_empty(), kind + ": divergence reported")
		if not r.first_div.is_empty():
			check_eq(r.first_div["tick"], inj, kind + ": first divergent tick equals injection tick")
			check_eq(r.first_div["report"]["body"], r.perturb_body, kind + ": body identified")
		r.free_run()


func test_snapshot_restore_repairs_the_perturbation() -> void:
	# Injected before the rewind point is reached again: the restore replaces B's state,
	# so the replayed ticks must be exact again although the first pass diverged.
	var r := DetRun.create("snapshot", "falling", {"ticks": 160, "perturb": true, "perturb_tick": 50, "tol": 1e-4})
	# schedule: save at 40, restore at 80; injection at 50 happens in the first pass
	r.run_to_end()
	check_eq(r.first_div["tick"], 50, "first pass diverges at the injection tick")
	var exact_after := 0
	for t in range(41, 81):
		if r.cells[t] == DetRun.CELL_EXACT:
			exact_after += 1
	check_eq(exact_after, 40, "after the restore the replayed ticks 41..80 are exact again")
	r.free_run()


func test_no_injection_no_divergence() -> void:
	for scn in ["falling", "pendulum", "character"]:
		var r := DetRun.create("batch", scn, {"ticks": 100})
		r.run_to_end()
		check(r.first_div.is_empty(), scn + ": no divergence reported without injection")
		r.free_run()
