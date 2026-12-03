## VbBenchmark: runs many VbRuns (configurations x scenarios) off-screen.
##
## Every run has its own SimWorld, built by the same recipe (VbTrack.build).
## pump(budget) advances the unfinished runs, a chunk of worlds at a time:
##
##     for each run in the chunk:  run.pre_tick()    (rays + forces on its own world)
##     SimWorld.step_batch(chunk worlds)             (one space_step_batch call)
##     for each run in the chunk:  run.post_tick()   (observe, check finish)
##
## until the per-frame time budget is used up, then returns so the UI can draw
## a progress bar. A finished run is evaluated (hash, metrics) and its world is
## freed immediately. Batching does not change any result: stepping a space
## inside a batch is bit-identical to stepping it alone (see tests).
##
## Wall-clock accounting: the controller/vehicle time of a run is measured on
## that run. The batched step time cannot be split between worlds, so each
## batch is apportioned equally among the runs that were in it.
class_name VbBenchmark
extends RefCounted

var configs: Array[VbConfig] = []
var scenario_ids: Array[String] = []
var runs: Array[VbRun] = []          ## config-major order
var active: Array[VbRun] = []
var finished_count := 0
var cancelled := false
var started_usec := 0
var finished_usec := 0
var pump_usec_total := 0             ## time spent inside pump() only (compute, not idle)
var batch_calls := 0
var world_ticks := 0                 ## sum over runs of ticks stepped (one per world per batch)
var max_concurrent := 0
var batch_size := 8                  ## worlds per space_step_batch call
var _cursor := 0
var step_batch_usec := 0
var _total_nominal := 0
var _results: Dictionary = {}        ## "<cfg index>:<scenario>" -> result dict


func start(p_configs: Array, p_scenarios: Array = VbRun.SCENARIOS, opts: Dictionary = {}) -> void:
	free_all()
	configs.clear()
	for c in p_configs:
		configs.append((c as VbConfig).duplicate())
	scenario_ids.clear()
	for s in p_scenarios:
		scenario_ids.append(s)
	runs.clear()
	active.clear()
	_results.clear()
	finished_count = 0
	_cursor = 0
	cancelled = false
	batch_calls = 0
	world_ticks = 0
	step_batch_usec = 0
	pump_usec_total = 0
	_total_nominal = 0
	for ci in configs.size():
		for sid in scenario_ids:
			var r := VbRun.start(sid, configs[ci], {"record_traj": opts.get("record_traj", false)})
			runs.append(r)
			active.append(r)
			_total_nominal += VbRun.NOMINAL_TICKS[sid]
	max_concurrent = active.size()
	started_usec = Time.get_ticks_usec()
	finished_usec = 0


func is_done() -> bool:
	return active.is_empty()


## Advances the batch until `budget_usec` of wall time has been used (at least one
## step_batch call). Unfinished runs are served round-robin in chunks of `batch_size`
## worlds per space_step_batch call, so one call stays short enough to respect the
## budget. Chunking cannot change a result: the runs are independent worlds.
## Returns true when every run has finished.
func pump(budget_usec: int) -> bool:
	if active.is_empty():
		return true
	var t_start := Time.get_ticks_usec()
	while not active.is_empty():
		if _cursor >= active.size():
			_cursor = 0
		var chunk := active.slice(_cursor, _cursor + maxi(batch_size, 1))
		for r in chunk:
			r.pre_tick()
		var worlds: Array = []
		for r in chunk:
			worlds.append(r.world)
		var us := SimWorld.step_batch(worlds)
		step_batch_usec += us
		batch_calls += 1
		world_ticks += chunk.size()
		var share := int(us / chunk.size())
		var n_done := 0
		for r in chunk:
			r.step_usec += share
			r.post_tick()
			if r.done:
				_complete(r)
				active.erase(r)
				n_done += 1
		_cursor += chunk.size() - n_done
		if Time.get_ticks_usec() - t_start >= budget_usec:
			break
	pump_usec_total += Time.get_ticks_usec() - t_start
	if active.is_empty():
		finished_usec = Time.get_ticks_usec()
	return active.is_empty()


func _complete(r: VbRun) -> void:
	finished_count += 1
	r.owns_world_free()
	var ci := runs.find(r) / scenario_ids.size()
	_results["%d:%s" % [ci, r.id]] = r.result()


## Runs the whole benchmark synchronously (tests and the headless showcase).
func run_blocking(p_configs: Array, p_scenarios: Array = VbRun.SCENARIOS, opts: Dictionary = {}) -> void:
	start(p_configs, p_scenarios, opts)
	while not pump(50000):
		pass


func cancel() -> void:
	cancelled = true
	free_all()


## Frees every world that is still alive (after cancel or when the scene closes).
func free_all() -> void:
	for r in runs:
		r.owns_world_free()
	active.clear()


func progress() -> float:
	if runs.is_empty():
		return 0.0
	var done_ticks := 0
	for r in runs:
		done_ticks += VbRun.NOMINAL_TICKS[r.id] if r.finished else mini(r.tick, VbRun.NOMINAL_TICKS[r.id])
	return clampf(float(done_ticks) / float(maxi(_total_nominal, 1)), 0.0, 1.0)


func result(config_index: int, scenario: String) -> Dictionary:
	return _results.get("%d:%s" % [config_index, scenario], {})


## The merged metric dictionary of one configuration (all scenarios).
func config_metrics(config_index: int) -> Dictionary:
	var m := {}
	for sid in scenario_ids:
		var r := result(config_index, sid)
		if not r.is_empty():
			for k in r["metrics"]:
				if k != "ticks" and k != "sim_seconds" and k != "peak_long_g":
					m[k] = r["metrics"][k]
			if sid == "accel":
				m["peak_long_g"] = r["metrics"].get("peak_long_g", 0.0)
			if sid == "brake":
				m["peak_decel_g"] = r["metrics"].get("peak_long_g", 0.0)
	return m


func config_ticks(config_index: int) -> int:
	var n := 0
	for sid in scenario_ids:
		n += int(result(config_index, sid).get("ticks", 0))
	return n


func config_sim_seconds(config_index: int) -> float:
	return config_ticks(config_index) * SimWorld.DT


## Wall time attributed to one configuration (own controller time + apportioned step time).
func config_wall_usec(config_index: int) -> int:
	var n := 0
	for sid in scenario_ids:
		n += int(result(config_index, sid).get("wall_usec", 0))
	return n


func total_ticks() -> int:
	var n := 0
	for r in runs:
		n += r.tick
	return n


func total_sim_seconds() -> float:
	return total_ticks() * SimWorld.DT


func wall_seconds() -> float:
	var end := finished_usec if finished_usec > 0 else Time.get_ticks_usec()
	return float(end - started_usec) / 1.0e6


## World-ticks per second of compute (time spent inside pump() only).
func throughput_ticks_per_s() -> float:
	return float(world_ticks) / (maxf(float(pump_usec_total), 1.0) / 1.0e6)


## Simulated seconds per wall second (real-time factor).
func realtime_factor() -> float:
	return total_sim_seconds() / (maxf(float(pump_usec_total), 1.0) / 1.0e6)


func series(config_index: int, scenario: String) -> PackedVector2Array:
	return result(config_index, scenario).get("series", PackedVector2Array())
