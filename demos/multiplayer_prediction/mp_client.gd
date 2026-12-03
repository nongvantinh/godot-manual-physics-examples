## MpClient: client-side prediction and server reconciliation.
##
## Each client owns two worlds, both built by the same recipe as the server's:
##   world    the PREDICTION world: always at the client's predicted tick, ahead
##            of the server by `lead` ticks. Local input is applied immediately;
##            remote players are predicted by holding their last known move.
##   confirm  the last CONFIRMED server state: the latest snapshot as received
##            (restored into its own world so it can be drawn and compared).
##
## Reconciliation on snapshot arrival:
##   1. the snapshot's tick is the authoritative tick T
##   2. the blob is restored into `confirm`; it is compared with what the
##      prediction history said the world looked like at T
##   3. if they differ, the blob + game state are restored into the PREDICTION
##      world (restore_state) and every input for ticks T..predicted-1 is
##      re-executed through MpGame.simulate_tick (local inputs from the log,
##      remote players = last known)
##   4. the prediction world is again at the predicted present
##   5. the jump between the old and new predicted pose goes into a render-only
##      offset that decays; physics is never smoothed
class_name MpClient
extends RefCounted

var player: int
var remote: int
var world: SimWorld
var confirm: SimWorld
var gs: MpGameState
var confirm_gs: MpGameState
var simulate_enabled := true     ## false: input source only (no prediction world stepping)
var reconcile_enabled := true
var always_resim := false        ## stress mode: re-simulate on every snapshot
var redundancy := 8              ## inputs per packet (newest unacked)

var tick := 0                    ## predicted tick (world.tick when simulating)
var lead := 0
var seq := 0
var input_log: Dictionary = {}   ## tick -> input record
var full_log: Dictionary = {}    ## tick -> input record, never pruned (tests)
var keep_full_log := false
var pending: Array = []          ## unacknowledged input records (seq > server ack)
var hist: Dictionary = {}        ## tick -> {cap, gs} of the PREDICTED world after that tick
var hist_keep := 320
var hist_stride := 1             ## history is kept every N ticks (= the snapshot interval)
var last_snap_tick := -1
var last_snapshot: MpSnapshot

# render-only smoothing
var offsets: Dictionary = {}     ## body ordinal -> Vector3
var correction_events: Array = []   ## [{from, to, age}] for the red markers

# ---- statistics (all measured) ----
var snapshots_received := 0
var snapshots_stale := 0
var snapshots_applied := 0
var matched := 0                 ## snapshots whose tick the prediction had exactly right
var reconciliations := 0         ## times the prediction world was rewound and re-simulated
var resim_last := 0
var resim_total := 0
var resim_usec := RollingStat.new(240)
var restore_usec := RollingStat.new(240)       ## confirm-world restore
var predict_restore_usec := RollingStat.new(240)
var err_players := 0.0           ## detected at the last snapshot, metres
var err_crates := 0.0
var err_players_max := 0.0
var err_crates_max := 0.0
var correction_last := 0.0       ## largest per-body pose jump of the last reconciliation
var last_compare: Dictionary = {}
var packets_sent := 0
var inputs_sent_total := 0


func _init(p_player: int, p_world: SimWorld = null, p_confirm: SimWorld = null) -> void:
	player = p_player
	remote = 1 - p_player
	world = p_world if p_world != null else MpGame.make_world("client%d_prediction" % p_player)
	confirm = p_confirm if p_confirm != null else MpGame.make_world("client%d_confirmed" % p_player)
	gs = MpGameState.new()
	confirm_gs = MpGameState.new()
	if simulate_enabled:
		hist[0] = {"cap": world.capture(), "gs": gs.to_bytes(false)}


## Runs the idle ticks before the first real input so the client starts `lead`
## ticks ahead of the server.
func preroll(p_lead: int) -> void:
	lead = p_lead
	while tick < lead:
		var rec := MpGame.idle_input()
		rec["tick"] = tick
		input_log[tick] = rec
		if simulate_enabled:
			_sim_tick(tick)
		tick += 1


## Late join (separate-process client): adopt a snapshot as the starting state and
## predict forward to `target_tick` with idle inputs.
func bootstrap(snap: MpSnapshot, target_tick: int, p_lead: int) -> void:
	lead = p_lead
	confirm.restore_state(snap.blob)
	confirm.tick = snap.tick
	confirm_gs = snap.gs.duplicate()
	world.restore_state(snap.blob)
	world.tick = snap.tick
	gs = snap.gs.duplicate()
	last_snap_tick = snap.tick
	last_snapshot = snap
	tick = snap.tick
	hist[tick] = {"cap": world.capture(), "gs": gs.to_bytes(false)}
	while tick < target_tick:
		var rec := MpGame.idle_input()
		rec["tick"] = tick
		input_log[tick] = rec
		_sim_tick(tick)
		tick += 1


## Records one sampled input for the next predicted tick and predicts it.
func sample_and_predict(sampled: Dictionary) -> void:
	var rec := MpGame.make_input(sampled["move"], sampled["jump"], sampled["fire"], seq, tick)
	seq += 1
	input_log[tick] = rec
	if keep_full_log:
		full_log[tick] = rec
	pending.append(rec)
	if simulate_enabled:
		_sim_tick(tick)
	tick += 1
	input_log.erase(tick - hist_keep - 8)


func _sim_tick(t: int) -> void:
	var inputs := {}
	inputs[player] = input_log.get(t, MpGame.hold_input(gs, player))
	inputs[remote] = MpGame.hold_input(gs, remote)       # predicted remote input = last known
	MpGame.simulate_tick(world, gs, inputs)
	if (t + 1) % hist_stride == 0:
		hist[t + 1] = {"cap": world.capture(), "gs": gs.to_bytes(false)}
		hist.erase(t + 1 - hist_stride * ceili(float(hist_keep) / hist_stride))


## Newest `redundancy` unacknowledged inputs (empty if nothing is pending).
func make_packet() -> Dictionary:
	if pending.is_empty():
		return {}
	var start := maxi(0, pending.size() - redundancy)
	var recs := pending.slice(start)
	packets_sent += 1
	inputs_sent_total += recs.size()
	return {"p": player, "inputs": recs}


static func packet_bytes(pkt: Dictionary) -> int:
	# 4-byte header + per input: seq u32, tick u32, move 2 x i8, flags u8 = 11 bytes
	return 4 + 11 * (pkt["inputs"] as Array).size()


## Handles one snapshot (the newest delivered this frame). Returns true if the
## prediction was rewound and re-simulated.
func on_snapshot(snap: MpSnapshot, force := false) -> bool:
	snapshots_received += 1
	if snap.tick <= last_snap_tick and not force:
		snapshots_stale += 1
		return false
	last_snap_tick = maxi(last_snap_tick, snap.tick)
	last_snapshot = snap
	snapshots_applied += 1
	var ack := snap.gs.ack[player]
	pending = pending.filter(func(r: Dictionary) -> bool: return int(r["seq"]) > ack)
	# (2) the confirmed view: the snapshot restored into its own world
	var ok := confirm.restore_state(snap.blob)
	assert(ok)
	confirm.tick = snap.tick
	confirm_gs = snap.gs.duplicate()
	restore_usec.push(confirm.last_restore_usec)
	if not simulate_enabled:
		return false
	var h: Dictionary = hist.get(snap.tick, {})
	var mismatch := true
	if not h.is_empty():
		var auth_cap := confirm.capture()
		last_compare = StateCompare.compare_captures(h["cap"], auth_cap, 0.0)
		err_players = MpGame.max_pos_error(h["cap"], auth_cap, MpGame.player_ordinals())
		err_crates = MpGame.max_pos_error(h["cap"], auth_cap, MpGame.crate_ordinals())
		err_players_max = maxf(err_players_max, err_players)
		err_crates_max = maxf(err_crates_max, err_crates)
		mismatch = last_compare["result"] != StateCompare.Result.EXACT or h["gs"] != snap.gs.to_bytes(false)
	if not mismatch:
		matched += 1
	if not reconcile_enabled or not (mismatch or always_resim):
		return false
	reconcile(snap)
	return true


## Steps (2)-(5): rewind the prediction world to the snapshot and replay.
func reconcile(snap: MpSnapshot) -> void:
	var pre := {}
	for i in MpGame.dynamic_ordinals():
		pre[i] = world.get_pos(i)
	var predicted_tick := tick
	var t0 := Time.get_ticks_usec()
	var ok := world.restore_state(snap.blob)       # (2) authoritative physics state
	assert(ok)
	predict_restore_usec.push(world.last_restore_usec)
	world.tick = snap.tick
	gs = snap.gs.duplicate()                       #     authoritative game state
	for t in range(snap.tick, predicted_tick):     # (3) re-execute the unacknowledged inputs
		_sim_tick(t)
	var spent := Time.get_ticks_usec() - t0
	resim_usec.push(spent)
	resim_last = predicted_tick - snap.tick        # (4) back at the predicted present
	resim_total += resim_last
	reconciliations += 1
	var biggest := 0.0
	for i in pre:
		var k: int = int(i) - MpGame.IDX_PROJ0
		if k >= 0:
			continue      # pooled projectiles are short-lived and fast: never smoothed or marked
		var d: Vector3 = (pre[i] as Vector3) - world.get_pos(i)
		var m := d.length()
		if m > 0.0:
			var off: Vector3 = offsets.get(i, Vector3.ZERO) + d
			offsets[i] = off if off.length() < 4.0 else Vector3.ZERO     # (5) render-only offset
		if m > 0.004:
			correction_events.append({"from": pre[i], "to": world.get_pos(i), "age": 0.0})
		biggest = maxf(biggest, m)
	correction_last = biggest


## Exponential decay of the render offsets. Never touches physics.
func decay_offsets(dt: float, tau: float) -> void:
	var k := exp(-dt / maxf(tau, 0.001))
	for i in offsets.keys():
		var o: Vector3 = offsets[i] * k
		if o.length() < 0.0005:
			offsets.erase(i)
		else:
			offsets[i] = o
	for e in correction_events:
		e["age"] += dt
	correction_events = correction_events.filter(func(e: Dictionary) -> bool: return e["age"] < 0.9)


func offset_magnitude() -> float:
	var m := 0.0
	for i in offsets:
		m = maxf(m, (offsets[i] as Vector3).length())
	return m


func dispose() -> void:
	if world:
		world.free_world()
	if confirm:
		confirm.free_world()
