## Tests for the spacecraft PID laboratory (demo 04).
## Every test asserts behaviour against a reference run or an analytic value
## derived from the engine's own readback; none merely checks that code ran.
extends TestCase

const GOOD := Vector3(8.0, 0.05, 4.4)
const BAD := Vector3(1.2, 0.0, 0.15)
const SCENE := "res://demos/spacecraft_pid/main.tscn"


# ------------------------------------------------------------------ helpers --

func _setup(cfg: SpacecraftConfig) -> Dictionary:
	var model := SpacecraftModel.new(cfg)
	var sc := SpacecraftSim.default_scenario()
	return {"model": model, "scenario": sc, "blob": SpacecraftSim.make_initial_blob(model.cfg, sc)}


func _eval(env: Dictionary, g: Vector3, batch_with: Array = [], batched: bool = true) -> Dictionary:
	return PidCandidate.evaluate_gains(env["model"], env["scenario"], env["blob"], g, batch_with, batched)


## Compares two metric dictionaries key by key with exact (bit) equality.
func _same(a: Dictionary, b: Dictionary) -> String:
	for k in a.keys():
		if not b.has(k):
			return "missing key " + str(k)
		if a[k] != b[k]:
			return "%s differs: %s vs %s" % [k, str(a[k]), str(b[k])]
	return ""


func _shifted_cfg() -> SpacecraftConfig:
	var c := SpacecraftConfig.new()
	c.ballast_mass = 200.0
	c.ballast_x = 2.5
	c.ballast_z = 0.8
	c.wing_balance = 0.4
	return c


## One scripted live flight; `hook` (Callable(tick)) runs twice per tick: once
## after the controller applied its forces and before the world steps (phase 0),
## and once after the step (phase 1). Returns the per-tick physics+gameplay hashes.
func _fly(cfg: SpacecraftConfig, ticks: int, hook: Callable = Callable()) -> Dictionary:
	var model := SpacecraftModel.new(cfg)
	var w := SpacecraftSim.new_world("live", model.cfg)
	var st := SpacecraftState.new()
	var hashes: Array[String] = []
	var script := {
		0: {"target": SpacecraftSim.attitude_from_ypr(50, 20, -30), "spin": Vector3(0.3, -0.2, 0.25)},
		120: {"impulse": Vector3(150, 40, -90), "impulse_at": Vector3(1.5, 0.4, 0.8)},
		200: {"target": SpacecraftSim.attitude_from_ypr(-40, -10, 60)},
	}
	for t in ticks:
		SpacecraftSim.pre_step(model, w, st, GOOD, script.get(t, {}))
		if hook.is_valid():
			hook.call(t, 0)
		w.step()
		if hook.is_valid():
			hook.call(t, 1)
		hashes.append(w.state_hash() + st.hash_state())
	var out := {"hashes": hashes, "hash": w.state_hash(), "state_hash": st.hash_state(), "tick": w.tick}
	w.free_world()
	return out


# ------------------------------------------------------------- ship recipe ---

func test_ship_mass_properties_reach_the_engine() -> void:
	var cfg := _shifted_cfg()
	var w := SpacecraftSim.new_world("props", cfg)
	var ds := PhysicsServer3D.body_get_direct_state(w.bodies[0])
	var mp := cfg.mass_properties()
	check_near(1.0 / ds.get_inverse_mass(), mp["mass"], 0.01, "engine mass equals configured total mass")
	var com: Vector3 = mp["com"]
	check((ds.get_center_of_mass_local() - com).length() < 1e-4, "BODY_PARAM_CENTER_OF_MASS reached the engine: %s vs %s" % [ds.get_center_of_mass_local(), com])
	var inv_i := ds.get_inverse_inertia()
	var inertia: Vector3 = mp["inertia"]
	check(absf(1.0 / inv_i.x - inertia.x) < 0.5 and absf(1.0 / inv_i.y - inertia.y) < 0.5 and absf(1.0 / inv_i.z - inertia.z) < 0.5,
		"BODY_PARAM_INERTIA reached the engine: %s vs %s" % [Vector3(1.0 / inv_i.x, 1.0 / inv_i.y, 1.0 / inv_i.z), inertia])
	var stock := SpacecraftConfig.new().mass_properties()
	check_gt((com - (stock["com"] as Vector3)).length(), 0.2, "ballast and wing imbalance move the centre of mass")
	metric("shifted_com", com)
	w.free_world()
	# the saved initial blob carries the tumble
	var env := _setup(SpacecraftConfig.new())
	var w2 := SpacecraftSim.new_world("restore", env["model"].cfg)
	check(w2.restore_state(env["blob"]), "initial blob restores into a world built by the same recipe")
	check_eq(w2.get_ang_vel(0), env["scenario"]["omega0"], "restored world has the saved initial tumble, bit-exact")
	w2.free_world()


func test_force_at_offset_produces_the_analytic_motion() -> void:
	# A real engine readback check: body_apply_force at an offset from the body
	# ORIGIN must give dv = F/m dt and dw = I^-1 ((r - com) x F) dt.
	var cfg := _shifted_cfg()
	var w := SpacecraftSim.new_world("force", cfg)
	var mp := cfg.mass_properties()
	var f := Vector3(0, 300, -120)
	var at := Vector3(1.4, 0.2, 0.9)
	w.apply_force(0, f, at)
	w.step()
	var dt := SimWorld.DT
	var dv_expected := f / float(mp["mass"]) * dt
	var inertia: Vector3 = mp["inertia"]
	var tq := (at - (mp["com"] as Vector3)).cross(f)
	var dw_expected := Vector3(tq.x / inertia.x, tq.y / inertia.y, tq.z / inertia.z) * dt
	check((w.get_vel(0) - dv_expected).length() < 1e-5, "linear velocity change %s expected %s" % [w.get_vel(0), dv_expected])
	check((w.get_ang_vel(0) - dw_expected).length() < 2e-5, "angular velocity change %s expected %s" % [w.get_ang_vel(0), dw_expected])
	# forces are consumed by the step: a second step without new force adds nothing
	var v1 := w.get_vel(0)
	var w1 := w.get_ang_vel(0)
	w.step()
	check_eq(w.get_vel(0), v1, "force does not persist across steps (linear)")
	check_eq(w.get_ang_vel(0), w1, "force does not persist across steps (angular), damping is zero")
	w.free_world()


# --------------------------------------------------------------- allocation ---

func test_thruster_allocation_tracks_clamps_and_respects_failure() -> void:
	var model := SpacecraftModel.new(SpacecraftConfig.new())
	var u := PackedFloat64Array()
	u.resize(SpacecraftModel.N)
	var fw := SpacecraftModel.FORCE_W
	# small torque request: realised torque equals the request, no net force
	var req := Vector3(120.0, -200.0, 90.0)
	model.allocate(0, 0, 0, req.x, req.y, req.z, u)
	var wr := model.wrench_of(u)
	check((Vector3(wr[3], wr[4], wr[5]) - req).length() < 8.0, "unsaturated torque request is realised (within 8 N*m of a 250 N*m request): %s vs %s" % [Vector3(wr[3], wr[4], wr[5]), req])
	check(Vector3(wr[0], wr[1], wr[2]).length() < 40.0, "a pure torque request produces little net force (well under the 1 kN thruster size): %s" % Vector3(wr[0], wr[1], wr[2]))
	# zero request: every thruster off
	model.allocate(0, 0, 0, 0, 0, 0, u)
	var sum_zero := 0.0
	for j in SpacecraftModel.N:
		sum_zero += u[j]
	check_eq(sum_zero, 0.0, "zero request -> zero thrust")
	# huge request: every thruster stays inside [0, max]
	model.allocate(1e5, -1e5, 1e5, 1e6, -1e6, 1e6, u)
	var inside := true
	for j in SpacecraftModel.N:
		inside = inside and u[j] >= 0.0 and u[j] <= model.max_thrust[j] + 1e-9
	check(inside, "saturated allocation is clamped to [0, max_j]")
	# failed thruster 0 (wing tip +Y, right) is never commanded, roll authority halves
	var cfg := SpacecraftConfig.new()
	cfg.failed_thruster = 0
	var m2 := SpacecraftModel.new(cfg)
	m2.allocate(0, 0, 0, 0, 0, 1e6, u)
	check_eq(u[0], 0.0, "failed thruster receives no command")
	var wr2 := m2.wrench_of(u)
	model.allocate(0, 0, 0, 0, 0, 1e6, u)
	var wr1 := model.wrench_of(u)
	check(wr2[5] > 0.3 * wr1[5] and wr2[5] < 0.8 * wr1[5], "roll authority drops but does not vanish: %.0f of %.0f N*m" % [wr2[5], wr1[5]])
	metric("roll_authority_full_Nm", wr1[5])
	metric("roll_authority_failed_Nm", wr2[5])


# ------------------------------------------------- (a) deterministic evaluation

func test_candidate_evaluation_is_bit_exact_when_repeated() -> void:
	var env := _setup(SpacecraftConfig.new())
	var a := _eval(env, GOOD)
	var b := _eval(env, GOOD)
	var diff := _same(a["metrics"], b["metrics"])
	check_eq(diff, "", "same gains, repeated run, identical metrics")
	check(a["curve"] == b["curve"], "error-vs-time curve bit-identical")
	check(a["traj"] == b["traj"], "attitude trajectory bit-identical")
	# a different gains vector really gives different metrics (the comparison can fail)
	var c := _eval(env, Vector3(4.0, 0.3, 3.0))
	check(_same(a["metrics"], c["metrics"]) != "", "different gains give different metrics")
	metric("single_eval_ms", a["usec"] / 1000.0)
	metric("single_eval_ticks", a["metrics"]["ticks"])
	metric("single_eval_us_per_tick", float(a["usec"]) / maxf(1.0, a["metrics"]["ticks"]))


func test_candidate_evaluation_is_independent_of_world_and_batch() -> void:
	var env := _setup(SpacecraftConfig.new())
	var alone := _eval(env, GOOD)
	var others := [Vector3(2.0, 0.1, 2.0), Vector3(20.0, 1.0, 1.0), BAD, Vector3(5.0, 0.2, 3.5)]
	# the same gains as the 3rd member of a batch of 6 (different world, different position)
	var mixed := PidCandidate.evaluate_gains(env["model"], env["scenario"], env["blob"], others[0], [others[1], GOOD, others[2], others[3], Vector3(10, 0.5, 6)])
	check_eq(_same(alone["metrics"], mixed["all"][2]), "", "batch member #3 equals the stand-alone evaluation")
	# stepped one world at a time (space_step_safe) instead of space_step_batch
	var single := _eval(env, GOOD, [], false)
	check_eq(_same(alone["metrics"], single["metrics"]), "", "per-world stepping equals batched stepping")
	# a world built from an independently constructed (but equal) config
	var env2 := _setup(SpacecraftConfig.new())
	var other_env := _eval(env2, GOOD)
	check_eq(_same(alone["metrics"], other_env["metrics"]), "", "independently built model/blob/worlds give identical metrics")


# ---------------------------------------------- (b) live world is unaffected --

func test_evaluation_does_not_affect_the_live_world() -> void:
	var ticks := 360
	var ref := _fly(SpacecraftConfig.new(), ticks)
	var holder := {"opt": null, "during": 0, "started_at": -1}
	# The optimiser is created at tick 40 and advanced in 1.5 ms slices at every
	# tick, both between the controller's force application and the world step
	# and after the step, until it has finished.
	var hook := func(t: int, phase: int) -> void:
		if t == 40 and phase == 0:
			holder["opt"] = PidOptimizer.new(SpacecraftConfig.new(), BAD, {"pop": 8, "gens": 2})
			holder["started_at"] = t
		var o: PidOptimizer = holder["opt"]
		if o != null and not o.done:
			o.advance(1500)
			holder["during"] += 1
	var with_opt := _fly(SpacecraftConfig.new(), ticks, hook)
	var o: PidOptimizer = holder["opt"]
	check(o != null, "optimiser was started during the flight")
	if o == null:
		return
	check(holder["during"] > 20, "the optimiser really ran interleaved with live ticks (%d slices)" % holder["during"])
	check_gt(o.sim_ticks, 1000.0, "candidate ticks were simulated while the live ship flew")
	var first_diff := -1
	for i in ticks:
		if ref["hashes"][i] != with_opt["hashes"][i]:
			first_diff = i
			break
	check_eq(first_diff, -1, "live physics hash AND controller-state hash identical at every tick with and without the optimiser")
	check_eq(with_opt["hash"], ref["hash"], "live world hash at tick %d identical" % ticks)
	check_eq(with_opt["state_hash"], ref["state_hash"], "live controller state identical")
	metric("live_ticks_compared", ticks)
	metric("optimiser_slices_interleaved", holder["during"])
	metric("candidate_ticks_during_live_flight", o.sim_ticks)
	o.free_worlds()


# ------------------------------------------------ (c) optimiser improves ------

func test_optimiser_improves_a_bad_controller_and_the_best_settles() -> void:
	var cfg := SpacecraftConfig.new()
	var opt := PidOptimizer.new(cfg, BAD, {"pop": 12, "gens": 3})
	opt.run_to_completion()
	check(opt.done, "search finished")
	var base := opt.baseline
	var best := opt.best()
	check(not base["settled"], "the deliberately bad controller does not settle (J %.2f)" % base["objective"])
	check_lt(best["objective"], base["objective"] * 0.1, "best objective is at least 10x better than the bad controller")
	check(best["settled"] and best["stable"], "the best candidate is stable and settles")
	check_lt(best["settling_time"], 5.0, "best settling time under 5 s")
	check_lt(best["overshoot"], 0.25, "best overshoot under 25 %")
	check_lt(rad_to_deg(best["sse"]), 0.5, "best steady-state error under 0.5 deg")
	# the search never gets worse: best-so-far is non-increasing and the ranking is sorted
	var prev := INF
	for g in opt.gen_stats:
		check(g["best_so_far"] <= prev, "best-so-far objective is non-increasing")
		prev = g["best_so_far"]
	var top := opt.top(5)
	for i in range(1, top.size()):
		check(top[i]["objective"] >= top[i - 1]["objective"], "ranked table is sorted by objective")
	# the optimiser's number is reproducible by an independent evaluation of the same gains
	var env := _setup(cfg)
	var again := _eval(env, best["gains"])
	check_eq(again["metrics"]["objective"], best["objective"], "re-evaluating the best gains in a fresh world reproduces its objective exactly")
	check(opt.sim_ticks > 0 and opt.evaluated() == 36, "36 candidates were evaluated")
	metric("baseline_objective", base["objective"])
	metric("best_objective", best["objective"])
	metric("best_gains", best["gains"])
	metric("best_settling_s", best["settling_time"])
	metric("best_overshoot_pct", best["overshoot"] * 100.0)
	metric("best_sse_deg", rad_to_deg(best["sse"]))
	metric("best_itae", best["itae"])
	metric("best_effort_Ns", best["effort"])
	metric("candidates", opt.evaluated())
	metric("candidate_ticks", opt.sim_ticks)
	metric("batch_calls", opt.batch_ticks)
	metric("throughput_end_to_end_ticks_per_s", opt.throughput_end_to_end())
	metric("throughput_physics_only_ticks_per_s", opt.throughput_physics())
	metric("optimisation_busy_s", opt.wall_usec / 1e6)
	metric("wall_ms_per_evaluation", opt.wall_usec / 1000.0 / opt.evaluated())
	metric("blob_bytes", opt.blob_size)
	opt.free_worlds()


func test_optimiser_is_deterministic_and_independent_of_time_slicing() -> void:
	var cfg := SpacecraftConfig.new()
	var settings := {"pop": 8, "gens": 2, "seed": 99}
	var a := PidOptimizer.new(cfg, BAD, settings)
	a.run_to_completion()
	var b := PidOptimizer.new(cfg, BAD, settings)
	var slices := 0
	while not b.advance(2500):
		slices += 1
	check(slices > 3, "the sliced run really took several frames' worth of slices (%d)" % slices)
	check_eq(a.results.size(), b.results.size(), "same number of evaluations")
	var same := true
	for i in a.results.size():
		same = same and a.results[i]["gains"] == b.results[i]["gains"] and a.results[i]["objective"] == b.results[i]["objective"]
	check(same, "run-to-completion and 2.5 ms slices produce identical gains and objectives for all candidates")
	var c := PidOptimizer.new(cfg, BAD, {"pop": 8, "gens": 2, "seed": 100})
	check(c.worlds.size() == 8, "worlds exist")
	c.run_to_completion()
	check(a.best()["gains"] != c.best()["gains"] or a.results[3]["gains"] != c.results[3]["gains"], "a different seed explores different gains")
	for o in [a, b, c]:
		(o as PidOptimizer).free_worlds()


# ------------------------------------------ (d) the configuration matters ----

func test_configuration_changes_metrics_and_optimal_gains() -> void:
	var envA := _setup(SpacecraftConfig.new())
	var envB := _setup(_shifted_cfg())
	var a: Dictionary = _eval(envA, GOOD)["metrics"]
	var b: Dictionary = _eval(envB, GOOD)["metrics"]
	check(_same(a, b) != "", "same gains give different metrics on the modified ship")
	var rel: float = absf(a["objective"] - b["objective"]) / a["objective"]
	check_gt(rel, 0.02, "objective differs by more than 2 %% (differs by %.1f %%)" % (rel * 100.0))
	var mpa: Dictionary = envA["model"].mass_props
	var mpb: Dictionary = envB["model"].mass_props
	var ratio: float = (mpb["inertia"] as Vector3).x / (mpa["inertia"] as Vector3).x
	check_gt(absf(ratio - 1.0), 0.1, "the modified ship has a noticeably different inertia (x ratio %.2f)" % ratio)
	# search again on the modified ship and compare against the stock ship's search
	var oa := PidOptimizer.new(SpacecraftConfig.new(), BAD, {"pop": 12, "gens": 3})
	oa.run_to_completion()
	var ob := PidOptimizer.new(_shifted_cfg(), BAD, {"pop": 12, "gens": 3})
	ob.run_to_completion()
	var ga: Vector3 = oa.best()["gains"]
	var gb: Vector3 = ob.best()["gains"]
	check(ga != gb, "the optimiser finds different best gains for the modified ship: %s vs %s" % [ga, gb])
	# stock-ship optimum evaluated on the modified ship versus the modified ship's own optimum
	var a_on_b: Dictionary = _eval(envB, ga)["metrics"]
	metric("stock_best_gains", ga)
	metric("modified_best_gains", gb)
	metric("modified_best_objective", ob.best()["objective"])
	metric("stock_best_objective", oa.best()["objective"])
	metric("stock_gains_on_modified_ship_objective", a_on_b["objective"])
	metric("good_gains_stock_objective", a["objective"])
	metric("good_gains_modified_objective", b["objective"])
	metric("com_shift_m", ((mpb["com"] as Vector3) - (mpa["com"] as Vector3)).length())
	check(ob.best()["settled"], "the modified ship can still be tuned to settle")
	oa.free_worlds()
	ob.free_worlds()


# ------------------------------------------------------- (e) freed worlds ----

func test_all_candidate_worlds_are_freed() -> void:
	var before := SimWorld.lifecycle_counts()
	var opt := PidOptimizer.new(SpacecraftConfig.new(), BAD, {"pop": 10, "gens": 2})
	var during := SimWorld.lifecycle_counts()
	check_eq(during["spaces"] - before["spaces"], 10, "one space per candidate slot (template already freed)")
	check_eq(during["bodies"] - before["bodies"], 10, "one ship body per candidate")
	opt.run_to_completion()
	opt.free_worlds()
	opt.free_worlds()   # idempotent
	var after := SimWorld.lifecycle_counts()
	for k in ["spaces", "bodies", "shapes", "joints", "areas"]:
		check_eq(after[k], before[k], "live %s back to baseline after the run" % k)
	# cancelling mid-run frees too
	var o2 := PidOptimizer.new(SpacecraftConfig.new(), BAD, {"pop": 10, "gens": 3})
	o2.advance(20000)
	check(not o2.done, "second optimiser is mid-run")
	o2.free_worlds()
	var after2 := SimWorld.lifecycle_counts()
	check_eq(after2["spaces"], before["spaces"], "cancelled optimiser leaves no spaces")
	check_eq(after2["shapes"], before["shapes"], "cancelled optimiser leaves no shapes")
	# created/freed totals advanced by the same amount
	check_eq(after2["spaces_created_total"] - before["spaces_created_total"], after2["spaces_freed_total"] - before["spaces_freed_total"], "every created space was freed")


# ---------------------------------------------------- gameplay state matters --

func test_snapshot_needs_physics_blob_and_controller_state() -> void:
	var cfg := SpacecraftConfig.new()
	var model := SpacecraftModel.new(cfg)
	var w := SpacecraftSim.new_world("snap", cfg)
	var st := SpacecraftState.new()
	SpacecraftSim.pre_step(model, w, st, GOOD, {"target": SpacecraftSim.attitude_from_ypr(70, 15, 40), "spin": Vector3(0.4, 0.3, -0.3)})
	w.step()
	for i in 90:
		SpacecraftSim.pre_step(model, w, st, GOOD)
		w.step()
	var blob := w.save_state()
	var snap := st.duplicate_state()
	var tick := w.tick
	for i in 120:
		SpacecraftSim.pre_step(model, w, st, GOOD)
		w.step()
	var h_ref := w.state_hash()
	var s_ref := st.hash_state()
	# restore both halves: exact replay
	check(w.restore_state(blob), "restore ok")
	var st2 := snap.duplicate_state()
	for i in 120:
		SpacecraftSim.pre_step(model, w, st2, GOOD)
		w.step()
	check_eq(w.state_hash(), h_ref, "restoring physics blob + controller state replays bit-exactly")
	check_eq(st2.hash_state(), s_ref, "controller state replays bit-exactly")
	# negative control: physics only, fresh controller (integrators and thruster spool lost)
	check(w.restore_state(blob), "restore ok (negative control)")
	var st3 := SpacecraftState.new()
	st3.target_q = snap.target_q
	for i in 120:
		SpacecraftSim.pre_step(model, w, st3, GOOD)
		w.step()
	check(w.state_hash() != h_ref, "restoring ONLY the physics blob diverges: controller state is part of the game state")
	metric("snapshot_tick", tick)
	w.free_world()


# ------------------------------------------------------------ controller ----

func test_stabilise_kills_rotation_then_holds_attitude() -> void:
	var cfg := SpacecraftConfig.new()
	var model := SpacecraftModel.new(cfg)
	var w := SpacecraftSim.new_world("stab", cfg)
	var st := SpacecraftState.new()
	SpacecraftSim.pre_step(model, w, st, GOOD, {"spin": Vector3(0.9, -0.6, 0.5), "detumble": true})
	w.step()
	for i in 900:
		SpacecraftSim.pre_step(model, w, st, GOOD)
		w.step()
		if st.mode == SpacecraftState.Mode.HOLD and i > 10:
			break
	check_eq(st.mode, SpacecraftState.Mode.HOLD, "stabilise finished and switched to attitude hold")
	for i in 120:
		SpacecraftSim.pre_step(model, w, st, GOOD)
		w.step()
	check_lt(w.get_ang_vel(0).length(), 0.01, "rotation killed")
	check_lt(rad_to_deg(st.err_angle), 0.5, "ship holds the attitude it ended up in")
	w.free_world()


func test_position_hold_returns_the_ship() -> void:
	var cfg := SpacecraftConfig.new()
	cfg.position_hold = true
	var model := SpacecraftModel.new(cfg)
	var w := SpacecraftSim.new_world("hold", cfg)
	var st := SpacecraftState.new()
	w.set_pos(0, Vector3(2.5, -1.0, 3.0))
	w.set_vel(0, Vector3(0.0, 0.3, -0.2))
	w.commit()
	for i in 2400:
		SpacecraftSim.pre_step(model, w, st, GOOD)
		w.step()
	check_lt(w.get_pos(0).length(), 0.35, "position hold brings the ship back to the origin (%s)" % w.get_pos(0))
	check_lt(rad_to_deg(st.err_angle), 1.0, "attitude stays held while translating")
	w.free_world()


# ----------------------------------------------------------- (f) scene test --

func test_scene_runs_showcase_and_cleans_up() -> void:
	var packed := load(SCENE) as PackedScene
	check(packed != null, "scene loads")
	if packed == null:
		return
	var inst := packed.instantiate()
	inst.set("autostart", false)
	inst.set("showcase_quick", true)
	tree.root.add_child(inst)
	await frames(3)
	inst.call("run_showcase_scenario")
	await frames(120)
	var opt: PidOptimizer = inst.get("opt")
	check(opt != null and opt.done, "showcase finished an optimisation")
	if opt != null and opt.done:
		check_lt(opt.best()["objective"], opt.baseline["objective"], "showcase: best candidate beats the live gains")
		check_eq(opt.worlds.size(), 0, "candidate worlds are already freed when the run ends")
	check_eq(int(inst.get("ref_mismatch")), 0, "live ship and its reference twin stayed bit-identical (%d ticks)" % int(inst.get("ref_checked")))
	check_gt(float(inst.get("ref_checked")), 20.0, "the live ship kept flying during the scene test")
	await close_scene(inst)
