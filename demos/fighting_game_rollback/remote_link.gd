## FightRemoteLink: carries the remote player's inputs to the local machine
## through the shared LossyChannel (latency = delay frames, plus jitter).
## Simulated time derives from the tick, so a fixed seed gives a reproducible
## delivery schedule.
class_name FightRemoteLink
extends RefCounted

const MS_PER_TICK := 1000.0 / 60.0

var channel: LossyChannel
var delay_frames := 6
var jitter_ms := 8.0


func _init(seed_value: int = 1, p_delay: int = 6, p_jitter_ms: float = 8.0) -> void:
	channel = LossyChannel.new(seed_value)
	configure(p_delay, p_jitter_ms)


func configure(p_delay: int, p_jitter_ms: float) -> void:
	delay_frames = p_delay
	jitter_ms = p_jitter_ms
	channel.configure(p_delay * MS_PER_TICK, p_jitter_ms, 0.0, 0.0)


func send(tick: int, buttons: int) -> void:
	channel.send({"tick": tick, "buttons": buttons}, tick * MS_PER_TICK, 4)


func poll(tick: int) -> Array:
	return channel.receive(tick * MS_PER_TICK + 0.001)


## Delivers everything still in flight (used to finish a run in tests).
func flush_all() -> Array:
	return channel.receive(1.0e12)
