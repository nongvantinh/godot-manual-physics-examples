## StateCompare: compares observable physics state captured by SimWorld.capture().
##
## Results distinguish four outcomes:
##   EXACT        every compared value is bit-identical
##   TOLERANCE    no value differs by more than `tolerance`, but some differ
##   MISMATCH     at least one value exceeds the tolerance, a sleep flag differs,
##                or the body sets differ (object existence)
##   UNSUPPORTED  the property cannot be observed through the public API
##
## The report always lists the unobservable properties so that a passing
## comparison is never presented as "complete engine-state equivalence".
class_name StateCompare
extends RefCounted

enum Result { EXACT, TOLERANCE, MISMATCH, UNSUPPORTED }

const RESULT_NAMES := ["EXACT", "TOLERANCE", "MISMATCH", "UNSUPPORTED"]
const UNOBSERVABLE := [
	"contact manifolds / warm-start impulses",
	"broadphase layout",
	"island / constraint solver order",
]


static func result_name(r: int) -> String:
	return RESULT_NAMES[r]


static func compare_worlds(a: SimWorld, b: SimWorld, tolerance: float = 1e-4) -> Dictionary:
	return compare_captures(a.capture(), b.capture(), tolerance)


## Compares two captures. Returns:
## { result, max_error, first_body, first_property, mismatches: [...],
##   compared_values, body_count_a, body_count_b, unobservable }
static func compare_captures(ca: Dictionary, cb: Dictionary, tolerance: float = 1e-4) -> Dictionary:
	var ba: Array = ca["bodies"]
	var bb: Array = cb["bodies"]
	var report := {
		"result": Result.EXACT, "max_error": 0.0, "first_body": -1, "first_property": "",
		"mismatches": [], "compared_values": 0,
		"body_count_a": ba.size(), "body_count_b": bb.size(),
		"unobservable": UNOBSERVABLE,
	}
	if ba.size() != bb.size():
		report["result"] = Result.MISMATCH
		report["first_property"] = "existence (body count %d vs %d)" % [ba.size(), bb.size()]
		return report
	for i in ba.size():
		var x: Dictionary = ba[i]
		var y: Dictionary = bb[i]
		for prop in ["p", "q", "v", "w"]:
			var err := _component_error(x[prop], y[prop])
			report["compared_values"] += 4 if prop == "q" else 3
			if err > report["max_error"]:
				report["max_error"] = err
			if err > 0.0:
				var exceeded := err > tolerance
				if exceeded:
					report["result"] = Result.MISMATCH
				elif report["result"] == Result.EXACT:
					report["result"] = Result.TOLERANCE
				if report["first_body"] == -1:
					report["first_body"] = i
					report["first_property"] = _prop_name(prop)
				if exceeded and report["mismatches"].size() < 32:
					report["mismatches"].append({"body": i, "property": _prop_name(prop), "error": err, "a": x[prop], "b": y[prop]})
		report["compared_values"] += 1
		if x["s"] != y["s"]:
			report["result"] = Result.MISMATCH
			if report["first_body"] == -1:
				report["first_body"] = i
				report["first_property"] = "sleeping"
			if report["mismatches"].size() < 32:
				report["mismatches"].append({"body": i, "property": "sleeping", "error": 1.0, "a": x["s"], "b": y["s"]})
	return report


static func _component_error(a: Variant, b: Variant) -> float:
	if a is Vector3:
		var d: Vector3 = (a as Vector3) - (b as Vector3)
		return maxf(absf(d.x), maxf(absf(d.y), absf(d.z)))
	if a is Quaternion:
		var qa: Quaternion = a
		var qb: Quaternion = b
		# q and -q describe the same rotation.
		var d1 := maxf(maxf(absf(qa.x - qb.x), absf(qa.y - qb.y)), maxf(absf(qa.z - qb.z), absf(qa.w - qb.w)))
		var d2 := maxf(maxf(absf(qa.x + qb.x), absf(qa.y + qb.y)), maxf(absf(qa.z + qb.z), absf(qa.w + qb.w)))
		return minf(d1, d2)
	return 0.0 if a == b else INF


static func _prop_name(p: String) -> String:
	return {"p": "position", "q": "rotation", "v": "linear_velocity", "w": "angular_velocity", "s": "sleeping"}[p]


## 16-hex-char SHA-256 over the raw float bits of a capture.
static func hash_capture(cap: Dictionary) -> String:
	var f := PackedFloat32Array()
	for b in cap["bodies"]:
		var p: Vector3 = b["p"]
		var q: Quaternion = b["q"]
		var v: Vector3 = b["v"]
		var w: Vector3 = b["w"]
		f.append_array([p.x, p.y, p.z, q.x, q.y, q.z, q.w, v.x, v.y, v.z, w.x, w.y, w.z, 1.0 if b["s"] else 0.0])
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(f.to_byte_array())
	return ctx.finish().hex_encode().substr(0, 16)


static func hash_bytes(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode().substr(0, 16)


## One-line human summary, e.g. "EXACT (0 error, 132 values)".
static func summary(report: Dictionary) -> String:
	var s: String = result_name(report["result"])
	if report["result"] == Result.EXACT:
		return "%s (%d values bit-identical)" % [s, report["compared_values"]]
	if report["first_body"] >= 0:
		return "%s max err %s, first: body #%d %s" % [s, fmt_err(report["max_error"]), report["first_body"], report["first_property"]]
	return "%s %s" % [s, report["first_property"]]


static func fmt_err(e: float) -> String:
	if e == 0.0:
		return "0"
	if e >= 0.01:
		return "%.4f" % e
	return sci(e)


## Scientific notation (GDScript's % operator has no %e / %g).
static func sci(v: float, digits: int = 2) -> String:
	if v == 0.0 or not is_finite(v):
		return str(v)
	var ex := int(floor(log(absf(v)) / log(10.0)))
	var mant := v / pow(10.0, ex)
	return ("%." + str(digits) + "fe%d") % [mant, ex]
