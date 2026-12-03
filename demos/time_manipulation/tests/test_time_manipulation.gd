## Tests for the time-manipulation demo. All of them drive the application-level
## TimelineEngine (no scene needed) except the last one.
extends TestCase

const END := 300


## Plays `ticks` of scripted input live and returns the engine.
func _play(interval: int, ticks: int, variant: int = 0, budget: int = 64 * 1048576) -> TimelineEngine:
	var e := TimelineEngine.new(interval, budget)
	for t in ticks:
		e.step_live(TimeScript.input(t, variant))
	return e


func _same(a: Dictionary, b: Dictionary) -> bool:
	return a["result"] == StateCompare.Result.EXACT and b["result"] == StateCompare.Result.EXACT


## (a) restore a historical state, re-execute the identical inputs, and the
## original future is reproduced bit-exactly, for several snapshot intervals.
func test_restore_and_replay_reproduces_original_future_exactly() -> void:
	for k in [1, 5, 10, 30]:
		var e := _play(k, END)
		var end_cap := e.sim.world.capture()
		var end_gs := e.sim.gs.digest()
		var end_hash := e.sim.state_hash()
		check(e.sim.gs.event_count() > 10, "K=%d: scenario produced pool/gameplay events" % k)
		for from_tick in [0, 1, 77, 150, 223]:
			var info := e.seek(from_tick, true)
			check_eq(info["to"], from_tick, "K=%d seek target" % k)
			check(info["restored_from"] >= 0 and info["restored_from"] <= from_tick, "K=%d restored a snapshot <= T (got %s)" % [k, info["restored_from"]])
			check(info["resim"] < k, "K=%d re-executed fewer than K ticks (%d)" % [k, info["resim"]])
			check_eq(info["restored_from"] + info["resim"], from_tick, "K=%d snapshot tick + re-executed ticks == T" % k)
			# play the recorded future forward again
			while e.step_replay():
				pass
			var rep := StateCompare.compare_captures(e.sim.world.capture(), end_cap, 0.0)
			check_eq(rep["result"], StateCompare.Result.EXACT, "K=%d from tick %d: EXACT at the original end tick (%s)" % [k, from_tick, StateCompare.summary(rep)])
			check_eq(e.sim.gs.digest(), end_gs, "K=%d from tick %d: game state identical at end" % [k, from_tick])
		# an independent reference run (fresh world, inputs from tick 0) agrees too
		var ref := TimeSim.reference_run(e.branch().inputs, END, "ref")
		var rrep := StateCompare.compare_worlds(e.sim.world, ref.world, 0.0)
		check_eq(rrep["result"], StateCompare.Result.EXACT, "K=%d reference run EXACT (%s)" % [k, StateCompare.summary(rrep)])
		check_eq(ref.state_hash(), end_hash, "K=%d state hash equals reference" % k)
		ref.free_sim()
		metric("K%d_blob_bytes_avg" % k, int(float(e.snapshot_bytes()) / e.snapshot_count()))
		metric("K%d_snapshot_count" % k, e.snapshot_count())
		metric("K%d_snapshot_total_bytes" % k, e.snapshot_bytes())
		e.free_engine()


## (b) seeking backwards then forwards gives the identical state; stepping back
## one tick at a time (each a snapshot restore + re-execution) does too.
func test_seek_backward_then_forward_is_identical() -> void:
	var e := _play(10, END)
	var cap_end := e.sim.world.capture()
	var digest_end := e.sim.gs.digest()
	var cap_250 := e.seek(250, true) # cursor to 250 and remember it
	var snap_250 := e.sim.world.capture()
	var gs_250 := e.sim.gs.digest()
	check(cap_250["restored_from"] == 250, "tick 250 is a snapshot tick for K=10")
	# back to the start, then forward again, both through the restore path
	e.seek(0, true)
	check_eq(e.cursor(), 0, "at tick 0")
	e.seek(250, true)
	check_eq(StateCompare.compare_captures(e.sim.world.capture(), snap_250, 0.0)["result"], StateCompare.Result.EXACT, "back to 0 then 250: EXACT")
	check_eq(e.sim.gs.digest(), gs_250, "game state identical after back/forward")
	# step back 25 ticks one by one (T-1 each time), then forward 25 recorded ticks
	var restore_total := 0
	var resim_total := 0
	for i in 25:
		var info := e.seek(e.cursor() - 1, true)
		restore_total += info["restore_usec"]
		resim_total += info["resim_usec"]
		check(info["restored_from"] >= 0, "step back restores a snapshot")
	check_eq(e.cursor(), 225, "stepped back 25 ticks")
	var cap_225 := e.sim.world.capture()
	for i in 25:
		e.step_replay()
	check_eq(StateCompare.compare_captures(e.sim.world.capture(), snap_250, 0.0)["result"], StateCompare.Result.EXACT, "25 back + 25 forward == original tick 250")
	# the state reached by stepping back must equal a fresh seek to 225
	e.seek(0, true)
	e.seek(225)
	check_eq(StateCompare.compare_captures(e.sim.world.capture(), cap_225, 0.0)["result"], StateCompare.Result.EXACT, "tick 225 identical however it is reached")
	# forward to the very end by plain seek (continue path) is exact too
	e.seek(END)
	check_eq(StateCompare.compare_captures(e.sim.world.capture(), cap_end, 0.0)["result"], StateCompare.Result.EXACT, "end state identical after all the seeking")
	check_eq(e.sim.gs.digest(), digest_end, "end game state identical")
	metric("step_back_restore_usec_avg", restore_total / 25.0)
	metric("step_back_resim_usec_avg", resim_total / 25.0)
	e.free_engine()


## (c) a different input after a rewind changes the future and records a branch;
## switching back to the original branch reproduces the original exactly.
func test_different_input_creates_branch_and_switching_back_is_exact() -> void:
	var e := _play(10, END, 0)
	var main_inputs := e.branch().inputs.duplicate()
	var main_cap := e.sim.world.capture()
	var main_hash := e.sim.state_hash()
	check_eq(e.branches.size(), 1, "one branch so far")

	# rewind to 150 and follow the same inputs: still no branch
	e.seek(150, true)
	var r0 := e.step_live(TimeScript.input(150, 0))
	check(not r0["forked"] and r0["following"], "identical input follows the recording, no branch")
	check_eq(e.branches.size(), 1, "still one branch")
	e.seek(150, true)

	# now play variant 1 from tick 150: the first differing input forks
	var forked_at := -1
	for t in range(150, END):
		var r := e.step_live(TimeScript.input(t, 1))
		if r["forked"]:
			forked_at = t
	check(forked_at >= 150, "a branch was created (at tick %d)" % forked_at)
	check_eq(e.branches.size(), 2, "two branches")
	check_eq(e.cur, 1, "live world is on the new branch")
	var nb := e.branch()
	check_eq(nb.parent, 0, "parent is main")
	check_eq(nb.fork_tick, forked_at, "fork tick recorded")
	check_eq(e.fork_log.size(), 1, "fork logged once")
	check_eq(e.branches[0].inputs, main_inputs, "the old future's inputs are untouched")
	for t in nb.fork_tick:
		if nb.inputs[t] != main_inputs[t]:
			fail("branch inputs before the fork must equal the parent's (tick %d)" % t)
			break
	check_eq(nb.head(), END, "new branch recorded to the same end tick")
	var b1_cap := e.sim.world.capture()
	var b1_hash := e.sim.state_hash()
	var rep := StateCompare.compare_captures(b1_cap, main_cap, 1e-4)
	check_eq(rep["result"], StateCompare.Result.MISMATCH, "different inputs give a different future at tick %d (%s)" % [END, StateCompare.summary(rep)])
	check(main_hash != b1_hash, "state hashes differ between branches")
	metric("branch_divergence_max_error_m", rep["max_error"])

	# switch back to the original branch: exact original end state
	var info := e.switch_branch(0)
	check_eq(e.cursor(), END, "switch keeps the tick")
	check(info["restored_from"] >= 0, "switching restores a snapshot of the target branch")
	check_eq(StateCompare.compare_captures(e.sim.world.capture(), main_cap, 0.0)["result"], StateCompare.Result.EXACT, "back on main: EXACT original end state")
	check_eq(e.sim.state_hash(), main_hash, "main end state hash reproduced (physics + game state)")
	# and the new branch is still intact
	e.switch_branch(1)
	check_eq(e.sim.state_hash(), b1_hash, "branch 1 end state reproduced after switching away and back")
	# seeking inside the branch before its fork point uses the parent's snapshots
	e.seek(forked_at - 25, true)
	var rec := TimeSim.reference_run(e.branch().inputs, forked_at - 25, "ref")
	check_eq(StateCompare.compare_worlds(e.sim.world, rec.world, 0.0)["result"], StateCompare.Result.EXACT, "seek before the fork on the child branch is exact")
	rec.free_sim()
	var ver := e.verify_cursor()
	check_eq(ver["result"], StateCompare.Result.EXACT, "verify_cursor EXACT")
	check(ver["game_state_equal"], "verify_cursor game state equal")
	e.free_engine()


## (d) pool spawn/destroy events survive rewinds: an object destroyed after T exists
## again after seeking to T, and is destroyed again exactly once on replay.
func test_pool_spawn_destroy_survive_rewind() -> void:
	var e := TimelineEngine.new(10)
	# tick 5: spawn a crate over the pit (x = 0, z = 0), it falls in and is destroyed
	for t in 220:
		var inp := TimeSim.make_input(0)
		if t == 5:
			inp = TimeSim.make_input(TimeSim.K_SPAWN, 0, 0)
		e.step_live(inp)
	var gs := e.sim.gs
	var spawn_i := -1
	var destroy_i := -1
	for i in gs.event_count():
		if gs.ev_kind[i] == TimeGameState.Ev.SPAWN and gs.ev_arg[i] == 2 and spawn_i < 0:
			spawn_i = i
		if gs.ev_kind[i] == TimeGameState.Ev.DESTROY and gs.ev_arg[i] == 0 and destroy_i < 0:
			destroy_i = i
	check(spawn_i >= 0, "a crate was spawned at the cursor")
	check(destroy_i >= 0, "a crate fell into the pit and was destroyed")
	if spawn_i < 0 or destroy_i < 0:
		e.free_engine()
		return
	var slot := gs.ev_slot[destroy_i]
	var t_destroy := gs.ev_tick[destroy_i]
	var t_spawn := gs.ev_tick[spawn_i]
	check_eq(gs.ev_slot[spawn_i], slot, "the destroyed object is the spawned one")
	check_eq(gs.pool_active[slot], 0, "destroyed: parked at the end")
	var parked_y: float = e.sim.world.get_pos(TimeSim.POOL0 + slot).y
	check_lt(parked_y, -50.0, "parked body is far away")
	var ids_end: Array[String] = []
	for i in gs.event_count():
		ids_end.append(gs.event_id(i))
	var digest_end := e.sim.state_hash()
	var live_bodies := SimWorld.live_bodies
	var count_spawn := gs.count_kind(TimeGameState.Ev.SPAWN)
	var count_destroy := gs.count_kind(TimeGameState.Ev.DESTROY)

	# seek to just before the destroy: the object is back in play, falling, same as a reference run
	e.seek(t_destroy - 4, true)
	var g2 := e.sim.gs
	check_eq(g2.pool_active[slot], 1, "after seeking to T < destroy tick the object exists again (pool membership restored)")
	check_gt(e.sim.world.get_pos(TimeSim.POOL0 + slot).y, TimeSim.PIT_KILL_Y, "its body is back above the kill height")
	check_eq(g2.count_kind(TimeGameState.Ev.DESTROY), count_destroy - _destroys_after(gs, t_destroy - 4), "destroy records after T are gone from the restored game state")
	var ref := TimeSim.reference_run(e.branch().inputs, t_destroy - 4, "ref")
	check_eq(StateCompare.compare_worlds(e.sim.world, ref.world, 0.0)["result"], StateCompare.Result.EXACT, "physics at T equals a fresh reference run")
	check_eq(e.sim.state_hash(), ref.state_hash(), "physics + game state at T equal the reference")
	ref.free_sim()
	# seek to before the spawn: the object does not exist yet
	e.seek(t_spawn - 1, true)
	check_eq(e.sim.gs.pool_active[slot], 0, "before the spawn tick the slot is parked")
	check_lt(e.sim.world.get_pos(TimeSim.POOL0 + slot).y, -50.0, "and its body is parked")
	check_eq(e.sim.gs.event_count(), _events_up_to(gs, t_spawn - 1), "event log truncated to the cursor")
	# replay to the end: same events, no duplicates, object parked again
	while e.step_replay():
		pass
	var ids_after: Array[String] = []
	var g3 := e.sim.gs
	for i in g3.event_count():
		ids_after.append(g3.event_id(i))
	check_eq(ids_after, ids_end, "event ids identical after rewind + replay")
	var uniq := {}
	for id in ids_after:
		if id.begins_with("spawn:0:"):
			continue
		if uniq.has(id):
			fail("duplicate event id %s" % id)
		uniq[id] = true
	check_eq(g3.count_kind(TimeGameState.Ev.SPAWN), count_spawn, "spawn count unchanged")
	check_eq(g3.count_kind(TimeGameState.Ev.DESTROY), count_destroy, "destroy count unchanged")
	check_eq(e.sim.state_hash(), digest_end, "end state reproduced exactly")
	check_eq(SimWorld.live_bodies, live_bodies, "no body was created or freed by spawn/destroy/rewind")
	e.free_engine()


func _destroys_after(gs: TimeGameState, t: int) -> int:
	var n := 0
	for i in gs.event_count():
		if gs.ev_kind[i] == TimeGameState.Ev.DESTROY and gs.ev_tick[i] > t:
			n += 1
	return n


func _events_up_to(gs: TimeGameState, t: int) -> int:
	var n := 0
	for i in gs.event_count():
		if gs.ev_tick[i] <= t:
			n += 1
	return n


## The explicit destroy key and the expiry of falling spheres use the same pool
## and must round-trip as well.
func test_pool_exhaustion_expiry_and_destroy_key_roundtrip() -> void:
	var e := TimelineEngine.new(5)
	for t in 700:
		var inp := TimeSim.make_input(0)
		if t % 12 == 0 and t < 300:
			inp = TimeSim.make_input(TimeSim.K_SPAWN, -40 + (t % 60), 20) # fills the 16 crate slots
		if t == 330 or t == 345:
			inp = TimeSim.make_input(TimeSim.K_DESTROY)
		e.step_live(inp)
	var gs := e.sim.gs
	check_gt(gs.count_kind(TimeGameState.Ev.SPAWN_FAIL), 0, "pool exhaustion is a recorded, deterministic event")
	var reasons := {}
	for i in gs.event_count():
		if gs.ev_kind[i] == TimeGameState.Ev.DESTROY:
			reasons[gs.ev_arg[i]] = true
	check(reasons.has(1), "expiry destroy happened")
	var h := e.sim.state_hash()
	e.seek(123, true)
	e.seek(700, true)
	check_eq(e.sim.state_hash(), h, "state after seeking back and forward over expiry/destroy/exhaustion is identical")
	e.free_engine()


## (e) snapshot memory accounting matches the sum of the blob sizes, including
## branches, and the budget evicts old snapshots without breaking seeks.
func test_snapshot_memory_accounting_and_budget() -> void:
	var e := _play(5, 200, 0)
	# fork a branch: rewind, then give different inputs
	e.seek(120, true)
	for t in range(120, 220):
		e.step_live(TimeScript.input(t, 1))
	check_eq(e.branches.size(), 2, "forked")
	var sum := 0
	var n := 0
	for b in e.branches:
		for s in b.snaps.values():
			sum += (s as TimelineEngine.Snapshot).blob.size()
			n += 1
	check_eq(e.snapshot_bytes(), sum, "tracked snapshot bytes == sum of blob sizes")
	check_eq(e.snapshot_count(), n, "tracked snapshot count == stored snapshots")
	check_eq(e.recount_snapshot_bytes(), sum, "recount agrees")
	var sizes := {}
	for b in e.branches:
		for s in b.snaps.values():
			sizes[(s as TimelineEngine.Snapshot).blob.size()] = true
	check(sizes.size() >= 1, "blobs have sizes")
	metric("blob_bytes_min", sizes.keys().min())
	metric("blob_bytes_max", sizes.keys().max())
	e.free_engine()

	# budget: a tiny budget evicts the oldest snapshots (never tick 0) and seeks stay exact
	var small := _play(5, 400, 0, 40 * 1024)
	check_gt(small.evicted_total, 0, "snapshots were evicted under the budget")
	check_lt(small.snapshot_bytes(), 40 * 1024 + 8192, "memory stays within the budget (plus at most one blob)")
	check(small.branches[0].snaps.has(0), "tick 0 snapshot is never evicted")
	var sum2 := 0
	for s in small.branches[0].snaps.values():
		sum2 += (s as TimelineEngine.Snapshot).blob.size()
	check_eq(small.snapshot_bytes(), sum2, "accounting still exact after eviction")
	var h := small.sim.state_hash()
	var info := small.seek(100, true)
	check_gt(info["resim"], 5, "evicted history costs more re-executed ticks (%d)" % info["resim"])
	var ref := TimeSim.reference_run(small.branch().inputs, 100, "ref")
	check_eq(StateCompare.compare_worlds(small.sim.world, ref.world, 0.0)["result"], StateCompare.Result.EXACT, "seek into evicted history is still exact")
	ref.free_sim()
	small.seek(400, true)
	check_eq(small.sim.state_hash(), h, "and forward again is exact")
	metric("evicted_snapshots_budget_40KiB", small.evicted_total)
	small.free_engine()


## The ghost is a separate world: following another branch's future never
## disturbs the live world, and it reproduces that future exactly.
func test_ghost_world_is_isolated_and_exact() -> void:
	var e := TimelineEngine.new(10)
	e.set_ghost_enabled(true)
	for t in END:
		e.step_live(TimeScript.input(t, 0))
	var main_cap := e.sim.world.capture()
	e.seek(150, true)
	for t in range(150, END):
		e.step_live(TimeScript.input(t, 1))
	check_eq(e.cur, 1, "forked")
	check_eq(e.ghost_branch, 0, "ghost follows the abandoned branch")
	var live_hash := e.sim.state_hash()
	var live_bodies := SimWorld.live_bodies
	# at the end tick the ghost has replayed the old branch's inputs to ITS end
	check(e.ghost_sync(), "ghost displayable")
	check_eq(e.ghost.gs.tick, END, "ghost at the old branch's end tick")
	check_eq(StateCompare.compare_captures(e.ghost.world.capture(), main_cap, 0.0)["result"], StateCompare.Result.EXACT, "ghost reproduces the abandoned future EXACTLY at the original end tick")
	check_eq(e.sim.state_hash(), live_hash, "live world unchanged by the ghost")
	# move the live cursor around; the ghost follows and the live world is untouched by ghost sync
	for tt in [40, 260, 120, 3, 200, 150, 151]:
		e.seek(tt, true)
		var lh := e.sim.state_hash()
		check(e.ghost_sync(), "ghost displayable at %d" % tt)
		check_eq(e.sim.state_hash(), lh, "ghost_sync leaves the live world untouched at cursor %d" % tt)
		var want := TimeSim.reference_run(e.branches[0].inputs, tt, "ref")
		check_eq(StateCompare.compare_worlds(e.ghost.world, want.world, 0.0)["result"], StateCompare.Result.EXACT, "ghost equals the other branch's state at tick %d" % tt)
		want.free_sim()
	e.seek(END, true)
	check_eq(e.sim.state_hash(), live_hash, "live world back at its original end state")
	check_eq(SimWorld.live_bodies, live_bodies, "ghost sync created no bodies")

	# copy_state_from at fork time: the ghost starts as an exact copy of the shared state
	var e2 := TimelineEngine.new(10)
	e2.set_ghost_enabled(true)
	for t in 120:
		e2.step_live(TimeScript.input(t, 0))
	e2.seek(100, true)
	var r := e2.step_live(TimeScript.input(100, 0) | TimeSim.K_JUMP)
	check(r["forked"], "different input forks")
	check_eq(e2.ghost.gs.tick, 100, "ghost copied at the fork tick")
	var ref100 := TimeSim.reference_run(e2.branches[0].inputs, 100, "ref")
	check_eq(StateCompare.compare_worlds(e2.ghost.world, ref100.world, 0.0)["result"], StateCompare.Result.EXACT, "copy_state_from gave an exact copy of the shared state")
	ref100.free_sim()
	e2.free_engine()
	e.free_engine()


func test_input_encoding_roundtrip() -> void:
	var v := TimeSim.make_input(TimeSim.K_SPAWN | TimeSim.K_FWD, -123, 77)
	check_eq(v & 0xFF, TimeSim.K_SPAWN | TimeSim.K_FWD, "key bits")
	var c := TimeSim.input_cursor(v)
	check_near(c.x, -12.3, 1e-4, "cursor x")
	check_near(c.z, 7.7, 1e-4, "cursor z")
	check_eq(TimeSim.make_input(TimeSim.K_FWD, 55, 55), TimeSim.K_FWD, "cursor not stored unless it is used")
	check_eq(TimeSim.make_input(0), 0, "idle input is exactly 0")


func test_timeline_cost_metrics() -> void:
	# measured seek costs per snapshot interval (wall clock, noisy on a loaded machine)
	for k in [1, 10, 30]:
		var e := _play(k, END)
		var restore := RollingStat.new(64)
		var replay := RollingStat.new(64)
		var ticks := RollingStat.new(64)
		for i in 40:
			var target := 20 + (i * 53) % 270
			var info := e.seek(target, true)
			restore.push(info["restore_usec"])
			replay.push(info["resim_usec"])
			ticks.push(info["resim"])
		metric("K%d_restore_usec_avg" % k, snappedf(restore.mean(), 0.1))
		metric("K%d_replay_usec_avg" % k, snappedf(replay.mean(), 0.1))
		metric("K%d_replay_ticks_avg" % k, snappedf(ticks.mean(), 0.1))
		metric("K%d_live_tick_usec_avg" % k, snappedf(e.live_step_stat.mean(), 0.1))
		metric("K%d_save_usec_avg" % k, snappedf(e.save_stat.mean(), 0.1))
		check_lt(ticks.max_value(), float(k), "K=%d never re-executes K or more ticks" % k)
		e.free_engine()


## (f) the scene: opens, runs its scripted scenario, closes without leaking.
func test_scene_runs_showcase_scenario() -> void:
	var scene := await open_scene("res://demos/time_manipulation/main.tscn", 5)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene exposes run_showcase_scenario")
	scene.call("run_showcase_scenario")
	await frames(120)
	var eng: TimelineEngine = scene.get("engine")
	check(eng != null, "scene has an engine")
	if eng:
		check_eq(eng.branches.size(), 2, "scenario created a branch")
		check(eng.snapshot_count() > 5, "scenario stored snapshots")
		check_eq(eng.verify_cursor()["result"], StateCompare.Result.EXACT, "scene's live world verifies EXACT against a replay")
	await close_scene(scene)
