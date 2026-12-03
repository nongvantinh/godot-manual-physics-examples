## EffectLedger: keeps presentation side effects (spark, shake, audio blip,
## damage number) honest under rollback.
##
## Damage and knockback live only in FightState, so they cannot duplicate. The
## ledger only decides when a side effect is spawned: once per event id.
##   SPECULATIVE  the event exists in the current simulation but some remote
##                input at or before its tick is still a prediction
##   CONFIRMED    every input up to the event's tick is confirmed; it can never
##                be removed by a later rollback
##   ROLLED_BACK  a rollback removed the event; its effect is cancelled/faded
## An id that was rolled back and later reappears is REVIVED (status changes,
## the effect is not spawned a second time).
class_name EffectLedger
extends RefCounted

enum Status { SPECULATIVE, CONFIRMED, ROLLED_BACK }
const STATUS_NAMES := ["SPECULATIVE", "CONFIRMED", "ROLLED BACK"]

var records: Dictionary = {}          ## id -> {event, status, spawns, rolled_back_times}
var order: Array[String] = []         ## ids in first-seen order
var spawn_total := 0
var confirm_total := 0
var rollback_total := 0
var revive_total := 0
var amend_total := 0
var confirmed_removed := 0            ## must stay 0: a confirmed event vanished


func clear() -> void:
	records.clear()
	order.clear()


## Reconciles the ledger with the current event list. Returns change records
## [{type: spawn|confirm|rollback|revive|amend, id, event, status}].
func sync(events: Array, conf_through: int) -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	var seen := {}
	for e in events:
		var id: String = e["id"]
		seen[id] = true
		var confirmed: bool = int(e["tick"]) <= conf_through
		var want := Status.CONFIRMED if confirmed else Status.SPECULATIVE
		if not records.has(id):
			records[id] = {"event": e, "status": want, "spawns": 1, "rolled_back_times": 0}
			order.append(id)
			spawn_total += 1
			changes.append({"type": "spawn", "id": id, "event": e, "status": want})
			continue
		var r: Dictionary = records[id]
		if r["status"] == Status.ROLLED_BACK:
			r["status"] = want
			r["event"] = e
			revive_total += 1
			changes.append({"type": "revive", "id": id, "event": e, "status": want})
		elif r["status"] == Status.SPECULATIVE and confirmed:
			r["status"] = Status.CONFIRMED
			confirm_total += 1
			changes.append({"type": "confirm", "id": id, "event": e, "status": Status.CONFIRMED})
		var old: Dictionary = r["event"]
		if old["damage"] != e["damage"] or old["blocked"] != e["blocked"]:
			r["event"] = e
			amend_total += 1
			changes.append({"type": "amend", "id": id, "event": e, "status": r["status"]})
	for id in order:
		var r: Dictionary = records[id]
		if seen.has(id) or r["status"] == Status.ROLLED_BACK:
			continue
		if r["status"] == Status.CONFIRMED:
			confirmed_removed += 1
		r["status"] = Status.ROLLED_BACK
		r["rolled_back_times"] += 1
		rollback_total += 1
		changes.append({"type": "rollback", "id": id, "event": r["event"], "status": Status.ROLLED_BACK})
	return changes


func status_of(id: String) -> int:
	return records[id]["status"] if records.has(id) else -1


func count(status: int) -> int:
	var n := 0
	for id in order:
		if records[id]["status"] == status:
			n += 1
	return n


func max_spawns_per_id() -> int:
	var m := 0
	for id in order:
		m = maxi(m, int(records[id]["spawns"]))
	return m
