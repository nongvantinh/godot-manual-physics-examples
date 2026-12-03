## MpServer: the authoritative simulation.
##
## Owns the one true world. Inputs arrive in packets (possibly late, duplicated,
## reordered or missing), are buffered by the tick they target, and are applied
## when the server reaches that tick. A missing input is replaced by "hold the
## previous move". An input that arrives after its tick has been simulated is
## counted as late and discarded: the server never rewinds.
##
## The server never reads a client's world and no client ever touches this one.
class_name MpServer
extends RefCounted

var world: SimWorld
var gs: MpGameState
var buffer: Array = [{}, {}]       ## per player: tick -> input record
var seen: Array = [{}, {}]         ## per player: seq -> true (dedupe)
var hist: Dictionary = {}          ## tick -> capture of the server world after that tick
var hist_keep := 320

# input accounting, per player
var received_unique := PackedInt32Array([0, 0])
var duplicates := PackedInt32Array([0, 0])
var late := PackedInt32Array([0, 0])
var applied_on_time := PackedInt32Array([0, 0])
var held := PackedInt32Array([0, 0])          ## ticks simulated with a held (substituted) input
var max_seq_received := PackedInt32Array([-1, -1])
var received_seqs: Array = [{}, {}]           ## every seq ever received (tests: "no input lost")

## When set, records the input actually used per tick (for tests/reference runs).
var keep_applied_log := false
var applied_log: Dictionary = {}              ## tick -> {0: rec, 1: rec}

var last_step_usec := 0
var last_applied: Array = [{}, {}]


func _init(p_world: SimWorld = null) -> void:
	world = p_world if p_world != null else MpGame.make_world("server")
	gs = MpGameState.new()
	hist[world.tick] = world.capture()


func receive(pkt: Dictionary) -> void:
	var p: int = pkt["p"]
	for rec: Dictionary in pkt["inputs"]:
		var seq: int = rec["seq"]
		if seen[p].has(seq):
			duplicates[p] += 1
			continue
		seen[p][seq] = true
		received_seqs[p][seq] = true
		received_unique[p] += 1
		max_seq_received[p] = maxi(max_seq_received[p], seq)
		if int(rec["tick"]) < world.tick:
			late[p] += 1          # its tick is already simulated: cannot be applied
			continue
		buffer[p][int(rec["tick"])] = rec
	# keep the dedupe set bounded
	if seen[p].size() > 600:
		var lo: int = max_seq_received[p] - 400
		for s in seen[p].keys():
			if s < lo:
				seen[p].erase(s)


## Simulates exactly one server tick.
func step() -> void:
	var t := world.tick
	var inputs := {}
	for p in MpGame.N_PLAYERS:
		var rec: Dictionary = buffer[p].get(t, {})
		if rec.is_empty():
			rec = MpGame.hold_input(gs, p)
			held[p] += 1
		else:
			applied_on_time[p] += 1
		inputs[p] = rec
		buffer[p].erase(t)
	for p in MpGame.N_PLAYERS:
		for k in buffer[p].keys():
			if k < t:
				buffer[p].erase(k)
	if keep_applied_log:
		applied_log[t] = inputs
	var t0 := Time.get_ticks_usec()
	MpGame.simulate_tick(world, gs, inputs)
	last_step_usec = Time.get_ticks_usec() - t0
	hist[world.tick] = world.capture()
	hist.erase(world.tick - hist_keep)


func make_snapshot() -> MpSnapshot:
	return MpSnapshot.take(world, gs)


## Server-only event the clients cannot predict (used by the demo's "shove" button).
func shove_crate(j: int, impulse: Vector3) -> void:
	var idx := MpGame.IDX_CRATE0 + (j % MpGame.PUSHABLES)
	world.wake(idx)
	world.apply_impulse(idx, impulse)


func dispose() -> void:
	if world:
		world.free_world()
