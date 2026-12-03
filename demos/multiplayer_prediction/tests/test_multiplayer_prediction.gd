## Multiplayer prediction tests. Every network run uses fixed seeds and the
## simulated clock, so results are reproducible. All comparisons use
## StateCompare (observable state) and, where noted, the engine's own
## space_save_state blob hashes.
extends TestCase

const ACTIVE_TICKS := 420      ## scripted scenario + bot
const SETTLE_TICKS := 360      ## everyone idle, long enough for every ack to arrive


func _cfg(preset: String, extra: Dictionary = {}) -> Dictionary:
	var base := {"keep_logs": true, "seed": 11}
	base.merge(extra, true)
	return MpSession.preset_config(preset, base)


func _scripted(s: MpSession) -> void:
	s.providers[0] = func(t: int) -> Dictionary: return MpGame.scenario_input(t)


func _idle(s: MpSession, bot_off := true) -> void:
	s.providers[0] = func(_t: int) -> Dictionary: return MpGame.idle_input()
	if bot_off:
		s.set_bot(false)


func _run(s: MpSession, frames_n: int) -> void:
	for i in frames_n:
		s.step_frame()


func _blob_hash(w: SimWorld) -> String:
	return StateCompare.hash_bytes(w.save_state())


## Runs the standard experiment: active phase, idle settle phase, then brings the
## server to the clients' predicted tick (clients frozen) for a same-tick comparison.
func _experiment(s: MpSession) -> void:
	_scripted(s)
	_run(s, ACTIVE_TICKS)
	_idle(s)
	_run(s, SETTLE_TICKS)
	var target := s.clients[0].tick
	while s.server.world.tick < target:
		s.advance_server_only()


# ------------------------------------------------------------------ (a) ---

func test_a_zero_latency_prediction_equals_server_every_tick() -> void:
	var cfg := _cfg("LAN", {"latency": 0.0, "jitter": 0.0, "loss": 0.0, "reorder": 0.0,
		"lead_override": 0, "snapshot_rate": 60, "input_rate": 60, "bot": true})
	var s := MpSession.new(cfg)
	_scripted(s)
	var bad_ticks := 0
	for i in 480:
		s.step_frame()
		for c in s.clients:
			if c.tick != s.server.world.tick:
				bad_ticks += 1
			elif StateCompare.compare_worlds(c.world, s.server.world, 0.0)["result"] != StateCompare.Result.EXACT:
				bad_ticks += 1
	check_eq(bad_ticks, 0, "with zero latency every client world equals the server world bit-exactly after every tick (bot active)")
	check_gt(s.crate_displacement(), 1.0, "crates were pushed during the zero-latency run")
	check_eq(_blob_hash(s.clients[0].world), _blob_hash(s.server.world), "engine blob hashes equal at the end")
	metric("zero_latency_reconciliations_bot_active", s.total_reconciliations())
	s.dispose()

	# Variant without the bot: remote prediction never wrong, so prediction alone
	# (no reconciliation at all) must equal the server at every tick.
	cfg["bot"] = false
	var s2 := MpSession.new(cfg)
	_scripted(s2)
	var bad2 := 0
	for i in 480:
		s2.step_frame()
		if StateCompare.compare_worlds(s2.clients[0].world, s2.server.world, 0.0)["result"] != StateCompare.Result.EXACT:
			bad2 += 1
	check_eq(bad2, 0, "pure prediction equals the server at every tick (no bot)")
	check_eq(s2.clients[0].reconciliations, 0, "no reconciliation was needed (no bot): prediction was exact")
	check_gt(s2.clients[0].matched, 100, "snapshots confirmed the prediction")
	check_eq(s2.clients[0].last_compare.get("result", -1), StateCompare.Result.EXACT, "last snapshot compare EXACT")
	check_gt(s2.server.gs.shots[0], 0, "projectiles were fired from the pool")
	s2.dispose()


# ------------------------------------------------------------------ (b) ---

func test_b_bad_preset_converges_bit_exactly() -> void:
	var s := MpSession.new(_cfg("Bad"))
	_experiment(s)
	var disp := s.crate_displacement()
	check_gt(disp, 1.5, "crates were pushed during the run (max displacement %.2f m)" % disp)
	check_gt(s.total_reconciliations(), 0, "the Bad preset caused reconciliations")
	check_eq(s.clients[0].tick, s.server.world.tick, "same tick for the comparison")
	# every acknowledgement for the last real input has arrived
	var last_real_seq := -1
	for t in s.clients[0].full_log:
		var r: Dictionary = s.clients[0].full_log[t]
		if r["move"] != Vector2.ZERO or r["jump"] or r["fire"]:
			last_real_seq = maxi(last_real_seq, int(r["seq"]))
	check_gt(s.clients[0].last_snapshot.gs.ack[0], last_real_seq, "ack for the last real input arrived at the client")
	for c in s.clients:
		var rep := StateCompare.compare_worlds(c.world, s.server.world, 0.0)
		check_eq(rep["result"], StateCompare.Result.EXACT, "client %d prediction world EXACT vs server: %s" % [c.player, StateCompare.summary(rep)])
		check_eq(c.gs.to_bytes(false), s.server.gs.to_bytes(false), "client %d game state equals server" % c.player)
	var same_blob := _blob_hash(s.clients[0].world) == _blob_hash(s.server.world)
	note("engine blob hash client0 == server after convergence: %s" % str(same_blob))
	metric("bad_blob_hash_equal", same_blob)
	metric("bad_crate_max_displacement_m", snappedf(disp, 0.01))
	metric("bad_reconciliations_c0", s.clients[0].reconciliations)
	metric("bad_reconciliations_c1", s.clients[1].reconciliations)
	metric("bad_resim_ticks_total_c0", s.clients[0].resim_total)
	metric("bad_resim_ticks_last_c0", s.clients[0].resim_last)
	metric("bad_resim_cost_us_avg_c0", snappedf(s.clients[0].resim_usec.mean(), 1.0))
	metric("bad_resim_cost_us_p95_c0", snappedf(s.clients[0].resim_usec.percentile(95), 1.0))
	metric("bad_prediction_error_players_max_m", snappedf(s.clients[0].err_players_max, 0.001))
	metric("bad_prediction_error_crates_max_m", snappedf(s.clients[0].err_crates_max, 0.001))
	metric("bad_server_late_inputs", s.server.late[0] + s.server.late[1])
	metric("bad_lead_ticks", s.clients[0].lead)
	s.dispose()


# ------------------------------------------------------------------ (c) ---

func test_c_reference_simulation_equals_server() -> void:
	var s := MpSession.new(_cfg("Bad"))
	_scripted(s)
	_run(s, ACTIVE_TICKS)
	_idle(s)
	_run(s, 200)
	var n := s.server.world.tick
	# Reference: the same inputs, delivered directly at their ticks, no network.
	var ref := MpGame.make_world("reference")
	var ref_gs := MpGameState.new()
	var wrong_ticks := 0
	var checked := 0
	for t in n:
		var inputs := {}
		for p in MpGame.N_PLAYERS:
			var log: Dictionary = s.clients[p].full_log
			inputs[p] = log[t] if log.has(t) else MpGame.hold_input(ref_gs, p)
			if log.has(t):
				checked += 1
				var applied: Dictionary = s.server.applied_log[t][p]
				if int(applied["seq"]) != int(inputs[p]["seq"]) or applied["move"] != inputs[p]["move"] or applied["jump"] != inputs[p]["jump"] or applied["fire"] != inputs[p]["fire"]:
					wrong_ticks += 1
		MpGame.simulate_tick(ref, ref_gs, inputs)
	check_eq(wrong_ticks, 0, "the server applied every client input at exactly its tick (%d inputs checked)" % checked)
	check_eq(s.server.late[0] + s.server.late[1], 0, "no input arrived late (client lead covers latency, jitter, reorder and one lost packet)")
	var rep := StateCompare.compare_worlds(ref, s.server.world, 0.0)
	check_eq(rep["result"], StateCompare.Result.EXACT, "reference run == server world: %s" % StateCompare.summary(rep))
	check_eq(ref_gs.to_bytes(), s.server.gs.to_bytes(), "reference game state == server game state")
	var blob_equal := _blob_hash(ref) == _blob_hash(s.server.world)
	check(blob_equal, "engine blob of the reference equals the server's")
	check_gt(s.crate_displacement(), 1.5, "crates moved")
	metric("reference_inputs_checked", checked)
	metric("reference_ticks", n)
	ref.free_world()
	s.dispose()


# ------------------------------------------------------------------ (d) ---

func test_d_reconciliation_never_mutates_the_server() -> void:
	var s := MpSession.new(_cfg("Bad"))
	_scripted(s)
	_run(s, 200)
	var snap_old := s.server.make_snapshot()
	_run(s, 12)
	var c := s.clients[0]
	var tick_before := s.server.world.tick
	var h_blob_before := _blob_hash(s.server.world)
	var h_cap_before := s.server.world.state_hash()
	var gs_before := s.server.gs.to_bytes()
	# force reconciliations from an older snapshot (rewinds the prediction ~12 ticks further back)
	var recon_before := c.reconciliations
	c.on_snapshot(snap_old, true)
	c.reconcile(snap_old)
	c.reconcile(s.server.make_snapshot())
	check_gt(c.reconciliations, recon_before + 1, "forced reconciliations ran")
	check_eq(s.server.world.tick, tick_before, "server tick unchanged by reconciliation")
	check_eq(_blob_hash(s.server.world), h_blob_before, "server blob hash identical before/after reconcile")
	check_eq(s.server.world.state_hash(), h_cap_before, "server observable state identical before/after reconcile")
	check_eq(s.server.gs.to_bytes(), gs_before, "server game state identical before/after reconcile")
	check(c.world.space != s.server.world.space, "client prediction world is a different space")
	_run(s, 100)
	# Whole-run isolation: the same session with reconciliation disabled yields a bit-identical server.
	var s_off := MpSession.new(_cfg("Bad", {"reconcile": false}))
	_scripted(s_off)
	var s_on := MpSession.new(_cfg("Bad"))
	_scripted(s_on)
	_run(s_off, 400)
	_run(s_on, 400)
	check_eq(_blob_hash(s_on.server.world), _blob_hash(s_off.server.world), "server world is identical with reconciliation on and off")
	check_gt(s_on.total_reconciliations(), 0, "reconciliations happened in the 'on' run")
	check_eq(s_off.total_reconciliations(), 0, "no reconciliations in the 'off' run")
	s_off.dispose()
	s_on.dispose()
	s.dispose()


# ------------------------------------------------------------------ (e) ---

func _fingerprint(s: MpSession) -> Dictionary:
	var c := s.clients[0]
	return {
		"server_blob": _blob_hash(s.server.world), "c0_blob": _blob_hash(c.world), "c1_blob": _blob_hash(s.clients[1].world),
		"recon": [c.reconciliations, s.clients[1].reconciliations], "resim": [c.resim_total, s.clients[1].resim_total],
		"late": [s.server.late[0], s.server.late[1]], "held": [s.server.held[0], s.server.held[1]],
		"up": s.up[0].stats(), "down": s.down[0].stats(), "err": [c.err_players_max, c.err_crates_max],
		"snap_bytes": s.snapshot_bytes.last,
	}


func test_e_same_seed_same_result() -> void:
	var a := MpSession.new(_cfg("Bad"))
	_scripted(a)
	_run(a, 500)
	var fa := _fingerprint(a)
	a.dispose()
	var b := MpSession.new(_cfg("Bad"))
	_scripted(b)
	_run(b, 500)
	var fb := _fingerprint(b)
	b.dispose()
	check_eq(fa, fb, "two runs with the same seed give identical blobs, counters and network statistics")
	var c := MpSession.new(_cfg("Bad", {"seed": 12}))
	_scripted(c)
	_run(c, 500)
	var fc := _fingerprint(c)
	c.dispose()
	check(fc["up"] != fa["up"] or fc["recon"] != fa["recon"], "a different seed produces a different network schedule")
	metric("repeat_run_fingerprint_server_blob", fa["server_blob"])


# ------------------------------------------------------------------ (f) ---

func _lost_inputs(s: MpSession, p: int) -> int:
	var lost := 0
	var cut: int = s.clients[p].seq - 100       # newer inputs may still be in flight
	for q in cut:
		if not s.server.received_seqs[p].has(q):
			lost += 1
	return lost


func test_f_redundancy_survives_twenty_percent_loss() -> void:
	var s := MpSession.new(_cfg("Bad", {"loss": 0.20, "reorder": 0.0, "jitter": 10.0, "redundancy": 8}))
	_scripted(s)
	_run(s, 900)
	check_gt(s.up[0].dropped, 80, "the channel really dropped ~20%% of packets (%d of %d)" % [s.up[0].dropped, s.up[0].sent])
	check_eq(_lost_inputs(s, 0), 0, "redundancy 8: no player-1 input lost at 20%% loss")
	check_eq(_lost_inputs(s, 1), 0, "redundancy 8: no bot input lost at 20%% loss")
	metric("loss20_packets_sent_up0", s.up[0].sent)
	metric("loss20_packets_dropped_up0", s.up[0].dropped)
	metric("loss20_inputs_lost_redundancy8", _lost_inputs(s, 0) + _lost_inputs(s, 1))
	metric("loss20_late_inputs_redundancy8", s.server.late[0] + s.server.late[1])
	s.dispose()
	# Control: without redundancy the same loss does lose inputs.
	var s1 := MpSession.new(_cfg("Bad", {"loss": 0.20, "reorder": 0.0, "jitter": 10.0, "redundancy": 1}))
	_scripted(s1)
	_run(s1, 900)
	var lost1 := _lost_inputs(s1, 0)
	check_gt(lost1, 50, "control: redundancy 1 loses inputs at 20%% loss (%d)" % lost1)
	metric("loss20_inputs_lost_redundancy1_p1", lost1)
	s1.dispose()


# ----------------------------------------------- additional properties ---

func test_late_inputs_are_corrected() -> void:
	# A deliberately too-small lead makes inputs arrive after their tick. The
	# server substitutes a held input, the prediction was wrong, and
	# reconciliation brings the client back to the exact server state.
	var s := MpSession.new(_cfg("Bad", {"lead_override": 4}))
	_experiment(s)
	var late: int = s.server.late[0] + s.server.late[1]
	check_gt(late, 40, "inputs arrived late with lead 4 (%d)" % late)
	check_gt(s.clients[0].reconciliations, 3, "late inputs forced reconciliations")
	check_gt(s.clients[0].err_players_max + s.clients[0].err_crates_max, 0.01, "a real prediction error was detected")
	var rep := StateCompare.compare_worlds(s.clients[0].world, s.server.world, 0.0)
	check_eq(rep["result"], StateCompare.Result.EXACT, "still converges exactly: %s" % StateCompare.summary(rep))
	metric("late_lead4_late_inputs", late)
	metric("late_lead4_error_players_max_m", snappedf(s.clients[0].err_players_max, 0.001))
	metric("late_lead4_error_crates_max_m", snappedf(s.clients[0].err_crates_max, 0.001))
	s.dispose()


func test_server_only_event_moves_crates_and_is_reconciled() -> void:
	# The server shoves crates at ticks no client knows about. Every client
	# mispredicts the crates (a dynamic-object error, not just a player error)
	# until the snapshot arrives; reconciliation then converges exactly.
	var s := MpSession.new(_cfg("Bad"))
	_scripted(s)
	for i in ACTIVE_TICKS:
		if i == 150 or i == 260 or i == 330:
			s.server.shove_crate(i % 7, Vector3(3.0, 3.5, -2.0))
		s.step_frame()
	_idle(s)
	_run(s, SETTLE_TICKS)
	var target := s.clients[0].tick
	while s.server.world.tick < target:
		s.advance_server_only()
	var c := s.clients[0]
	check_gt(c.err_crates_max, 0.05, "crate misprediction was detected (max %.3f m)" % c.err_crates_max)
	check_gt(c.reconciliations, 2, "crate errors triggered reconciliations")
	for cl in s.clients:
		var rep := StateCompare.compare_worlds(cl.world, s.server.world, 0.0)
		check_eq(rep["result"], StateCompare.Result.EXACT, "client %d converged exactly after server-only events: %s" % [cl.player, StateCompare.summary(rep)])
	metric("shove_error_crates_max_m_c0", snappedf(c.err_crates_max, 0.001))
	metric("shove_error_crates_max_m_c1", snappedf(s.clients[1].err_crates_max, 0.001))
	metric("shove_reconciliations_c0", c.reconciliations)
	metric("shove_stale_snapshots_c0", c.snapshots_stale)
	s.dispose()


func test_without_reconciliation_the_client_stays_wrong() -> void:
	var s := MpSession.new(_cfg("Bad", {"lead_override": 4, "reconcile": false}))
	_experiment(s)
	var rep := StateCompare.compare_worlds(s.clients[0].world, s.server.world, 0.0)
	check(rep["result"] != StateCompare.Result.EXACT, "prediction without reconciliation does NOT match the server")
	metric("no_reconcile_final_max_error_m", snappedf(rep["max_error"], 0.001))
	s.dispose()


func test_pool_lifecycle_and_hold_input() -> void:
	var w := MpGame.make_world("pool")
	var gs := MpGameState.new()
	check_eq(w.bodies.size(), MpGame.BODY_COUNT, "recipe body count")
	var fire := MpGame.make_input(Vector2(1, 0), false, true, 0)
	for t in 120:
		MpGame.simulate_tick(w, gs, {0: fire, 1: MpGame.idle_input()})
	check_eq(w.bodies.size(), MpGame.BODY_COUNT, "firing never creates or destroys bodies")
	check_gt(gs.shots[0], 3, "several shots fired")
	check(gs.projectiles_in_play() <= MpGame.POOL, "pool bounded")
	# stop firing: every projectile expires and is parked again
	for t in MpGame.PROJ_TTL + 5:
		MpGame.simulate_tick(w, gs, {0: MpGame.idle_input(), 1: MpGame.idle_input()})
	check_eq(gs.projectiles_in_play(), 0, "all projectiles expired back into the pool")
	check_lt(w.get_pos(MpGame.IDX_PROJ0).y, -4.0, "expired projectile is parked")
	# hold input keeps the previous move and acknowledges nothing
	var gs2 := MpGameState.new()
	MpGame.simulate_tick(w, gs2, {0: MpGame.make_input(Vector2(0, 1), false, false, 5), 1: MpGame.idle_input()})
	var h := MpGame.hold_input(gs2, 0)
	check_eq(h["move"], Vector2(0, 1), "hold keeps the last move")
	check_eq(h["seq"], -1, "hold carries no seq")
	w.free_world()


func test_ground_ray_gates_jumping() -> void:
	var w := MpGame.make_world("jump")
	var gs := MpGameState.new()
	for t in 20:
		MpGame.simulate_tick(w, gs, {})
	check(MpGame.is_grounded(w, MpGame.IDX_P0), "player standing on the ground: ray query hits")
	var jump := MpGame.make_input(Vector2.ZERO, true, false, 0)
	MpGame.simulate_tick(w, gs, {0: jump})
	check_gt(w.get_vel(MpGame.IDX_P0).y, 5.0, "jump applied while grounded")
	for t in 6:
		MpGame.simulate_tick(w, gs, {0: jump})
	check(not MpGame.is_grounded(w, MpGame.IDX_P0), "airborne: ray query misses")
	check_lt(w.get_vel(MpGame.IDX_P0).y, 6.4, "no double jump while airborne")
	w.free_world()


func test_snapshot_metrics() -> void:
	var s := MpSession.new(_cfg("Typical"))
	_scripted(s)
	_run(s, 300)
	check_gt(s.snapshot_bytes.last, 1000.0, "snapshot has a real size")
	metric("snapshot_bytes_last", s.snapshot_bytes.last)
	metric("snapshot_bytes_avg", snappedf(s.snapshot_bytes.mean(), 1.0))
	metric("snapshot_save_us_avg", snappedf(s.snapshot_save_usec.mean(), 1.0))
	metric("confirm_restore_us_avg", snappedf(s.clients[0].restore_usec.mean(), 1.0))
	metric("downlink_bytes_per_s_20hz_2clients", snappedf(s.downlink_bytes_per_sec(), 1.0))
	metric("frame_us_avg_3_worlds_plus_2_confirm", snappedf(s.frame_usec.mean(), 1.0))
	metric("server_step_us_last", s.server.last_step_usec)
	s.dispose()


# ------------------------------------------------------------------ (g) ---

func test_g_scene_showcase() -> void:
	var scene := await open_scene("res://demos/multiplayer_prediction/main.tscn", 3)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene has run_showcase_scenario")
	scene.call("run_showcase_scenario")
	await frames(120)
	var sess = scene.get("session")
	check(sess != null, "scene exposes its session")
	if sess != null:
		check_gt(sess.server_tick(), 100, "scene simulation advanced")
		check_gt(sess.clients[0].tick, sess.server_tick(), "client predicts ahead of the server")
	await close_scene(scene)
