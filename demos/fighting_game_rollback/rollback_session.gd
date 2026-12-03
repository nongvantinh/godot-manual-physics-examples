## RollbackSession: the application-level rollback layer (GGPO style).
##
## The engine supplies exact snapshot/restore of a space (space_save_state /
## space_restore_state), a world that is independent of every other world, and
## per-world shape queries. Everything below is ordinary game code:
##   * a per-tick ring buffer of {tick, physics blob, FightState copy}
##   * remote input prediction (= the latest confirmed remote input)
##   * detecting that a late input differs from what was predicted
##   * restore snapshot at that tick (physics blob and game state) and
##     re-run simulate_tick up to the present with corrected inputs
##
## Tick semantics: ring[t] holds the state at the START of tick t (before
## inputs[t] are applied). Input for tick t therefore needs ring[t] to roll back.
class_name RollbackSession
extends RefCounted

const RING := 256
const KEEP := 400            ## ticks of input history kept for the UI

var fw: FightWorld
var st: FightState
var ring: Array = []
var local_hist: Dictionary = {}     ## tick -> P1 buttons (always known)
var remote_conf: Dictionary = {}    ## tick -> confirmed P2 buttons
var remote_used: Dictionary = {}    ## tick -> P2 buttons the CURRENT simulation used
var resim_count: Dictionary = {}    ## tick -> how many times it was re-simulated
var last_conf_tick := -1            ## highest confirmed remote tick
var conf_through := -1              ## every remote input <= this tick is confirmed

var rollback_count := 0
var max_depth := 0
var total_resim_ticks := 0
var mispredicted_inputs := 0
var depth_histogram: Dictionary = {}
var rollbacks: Array[Dictionary] = []   ## most recent rollbacks (capped)
var last_rollback: Dictionary = {}
var serial := 0

var resim_usec := RollingStat.new(240)  ## cost of each whole rollback (restore + re-simulation)
var save_usec := RollingStat.new(240)   ## cost of each per-tick snapshot
var tick_usec := RollingStat.new(240)   ## cost of each forward tick (snapshot + simulate)
var restore_usec := RollingStat.new(240)


func _init(opts: Dictionary = {}) -> void:
	fw = FightSim.build_world("live", opts)
	st = FightState.new(int(opts.get("seed", 1)))
	ring.resize(RING)


func free_world() -> void:
	fw.free_world()


## Prediction rule: repeat the latest confirmed remote input at or before `t`
## (or the newest one we have, if `t` is ahead of everything confirmed).
func predict(t: int) -> int:
	var k := mini(t, last_conf_tick)
	var lo := maxi(0, k - 90)
	while k >= lo:
		if remote_conf.has(k):
			return remote_conf[k]
		k -= 1
	return 0


## Delivers remote inputs. If any of them disagrees with what was simulated for
## its tick, rolls back to the earliest such tick and re-simulates to the present.
## `arrivals`: [{tick, buttons}, ...]
func receive(arrivals: Array) -> void:
	var mismatch := -1
	for a in arrivals:
		var t: int = a["tick"]
		var b: int = a["buttons"]
		if remote_conf.has(t):
			continue                       # duplicate delivery
		remote_conf[t] = b
		last_conf_tick = maxi(last_conf_tick, t)
		if t < st.tick and remote_used.get(t, -1) != b:
			mispredicted_inputs += 1
			if mismatch < 0 or t < mismatch:
				mismatch = t
	while remote_conf.has(conf_through + 1):
		conf_through += 1
	if mismatch >= 0:
		_rollback(mismatch)


## Simulates the next tick with the local P1 input and the confirmed-or-predicted
## P2 input, saving the restore point first.
func simulate_next(local_buttons: int) -> void:
	local_hist[st.tick] = local_buttons
	var t0 := Time.get_ticks_usec()
	_sim_tick(st.tick)
	tick_usec.push(Time.get_ticks_usec() - t0)
	if st.tick % 128 == 0:
		_prune()


func advance(local_buttons: int, arrivals: Array) -> void:
	receive(arrivals)
	simulate_next(local_buttons)


func _sim_tick(t: int) -> void:
	var t0 := Time.get_ticks_usec()
	ring[t % RING] = {"tick": t, "blob": fw.world.save_state(), "state": st.duplicate()}
	save_usec.push(Time.get_ticks_usec() - t0)
	var p1: int = local_hist[t]
	var p2: int = remote_conf[t] if remote_conf.has(t) else predict(t)
	remote_used[t] = p2
	FightSim.simulate_tick(fw, st, [p1, p2])


func _rollback(m: int) -> void:
	var now := st.tick
	var depth := now - m
	var snap: Dictionary = ring[m % RING]
	if depth >= RING - 1 or snap.is_empty() or snap["tick"] != m:
		push_error("RollbackSession: tick %d is outside the ring buffer (now %d)" % [m, now])
		return
	var t0 := Time.get_ticks_usec()
	var w := fw.world
	var pre: Array[Vector3] = [w.get_pos(FightSim.B_P1), w.get_pos(FightSim.B_P2), w.get_pos(FightSim.B_CRATE)]
	var predicted: int = remote_used.get(m, 0)
	var actual: int = remote_conf[m]
	var t1 := Time.get_ticks_usec()
	var ok := w.restore_state(snap["blob"])
	restore_usec.push(Time.get_ticks_usec() - t1)
	if not ok:
		push_error("RollbackSession: space_restore_state failed for tick %d" % m)
		return
	st = (snap["state"] as FightState).duplicate()
	w.tick = m
	for t in range(m, now):
		resim_count[t] = resim_count.get(t, 0) + 1
		_sim_tick(t)
	var usec := Time.get_ticks_usec() - t0
	rollback_count += 1
	serial += 1
	max_depth = maxi(max_depth, depth)
	total_resim_ticks += depth
	depth_histogram[depth] = depth_histogram.get(depth, 0) + 1
	resim_usec.push(usec)
	last_rollback = {
		"serial": serial, "from": m, "at": now, "depth": depth, "usec": usec, "pre": pre,
		"predicted": predicted, "actual": actual,
	}
	rollbacks.append(last_rollback)
	if rollbacks.size() > 64:
		rollbacks.pop_front()


func _prune() -> void:
	var lo := st.tick - KEEP
	for d in [local_hist, remote_conf, remote_used, resim_count]:
		for k in d.keys():
			if k < lo:
				d.erase(k)


## Timeline info for the UI.
func tick_info(t: int) -> Dictionary:
	return {
		"confirmed": t <= conf_through,
		"resim": resim_count.get(t, 0),
		"predicted": remote_used.get(t, -1) != remote_conf.get(t, -2),
	}


## Health as of the newest tick whose inputs are all confirmed (what the
## authoritative result is, regardless of speculation after it).
func confirmed_health() -> Array[int]:
	var t := conf_through + 1
	if t >= st.tick:
		return st.health
	var e: Dictionary = ring[t % RING]
	if not e.is_empty() and e["tick"] == t:
		return (e["state"] as FightState).health
	return st.health


func is_p2_input_predicted() -> bool:
	return st.tick - 1 > conf_through


func lag_ticks() -> int:
	return st.tick - 1 - conf_through
