## FightState: the gameplay half of a snapshot (the physics half is the
## engine blob from space_save_state). Everything that simulate_tick reads or
## writes outside the physics space lives here, so duplicate() + a physics blob
## is a complete restore point: health, attack state machines, stun timers,
## facing, previous-button edges, the RNG state, the round timer and the list
## of hit events.
class_name FightState
extends RefCounted

var tick: int = 0
var health: Array[int] = [FightSim.MAX_HEALTH, FightSim.MAX_HEALTH]
var mode: Array[int] = [FightSim.MODE_FREE, FightSim.MODE_FREE]
var move: Array[String] = ["", ""]
var frame: Array[int] = [0, 0]          ## ticks since the current attack began
var stun: Array[int] = [0, 0]           ## ticks of hit/block stun remaining
var facing: Array[int] = [1, -1]
var grounded: Array[bool] = [true, true]
var blocking: Array[bool] = [false, false]
var prev_buttons: Array[int] = [0, 0]   ## for press-edge detection
var landed_hit: Array[bool] = [false, false]
var landed_crate: Array[bool] = [false, false]
var rng_state: int = 1
var timer: int = FightSim.ROUND_TICKS
var over: bool = false
var winner: int = -1                    ## -1 none, 0 P1, 1 P2, 2 draw
## Hit events. Entries are never mutated after creation, so a shallow copy is a
## correct snapshot.
var events: Array[Dictionary] = []


func _init(seed_value: int = 1) -> void:
	rng_state = seed_value * 2654435761 + 12345


func duplicate() -> FightState:
	var s := FightState.new()
	s.tick = tick
	s.health = health.duplicate()
	s.mode = mode.duplicate()
	s.move = move.duplicate()
	s.frame = frame.duplicate()
	s.stun = stun.duplicate()
	s.facing = facing.duplicate()
	s.grounded = grounded.duplicate()
	s.blocking = blocking.duplicate()
	s.prev_buttons = prev_buttons.duplicate()
	s.landed_hit = landed_hit.duplicate()
	s.landed_crate = landed_crate.duplicate()
	s.rng_state = rng_state
	s.timer = timer
	s.over = over
	s.winner = winner
	s.events = events.duplicate()
	return s


## Plain-data view used for exact equality checks in tests.
func to_dict() -> Dictionary:
	return {
		"tick": tick, "health": health.duplicate(), "mode": mode.duplicate(), "move": move.duplicate(),
		"frame": frame.duplicate(), "stun": stun.duplicate(), "facing": facing.duplicate(),
		"grounded": grounded.duplicate(), "blocking": blocking.duplicate(),
		"prev_buttons": prev_buttons.duplicate(), "landed_hit": landed_hit.duplicate(),
		"landed_crate": landed_crate.duplicate(), "rng_state": rng_state, "timer": timer,
		"over": over, "winner": winner, "events": events.duplicate(true),
	}


func event_ids() -> Array[String]:
	var out: Array[String] = []
	for e in events:
		out.append(e["id"])
	return out
