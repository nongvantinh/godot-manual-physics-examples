## PidOptimizer: tunes (Kp, Ki, Kd) by simulating candidates in independent
## physics worlds. No scene tree needed; the live ship is never touched.
##
## Search: cross-entropy method (CEM) in log10(Kp, Ki, Kd) with a fixed seed.
##   generation 0   `pop` candidates drawn uniformly (log-uniform gains) from the
##                  search box; candidate 0 is the LIVE gains (the baseline).
##   generation g>0 `pop` candidates drawn from a diagonal Gaussian fitted to the
##                  `elite` best candidates so far in the previous generation,
##                  smoothed (0.7 new + 0.3 old) with a standard-deviation floor.
## Each generation is one physics batch: every candidate has its own SimWorld
## (built by SpacecraftSim.build_ship, restored from one saved initial blob that
## holds the initial tumble) and all of them advance with a single
## SimWorld.step_batch per tick. Finished candidates (converged / unstable /
## horizon reached) drop out of the batch.
##
## advance(budget_usec) does as many batched ticks as fit in the budget and
## returns, so a scene can call it every frame and keep its UI responsive.
class_name PidOptimizer
extends RefCounted

const LO := Vector3(-0.523, -3.0, -0.699)    # log10 of (0.3, 0.001, 0.2)
const HI := Vector3(1.477, 1.0, 1.477)       # log10 of (30, 10, 30)
const SIGMA_FLOOR := 0.04

var model: SpacecraftModel
var scenario: Dictionary
var pop := 24
var gens := 5
var elite := 6
var rng_seed := 20260603
var baseline_gains := Vector3.ZERO

var blob := PackedByteArray()
var worlds: Array[SimWorld] = []
var cands: Array[PidCandidate] = []
var gen := 0
var gen_tick := 0
var done := false
var results: Array[Dictionary] = []     ## every evaluated candidate
var gen_stats: Array[Dictionary] = []   ## per generation: best, median
var baseline: Dictionary = {}

# measurements
var wall_usec := 0        ## time spent inside advance() (controller + physics + bookkeeping)
var physics_usec := 0     ## time spent inside space_step_batch only
var sim_ticks := 0        ## candidate-ticks simulated (one physics step of one world)
var batch_ticks := 0      ## space_step_batch calls
var blob_size := 0

var _rng := RandomNumberGenerator.new()
var _mu := Vector3.ZERO
var _sigma := Vector3.ZERO
var _freed := false


func _init(p_cfg: SpacecraftConfig, p_baseline: Vector3, p_settings: Dictionary = {}) -> void:
	model = SpacecraftModel.new(p_cfg)
	baseline_gains = p_baseline
	scenario = p_settings.get("scenario", SpacecraftSim.default_scenario())
	pop = p_settings.get("pop", pop)
	gens = p_settings.get("gens", gens)
	elite = p_settings.get("elite", elite)
	rng_seed = p_settings.get("seed", rng_seed)
	_rng.seed = rng_seed
	# Build the initial conditions ONCE and save them as a blob.
	blob = SpacecraftSim.make_initial_blob(model.cfg, scenario)
	blob_size = blob.size()
	# One world per candidate slot, all from the same recipe.
	for i in pop:
		worlds.append(SpacecraftSim.new_world("cand_%d" % i, model.cfg))
	_mu = (LO + HI) * 0.5
	_sigma = (HI - LO) * 0.25
	_start_generation()


## Frees every candidate world. Safe to call twice.
func free_worlds() -> void:
	if _freed:
		return
	_freed = true
	for w in worlds:
		w.free_world()
	worlds.clear()
	cands.clear()


func _sample_gains(i: int) -> Vector3:
	if gen == 0:
		if i == 0:
			return baseline_gains
		return _to_gains(Vector3(
			_rng.randf_range(LO.x, HI.x), _rng.randf_range(LO.y, HI.y), _rng.randf_range(LO.z, HI.z)))
	var x := Vector3(_rng.randfn(_mu.x, _sigma.x), _rng.randfn(_mu.y, _sigma.y), _rng.randfn(_mu.z, _sigma.z))
	return _to_gains(x.clamp(LO, HI))


static func _to_gains(x: Vector3) -> Vector3:
	return Vector3(pow(10.0, x.x), pow(10.0, x.y), pow(10.0, x.z))


static func _to_log(g: Vector3) -> Vector3:
	return Vector3(log(maxf(g.x, 1e-9)) / log(10.0), log(maxf(g.y, 1e-9)) / log(10.0), log(maxf(g.z, 1e-9)) / log(10.0))


func _start_generation() -> void:
	cands.clear()
	gen_tick = 0
	for i in pop:
		var c := PidCandidate.new()
		var ok := c.begin(worlds[i], blob, scenario, _sample_gains(i), "live gains" if (gen == 0 and i == 0) else "")
		if not ok:
			push_error("PidOptimizer: restore_state failed for candidate %d" % i)
		cands.append(c)


## One batched tick. Returns nothing; sets `done` when the last generation ends.
func _tick() -> void:
	var active: Array = []
	for c in cands:
		if c.finished:
			continue
		c.pre_step(model)
		if not c.finished:
			c.steps += 1
			active.append(c.world)
	if active.is_empty():
		_finish_generation()
		return
	physics_usec += SimWorld.step_batch(active)
	sim_ticks += active.size()
	batch_ticks += 1
	gen_tick += 1


func _finish_generation() -> void:
	var these: Array[Dictionary] = []
	for c in cands:
		var m := c.result()
		m["gen"] = gen
		m["tag"] = c.tag
		m["curve"] = c.curve
		m["traj"] = c.traj
		m["id"] = results.size()
		results.append(m)
		these.append(m)
		if gen == 0 and c.tag == "live gains":
			baseline = m
	these.sort_custom(_better)
	var objs: Array = these.map(func(m): return m["objective"])
	gen_stats.append({
		"gen": gen, "best": objs[0], "median": objs[objs.size() / 2],
		"best_so_far": minf(objs[0], gen_stats[-1]["best_so_far"] if not gen_stats.is_empty() else INF),
	})
	if gen + 1 >= gens:
		done = true
		return
	# CEM update in log10 space from the elite of THIS generation.
	var n := mini(elite, these.size())
	var mean := Vector3.ZERO
	for i in n:
		mean += _to_log(these[i]["gains"])
	mean /= n
	var var_v := Vector3.ZERO
	for i in n:
		var d := _to_log(these[i]["gains"]) - mean
		var_v += Vector3(d.x * d.x, d.y * d.y, d.z * d.z)
	var_v /= n
	var sd := Vector3(sqrt(var_v.x), sqrt(var_v.y), sqrt(var_v.z))
	_mu = mean * 0.7 + _mu * 0.3
	_sigma = Vector3(
		maxf(sd.x * 0.7 + _sigma.x * 0.3, SIGMA_FLOOR),
		maxf(sd.y * 0.7 + _sigma.y * 0.3, SIGMA_FLOOR),
		maxf(sd.z * 0.7 + _sigma.z * 0.3, SIGMA_FLOOR))
	gen += 1
	_start_generation()


## Deterministic ordering: objective, then evaluation id.
static func _better(a: Dictionary, b: Dictionary) -> bool:
	if a["objective"] != b["objective"]:
		return a["objective"] < b["objective"]
	return a["id"] < b["id"]


## Runs batched ticks until `budget_usec` microseconds have elapsed (checked
## after each batched tick) or the search is finished. budget_usec < 0 means
## "run to completion". Returns `done`.
func advance(budget_usec: int = 6000) -> bool:
	if done:
		return true
	var t0 := Time.get_ticks_usec()
	while not done:
		_tick()
		if budget_usec >= 0 and Time.get_ticks_usec() - t0 >= budget_usec:
			break
	wall_usec += Time.get_ticks_usec() - t0
	return done


func run_to_completion() -> void:
	advance(-1)


## 0..1
func progress() -> float:
	if done:
		return 1.0
	var h := float(scenario["horizon"])
	var s := 0.0
	for c in cands:
		s += (h if c.finished else float(c.k)) / h
	return (gen + s / maxf(1.0, cands.size())) / gens


func top(n: int) -> Array[Dictionary]:
	var sorted: Array[Dictionary] = results.duplicate()
	sorted.sort_custom(_better)
	return sorted.slice(0, n)


func best() -> Dictionary:
	var t := top(1)
	return t[0] if not t.is_empty() else {}


func evaluated() -> int:
	return results.size()


## candidate-ticks per second of wall clock spent in advance() (includes the GDScript controller).
func throughput_end_to_end() -> float:
	return sim_ticks / (wall_usec / 1e6) if wall_usec > 0 else 0.0


## candidate-ticks per second of time spent inside space_step_batch only.
func throughput_physics() -> float:
	return sim_ticks / (physics_usec / 1e6) if physics_usec > 0 else 0.0
