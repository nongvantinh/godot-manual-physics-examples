## LossyChannel: a one-way, in-process simulated network link.
##
## Time is SIMULATED (milliseconds derived from the simulation tick), not wall
## clock, so a scenario with a fixed seed produces exactly the same delivery
## schedule every run. That makes adverse network conditions reproducible in
## automated tests.
##
## Conditions: latency, jitter (uniform ±), packet loss, reordering (a packet is
## held back by an extra delay so later packets overtake it), and duplicate
## delivery.
class_name LossyChannel
extends RefCounted

var latency_ms: float = 80.0
var jitter_ms: float = 10.0
var loss: float = 0.0         ## probability [0..1] a packet is dropped
var reorder: float = 0.0      ## probability [0..1] a packet is delayed by reorder_extra_ms
var reorder_extra_ms: float = 60.0
var duplicate: float = 0.0    ## probability [0..1] a packet is delivered twice

var rng := RandomNumberGenerator.new()
var _queue: Array = []        ## [{at: float, seq: int, payload: Variant}]
var _seq: int = 0

var sent: int = 0
var dropped: int = 0
var delivered: int = 0
var reordered: int = 0
var duplicated: int = 0
var bytes_sent: int = 0


func _init(seed_value: int = 1) -> void:
	rng.seed = seed_value


func configure(p_latency: float, p_jitter: float, p_loss: float, p_reorder: float) -> void:
	latency_ms = p_latency
	jitter_ms = p_jitter
	loss = p_loss
	reorder = p_reorder


## Queues a payload sent at simulated time `now_ms`. `size_bytes` is only used
## for bandwidth statistics.
func send(payload: Variant, now_ms: float, size_bytes: int = 0) -> void:
	sent += 1
	bytes_sent += size_bytes
	_seq += 1
	# Every random draw happens unconditionally so the RNG sequence does not
	# depend on which branch was taken.
	var r_loss := rng.randf()
	var r_jit := rng.randf_range(-1.0, 1.0)
	var r_reorder := rng.randf()
	var r_dup := rng.randf()
	if r_loss < loss:
		dropped += 1
		return
	var at := now_ms + latency_ms + r_jit * jitter_ms
	if r_reorder < reorder:
		at += reorder_extra_ms
		reordered += 1
	_queue.append({"at": at, "seq": _seq, "payload": payload})
	if r_dup < duplicate:
		duplicated += 1
		_queue.append({"at": at + 5.0, "seq": _seq, "payload": payload})


## Returns all payloads whose delivery time has arrived, in delivery-time order.
func receive(now_ms: float) -> Array:
	var ready := []
	var keep := []
	for p in _queue:
		if p["at"] <= now_ms:
			ready.append(p)
		else:
			keep.append(p)
	_queue = keep
	ready.sort_custom(func(a, b): return a["at"] < b["at"] or (a["at"] == b["at"] and a["seq"] < b["seq"]))
	delivered += ready.size()
	var out := []
	for p in ready:
		out.append(p["payload"])
	return out


func in_flight() -> int:
	return _queue.size()


func clear() -> void:
	_queue.clear()


func stats() -> Dictionary:
	return {"sent": sent, "dropped": dropped, "delivered": delivered, "reordered": reordered, "duplicated": duplicated, "in_flight": _queue.size(), "bytes_sent": bytes_sent}
