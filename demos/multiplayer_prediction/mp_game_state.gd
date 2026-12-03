## MpGameState: everything the gameplay rules need that is not in the physics
## blob: input acknowledgement, facing, fire cooldowns, scores and the state of
## the projectile pool. It is part of every snapshot and of every client
## prediction. Restoring a physics blob without restoring this is a bug.
class_name MpGameState
extends RefCounted

var ack := PackedInt32Array([-1, -1])            ## last input seq applied per player
var last_move: Array[Vector2] = [Vector2.ZERO, Vector2.ZERO]   ## last applied move (used to "hold" input)
var facing: Array[Vector2] = [Vector2(1, 0), Vector2(-1, 0)]
var cooldown := PackedInt32Array([0, 0])          ## ticks until the next shot is allowed
var shots := PackedInt32Array([0, 0])
var scores := PackedInt32Array([0, 0])
var proj_active := PackedByteArray()              ## pooled projectile in play?
var proj_ttl := PackedInt32Array()
var proj_owner := PackedInt32Array()
var scored := PackedInt32Array()                  ## per pushable object: tick it entered the goal, or -1


func _init() -> void:
	proj_active.resize(MpGame.POOL)
	proj_ttl.resize(MpGame.POOL)
	proj_owner.resize(MpGame.POOL)
	scored.resize(MpGame.PUSHABLES)
	scored.fill(-1)


func duplicate() -> MpGameState:
	var g := MpGameState.new()
	g.ack = ack.duplicate()
	g.last_move = last_move.duplicate()
	g.facing = facing.duplicate()
	g.cooldown = cooldown.duplicate()
	g.shots = shots.duplicate()
	g.scores = scores.duplicate()
	g.proj_active = proj_active.duplicate()
	g.proj_ttl = proj_ttl.duplicate()
	g.proj_owner = proj_owner.duplicate()
	g.scored = scored.duplicate()
	return g


func to_dict(include_ack: bool = true) -> Dictionary:
	var d := {
		"last_move": last_move, "facing": facing, "cooldown": cooldown, "shots": shots,
		"scores": scores, "proj_active": proj_active, "proj_ttl": proj_ttl,
		"proj_owner": proj_owner, "scored": scored,
	}
	if include_ack:
		d["ack"] = ack
	return d


static func from_dict(d: Dictionary) -> MpGameState:
	var g := MpGameState.new()
	g.last_move.assign(d["last_move"])
	g.facing.assign(d["facing"])
	g.cooldown = d["cooldown"]
	g.shots = d["shots"]
	g.scores = d["scores"]
	g.proj_active = d["proj_active"]
	g.proj_ttl = d["proj_ttl"]
	g.proj_owner = d["proj_owner"]
	g.scored = d["scored"]
	g.ack = d["ack"]
	return g


## Serialised form (used for size accounting and bit-exact comparison).
func to_bytes(include_ack: bool = true) -> PackedByteArray:
	return var_to_bytes(to_dict(include_ack))


func projectiles_in_play() -> int:
	var n := 0
	for a in proj_active:
		n += a
	return n
