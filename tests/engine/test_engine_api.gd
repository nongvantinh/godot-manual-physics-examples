## Engine API contract tests: each test pins down one verified behaviour of the
## custom engine build that the demos rely on. If the engine changes, these fail
## first and say exactly which assumption broke.
extends TestCase

const DT := 1.0 / 60.0


func _stack_world(label: String) -> SimWorld:
	var w := SimWorld.new(label)
	Scenarios.ground(w)
	Scenarios.box_stack(w, 10)
	Scenarios.rain(w, 12, 7, 4.0, 14.0)
	w.commit()
	return w


func test_feature_levels_jolt() -> void:
	var w := SimWorld.new("features")
	var f := w.features()
	check_eq(f["manual_step"], PhysicsServer3D.SPACE_FEATURE_FULL, "FEATURE_MANUAL_STEP is FULL")
	check_eq(f["snapshot"], PhysicsServer3D.SPACE_FEATURE_FULL, "FEATURE_STATE_SNAPSHOT is FULL on Jolt")
	check_eq(f["clone"], PhysicsServer3D.SPACE_FEATURE_PARTIAL, "FEATURE_STATE_CLONE is PARTIAL")
	check_eq(PhysicsServer3D.space_get_stepping_mode(w.space), PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL, "SimWorld spaces are MANUAL")
	metric("features", f)
	w.free_world()


func test_manual_space_not_advanced_by_engine_loop() -> void:
	var manual := SimWorld.new("manual")
	var m := manual.add_body("sphere", Vector3.ONE * 0.5, Vector3(0, 10, 0))
	manual.commit()
	# An AUTO-mode space for comparison, stepped by the engine's normal loop.
	var auto := SimWorld.new("auto")
	PhysicsServer3D.space_set_stepping_mode(auto.space, PhysicsServer3D.SPACE_STEPPING_MODE_AUTO)
	var a := auto.add_body("sphere", Vector3.ONE * 0.5, Vector3(0, 10, 0))
	var frames_before := Engine.get_physics_frames()
	await frames(20)
	var ran_physics := Engine.get_physics_frames() > frames_before
	check_eq(manual.get_pos(m).y, 10.0, "MANUAL space unchanged while the engine loop runs")
	if ran_physics:
		check_lt(auto.get_pos(a).y, 10.0, "AUTO space advanced by the engine loop")
	else:
		note("engine physics loop did not tick during the wait; AUTO comparison skipped")
	manual.free_world()
	auto.free_world()


func test_manual_step_does_not_touch_engine_counters() -> void:
	var w := _stack_world("counters")
	var f0 := Engine.get_physics_frames()
	var fp0 := Input.get_action_edge_fingerprint()
	for i in 30:
		w.step()
	check_eq(Engine.get_physics_frames(), f0, "space_step_safe does not advance Engine.get_physics_frames()")
	check_eq(Input.get_action_edge_fingerprint(), fp0, "space_step_safe consumes no input edges")
	check_eq(w.tick, 30, "SimWorld counts its own ticks")
	w.free_world()


func test_single_vs_batched_stepping_bit_exact() -> void:
	var a := _stack_world("serial")
	var b := _stack_world("batch")
	var c := _stack_world("raw")
	for i in 240:
		a.step()
		SimWorld.step_batch([b])
		PhysicsServer3D.space_step(c.space, DT)
	var r1 := StateCompare.compare_worlds(a, b, 0.0)
	var r2 := StateCompare.compare_worlds(a, c, 0.0)
	check_eq(r1["result"], StateCompare.Result.EXACT, "space_step_safe == space_step_batch: " + StateCompare.summary(r1))
	check_eq(r2["result"], StateCompare.Result.EXACT, "space_step_safe == space_step: " + StateCompare.summary(r2))
	metric("hash", a.state_hash())
	a.free_world()
	b.free_world()
	c.free_world()


func test_batch_order_independence() -> void:
	# Spaces are independent, so stepping [a, b] or [b, a] must give the same result.
	var a1 := _stack_world("a1")
	var b1 := _stack_world("b1")
	var a2 := _stack_world("a2")
	var b2 := _stack_world("b2")
	for i in 120:
		SimWorld.step_batch([a1, b1])
		SimWorld.step_batch([b2, a2])
	check_eq(a1.state_hash(), a2.state_hash(), "batch order does not change results (a)")
	check_eq(b1.state_hash(), b2.state_hash(), "batch order does not change results (b)")
	for w in [a1, b1, a2, b2]:
		w.free_world()


func test_snapshot_restore_replay_bit_exact() -> void:
	var w := _stack_world("snap")
	for i in 40:
		w.step()
	var blob := w.save_state()
	check_gt(blob.size(), 0, "save_state returns a blob")
	for i in 90:
		w.step()
	var reference := w.capture()
	var ok := w.restore_state(blob)
	check(ok, "restore_state returns true")
	for i in 90:
		w.step()
	var r := StateCompare.compare_captures(reference, w.capture(), 0.0)
	check_eq(r["result"], StateCompare.Result.EXACT, "restore + identical re-execution is bit-exact: " + StateCompare.summary(r))
	metric("blob_bytes", blob.size())
	metric("save_usec", w.last_save_usec)
	metric("restore_usec", w.last_restore_usec)
	w.free_world()


func test_cross_space_state_transfer_bit_exact() -> void:
	# The pattern used for prediction/rollback: build two worlds from the same
	# recipe, copy the authoritative state into the speculative world with
	# save_state -> restore_state, and step both identically.
	var src := _stack_world("authority")
	var dst := _stack_world("speculative")
	for i in 55:
		src.step()
	var src_blob_before := src.save_state()
	check(dst.copy_state_from(src), "restore of a blob from a structurally identical space succeeds")
	var r0 := StateCompare.compare_worlds(src, dst, 0.0)
	check_eq(r0["result"], StateCompare.Result.EXACT, "transfer is exact immediately")
	for i in 200:
		src.step()
		dst.step()
	var r := StateCompare.compare_worlds(src, dst, 0.0)
	check_eq(r["result"], StateCompare.Result.EXACT, "transferred world evolves bit-identically: " + StateCompare.summary(r))
	metric("transfer_usec", dst.last_clone_usec)
	src.free_world()
	dst.free_world()
	check(src_blob_before.size() > 0, "source blob captured")


func test_restore_rejects_structurally_different_space() -> void:
	var src := _stack_world("src")
	var other := SimWorld.new("different")
	Scenarios.ground(other)
	Scenarios.box_stack(other, 4)
	other.commit()
	for i in 10:
		src.step()
		other.step()
	var before := other.capture()
	var ok := other.restore_state(src.save_state())
	check(not ok, "restore into a space with a different body set returns false")
	var r := StateCompare.compare_captures(before, other.capture(), 0.0)
	metric("failed_restore_mutation", StateCompare.summary(r))
	if r["result"] != StateCompare.Result.EXACT:
		# Engine docs say restore is transactional; on Jolt the blob header is
		# validated first, but JPH RestoreState can partially apply body state
		# before it detects the inconsistency. Documented in docs/known_limitations.md.
		known_issue("restore_state into a structurally different space returns false but partially mutates it: " + StateCompare.summary(r))
	src.free_world()
	other.free_world()


func test_clone_state_isolation_and_partial_fidelity() -> void:
	var src := _stack_world("clone-src")
	var dst := _stack_world("clone-dst")
	for i in 30:
		src.step()
	check(dst.clone_state_from(src), "space_clone_state succeeds for matching body counts")
	var r0 := StateCompare.compare_worlds(src, dst, 1e-5)
	check(r0["result"] != StateCompare.Result.MISMATCH, "clone copies transforms/velocities: " + StateCompare.summary(r0))
	var src_hash := src.state_hash()
	var src_blob := src.save_state()
	for i in 120:
		dst.step()
	check_eq(src.state_hash(), src_hash, "stepping the clone leaves the source unchanged")
	check_eq(src.save_state(), src_blob, "source snapshot blob is byte-identical after clone was stepped")
	for i in 120:
		src.step()
	var r := StateCompare.compare_worlds(src, dst, 1e-4)
	metric("clone_divergence_after_120_steps_m", r["max_error"])
	note("space_clone_state is PARTIAL (no contact cache): divergence after 120 steps = %s m" % StateCompare.fmt_err(r["max_error"]))
	src.free_world()
	dst.free_world()


func test_clone_count_mismatch_is_all_or_nothing() -> void:
	var a := SimWorld.new("a")
	a.add_body("sphere", Vector3.ONE * 0.5, Vector3(0, 5, 0))
	var b := SimWorld.new("b")
	var b0 := b.add_body("sphere", Vector3.ONE * 0.5, Vector3(3, 3, 3))
	b.add_body("sphere", Vector3.ONE * 0.5, Vector3(4, 4, 4))
	a.commit()
	b.commit()
	check(not b.clone_state_from(a), "clone with differing body counts returns false")
	check_eq(b.get_pos(b0), Vector3(3, 3, 3), "no partial write on mismatch")
	a.free_world()
	b.free_world()


func test_queries_run_against_independent_space() -> void:
	var w := SimWorld.new("query")
	Scenarios.ground(w)
	var box := w.add_body("box", Vector3.ONE, Vector3(0, 3, 0), PhysicsServer3D.BODY_MODE_STATIC)
	w.commit()
	var hit := w.raycast(Vector3(0, 10, 0), Vector3(0, -10, 0))
	check(not hit.is_empty(), "ray query hits in a manual space")
	check_eq(w.ordinal_of(hit.get("rid", RID())), box, "ray hits the expected body")
	# The scene's default world must not see this body.
	var default_space := tree.root.get_world_3d().direct_space_state
	var miss := default_space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(0, 10, 0), Vector3(0, -10, 0)))
	check(miss.is_empty(), "default world does not see bodies of an independent space")
	w.free_world()


func test_area_events_delivered_on_flush() -> void:
	var w := SimWorld.new("areas")
	Scenarios.ground(w)
	var events: Array = []
	w.add_area(Vector3(4, 2, 4), Vector3(0, 1, 0), func(status, _rid, _id, _bs, _as): events.append(status))
	w.add_body("sphere", Vector3.ONE * 0.4, Vector3(0, 6, 0))
	w.commit()
	for i in 90:
		w.step()
	w.flush_queries()
	check(events.has(PhysicsServer3D.AREA_BODY_ADDED), "area reports the body entering")
	metric("area_events", events.size())
	w.free_world()


func test_joints_restored_by_snapshot() -> void:
	var w := SimWorld.new("joint")
	var anchor := w.add_body("box", Vector3.ONE * 0.4, Vector3(0, 6, 0), PhysicsServer3D.BODY_MODE_STATIC)
	var bob := w.add_body("sphere", Vector3.ONE * 0.4, Vector3(0, 4, 0))
	w.add_pin_joint(anchor, Vector3(0, -1, 0), bob, Vector3(0, 1, 0))
	w.commit()
	w.apply_impulse(bob, Vector3(4, 0, 0))
	for i in 45:
		w.step()
	var blob := w.save_state()
	for i in 60:
		w.step()
	var ref := w.get_pos(bob)
	w.restore_state(blob)
	for i in 60:
		w.step()
	check_eq(w.get_pos(bob), ref, "pendulum replay after restore is bit-exact")
	check_near(w.get_pos(bob).distance_to(Vector3(0, 5, 0)), 1.0, 0.05, "joint constraint holds")
	w.free_world()


func test_step_from_worker_thread_is_rejected() -> void:
	var w := SimWorld.new("thread")
	var b := w.add_body("sphere", Vector3.ONE * 0.5, Vector3(0, 10, 0))
	w.commit()
	note("an engine error 'space_step_safe must be called from the main thread' is expected below")
	var id := WorkerThreadPool.add_task(func(): PhysicsServer3D.space_step_safe(w.space, DT))
	WorkerThreadPool.wait_for_task_completion(id)
	check_eq(w.get_pos(b).y, 10.0, "space_step_safe from a worker thread does not step (main-thread only)")
	w.free_world()


func test_cross_process_reproducibility() -> void:
	# Run the same scenario in a separate engine process and compare hashes.
	var w := _stack_world("xproc")
	for i in 300:
		w.step()
	var local_hash := w.state_hash()
	w.free_world()
	var out := []
	var args := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "-s", "res://tests/engine/hash_scenario.gd"]
	var code := OS.execute(OS.get_executable_path(), args, out, true)
	var text := "\n".join(out)
	var remote_hash := ""
	for line in text.split("\n"):
		if line.begins_with("HASH="):
			remote_hash = line.substr(5).strip_edges()
	check_eq(code, 0, "child process exited cleanly")
	check_eq(remote_hash, local_hash, "same scenario in a separate process gives the identical state hash")
	metric("hash", local_hash)


func test_space_lifecycle_stress() -> void:
	var before := SimWorld.lifecycle_counts()
	var t0 := Time.get_ticks_usec()
	for i in 60:
		var a := _stack_world("life-a")
		var b := _stack_world("life-b")
		a.step()
		b.copy_state_from(a)
		b.clone_state_from(a)
		b.step()
		a.restore_state(b.save_state())
		a.free_world()
		b.free_world()
	var after := SimWorld.lifecycle_counts()
	for k in ["spaces", "bodies", "shapes"]:
		check_eq(after[k], before[k], "live %s returns to baseline after 120 create/clone/restore/free cycles" % k)
	metric("cycle_usec_avg", (Time.get_ticks_usec() - t0) / 60.0)


func test_manual_mode_disables_sleeping() -> void:
	# Verified behaviour of this build: bodies in MANUAL spaces never fall
	# asleep. An AUTO space stepped by hand still lets them sleep.
	var manual := SimWorld.new("sleep-manual")
	Scenarios.ground(manual, 5.0)
	var mb := manual.add_body("box", Vector3.ONE, Vector3(0, 0.55, 0))
	manual.commit()
	var auto := SimWorld.new("sleep-auto")
	PhysicsServer3D.space_set_stepping_mode(auto.space, PhysicsServer3D.SPACE_STEPPING_MODE_AUTO)
	Scenarios.ground(auto, 5.0)
	var ab := auto.add_body("box", Vector3.ONE, Vector3(0, 0.55, 0))
	# Synchronous loop: no frame yields, so the engine loop never steps the AUTO space here.
	for i in 300:
		manual.step()
		PhysicsServer3D.space_step(auto.space, DT)
	check(auto.is_sleeping(ab), "resting body in an AUTO space falls asleep")
	check(not manual.is_sleeping(mb), "resting body in a MANUAL space never sleeps")
	manual.free_world()
	auto.free_world()
