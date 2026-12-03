## DetRun: one comparison experiment, executed as a resumable state machine so
## that the UI can animate it tick by tick and tests can run it to completion
## (`run_to_end()`).
##
## World A is always the reference: a world built from the scenario recipe and
## stepped one tick at a time with space_step_safe. World B is the subject, which
## is advanced, transferred or restored according to the comparison `kind`.
## After every B tick the observation of B is compared with A's observation of
## the same tick (DetCompare). A never depends on B.
##
## kinds:
##   batch          B is stepped with space_step_batch in mixed groups, interleaved
##                  with two other worlds, and with single steps
##   snapshot       B saves a snapshot, advances, restores it and re-executes
##   clone_exact    B joins late through save_state -> restore_state (exact transfer)
##   clone_partial  B joins late through the engine's space_clone_state (PARTIAL)
##   isolation      the source A is cloned (both ways) and the clones are mutated
##                  and advanced; A must be bit-unchanged (hash and blob bytes)
##   lifecycle      repeated create / clone / restore / destroy; resource tracking
##   extended       thousands of ticks with periodic restore/replay and stability
##                  monitoring (NaN, blow-up, memory, timing drift)
class_name DetRun
extends RefCounted

const KINDS: Array[String] = ["batch", "snapshot", "clone_exact", "clone_partial", "isolation", "lifecycle", "extended"]

const KIND_INFO := {
	"batch": {"name": "Single vs batched stepping", "short": "Batch", "ticks": 240, "expect": "EXACT",
		"desc": "A uses space_step_safe. B is stepped with space_step_batch in mixed groups, interleaved with two other worlds."},
	"snapshot": {"name": "Snapshot restore + replay", "short": "Restore", "ticks": 240, "expect": "EXACT",
		"desc": "B saves at 1/4, runs to 1/2, restores the blob and the gameplay state, then re-executes."},
	"clone_exact": {"name": "Clone: exact transfer", "short": "Xfer", "ticks": 240, "expect": "EXACT",
		"desc": "B joins at 1/3 through space_save_state -> space_restore_state into an identically built world."},
	"clone_partial": {"name": "Clone: space_clone_state", "short": "Clone", "ticks": 240, "expect": "PARTIAL",
		"desc": "B joins at 1/3 through space_clone_state, which copies transforms, velocities and sleep flags only."},
	"isolation": {"name": "Clone isolation", "short": "Isol.", "ticks": 240, "expect": "EXACT",
		"desc": "Clones of A are mutated and advanced; A must stay bit-identical (hash and blob bytes) to an untouched reference B."},
	"lifecycle": {"name": "Resource lifecycle", "short": "Life", "ticks": 60, "expect": "EXACT",
		"desc": "Each cycle creates, clones, restores and destroys worlds. Counters, memory and timing are tracked."},
	"extended": {"name": "Extended re-simulation", "short": "Long", "ticks": 600, "expect": "EXACT",
		"desc": "Thousands of ticks with a periodic restore/replay check; watches NaN, blow-up, memory and timing drift."},
}

const CELL_NONE := 0
const CELL_EXACT := 1
const CELL_TOLERANCE := 2
const CELL_MISMATCH := 3

var kind: String = "batch"
var scenario: String = "falling"
var ticks: int = 240
var tol: float = 1e-4
var area_mode: String = "raw"

# --- perturbation injection (deliberate fault, to prove detection) ---
var perturb_enabled: bool = false
var perturb_tick: int = 60
var perturb_body: int = -1
var perturb_delta: Vector3 = Vector3(1e-6, 0.0, 0.0)
var perturb_applied: Vector3 = Vector3.ZERO
var _injected: bool = false

var a: DetSim
var b: DetSim
var mates: Array[DetSim] = []
var hist_a: Array = []

var cells: PackedByteArray = PackedByteArray()
var hashes_a: PackedStringArray = PackedStringArray()
var hashes_b: PackedStringArray = PackedStringArray()
## log10 of the max error per tick (or cycle); -10 = exact / not compared. For the graph.
var err_log: PackedFloat32Array = PackedFloat32Array()
## B's most recent observation (for drawing query results).
var last_obs_b: DetObs
## [{tick, kind, label}] for the hash timeline.
var markers: Array = []

var done: bool = false
var unsupported: bool = false
var result: int = StateCompare.Result.EXACT
var first_div: Dictionary = {}       ## {tick, report} first tick whose result != EXACT
var first_mismatch: Dictionary = {}  ## {tick, report} first MISMATCH
var last_report: Dictionary = {}
var max_error: float = 0.0
var compared: int = 0
var exact_n: int = 0
var tol_n: int = 0
var mismatch_n: int = 0
var checks: Array = []               ## [{name, ok, detail}] extra assertions of the comparison
var notes: Array[String] = []
var current_divergent: PackedInt32Array = PackedInt32Array()

# --- costs ---
var save_stat := RollingStat.new(512)
var restore_stat := RollingStat.new(512)
var transfer_stat := RollingStat.new(512)
var step_stat := RollingStat.new(512)
var blob_size: int = 0
var wall_usec: int = 0
var b_steps: int = 0
var restores: int = 0
## Immediate post-restore / post-transfer reads whose contact counts differed
## from the reference (stale: contacts are not part of the snapshot).
var stale_contact_reads: int = 0

# --- schedule state ---
var _sched: Array = []
var _si: int = 0
var _snap: Dictionary = {}
var _snap_tick: int = -1
var _synced: bool = false
var _sync_tick: int = 0
var _iso_ticks: Array[int] = []
var _iso_done: int = 0
var _cycle: int = 0
var _baseline: Dictionary = {}

# --- lifecycle / extended monitoring ---
var mem_series: PackedFloat64Array = PackedFloat64Array()
var obj_series: PackedFloat64Array = PackedFloat64Array()
var res_series: PackedFloat64Array = PackedFloat64Array()
var cycle_usec: PackedFloat64Array = PackedFloat64Array()
var step_us_series: PackedInt32Array = PackedInt32Array()
var max_speed: float = 0.0
var max_abs_pos: float = 0.0
var nonfinite_tick: int = -1
var period: int = 250
var rewind_len: int = 40
var sleeping_max: int = 0
var growth_per_cycle: float = 0.0
var memory_available: bool = true

const SPEED_LIMIT := 150.0
const POS_LIMIT := 500.0
const MEM_GROWTH_LIMIT_B := 4096.0


static func create(p_kind: String, p_scenario: String, opts: Dictionary = {}) -> DetRun:
	var r := DetRun.new()
	r.kind = p_kind
	r.scenario = p_scenario
	r.ticks = opts.get("ticks", KIND_INFO[p_kind]["ticks"])
	r.tol = opts.get("tol", 1e-4)
	r.perturb_enabled = opts.get("perturb", false)
	r.perturb_tick = opts.get("perturb_tick", maxi(2, r.ticks / 4))
	r.perturb_body = opts.get("perturb_body", -1)
	r.perturb_delta = opts.get("perturb_delta", Vector3(1e-6, 0, 0))
	r.area_mode = opts.get("area_mode", "raw")
	r.period = opts.get("period", 250)
	r.rewind_len = opts.get("rewind_len", 40)
	r._setup()
	return r


func _setup() -> void:
	var agitate := kind == "extended"
	a = DetSim.create(scenario, "A", {"agitate": agitate, "area_mode": area_mode})
	b = DetSim.create(scenario, "B", {"agitate": agitate, "area_mode": area_mode})
	var n := ticks + 1
	cells.resize(n)
	cells.fill(CELL_NONE)
	hashes_a.resize(n)
	hashes_b.resize(n)
	err_log.resize(n)
	err_log.fill(-10.0)
	if perturb_body < 0:
		var dyn: Array = a.roles["dynamic"]
		perturb_body = dyn[dyn.size() / 2]
	_baseline = SimWorld.lifecycle_counts()
	var f := a.world.features()
	match kind:
		"snapshot", "clone_exact", "isolation", "lifecycle", "extended":
			if f["snapshot"] == 0:
				_mark_unsupported("space_get_feature(FEATURE_STATE_SNAPSHOT) == NONE")
		"clone_partial":
			if f["clone"] == 0:
				_mark_unsupported("space_get_feature(FEATURE_STATE_CLONE) == NONE")
	hist_a.append(a.observe())
	hashes_a[0] = hist_a[0].hash
	var ob := b.observe()
	if kind != "clone_exact" and kind != "clone_partial":
		_compare_b(ob)
	match kind:
		"batch":
			var pick: Array[String] = ["restitution", "pendulum"]
			if scenario == "restitution" or scenario == "pendulum":
				pick = ["falling", "stacks"]
			for s in pick:
				mates.append(DetSim.create(s, "mate-" + s))
		"snapshot":
			_sched = [[maxi(1, ticks / 4), maxi(2, ticks / 2)]]
		"extended":
			var k := 1
			while k * period + rewind_len <= ticks:
				_sched.append([k * period, k * period + rewind_len])
				k += 1
			if _sched.is_empty():
				_sched = [[maxi(1, ticks / 4), maxi(2, ticks / 2)]]
			step_us_series.resize(0)
		"clone_exact", "clone_partial":
			_sync_tick = maxi(1, ticks / 3)
		"isolation":
			_iso_ticks = [maxi(1, ticks / 3), maxi(2, 2 * ticks / 3)]
		"lifecycle":
			_baseline = SimWorld.lifecycle_counts()
			if OS.get_static_memory_usage() <= 0:
				memory_available = false
	if kind == "extended":
		mem_series.append(float(OS.get_static_memory_usage()))
		obj_series.append(Performance.get_monitor(Performance.OBJECT_COUNT))
	if unsupported:
		done = true


func _mark_unsupported(why: String) -> void:
	unsupported = true
	result = StateCompare.Result.UNSUPPORTED
	notes.append("UNSUPPORTED: " + why)


func free_run() -> void:
	for m in mates:
		m.free_sim()
	mates.clear()
	if a:
		a.free_sim()
	if b:
		b.free_sim()


# --------------------------------------------------------------- driving ---

func progress() -> float:
	if done:
		return 1.0
	if kind == "lifecycle":
		return float(_cycle) / maxf(1.0, ticks)
	return float(b.world.tick) / maxf(1.0, ticks)


## Advances the experiment by one unit (one B tick, one restore, one transfer or
## one lifecycle cycle). Returns false when finished.
func step() -> bool:
	if done:
		return false
	var t0 := Time.get_ticks_usec()
	match kind:
		"batch": _step_batch()
		"snapshot", "extended": _step_rewind()
		"clone_exact", "clone_partial": _step_clone()
		"isolation": _step_isolation()
		"lifecycle": _step_lifecycle()
	wall_usec += Time.get_ticks_usec() - t0
	match kind:
		"lifecycle":
			if _cycle >= ticks:
				_finish()
		"snapshot", "extended":
			if b.world.tick >= ticks and _si >= _sched.size():
				_finish()
		_:
			if b.world.tick >= ticks:
				_finish()
	return not done


## Runs until finished or `budget_usec` of wall time has elapsed.
func advance(budget_usec: int) -> void:
	var t0 := Time.get_ticks_usec()
	while not done and Time.get_ticks_usec() - t0 < budget_usec:
		step()


func run_to_end() -> DetRun:
	while not done:
		step()
	return self


# ------------------------------------------------------------ comparison ---

func _advance_a() -> void:
	var o := a.step_single()
	hist_a.append(o)
	if kind != "lifecycle":
		hashes_a[o.tick] = o.hash
	var keep := 0
	if kind == "lifecycle":
		keep = 9
	elif kind == "extended":
		keep = rewind_len + 30
	if keep > 0 and o.tick - keep >= 0:
		hist_a[o.tick - keep] = null


## Compares B's observation (for B's current tick) against A's observation of
## the same tick, advancing A lazily as far as needed.
func _compare_b(ob: DetObs) -> Dictionary:
	while a.world.tick < ob.tick:
		_advance_a()
	var oa: DetObs = hist_a[ob.tick]
	last_obs_b = ob
	return _record(ob.tick, oa, ob)


func _record(idx: int, oa: DetObs, ob: DetObs) -> Dictionary:
	var r := DetCompare.compare(oa, ob, tol, a.tags)
	_account(idx, r, oa.hash, ob.hash)
	return r


## Books one comparison report: per-tick cell, counters, first divergence, worst result.
func _account(idx: int, r: Dictionary, hash_a: String, hash_b: String) -> void:
	if idx >= 0 and idx < cells.size():
		cells[idx] = r["result"] + 1
		var me: float = r["max_error"]
		err_log[idx] = 2.0 if is_inf(me) else (clampf(log(me) / log(10.0), -10.0, 2.0) if me > 0.0 else -10.0)
		hashes_b[idx] = hash_b
		if hashes_a[idx] == "":
			hashes_a[idx] = hash_a
	compared += 1
	last_report = r
	var res: int = r["result"]
	match res:
		StateCompare.Result.EXACT: exact_n += 1
		StateCompare.Result.TOLERANCE: tol_n += 1
		StateCompare.Result.MISMATCH: mismatch_n += 1
	if r["max_error"] > max_error or (is_inf(r["max_error"]) and not is_inf(max_error)):
		max_error = r["max_error"]
	if res != StateCompare.Result.EXACT and first_div.is_empty():
		first_div = {"tick": idx, "report": r}
	if res == StateCompare.Result.MISMATCH and first_mismatch.is_empty():
		first_mismatch = {"tick": idx, "report": r}
	if res > result and not unsupported:
		result = res
	# bodies that differ right now (for red highlighting)
	current_divergent = PackedInt32Array()
	if res != StateCompare.Result.EXACT:
		var seen := {}
		for m in r["mismatches"]:
			if m["body"] >= 0 and not seen.has(m["body"]):
				seen[m["body"]] = true
				current_divergent.append(m["body"])
		if r["body"] >= 0 and not seen.has(r["body"]):
			current_divergent.append(r["body"])


## Compares the observation taken right after a restore / transfer (no step in
## between). Contact counts are excluded here: they are produced by the last step
## and are not part of the blob, so they are stale until the next step rebuilds
## them. The staleness is counted and reported, and every following tick is
## compared with contact counts.
func _record_immediate(idx: int, oa: DetObs, ob: DetObs) -> Dictionary:
	_mask_step_products(oa, ob)
	return _record(idx, oa, ob)


## Replaces the step-derived extras of `ob` (contact counts, area events of the
## tick) by the reference's when this observation was not produced by a step.
func _mask_step_products(oa: DetObs, ob: DetObs) -> void:
	var changed := false
	if oa.x.has("contacts") and ob.x.has("contacts") and oa.x["contacts"] != ob.x["contacts"]:
		stale_contact_reads += 1
		ob.x["contacts"] = oa.x["contacts"]
		changed = true
	if oa.x.has("events") and ob.x.has("events") and oa.x["events"] != ob.x["events"]:
		ob.x["events"] = oa.x["events"]
		changed = true
	if changed:
		ob.finalize()


func _mark(tick: int, k: String, label: String) -> void:
	markers.append({"tick": tick, "kind": k, "label": label})


## Common tail of every B tick: optional perturbation, delivery of callbacks,
## observation, comparison and monitoring.
func _b_finish() -> DetObs:
	if perturb_enabled and not _injected and b.world.tick == perturb_tick:
		_injected = true
		perturb_applied = b.perturb(perturb_body, perturb_delta)
		if perturb_applied == Vector3.ZERO:
			perturb_applied = b.perturb(perturb_body, perturb_delta * 4.0)
		_mark(b.world.tick, "inject", "perturb body #%d by %s" % [perturb_body, StateCompare.sci(perturb_applied.x)])
	var ob := b.post_tick()
	b_steps += 1
	step_stat.push(b.world.last_step_usec)
	_compare_b(ob)
	if kind == "extended":
		_monitor(ob)
	return ob


func _step_b_single() -> void:
	b.pre_tick()
	b.world.step()
	_b_finish()


# ---------------------------------------------------------------- batch ---

func _step_batch() -> void:
	var t := b.world.tick
	var all: Array[DetSim] = [b]
	all.append_array(mates)
	for s in all:
		s.pre_tick()
	var m1: DetSim = mates[0]
	var m2: DetSim = mates[1]
	# Each pattern is a list of groups; a group of >1 world, or marked "batch", uses space_step_batch.
	var patterns := [
		[["batch", b, m1, m2]],
		[["batch", m1, b], ["single", m2]],
		[["batch", m2, b, m1]],
		[["single", b], ["batch", m1, m2]],
		[["batch", b], ["batch", m1], ["single", m2]],
		[["single", m2], ["single", m1], ["batch", b]],
	]
	var pat: Array = patterns[t % patterns.size()]
	for g in pat:
		var mode: String = g[0]
		if mode == "batch":
			var ws := []
			for i in range(1, g.size()):
				ws.append((g[i] as DetSim).world)
			SimWorld.step_batch(ws)
		else:
			for i in range(1, g.size()):
				(g[i] as DetSim).world.step()
	if t % patterns.size() == 0:
		_mark(t + 1, "batch", "pattern cycle")
	for m in mates:
		m.post_tick()
	_b_finish()


# -------------------------------------------------------- snapshot/rewind ---

func _step_rewind() -> void:
	if _si < _sched.size():
		var s: Array = _sched[_si]
		if b.world.tick == s[1] and _snap_tick == s[0]:
			var ok := b.restore(_snap)
			restore_stat.push(b.world.last_restore_usec)
			restores += 1
			_si += 1
			_mark(b.world.tick, "restore", "restore blob of tick %d" % s[0])
			if not ok:
				checks.append({"name": "restore accepted", "ok": false, "detail": "space_restore_state returned false"})
			_record_immediate(s[0], hist_a[s[0]], b.observe())
			return
	_step_b_single()
	if _si < _sched.size() and b.world.tick == _sched[_si][0] and _snap_tick != _sched[_si][0]:
		_snap = b.snapshot()
		_snap_tick = b.world.tick
		save_stat.push(b.world.last_save_usec)
		blob_size = b.world.last_blob_size
		_mark(b.world.tick, "snapshot", "snapshot (%s)" % RollingStat.fmt_bytes(blob_size))


func _monitor(ob: DetObs) -> void:
	step_us_series.append(b.world.last_step_usec)
	var n := ob.body_count()
	var asleep := 0
	for i in n:
		var o := i * DetObs.STRIDE
		var finite := true
		for k in 13:
			if not is_finite(ob.f[o + k]):
				finite = false
				break
		if not finite:
			if nonfinite_tick < 0:
				nonfinite_tick = ob.tick
			continue
		var sp := Vector3(ob.f[o + 7], ob.f[o + 8], ob.f[o + 9]).length()
		max_speed = maxf(max_speed, sp)
		max_abs_pos = maxf(max_abs_pos, maxf(absf(ob.f[o]), maxf(absf(ob.f[o + 1]), absf(ob.f[o + 2]))))
		if ob.f[o + 13] > 0.5:
			asleep += 1
	sleeping_max = maxi(sleeping_max, asleep)
	if ob.tick % 250 == 0:
		mem_series.append(float(OS.get_static_memory_usage()))
		obj_series.append(Performance.get_monitor(Performance.OBJECT_COUNT))


# ----------------------------------------------------------------- clone ---

func _step_clone() -> void:
	if not _synced:
		if a.world.tick < _sync_tick:
			_advance_a()
			return
		var ok: bool
		if kind == "clone_exact":
			ok = b.copy_exact_from(a)
			save_stat.push(a.world.last_save_usec)
			restore_stat.push(b.world.last_restore_usec)
			blob_size = a.world.last_blob_size
			transfer_stat.push(a.world.last_save_usec + b.world.last_restore_usec)
		else:
			ok = b.clone_partial_from(a)
			transfer_stat.push(b.world.last_clone_usec)
		_synced = true
		_mark(_sync_tick, "transfer", "B joins via " + ("save/restore" if kind == "clone_exact" else "space_clone_state"))
		if not ok:
			checks.append({"name": "transfer accepted", "ok": false, "detail": "the engine returned false"})
		_record_immediate(_sync_tick, hist_a[_sync_tick], b.observe())
		return
	_step_b_single()


# ------------------------------------------------------------- isolation ---

## B is the world whose isolation is verified: it is the source of the clones.
## A is the untouched reference. After each check B keeps running and is still
## compared with A tick by tick, so any side effect of cloning would show up.
func _step_isolation() -> void:
	_step_b_single()
	if _iso_done < _iso_ticks.size() and b.world.tick == _iso_ticks[_iso_done]:
		_iso_done += 1
		_run_isolation_check(b.world.tick)


func _run_isolation_check(tick: int) -> void:
	var src := b
	var blob0 := src.world.save_state()
	var blob_hash0 := StateCompare.hash_bytes(blob0)
	blob_size = blob0.size()
	var hash0 := src.observe().hash
	var tick0 := src.world.tick
	for method in ["exact transfer", "space_clone_state"]:
		var c := DetSim.create(scenario, "C")
		if method == "exact transfer":
			c.copy_exact_from(src)
		else:
			c.clone_partial_from(src)
		var before_c := c.observe().hash
		var dyn: Array = c.roles["dynamic"]
		for i in dyn.size():
			var k: int = dyn[i]
			var m: float = PhysicsServer3D.body_get_param(c.world.bodies[k], PhysicsServer3D.BODY_PARAM_MASS)
			c.world.apply_impulse(k, Vector3(0.7 * ((i % 3) - 1), 3.0 + i % 2, 0.5 * ((i % 4) - 1.5)) * m)
		c.world.set_pos(dyn[0], c.world.get_pos(dyn[0]) + Vector3(0, 0.5, 0))
		for i in 40:
			c.step_single()
		var after_c := c.observe().hash
		c.free_sim()
		var blob_hash1 := StateCompare.hash_bytes(src.world.save_state())
		var hash1 := src.observe().hash
		checks.append({"name": "tick %d, %s: source blob bytes unchanged" % [tick, method], "ok": blob_hash1 == blob_hash0,
			"detail": "%s -> %s" % [blob_hash0, blob_hash1]})
		checks.append({"name": "tick %d, %s: source state hash unchanged" % [tick, method], "ok": hash1 == hash0,
			"detail": "%s -> %s" % [hash0, hash1]})
		checks.append({"name": "tick %d, %s: source tick unchanged" % [tick, method], "ok": src.world.tick == tick0,
			"detail": "%d -> %d" % [tick0, src.world.tick]})
		checks.append({"name": "tick %d, %s: mutated clone really evolved" % [tick, method], "ok": after_c != before_c,
			"detail": "clone hash %s -> %s" % [before_c, after_c]})
	_mark(tick, "isolate", "clones mutated, source verified")


# ------------------------------------------------------------- lifecycle ---

func _step_lifecycle() -> void:
	var t0 := Time.get_ticks_usec()
	for i in 3:
		_advance_a()
	var snap := a.snapshot()
	save_stat.push(a.world.last_save_usec)
	blob_size = a.world.last_blob_size
	var tick := a.world.tick
	# (1) restore into a different, advanced world: must reproduce A exactly.
	var w1 := DetSim.create(scenario, "cyc-restore")
	w1.step_single()
	w1.step_single()
	w1.restore(snap)
	restore_stat.push(w1.world.last_restore_usec)
	var o1 := w1.observe()
	_mask_step_products(hist_a[tick], o1)
	var r1 := DetCompare.compare(hist_a[tick], o1, tol, a.tags)
	# (2) exact transfer into a fresh world, then step it one tick.
	var w2 := DetSim.create(scenario, "cyc-xfer")
	w2.copy_exact_from(a)
	transfer_stat.push(a.world.last_save_usec + w2.world.last_restore_usec)
	var o2 := w2.step_single()
	# (3) engine clone into a fresh world (exercised, expected to differ: not compared).
	var w3 := DetSim.create(scenario, "cyc-clone")
	w3.clone_partial_from(a)
	w3.step_single()
	w1.free_sim()
	w2.free_sim()
	w3.free_sim()
	# (4) persistent B receives the state every cycle (so B is displayed), is
	# compared immediately, then both worlds take one more tick and are compared again.
	b.copy_exact_from(a)
	var ob := b.observe()
	_mask_step_products(hist_a[tick], ob)
	var rb := DetCompare.compare(hist_a[tick], ob, tol, a.tags)
	_advance_a()
	var r_w2 := DetCompare.compare(hist_a[o2.tick], o2, tol, a.tags)
	b.pre_tick()
	b.world.step()
	var ob2 := b.post_tick()
	var r_b2 := DetCompare.compare(hist_a[ob2.tick], ob2, tol, a.tags)
	var worst: Dictionary = r1
	for cand in [rb, r_w2, r_b2]:
		if cand["result"] > worst["result"]:
			worst = cand
	_account(_cycle, worst, hist_a[ob2.tick].hash, ob2.hash)
	var us := Time.get_ticks_usec() - t0
	cycle_usec.append(us)
	step_stat.push(us)
	mem_series.append(float(OS.get_static_memory_usage()))
	obj_series.append(Performance.get_monitor(Performance.OBJECT_COUNT))
	res_series.append(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT))
	_cycle += 1
	b_steps += 1
	# b.world.tick is set by copy; keep the generic termination logic on cycles.


# ---------------------------------------------------------------- finish ---

func _finish() -> void:
	if done:
		return
	done = true
	match kind:
		"batch": _finish_batch()
		"lifecycle": _finish_lifecycle()
		"extended": _finish_extended()
	for c in checks:
		if not c["ok"] and not unsupported:
			result = StateCompare.Result.MISMATCH


func _finish_batch() -> void:
	# The mates were stepped through the same mixed schedule; each must equal a
	# single-step reference of its own scenario.
	for m in mates:
		var ref := DetSim.create(m.scenario, "mate-ref")
		var last: DetObs = null
		for i in b.world.tick:
			last = ref.step_single()
		var mine := m.observe()
		var ok := last != null and last.hash == mine.hash
		checks.append({"name": "batch-mate '%s' equals its single-step reference after %d ticks" % [m.scenario, b.world.tick], "ok": ok,
			"detail": "%s vs %s" % [mine.hash, last.hash if last else "-"]})
		ref.free_sim()


func _finish_lifecycle() -> void:
	var now := SimWorld.lifecycle_counts()
	var base_ok := true
	for k in ["spaces", "bodies", "shapes", "joints", "areas"]:
		if now[k] != _baseline[k]:
			base_ok = false
	checks.append({"name": "SimWorld live counters back at baseline after %d cycles" % _cycle, "ok": base_ok,
		"detail": "now %s, baseline %s" % [str({"spaces": now["spaces"], "bodies": now["bodies"], "shapes": now["shapes"], "joints": now["joints"], "areas": now["areas"]}),
			str({"spaces": _baseline["spaces"], "bodies": _baseline["bodies"], "shapes": _baseline["shapes"], "joints": _baseline["joints"], "areas": _baseline["areas"]})]})
	var n := mem_series.size()
	if n >= 8 and memory_available:
		var half := n / 2
		growth_per_cycle = (mem_series[n - 1] - mem_series[half]) / float(n - 1 - half)
		notes.append("static memory growth over the second half: %.0f B/cycle" % growth_per_cycle)
		if growth_per_cycle > MEM_GROWTH_LIMIT_B and result < StateCompare.Result.TOLERANCE:
			result = StateCompare.Result.TOLERANCE
			notes.append("memory growth above %.0f B/cycle" % MEM_GROWTH_LIMIT_B)
	elif not memory_available:
		notes.append("OS.get_static_memory_usage() reports 0 in this build: memory not tracked")


func _finish_extended() -> void:
	checks.append({"name": "no NaN / infinity in %d ticks" % b.world.tick, "ok": nonfinite_tick < 0,
		"detail": "first non-finite tick: %d" % nonfinite_tick})
	checks.append({"name": "no energy blow-up (max speed < %.0f m/s, |pos| < %.0f m)" % [SPEED_LIMIT, POS_LIMIT],
		"ok": max_speed < SPEED_LIMIT and max_abs_pos < POS_LIMIT,
		"detail": "max speed %.1f m/s, max |pos| %.1f m" % [max_speed, max_abs_pos]})
	checks.append({"name": "%d restore/replay checks all exact" % restores, "ok": restores > 0 and mismatch_n == 0 and tol_n == 0,
		"detail": "%d restores, %d tolerance ticks, %d mismatch ticks" % [restores, tol_n, mismatch_n]})
	var n := step_us_series.size()
	if n >= 8:
		notes.append("step time drift: median first quarter %d us, last quarter %d us" % [_median_us(0, n / 4), _median_us(n - n / 4, n)])


func _median_us(from: int, to: int) -> int:
	var s := PackedInt32Array()
	for i in range(from, to):
		s.append(step_us_series[i])
	s.sort()
	return s[s.size() / 2] if not s.is_empty() else 0


## Median step time (us) of the first and last quarter, for the drift display.
func step_drift() -> Vector2i:
	var n := step_us_series.size()
	if n < 8:
		return Vector2i.ZERO
	return Vector2i(_median_us(0, n / 4), _median_us(n - n / 4, n))


# ---------------------------------------------------------------- report ---

func checks_ok() -> bool:
	for c in checks:
		if not c["ok"]:
			return false
	return true


func result_name() -> String:
	return StateCompare.result_name(result)


func throughput() -> float:
	if wall_usec <= 0:
		return 0.0
	return b_steps * 1e6 / float(wall_usec)


## One-line verdict, e.g. "EXACT: 241 ticks compared, 0 differ".
func verdict() -> String:
	if unsupported:
		return "UNSUPPORTED: " + (notes[0] if not notes.is_empty() else "")
	var s := "%s: %d compared, %d exact" % [result_name(), compared, exact_n]
	if tol_n > 0:
		s += ", %d within tolerance" % tol_n
	if mismatch_n > 0:
		s += ", %d mismatch" % mismatch_n
	if not first_div.is_empty():
		s += ". First divergence tick %d: %s" % [first_div["tick"], DetCompare.describe(first_div["report"])]
	return s
