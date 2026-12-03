## Tests for the rollback fighting game.
##
## What they pin down:
##  * the single simulate_tick is deterministic and the fight is non-trivial
##  * rollback + re-simulation equals a reference that had correct inputs from tick 0 (bit exact)
##  * effects spawn once per event id; confirmed events never vanish
##  * scripted late inputs flip hit->miss and miss->hit
##  * every rollback depth 0..15 converges exactly
##  * ring-buffer restores never touch other worlds
extends TestCase

const P1_SEED := 7
const P2_SEED := 11


const OPTS := {"p1x": -1.5, "p2x": 1.5}


func _p1(t: int) -> int:
	return FightBot.input(P1_SEED, t, FightSim.IN_RIGHT)


func _p2(t: int) -> int:
	return FightBot.input(P2_SEED, t, FightSim.IN_LEFT)


## Runs a live match with delayed remote inputs for `ticks` ticks, then delivers
## everything still in flight. Returns the match plus per-id effect spawn counts.
func _run_match(ticks: int, delay: int, jitter: float, link_seed: int, opts: Dictionary = OPTS) -> Dictionary:
	var m := FightMatch.new(opts, delay, jitter, link_seed)
	var spawns := {}
	for t in ticks:
		for c in m.step(_p1(t), _p2(t)):
			if c["type"] == "spawn":
				spawns[c["id"]] = int(spawns.get(c["id"], 0)) + 1
	for c in m.flush_remote():
		if c["type"] == "spawn":
			spawns[c["id"]] = int(spawns.get(c["id"], 0)) + 1
	return {"match": m, "spawns": spawns}


## Independent reference: a fresh world fed the correct inputs from tick 0.
func _reference(ticks: int, opts: Dictionary = OPTS) -> Dictionary:
	var fw := FightSim.build_world("reference", opts)
	var st := FightState.new(int(opts.get("seed", 1)))
	for t in ticks:
		FightSim.simulate_tick(fw, st, [_p1(t), _p2(t)])
	return {"fw": fw, "st": st}


func _positions_exact(a: SimWorld, b: SimWorld) -> bool:
	return StateCompare.compare_worlds(a, b, 0.0)["result"] == StateCompare.Result.EXACT


func test_fight_is_deterministic_and_non_trivial() -> void:
	var a := _reference(900)
	var b := _reference(900)
	check(a["st"].to_dict() == b["st"].to_dict(), "two reference runs produce identical game state")
	check_eq(a["fw"].world.state_hash(), b["fw"].world.state_hash(), "two reference runs produce identical physics")
	var st: FightState = a["st"]
	check_gt(st.events.size(), 2.0, "the bots land several hits (fight is non-trivial)")
	check(st.health[0] < FightSim.MAX_HEALTH or st.health[1] < FightSim.MAX_HEALTH, "health went down")
	var blocked := 0
	for e in st.events:
		if e["blocked"]:
			blocked += 1
	metric("reference_events_900_ticks", st.events.size())
	metric("reference_blocked_900_ticks", blocked)
	metric("reference_health", st.health)
	(a["fw"] as FightWorld).free_world()
	(b["fw"] as FightWorld).free_world()


func test_side_view_constraints_hold() -> void:
	var r := _reference(600)
	var w: SimWorld = (r["fw"] as FightWorld).world
	for i in [FightSim.B_P1, FightSim.B_P2, FightSim.B_CRATE]:
		var xf := w.get_xform(i)
		check_eq(xf.origin.z, 0.0, "body %d stays on the z=0 plane" % i)
		var ang := w.get_ang_vel(i)
		check_eq(ang.x, 0.0, "body %d has no angular x" % i)
		check_eq(ang.y, 0.0, "body %d has no angular y" % i)
		if i != FightSim.B_CRATE:
			check_eq(ang.z, 0.0, "fighter %d has no angular z" % i)
			check_lt(absf(xf.basis.get_euler().z), 1e-6, "fighter %d is upright" % i)
	(r["fw"] as FightWorld).free_world()


func test_ground_check_and_jump_use_world_queries() -> void:
	var fw := FightSim.build_world("jump")
	var st := FightState.new(1)
	for t in 20:
		FightSim.simulate_tick(fw, st, [0, 0])
	check(st.grounded[0], "fighter standing on the floor is grounded (ray query)")
	var y0 := fw.world.get_pos(FightSim.B_P1).y
	var apex := y0
	var left_ground := false
	FightSim.simulate_tick(fw, st, [FightSim.IN_JUMP, 0])
	for t in 80:
		FightSim.simulate_tick(fw, st, [0, 0])
		apex = maxf(apex, fw.world.get_pos(FightSim.B_P1).y)
		if not st.grounded[0]:
			left_ground = true
	check(left_ground, "jump leaves the ground")
	check_gt(apex - y0, 2.0, "jump apex is above 2 m")
	check(st.grounded[0], "fighter lands again")
	fw.free_world()


func test_hit_queries_are_per_world() -> void:
	# Same attack, same tick, two worlds that differ only in P2's distance: one
	# connects, the other whiffs. The query runs against each world's own space.
	var near := FightSim.build_world("near", {"p1x": -1.0, "p2x": 0.8})
	var far := FightSim.build_world("far", {"p1x": -1.0, "p2x": 1.2})
	var sn := FightState.new(1)
	var sf := FightState.new(1)
	for t in 40:
		var inp := [FightSim.IN_LIGHT if t == 5 else 0, 0]
		FightSim.simulate_tick(near, sn, inp)
		FightSim.simulate_tick(far, sf, inp)
	check_eq(sn.events.size(), 1, "near world: the light attack connects")
	check_eq(sf.events.size(), 0, "far world: the same attack whiffs")
	check_eq(sn.health[1], FightSim.MAX_HEALTH - int(sn.events[0]["damage"]), "damage applied exactly once")
	check_eq(sf.health[1], FightSim.MAX_HEALTH, "far world untouched")
	near.free_world()
	far.free_world()


func test_knockback_impulse_moves_victim_and_prop() -> void:
	var fw := FightSim.build_world("knock", {"p1x": -0.5, "p2x": 1.2, "cratex": 2.4})
	var st := FightState.new(1)
	var x0 := fw.world.get_pos(FightSim.B_P2).x
	var c0 := fw.world.get_pos(FightSim.B_CRATE).x
	for t in 80:
		FightSim.simulate_tick(fw, st, [FightSim.IN_HEAVY if t == 3 else 0, 0])
	check_eq(st.events.size(), 1, "heavy attack connects once")
	check_gt(fw.world.get_pos(FightSim.B_P2).x - x0, 1.0, "victim was knocked back by the impulse")
	check_gt(fw.world.get_pos(FightSim.B_CRATE).x - c0, 0.2, "the crate was pushed by the knocked-back fighter")
	fw.free_world()


func test_block_reduces_damage_and_gives_blockstun() -> void:
	var fw := FightSim.build_world("block", {"p1x": -1.0, "p2x": 0.8})
	var st := FightState.new(1)
	for t in 30:
		FightSim.simulate_tick(fw, st, [FightSim.IN_LIGHT if t == 5 else 0, FightSim.IN_BLOCK])
	check_eq(st.events.size(), 1, "one event")
	check(st.events[0]["blocked"], "event is a block")
	check_eq(st.health[1], FightSim.MAX_HEALTH - int(FightSim.MOVES["light"]["chip"]), "blocked hit deals chip damage only")
	fw.free_world()


func test_rollback_final_state_equals_reference() -> void:
	var ticks := 900
	var r := _run_match(ticks, 8, 25.0, 5)
	var m: FightMatch = r["match"]
	var ref := _reference(ticks)
	var rfw: FightWorld = ref["fw"]
	var rst: FightState = ref["st"]
	check_gt(m.session.rollback_count, 5.0, "delayed inputs caused several rollbacks")
	check_eq(m.session.st.tick, ticks, "session reached the final tick")
	check(_positions_exact(m.session.fw.world, rfw.world), "all body positions/velocities bit-exact vs reference")
	check_eq(m.session.fw.world.state_hash(), rfw.world.state_hash(), "physics hash equals reference")
	check_eq(m.session.st.health, rst.health, "health equals reference")
	check_eq(m.session.st.event_ids(), rst.event_ids(), "event ids equal reference")
	check(m.session.st.to_dict() == rst.to_dict(), "full game state (timers, RNG, stun, events) equals reference")
	check(m.session.st.to_dict() == m.oracle_st.to_dict(), "equals the live oracle too")
	check_eq(m.ledger.confirmed_removed, 0, "no confirmed event ever vanished")
	metric("rollbacks_900_ticks_delay8_jitter25", m.session.rollback_count)
	metric("max_depth_frames", m.session.max_depth)
	metric("resim_ticks_total", m.session.total_resim_ticks)
	metric("rollback_cost_usec_avg", int(m.session.resim_usec.mean()))
	metric("rollback_cost_usec_p95", int(m.session.resim_usec.percentile(95)))
	metric("rollback_cost_usec_max", int(m.session.resim_usec.max_value()))
	metric("snapshot_save_usec_avg", int(m.session.save_usec.mean()))
	metric("snapshot_blob_bytes", m.session.fw.world.last_blob_size)
	metric("forward_tick_usec_avg", int(m.session.tick_usec.mean()))
	m.free_worlds()
	rfw.free_world()


func test_no_duplicate_damage_events_or_effects() -> void:
	var ticks := 1800
	var r := _run_match(ticks, 10, 40.0, 9)
	var m: FightMatch = r["match"]
	var spawns: Dictionary = r["spawns"]
	var ref := _reference(ticks)
	var rst: FightState = ref["st"]
	check_gt(m.session.rollback_count, 20.0, "many rollbacks happened")
	for id in spawns:
		check_eq(spawns[id], 1, "effect for %s spawned exactly once" % id)
	var ids := m.session.st.event_ids()
	var uniq := {}
	for id in ids:
		check(not uniq.has(id), "event id %s appears once in the event list" % id)
		uniq[id] = true
	check_eq(ids, rst.event_ids(), "final events equal the reference events")
	var dmg := [0, 0]
	for e in m.session.st.events:
		dmg[1 if e["victim"] == "p2" else 0] += int(e["damage"])
	check_eq(maxi(0, FightSim.MAX_HEALTH - dmg[0]), m.session.st.health[0], "P1 health = 100 - sum of its event damage")
	check_eq(maxi(0, FightSim.MAX_HEALTH - dmg[1]), m.session.st.health[1], "P2 health = 100 - sum of its event damage")
	for id in ids:
		check_eq(m.ledger.status_of(id), EffectLedger.Status.CONFIRMED, "%s is confirmed at the end" % id)
	check_eq(m.ledger.confirmed_removed, 0, "no confirmed event vanished")
	var rolled := 0
	for id in m.ledger.order:
		if m.ledger.records[id]["rolled_back_times"] > 0:
			rolled += 1
	check_gt(rolled, 0.0, "at least one speculative event was rolled back (and still spawned its effect only once)")
	metric("rollbacks_1800_ticks_delay10_jitter40", m.session.rollback_count)
	metric("effect_spawns_total", m.ledger.spawn_total)
	metric("unique_event_ids_ever_spawned", spawns.size())
	metric("events_rolled_back_at_least_once", rolled)
	metric("final_events", ids.size())
	check_eq(m.ledger.spawn_total, spawns.size(), "spawn count equals number of distinct ids")
	m.free_worlds()
	(ref["fw"] as FightWorld).free_world()


## Drives one scripted case; returns the match and the log of ledger changes.
func _run_case(c: Dictionary) -> Dictionary:
	var m := FightMatch.new(c["opts"], c["delay"], 0.0, 3)
	var log: Array = []
	var spec_seen_tick := -1
	var hit_id := "hit:%d:p1:light" % c["hit_tick"]
	for t in c["ticks"]:
		for ch in m.step(FightScenarios.input_at(c["p1"], t), FightScenarios.input_at(c["p2"], t)):
			log.append({"at": t, "type": ch["type"], "id": ch["id"], "status": ch["status"]})
		if spec_seen_tick < 0 and m.session.st.event_ids().has(hit_id):
			spec_seen_tick = t
	m.flush_remote()
	return {"match": m, "log": log, "spec_seen_tick": spec_seen_tick, "hit_id": hit_id}


func _check_case_matches_reference(c: Dictionary, m: FightMatch, label: String) -> void:
	var fw := FightSim.build_world("case_ref", c["opts"])
	var st := FightState.new(1)
	for t in c["ticks"]:
		FightSim.simulate_tick(fw, st, [FightScenarios.input_at(c["p1"], t), FightScenarios.input_at(c["p2"], t)])
	check(_positions_exact(m.session.fw.world, fw.world), label + ": final physics bit-exact vs reference")
	check(m.session.st.to_dict() == st.to_dict(), label + ": final game state equals reference")
	fw.free_world()


func test_scripted_hit_becomes_miss() -> void:
	var c := FightScenarios.hit_to_miss()
	var r := _run_case(c)
	var m: FightMatch = r["match"]
	var id: String = r["hit_id"]
	check_eq(r["spec_seen_tick"], c["hit_tick"], "the hit first appears (speculatively) at its own tick")
	var spawn_log: Array = r["log"].filter(func(x): return x["id"] == id and x["type"] == "spawn")
	check_eq(spawn_log.size(), 1, "one effect spawn for the speculative hit")
	if spawn_log.size() == 1:
		check_eq(spawn_log[0]["status"], EffectLedger.Status.SPECULATIVE, "it was spawned as SPECULATIVE")
	var rb: Array = r["log"].filter(func(x): return x["id"] == id and x["type"] == "rollback")
	check_eq(rb.size(), 1, "the hit was rolled back exactly once")
	check_eq(m.ledger.status_of(id), EffectLedger.Status.ROLLED_BACK, "ledger marks it ROLLED BACK")
	check_eq(m.session.st.events.size(), 0, "confirmed event list is empty: the attack missed")
	check_eq(m.session.st.health[1], FightSim.MAX_HEALTH, "no damage survives the rollback")
	check_eq(m.session.rollback_count, 1, "exactly one rollback")
	check_eq(m.session.max_depth, FightScenarios.DELAY, "rollback depth equals the input delay")
	_check_case_matches_reference(c, m, "hit->miss")
	metric("hit_to_miss_depth", m.session.max_depth)
	metric("hit_to_miss_rollback_usec", int(m.session.resim_usec.last))
	m.free_worlds()


func test_scripted_miss_becomes_hit() -> void:
	var c := FightScenarios.miss_to_hit()
	var r := _run_case(c)
	var m: FightMatch = r["match"]
	var id: String = r["hit_id"]
	check_eq(r["spec_seen_tick"], c["p2_change_tick"] + FightScenarios.DELAY, "the hit appears only when the late input arrives")
	var spawn_log: Array = r["log"].filter(func(x): return x["id"] == id and x["type"] == "spawn")
	check_eq(spawn_log.size(), 1, "one effect spawn for the corrected hit")
	check_eq(m.session.st.event_ids(), [id], "confirmed event list has exactly the corrected hit")
	check_eq(m.ledger.status_of(id), EffectLedger.Status.CONFIRMED, "ledger marks it CONFIRMED")
	check_lt(m.session.st.health[1], FightSim.MAX_HEALTH * 1.0, "damage applied")
	check_eq(m.session.st.health[1], FightSim.MAX_HEALTH - int(m.session.st.events[0]["damage"]), "damage applied once")
	check_eq(m.session.rollback_count, 1, "exactly one rollback")
	_check_case_matches_reference(c, m, "miss->hit")
	m.free_worlds()


func test_scripted_hit_becomes_block() -> void:
	var c := FightScenarios.hit_to_block()
	var r := _run_case(c)
	var m: FightMatch = r["match"]
	var id: String = r["hit_id"]
	check_eq(m.session.st.event_ids(), [id], "same event id before and after")
	check(m.session.st.events[0]["blocked"], "final outcome is a block")
	check_eq(m.session.st.health[1], FightSim.MAX_HEALTH - int(FightSim.MOVES["light"]["chip"]), "only chip damage remains")
	var amends: Array = r["log"].filter(func(x): return x["type"] == "amend")
	check_gt(amends.size(), 0.0, "the ledger saw the outcome amended")
	var spawns: Array = r["log"].filter(func(x): return x["type"] == "spawn")
	check_eq(spawns.size(), 1, "still a single effect spawn")
	_check_case_matches_reference(c, m, "hit->block")
	m.free_worlds()


func test_rollback_depth_0_to_15_converges_exactly() -> void:
	var ticks := 360
	var ref := _reference(ticks)
	var rfw: FightWorld = ref["fw"]
	var rst: FightState = ref["st"]
	var costs := {}
	var rollbacks := {}
	for d in range(0, 16):
		var r := _run_match(ticks, d, 0.0, 100 + d)
		var m: FightMatch = r["match"]
		check(_positions_exact(m.session.fw.world, rfw.world), "depth %d: physics bit-exact" % d)
		check(m.session.st.to_dict() == rst.to_dict(), "depth %d: game state equals reference" % d)
		check_lt(float(m.session.max_depth), float(d) + 0.5, "depth %d: max depth never exceeds the delay" % d)
		if d == 0:
			check_eq(m.session.rollback_count, 0, "delay 0 never rolls back")
		else:
			check_eq(m.session.max_depth, d, "delay %d: observed max depth is %d" % [d, d])
			check_gt(m.session.rollback_count, 0.0, "delay %d: rollbacks occurred" % d)
		costs[d] = int(m.session.resim_usec.mean())
		rollbacks[d] = m.session.rollback_count
		m.free_worlds()
	metric("rollback_count_by_delay", rollbacks)
	metric("rollback_cost_usec_avg_by_delay", costs)
	rfw.free_world()


func test_ring_restore_does_not_leak_or_mutate_other_worlds() -> void:
	# Bystander worlds built by the same recipe and stepped independently.
	var by_a := FightSim.build_world("bystander_a", {"p1x": -3.0})
	var by_b := FightSim.build_world("bystander_b")
	var sa := FightState.new(2)
	var sb := FightState.new(3)
	for t in 60:
		FightSim.simulate_tick(by_a, sa, [_p1(t), _p2(t)])
		FightSim.simulate_tick(by_b, sb, [_p2(t), _p1(t)])
	var hash_a := by_a.world.state_hash()
	var blob_a := by_a.world.save_state()
	var hash_b := by_b.world.state_hash()
	var blob_b := by_b.world.save_state()
	var tick_a := by_a.world.tick
	var before := SimWorld.lifecycle_counts()
	var r := _run_match(600, 9, 30.0, 4)
	var m: FightMatch = r["match"]
	check_gt(m.session.rollback_count, 5.0, "rollbacks occurred while bystanders existed")
	check_eq(by_a.world.state_hash(), hash_a, "bystander A physics unchanged by another world's rollbacks")
	check_eq(by_b.world.state_hash(), hash_b, "bystander B physics unchanged")
	check(by_a.world.save_state() == blob_a, "bystander A engine blob byte-identical")
	check(by_b.world.save_state() == blob_b, "bystander B engine blob byte-identical")
	check_eq(by_a.world.tick, tick_a, "bystander A tick counter unchanged")
	# Restoring a ring entry into a third world (same recipe) is exact and again leaves everyone else alone.
	var snap: Dictionary = m.session.ring[(m.session.st.tick - 5) % RollbackSession.RING]
	var third := FightSim.build_world("third")
	check(third.world.restore_state(snap["blob"]), "ring blob restores into a structurally identical world")
	var probe := FightSim.build_world("probe")
	check(probe.world.restore_state(snap["blob"]), "and into another one")
	check_eq(third.world.state_hash(), probe.world.state_hash(), "both restored worlds are identical")
	var s3 := (snap["state"] as FightState).duplicate()
	var sp := (snap["state"] as FightState).duplicate()
	for t in range(snap["tick"], snap["tick"] + 30):
		var inp := [_p1(t), _p2(t)]
		FightSim.simulate_tick(third, s3, inp)
		FightSim.simulate_tick(probe, sp, inp)
	check_eq(third.world.state_hash(), probe.world.state_hash(), "restored worlds evolve identically")
	check(s3.to_dict() == sp.to_dict(), "restored game states evolve identically")
	check_eq(by_a.world.state_hash(), hash_a, "bystander A still unchanged after restoring into other worlds")
	var during := SimWorld.lifecycle_counts()
	check_eq(during["spaces"] - before["spaces"], 4, "exactly the match's 2 worlds + third + probe are live")
	third.free_world()
	probe.free_world()
	m.free_worlds()
	check_eq(SimWorld.lifecycle_counts()["spaces"], before["spaces"], "all match/probe worlds freed")
	by_a.free_world()
	by_b.free_world()


func test_oracle_prediction_error_is_visible_then_converges() -> void:
	var c := FightScenarios.miss_to_hit()
	var m := FightMatch.new(c["opts"], c["delay"], 0.0, 3)
	var max_err := 0.0
	for t in 40:
		m.step(FightScenarios.input_at(c["p1"], t), FightScenarios.input_at(c["p2"], t))
		max_err = maxf(max_err, m.p2_error())
	check_gt(max_err, 0.1, "while the late input is missing, the live P2 is measurably wrong vs the oracle")
	for t in range(40, 100):
		m.step(0, 0)
	m.flush_remote()
	check_eq(m.p2_error(), 0.0, "after confirmation the live P2 equals the oracle exactly")
	metric("max_prediction_error_m_scenario_B", snappedf(max_err, 0.001))
	m.free_worlds()


func test_scene_runs_showcase_scenario() -> void:
	var scene := await open_scene("res://demos/fighting_game_rollback/main.tscn", 5)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene exposes run_showcase_scenario")
	scene.call("run_showcase_scenario")
	await frames(120)
	# The physics loop is wall-clock driven; keep waiting (bounded) until the
	# scripted late input has actually arrived (tick 22 + delay 6 = tick 28).
	var info: Dictionary = scene.call("debug_info")
	var guard := 0
	while int(info.get("tick", 0)) < 60 and guard < 600:
		await frames(5)
		guard += 1
		info = scene.call("debug_info")
	check_gt(float(info.get("rollbacks", 0)), 0.0, "the scripted scenario caused a rollback in the live scene")
	check_eq(int(info.get("confirmed_removed", -1)), 0, "no confirmed effect removed in the scene")
	metric("scene_rollbacks_after_120_frames", info.get("rollbacks", 0))
	await close_scene(scene)
