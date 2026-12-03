## DetObs: one observation of a world at one tick: everything the laboratory
## can compare, not just transforms.
##   f        per body, 14 floats: position(3) rotation quaternion(4) linear
##            velocity(3) angular velocity(3) sleeping(1)
##   x        extras (gameplay-visible state that is not a transform):
##              exist     pool membership flags (object existence)
##              contacts  contact count per body (PhysicsDirectBodyState3D)
##              queries   ray / shape / point query results recorded this tick
##              events    area enter/exit events delivered this tick
##   hash     SHA-256 (16 hex chars) over the raw float bits of f and x
## Equal hashes mean bit-identical observable state. They say nothing about
## unobservable state (contact manifolds, warm start, broadphase). See
## DetCompare.UNOBSERVABLE.
class_name DetObs
extends RefCounted

const STRIDE := 14
const EXTRA_KEYS := ["exist", "contacts", "queries", "events"]

var tick: int = 0
var f: PackedFloat32Array = PackedFloat32Array()
var x: Dictionary = {}
var hash: String = ""


func body_count() -> int:
	return f.size() / STRIDE


func finalize() -> void:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(f.to_byte_array())
	for k in EXTRA_KEYS:
		if x.has(k):
			var v: Variant = x[k]
			var bytes := PackedByteArray()
			if v is PackedInt32Array:
				bytes = (v as PackedInt32Array).to_byte_array()
			elif v is PackedFloat64Array:
				bytes = (v as PackedFloat64Array).to_byte_array()
			# HashingContext.update rejects empty input, so the key and the byte
			# length are hashed as text and the payload only when present.
			ctx.update(("%s:%d;" % [k, bytes.size()]).to_utf8_buffer())
			if not bytes.is_empty():
				ctx.update(bytes)
	hash = ctx.finish().hex_encode().substr(0, 16)


## Converts the physics part to the dictionary format used by StateCompare.
func to_capture() -> Dictionary:
	var out := []
	for i in body_count():
		var o := i * STRIDE
		out.append({
			"p": Vector3(f[o], f[o + 1], f[o + 2]),
			"q": Quaternion(f[o + 3], f[o + 4], f[o + 5], f[o + 6]),
			"v": Vector3(f[o + 7], f[o + 8], f[o + 9]),
			"w": Vector3(f[o + 10], f[o + 11], f[o + 12]),
			"s": f[o + 13] > 0.5,
		})
	return {"tick": tick, "bodies": out}


## Returns the ordinal of the first body with a non-finite value, or -1.
func first_non_finite() -> int:
	for i in body_count():
		var o := i * STRIDE
		for k in 13:
			if not is_finite(f[o + k]):
				return i
	return -1
