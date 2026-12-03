## FightMatch: one local match: the rolled-back session, the delayed link to
## the remote player, the effect ledger and an "oracle" world that receives the
## remote inputs with no delay (the reference run). main.gd and the tests drive
## exactly this class, so what you see is what is tested.
class_name FightMatch
extends RefCounted

var opts: Dictionary
var session: RollbackSession
var link: FightRemoteLink
var ledger := EffectLedger.new()
var oracle: FightWorld
var oracle_st: FightState
var p2_true_hist: Dictionary = {}      ## tick -> true P2 buttons (for the UI)
var last_changes: Array[Dictionary] = []


func _init(p_opts: Dictionary = {}, delay_frames: int = 6, jitter_ms: float = 8.0, link_seed: int = 1) -> void:
	opts = p_opts
	session = RollbackSession.new(opts)
	link = FightRemoteLink.new(link_seed, delay_frames, jitter_ms)
	oracle = FightSim.build_world("oracle", opts)
	oracle_st = FightState.new(int(opts.get("seed", 1)))


func free_worlds() -> void:
	session.free_world()
	oracle.free_world()


## One tick: P1 is local, `p2_true` is what the remote player really pressed.
## The session only learns it after the link delivers it.
func step(p1: int, p2_true: int) -> Array[Dictionary]:
	var t := session.st.tick
	p2_true_hist[t] = p2_true
	link.send(t, p2_true)
	FightSim.simulate_tick(oracle, oracle_st, [p1, p2_true])
	session.receive(link.poll(t))
	session.simulate_next(p1)
	last_changes = ledger.sync(session.st.events, session.conf_through)
	if t % 128 == 0:
		for k in p2_true_hist.keys():
			if k < t - RollbackSession.KEEP:
				p2_true_hist.erase(k)
	return last_changes


## Delivers every remote input still in flight and lets the session roll back
## and catch up. Afterwards the session state must equal the oracle exactly.
func flush_remote() -> Array[Dictionary]:
	session.receive(link.flush_all())
	last_changes = ledger.sync(session.st.events, session.conf_through)
	return last_changes


## Distance between the live P2 and the oracle P2 (prediction error in metres).
func p2_error() -> float:
	return session.fw.world.get_pos(FightSim.B_P2).distance_to(oracle.world.get_pos(FightSim.B_P2))


func p1_error() -> float:
	return session.fw.world.get_pos(FightSim.B_P1).distance_to(oracle.world.get_pos(FightSim.B_P1))
