## TrajectorySession: the live world, the prediction worlds and the flight
## bookkeeping. RefCounted, no scene tree: used by main.gd and by the tests.
##
## Architecture (guide section 2):
##   * `live` is the authoritative SimWorld. Only `step_live` advances it.
##   * Predictions NEVER step `live`. A prediction job copies the live state into
##     a second SimWorld built by the same recipe (copy_state_from = save_state +
##     restore_state), applies the launch as input data and steps that copy.
##   * Two prediction worlds are used alternately so the last finished prediction
##     stays on screen (ghost poses) while the next one is being computed in
##     small per-frame slices.
##   * Every slice is bracketed by a proof: live blob, state hash and tick are
##     compared before and after. Nothing is assumed.
class_name TrajectorySession
extends RefCounted

const SETTLE_TICKS := 90
const CONTINUOUS_MIN_TICKS := 12   ## continuous mode: no more than ~5 refreshes per second of game time

## One prediction run.
class Job extends RefCounted:
	var world_idx := 0
	var mult := 1                      ## prediction dt = mult * live dt
	var dt := SimWorld.DT
	var steps := 0
	var done_steps := 0
	var gs: Dictionary = {}
	var inputs: Dictionary = {}        ## step index -> inputs dictionary
	var launch: Dictionary = {}
	var start_tick := 0
	var start_hash := ""
	var body_pos: Array = []           ## per dynamic body: Array of Vector3, index 0 = start, k+1 = after step k
	var proj_di := 0
	var events: Array = []
	var prev_contacts: Dictionary = {}
	var hit_step := -1                 ## first step at which the projectile is inside the target zone
	var affected: Array[int] = []      ## ordinals of dynamic bodies that move >5 cm by the end
	var usec_copy := 0
	var usec_step := 0                 ## time inside space_step_safe only
	var usec_tick := 0                 ## whole simulate_tick (step + the little input work)
	var usec_record := 0
	var usec_check := 0
	var blob_size := 0
	var done := false
	var verified := true               ## every slice left the live world byte-identical
	var slices := 0

	func positions() -> PackedVector3Array:
		return PackedVector3Array(body_pos[proj_di])

	func horizon_seconds() -> float:
		return done_steps * dt

	func usec_total() -> int:
		return usec_copy + usec_tick + usec_record

	func steps_per_second() -> float:
		return done_steps / (maxf(1.0, float(usec_tick + usec_record)) / 1e6)

	## Predicted position of dynamic body `di` at live tick `n` (n live ticks after
	## the start, counting from 1 = after the first live step). Exact when the
	## prediction dt equals the live dt; linearly interpolated otherwise.
	func pos_at_live_tick(di: int, n: int) -> Vector3:
		var arr: Array = body_pos[di]
		var q := n / mult
		var r := n % mult
		if q >= arr.size() - 1:
			return arr[arr.size() - 1]
		if r == 0:
			return arr[q]
		return arr[q].lerp(arr[q + 1], float(r) / float(mult))

	func covers_live_tick(n: int) -> bool:
		return n <= done_steps * mult


## The live flight after a launch, compared tick by tick with its prediction.
class Flight extends RefCounted:
	var launch_tick := 0               ## live tick at which the launch was applied
	var pred: Job
	var launch: Dictionary = {}
	var actual := PackedVector3Array()           ## [0] = launch position, [j+1] = after live step j
	var err_proj := PackedFloat64Array()         ## per live step
	var err_world := PackedFloat64Array()        ## max over all dynamic bodies
	var events: Array = []                       ## real contact events of the live flight
	var prev_contacts: Dictionary = {}
	var steps := 0
	var active := true
	var disturb_step := -1                       ## live step (0-based) at which a disturbance was applied
	var disturb_note := ""
	var disturb_pos := Vector3.ZERO
	var first_div_proj := -1
	var first_div_world := -1
	var max_err_proj := 0.0
	var max_err_world := 0.0


var live: SimWorld
var ids: Dictionary = {}
var gs: Dictionary = {}
var preds: Array[SimWorld] = []
var pred_ids: Array[Dictionary] = []
var display_idx := -1
var job: Job = null
var last_job: Job = null
var flight: Flight = null
var pending: Dictionary = {}
var dirty := true
var last_start_hash := ""
var last_start_tick := -1000000

# --- proof bookkeeping (every slice) ---
var checks_ok := 0
var checks_failed := 0
var last_check_ok := true
var last_check_text := "no prediction yet"
var last_check_hash := ""
var jobs_completed := 0

# --- cost statistics (real measurements, µs) ---
var stat_total := RollingStat.new(120)     ## one whole prediction (copy + steps + recording)
var stat_steps := RollingStat.new(120)     ## space_step_safe time of one whole prediction
var stat_copy := RollingStat.new(120)      ## copy_state_from (save + restore)
var stat_steps_n := RollingStat.new(120)
var stat_record := RollingStat.new(120)
var stat_check := RollingStat.new(120)


func _init() -> void:
	live = SimWorld.new("live")
	ids = TrajectorySim.build(live)
	live.commit()
	gs = TrajectorySim.new_state()
	for i in 2:
		var p := SimWorld.new("prediction_%d" % i)
		pred_ids.append(TrajectorySim.build(p))
		p.commit()
		preds.append(p)
	# Let the crates, dominoes and ball settle under gravity before anything is predicted (bodies in MANUAL worlds never sleep).
	for i in SETTLE_TICKS:
		TrajectorySim.simulate_tick(live, ids, gs, {}, TrajectorySim.DT)


func free_all() -> void:
	live.free_world()
	for p in preds:
		p.free_world()


# ------------------------------------------------------------------ inputs ---

func queue_place(slot: int, pos: Vector3) -> void:
	if not pending.has("place"):
		pending["place"] = []
	pending["place"].append({"slot": slot, "pos": pos})


func queue_remove(slot: int) -> void:
	if not pending.has("remove"):
		pending["remove"] = []
	pending["remove"].append(slot)


func queue_mover(on: bool) -> void:
	pending["mover"] = on


func queue_nudge(body: int, impulse: Vector3) -> void:
	if not pending.has("nudge"):
		pending["nudge"] = []
	pending["nudge"].append({"body": body, "impulse": impulse})


## Slots that are in play once the queued inputs have been applied.
func _slots_after_pending() -> Array:
	var active: Array = gs["pool_active"].duplicate()
	for r in pending.get("remove", []):
		active[r] = false
	for p in pending.get("place", []):
		active[p["slot"]] = true
	return active


func first_free_slot() -> int:
	var active := _slots_after_pending()
	for i in TrajectorySim.POOL_COUNT:
		if not active[i]:
			return i
	return -1


## Slot of an active pool crate near (x, z), or -1.
func slot_near(x: float, z: float, radius: float = 0.8) -> int:
	for i in TrajectorySim.POOL_COUNT:
		if gs["pool_active"][i]:
			var p := live.get_pos(ids["pool"][i])
			if Vector2(p.x - x, p.z - z).length() < radius:
				return i
	return -1


## True if a 1 m crate at `pos` would overlap anything in the live world.
func spot_is_free(pos: Vector3) -> bool:
	for p in pending.get("place", []):
		if absf(p["pos"].x - pos.x) < 0.98 and absf(p["pos"].y - pos.y) < 0.98 and absf(p["pos"].z - pos.z) < 0.98:
			return false
	var shape := BoxShape3D.new()
	shape.size = Vector3.ONE * 0.98
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape = shape
	q.transform = Transform3D(Basis(), pos)
	return live.space_state().intersect_shape(q, 1).is_empty()


# -------------------------------------------------------------------- live ---

## Advances the live world by one tick with the queued inputs and, during a
## flight, records the real path and compares it with the frozen prediction.
func step_live() -> void:
	var inputs := pending
	pending = {}
	if flight != null and flight.active and (inputs.has("nudge") or inputs.has("mover") or inputs.has("place") or inputs.has("remove")):
		_note_disturbance(inputs)
	TrajectorySim.simulate_tick(live, ids, gs, inputs, TrajectorySim.DT)
	if flight != null and flight.active:
		_record_flight_step()


func _note_disturbance(inputs: Dictionary) -> void:
	if flight.disturb_step >= 0:
		return
	flight.disturb_step = flight.steps
	var what: Array[String] = []
	if inputs.has("nudge"):
		var b: int = inputs["nudge"][0]["body"]
		flight.disturb_pos = live.get_pos(b)
		what.append("shoved a %s" % TrajectorySim.tag_name(live.body_info[b]["tag"]))
	if inputs.has("mover"):
		what.append("gate %s" % ("started" if inputs["mover"] else "stopped"))
		if not inputs.has("nudge"):
			flight.disturb_pos = live.get_pos(ids["gate"])
	if inputs.has("place") or inputs.has("remove"):
		what.append("crate placed or removed")
		if not inputs.has("nudge") and not inputs.has("mover"):
			flight.disturb_pos = live.get_pos(ids["proj"])
	flight.disturb_note = ", ".join(what)


func _record_flight_step() -> void:
	var f := flight
	var j := f.steps                       # 0-based live step just taken
	var n := j + 1
	var p := live.get_pos(ids["proj"])
	f.actual.append(p)
	f.steps += 1
	if f.pred.covers_live_tick(n):
		var ep := (p - f.pred.pos_at_live_tick(f.pred.proj_di, n)).length()
		var ew := 0.0
		var dyn: Array = ids["dyn"]
		for di in dyn.size():
			var d := (live.get_pos(dyn[di]) - f.pred.pos_at_live_tick(di, n)).length()
			ew = maxf(ew, d)
		f.err_proj.append(ep)
		f.err_world.append(ew)
		f.max_err_proj = maxf(f.max_err_proj, ep)
		f.max_err_world = maxf(f.max_err_world, ew)
		if ep > 0.0 and f.first_div_proj < 0:
			f.first_div_proj = j
		if ew > 0.0 and f.first_div_world < 0:
			f.first_div_world = j
	f.prev_contacts = TrajectorySim.collect_contacts(live, ids, f.prev_contacts, j, TrajectorySim.DT, f.events)
	if not f.pred.covers_live_tick(n + 1):
		f.active = false


# -------------------------------------------------------------- prediction ---

func _make_job(launch: Dictionary, steps: int, mult: int, extra_inputs: Dictionary) -> Job:
	var j := Job.new()
	j.mult = mult
	j.dt = TrajectorySim.DT * mult
	j.steps = steps
	j.launch = launch
	j.world_idx = 0 if display_idx != 0 else 1
	j.start_tick = live.tick
	j.start_hash = live.state_hash()
	j.proj_di = ids["proj_di"]
	var pw := preds[j.world_idx]
	# --- exact copy of the live state (the only place live is read) ---
	var t0 := Time.get_ticks_usec()
	var ok := pw.copy_state_from(live)
	j.usec_copy = Time.get_ticks_usec() - t0
	j.blob_size = live.last_blob_size
	if not ok:
		push_error("copy_state_from failed: recipes differ")
	pw.tick = live.tick
	j.gs = gs.duplicate(true)
	var first := extra_inputs.duplicate(true)
	if not launch.is_empty():
		first["launch"] = launch
	j.inputs[0] = first
	var dyn: Array = ids["dyn"]
	for di in dyn.size():
		var a: Array = [pw.get_pos(dyn[di])]
		j.body_pos.append(a)
	if not launch.is_empty():
		j.body_pos[j.proj_di][0] = launch["pos"]
	return j


## Starts an incremental prediction job from the CURRENT live state.
## `launch` may be empty (predict the world with no shot).
func begin_job(launch: Dictionary, steps: int, mult: int = 1) -> Job:
	var blob_before := live.save_state()
	var hash_before := StateCompare.hash_bytes(blob_before)
	var tick_before := live.tick
	var j := _make_job(launch, steps, mult, pending.duplicate(true))
	var blob_after := live.save_state()
	_record_check(j, blob_before, blob_after, hash_before, tick_before, "copy")
	job = j
	last_start_hash = j.start_hash
	last_start_tick = live.tick
	dirty = false
	return j


## Runs prediction steps until `budget_usec` is used (negative = run to the end).
## Returns true when the job is finished.
func advance_job(j: Job, budget_usec: int = -1) -> bool:
	if j.done:
		return true
	var pw := preds[j.world_idx]
	var blob_before := live.save_state()
	var hash_before := StateCompare.hash_bytes(blob_before)
	var tick_before := live.tick
	var t_begin := Time.get_ticks_usec()
	var dyn: Array = ids["dyn"]
	var proj: int = ids["proj"]
	while j.done_steps < j.steps:
		var k := j.done_steps
		var t0 := Time.get_ticks_usec()
		TrajectorySim.simulate_tick(pw, ids, j.gs, j.inputs.get(k, {}), j.dt)
		var t1 := Time.get_ticks_usec()
		j.usec_step += pw.last_step_usec
		j.usec_tick += t1 - t0
		for di in dyn.size():
			j.body_pos[di].append(pw.get_pos(dyn[di]))
		j.prev_contacts = TrajectorySim.collect_contacts(pw, ids, j.prev_contacts, k, j.dt, j.events)
		if j.hit_step < 0:
			var pp := pw.get_pos(proj)
			if Vector2(pp.x - TrajectorySim.TARGET_CENTER.x, pp.z - TrajectorySim.TARGET_CENTER.z).length() < TrajectorySim.TARGET_RADIUS and pp.y < 1.2:
				j.hit_step = k
		j.usec_record += Time.get_ticks_usec() - t1
		j.done_steps += 1
		if budget_usec >= 0 and Time.get_ticks_usec() - t_begin >= budget_usec:
			break
	j.slices += 1
	var blob_after := live.save_state()
	_record_check(j, blob_before, blob_after, hash_before, tick_before, "steps")
	if j.done_steps >= j.steps:
		_finish_job(j)
	return j.done


func _record_check(j: Job, blob_before: PackedByteArray, blob_after: PackedByteArray, hash_before: String, tick_before: int, what: String) -> void:
	var t0 := Time.get_ticks_usec()
	var same_blob := blob_before == blob_after
	var hash_after := StateCompare.hash_bytes(blob_after)
	var same_tick := live.tick == tick_before
	var ok := same_blob and hash_before == hash_after and same_tick
	j.usec_check += Time.get_ticks_usec() - t0
	if ok:
		checks_ok += 1
	else:
		checks_failed += 1
		j.verified = false
	last_check_ok = ok
	last_check_hash = StateCompare.hash_bytes(blob_after)
	last_check_text = "%s: blob %s, tick %s" % [what, "identical" if same_blob else "CHANGED", "same" if same_tick else "CHANGED"]


func _finish_job(j: Job) -> void:
	j.done = true
	display_idx = j.world_idx
	var dyn: Array = ids["dyn"]
	for di in dyn.size():
		if di == j.proj_di:
			continue
		var arr: Array = j.body_pos[di]
		if (arr[arr.size() - 1] - arr[0]).length() > 0.05:
			j.affected.append(dyn[di])
	last_job = j
	if job == j:
		job = null
	jobs_completed += 1
	stat_total.push(j.usec_total())
	stat_steps.push(j.usec_step)
	stat_copy.push(j.usec_copy)
	stat_record.push(j.usec_record)
	stat_steps_n.push(j.done_steps)
	stat_check.push(j.usec_check)


## Synchronous prediction (tests, and the moment of launch): copy, run all
## steps, finish. Returns the finished job.
func predict_sync(launch: Dictionary, steps: int, mult: int = 1) -> Job:
	var j := begin_job(launch, steps, mult)
	advance_job(j, -1)
	return j


## Per-frame pump used by the scene: starts a new job when something changed
## (aim, environment, or - in continuous mode - the live world itself) and runs
## at most `budget_usec` of prediction steps. Not used during a flight.
func pump(budget_usec: int, steps: int, mult: int, launch_params: Dictionary, continuous: bool) -> void:
	if flight != null:
		return   # the flight keeps its frozen prediction (and its ghost world) until the user acts
	if job == null:
		var need := dirty
		if not need and continuous and live.tick - last_start_tick >= CONTINUOUS_MIN_TICKS:
			need = live.state_hash() != last_start_hash
		if need:
			begin_job(launch_params, steps, mult)
	if job != null:
		advance_job(job, budget_usec)


func request_refresh() -> void:
	dirty = true
	if flight != null and not flight.active:
		clear_flight()


## Launch: compute the prediction for THIS tick from the current live state,
## freeze it, queue the launch input for the live world. The caller calls
## step_live() next (same tick), which applies the input.
func launch(params: Dictionary, steps: int, mult: int = 1) -> Flight:
	job = null
	var j := predict_sync(params, steps, mult)
	var f := Flight.new()
	f.pred = j
	f.launch = params
	f.launch_tick = live.tick
	f.actual.append(params["pos"])
	flight = f
	pending["launch"] = params
	return f


func clear_flight() -> void:
	flight = null
	dirty = true


## Convenience for tests: launch and run the live world until the flight ends.
func fly(params: Dictionary, steps: int, mult: int = 1, on_tick: Callable = Callable()) -> Flight:
	var f := launch(params, steps, mult)
	var guard := 0
	while f.active and guard < 5000:
		if on_tick.is_valid():
			on_tick.call(f)
		step_live()
		guard += 1
	return f
