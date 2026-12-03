## TimeGameState: everything the time-manipulation demo keeps OUTSIDE the physics
## engine. A physics snapshot (space_save_state) does not contain any of it, so a
## timeline snapshot is the pair {physics blob, TimeGameState.duplicate()}.
##
## Contents: tick counter, score, collected-coin mask, countdown timer, cooldowns,
## RNG state, pool membership (which pooled bodies are "in play"), and the
## append-only spawn/destroy/pickup event records.
class_name TimeGameState
extends RefCounted

enum Ev { SPAWN, DESTROY, COIN, KICK, RESPAWN, SPAWN_FAIL }
const EV_NAMES := ["spawn", "destroy", "coin", "kick", "respawn", "spawn_fail"]

var tick: int = 0
var score: int = 0
var coins: int = 0              ## bitmask of collected coins
var time_left: int = 3600       ## countdown timer in ticks
var kick_cd: int = 0
var act_cd: int = 0             ## shared cooldown for spawn/destroy keys
var deaths: int = 0
var next_fall: int = 90         ## tick at which the next falling sphere is spawned
var facing: Vector2 = Vector2(1, 0)
var rng := RandomNumberGenerator.new()
var pool_active: PackedByteArray = PackedByteArray()   ## 1 = in play, 0 = parked
var pool_born: PackedInt32Array = PackedInt32Array()   ## tick at which the slot was brought into play
# Append-only event log (parallel arrays keep duplicate() cheap).
var ev_tick: PackedInt32Array = PackedInt32Array()
var ev_kind: PackedInt32Array = PackedInt32Array()
var ev_slot: PackedInt32Array = PackedInt32Array()
var ev_arg: PackedInt32Array = PackedInt32Array()


func _init(pool_size: int = 0, seed_value: int = 1) -> void:
	pool_active.resize(pool_size)
	pool_born.resize(pool_size)
	rng.seed = seed_value


func add_event(kind: int, slot: int, arg: int = 0) -> void:
	ev_tick.append(tick)
	ev_kind.append(kind)
	ev_slot.append(slot)
	ev_arg.append(arg)


func event_count() -> int:
	return ev_tick.size()


## Stable id of an event ("destroy:412:7"): side effects (sound, particles, log
## lines) are keyed by it and fired once, so a rewind can never duplicate them.
func event_id(i: int) -> String:
	return "%s:%d:%d" % [EV_NAMES[ev_kind[i]], ev_tick[i], ev_slot[i]]


func count_kind(kind: int) -> int:
	var n := 0
	for k in ev_kind:
		if k == kind:
			n += 1
	return n


func active_count() -> int:
	var n := 0
	for a in pool_active:
		n += a
	return n


func duplicate() -> TimeGameState:
	var n := TimeGameState.new(0, 1)
	n.tick = tick
	n.score = score
	n.coins = coins
	n.time_left = time_left
	n.kick_cd = kick_cd
	n.act_cd = act_cd
	n.deaths = deaths
	n.next_fall = next_fall
	n.facing = facing
	n.rng.seed = rng.seed
	n.rng.state = rng.state
	n.pool_active = pool_active.duplicate()
	n.pool_born = pool_born.duplicate()
	n.ev_tick = ev_tick.duplicate()
	n.ev_kind = ev_kind.duplicate()
	n.ev_slot = ev_slot.duplicate()
	n.ev_arg = ev_arg.duplicate()
	return n


## Approximate size of this record (for the memory readout).
func byte_estimate() -> int:
	return 72 + pool_active.size() + pool_born.size() * 4 + event_count() * 16


## Fingerprint of every field (16 hex chars of SHA-256).
func digest() -> String:
	var ints := PackedInt64Array([tick, score, coins, time_left, kick_cd, act_cd, deaths, next_fall,
		rng.seed, rng.state, event_count()])
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(ints.to_byte_array())
	ctx.update(PackedFloat32Array([facing.x, facing.y]).to_byte_array())
	ctx.update(pool_active)
	ctx.update(pool_born.to_byte_array())
	ctx.update(ev_tick.to_byte_array())
	ctx.update(ev_kind.to_byte_array())
	ctx.update(ev_slot.to_byte_array())
	ctx.update(ev_arg.to_byte_array())
	return ctx.finish().hex_encode().substr(0, 16)
