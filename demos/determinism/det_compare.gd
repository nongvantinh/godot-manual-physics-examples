## DetCompare: extends StateCompare to the whole observation (existence,
## sleeping, contacts, queries, area events) and names the divergent object.
##
## Result values are StateCompare.Result (EXACT / TOLERANCE / MISMATCH /
## UNSUPPORTED). Rules:
##   * identical hash                          -> EXACT (nothing else is inspected)
##   * transform/velocity differences <= tol   -> TOLERANCE
##   * larger difference, non-finite value, sleep flag, existence, contact count,
##     query result or area event differs      -> MISMATCH
class_name DetCompare
extends RefCounted

const UNOBSERVABLE := [
	"contact manifolds / warm-start impulses",
	"broadphase layout",
	"island / constraint solver order",
	"Jolt-internal body ids and sleep timers",
]
const NOT_CLAIMED := "contact manifold internals, warm-start, broadphase: not observable -> not claimed"


## Returns { result, max_error, kind, property, body, tag, error, mismatches }.
## `kind`: "state", "existence", "contacts", "queries", "events", "non-finite", "bits".
## `tags` maps body ordinal -> tag for identification (may be empty).
static func compare(oa: DetObs, ob: DetObs, tol: float, tags: PackedStringArray = PackedStringArray()) -> Dictionary:
	var r := {"result": StateCompare.Result.EXACT, "max_error": 0.0, "kind": "", "property": "", "body": -1, "tag": "", "error": 0.0, "mismatches": []}
	if oa.hash == ob.hash:
		return r
	if oa.body_count() != ob.body_count():
		r["result"] = StateCompare.Result.MISMATCH
		r["kind"] = "existence"
		r["property"] = "body count %d vs %d" % [oa.body_count(), ob.body_count()]
		return r
	var nf := ob.first_non_finite()
	if nf < 0:
		nf = oa.first_non_finite()
	if nf >= 0:
		r["result"] = StateCompare.Result.MISMATCH
		r["kind"] = "non-finite"
		r["property"] = "non-finite value"
		r["body"] = nf
		r["tag"] = _tag(tags, nf)
		r["error"] = INF
		r["max_error"] = INF
		return r
	# Extras first: they are discrete, so any difference is a mismatch.
	var first_extra: Dictionary = {}
	for k in DetObs.EXTRA_KEYS:
		var xa: Variant = oa.x.get(k)
		var xb: Variant = ob.x.get(k)
		if xa != xb:
			var ident := _extra_identity(k, xa, xb)
			if first_extra.is_empty():
				first_extra = {"kind": k, "property": ident["property"], "body": ident["body"]}
			r["mismatches"].append({"kind": k, "body": ident["body"], "property": ident["property"]})
	var rep := StateCompare.compare_captures(oa.to_capture(), ob.to_capture(), tol)
	r["max_error"] = rep["max_error"]
	var phys_result: int = rep["result"]
	if phys_result != StateCompare.Result.EXACT:
		for m in rep["mismatches"]:
			if r["mismatches"].size() < 32:
				r["mismatches"].append({"kind": "state", "body": m["body"], "property": m["property"], "error": m["error"]})
	var result: int = phys_result
	if not first_extra.is_empty():
		result = StateCompare.Result.MISMATCH
	if phys_result != StateCompare.Result.EXACT:
		r["kind"] = "state"
		r["property"] = rep["first_property"]
		r["body"] = rep["first_body"]
		r["error"] = rep["max_error"]
	elif not first_extra.is_empty():
		r["kind"] = first_extra["kind"]
		r["property"] = first_extra["property"]
		r["body"] = first_extra["body"]
		r["error"] = 1.0
	else:
		# Hash differs but every compared value is numerically equal: a
		# bit-pattern difference such as -0.0 vs 0.0.
		r["kind"] = "bits"
		r["property"] = "bit pattern (e.g. -0.0 vs 0.0)"
		result = StateCompare.Result.TOLERANCE
	r["result"] = result
	r["tag"] = _tag(tags, r["body"])
	return r


static func _tag(tags: PackedStringArray, i: int) -> String:
	if i >= 0 and i < tags.size():
		return tags[i]
	return ""


## Finds which element of an extra-state array differs first.
static func _extra_identity(kind: String, xa: Variant, xb: Variant) -> Dictionary:
	if xa == null or xb == null or xa.size() != xb.size():
		return {"property": "%s (shape differs)" % kind, "body": -1}
	var n: int = xa.size()
	for i in n:
		if xa[i] != xb[i]:
			match kind:
				"exist":
					return {"property": "exists (pool slot %d: %d vs %d)" % [i, xa[i], xb[i]], "body": -1}
				"contacts":
					return {"property": "contact_count (%d vs %d)" % [xa[i], xb[i]], "body": i}
				"queries":
					return {"property": "query result #%d (%s vs %s)" % [i, str(xa[i]), str(xb[i])], "body": -1}
				"events":
					return {"property": "area event #%d" % i, "body": -1}
	return {"property": kind, "body": -1}


static func describe(r: Dictionary) -> String:
	var s: String = StateCompare.result_name(r["result"])
	if r["result"] == StateCompare.Result.EXACT:
		return "EXACT"
	var who := ""
	if r["body"] >= 0:
		who = "body #%d%s " % [r["body"], (" (%s)" % r["tag"]) if r["tag"] != "" else ""]
	return "%s %s%s, err %s" % [s, who, r["property"], StateCompare.fmt_err(r["max_error"])]
