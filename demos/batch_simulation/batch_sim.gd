## BatchSim: owns many independent BatchWorlds and schedules their stepping.
##
## Note: this scheduler is sequential. Every space_* call is main-thread
## only in this engine build (a worker-thread call is rejected), so worlds are
## stepped one after another on the main thread, never concurrently.
## space_step_batch steps its spaces serially too; it saves the per-call
## sync/end_sync handshake, not CPU cores.
##
## Per frame each world earns `rate` ticks into a fractional accumulator
## (0x, 0.5x, 1x, 4x, 16x ...). The due ticks are executed in rounds: round r
## steps every world that still owes more than r ticks, as one step_batch call
## (or as individual space_step_safe calls, for comparison). An optional budget
## (world-ticks per frame, or microseconds per frame) stops the frame early;
## the unmet ticks stay in the accumulator as debt.
class_name BatchSim
extends RefCounted

enum Budget { UNLIMITED, TICK_CAP, TIME }

const MAX_DEBT := 256.0

var worlds: Array[BatchWorld] = []
var forks: Array[BatchWorld] = []
var kind := "rain"
var bodies_n := 12
var horizon := 0
var dt := SimWorld.DT
var seed_base := 1000
var use_batch := true
var budget_mode: int = Budget.UNLIMITED
var tick_cap := 64
var time_budget_usec := 8000

# --- measured totals (real counters, never estimates) ---
var frames := 0
var total_ticks := 0            ## world-ticks executed
var total_body_steps := 0       ## sum over executed ticks of the world's body count
var step_usec_total := 0        ## wall-clock microseconds spent inside the step calls
var dropped_ticks := 0.0        ## debt discarded because it exceeded MAX_DEBT
var frame_usec := RollingStat.new(240)
var frame_world_ticks := RollingStat.new(240)
var _rr := 0


func all() -> Array[BatchWorld]:
	var out: Array[BatchWorld] = []
	out.append_array(worlds)
	out.append_array(forks)
	return out


func clear() -> void:
	for bw in worlds:
		bw.free_world()
	for bw in forks:
		bw.free_world()
	worlds.clear()
	forks.clear()


func clear_forks() -> void:
	for bw in forks:
		bw.free_world()
	forks.clear()


func build(n: int, p_kind: String, p_bodies: int, p_horizon: int, p_seed_base: int = 1000) -> void:
	clear()
	kind = p_kind
	bodies_n = p_bodies
	horizon = p_horizon
	seed_base = p_seed_base
	for i in n:
		var bw := BatchWorld.new()
		bw.id = i
		bw.kind = kind
		bw.bodies_n = bodies_n
		bw.seed_value = seed_base + i
		bw.world = BatchRecipes.build(kind, bodies_n, bw.seed_value, "w%d" % i)
		bw.initial_blob = bw.world.save_state()
		bw.start_hash = bw.world.state_hash()
		bw.horizon = horizon
		worlds.append(bw)


func get_by_id(id: int) -> BatchWorld:
	for bw in worlds:
		if bw.id == id:
			return bw
	return null


func set_rates(rates: Array) -> void:
	for i in worlds.size():
		var r: float = rates[i % rates.size()]
		worlds[i].rate = r
		worlds[i].paused = false


func reset_world(bw: BatchWorld) -> bool:
	return bw.reset()


## One scheduler frame. Returns {ticks, usec, rounds, unmet}.
func frame() -> Dictionary:
	var act := all()
	var n := act.size()
	var due := PackedInt32Array()
	due.resize(n)
	for i in n:
		var bw := act[i]
		bw.frame_ticks = 0
		if bw.paused or bw.rate <= 0.0 or bw.is_finished():
			bw.acc = 0.0
			continue
		bw.acc += bw.rate
		var d := int(floor(bw.acc))
		if bw.horizon > 0:
			d = mini(d, bw.horizon - bw.world.tick)
		bw.acc -= d
		due[i] = d
	var done := 0
	var rounds := 0
	var cap_left: int = tick_cap if budget_mode == Budget.TICK_CAP else (1 << 30)
	var t0 := Time.get_ticks_usec()
	var round_i := 0
	while n > 0:
		var batch: Array = []
		var idxs: Array[int] = []
		for k in n:
			var i := (k + _rr) % n
			if due[i] > round_i:
				batch.append(act[i].world)
				idxs.append(i)
		if batch.is_empty():
			break
		if batch.size() > cap_left:
			batch = batch.slice(0, cap_left)
			idxs = idxs.slice(0, cap_left)
		if batch.is_empty():
			break
		if use_batch:
			SimWorld.step_batch(batch, dt)
		else:
			for w in batch:
				(w as SimWorld).step(dt)
		for i in idxs:
			act[i].frame_ticks += 1
		done += batch.size()
		cap_left -= batch.size()
		rounds += 1
		round_i += 1
		if cap_left <= 0:
			break
		if budget_mode == Budget.TIME and Time.get_ticks_usec() - t0 >= time_budget_usec:
			break
	var elapsed := Time.get_ticks_usec() - t0
	var unmet := 0
	for i in n:
		var bw := act[i]
		var owed := due[i] - bw.frame_ticks
		if owed > 0:
			unmet += owed
			bw.acc += owed
			if bw.acc > MAX_DEBT:
				dropped_ticks += bw.acc - MAX_DEBT
				bw.acc = MAX_DEBT
		total_body_steps += bw.frame_ticks * bw.world.bodies.size()
	if n > 0:
		_rr = (_rr + 1) % n
	frames += 1
	total_ticks += done
	step_usec_total += elapsed
	frame_usec.push(elapsed)
	frame_world_ticks.push(done)
	return {"ticks": done, "usec": elapsed, "rounds": rounds, "unmet": unmet}


## Speculative branching: creates `k` worlds by the same recipe as `src`, copies
## the source's complete state into each (one save_state, k restore_state calls,
## which is what SimWorld.copy_state_from does per world), then applies a
## different action to each: an impulse of `magnitude` on the probe body, with the
## horizontal direction spread evenly over 360 degrees. The source is only read.
func fork(src: BatchWorld, k: int, magnitude: float = 7.0, fork_horizon: int = 240, fork_rate: float = 4.0) -> Array[BatchWorld]:
	clear_forks()
	var blob := src.world.save_state()
	for j in k:
		var f := BatchWorld.new()
		f.id = j
		f.group = "fork"
		f.parent_id = src.id
		f.kind = src.kind
		f.bodies_n = src.bodies_n
		f.seed_value = src.seed_value
		f.world = BatchRecipes.build(src.kind, src.bodies_n, src.seed_value, "fork%d" % j)
		f.world.restore_state(blob)
		f.world.tick = src.world.tick
		f.start_tick = src.world.tick
		f.start_hash = f.world.state_hash()
		f.initial_blob = blob
		var angle := 360.0 * j / k
		var dir := Vector3(cos(deg_to_rad(angle)), 0.35, sin(deg_to_rad(angle))).normalized()
		var probe := BatchRecipes.probe_body(f.world)
		f.probe_start = f.world.get_pos(probe)
		f.action = {"body": probe, "impulse": dir * magnitude, "angle_deg": angle}
		f.apply_action()
		f.horizon = src.world.tick + fork_horizon
		f.rate = fork_rate
		forks.append(f)
	return forks


func stepping_seconds() -> float:
	return step_usec_total / 1.0e6


## Aggregate throughput over the time actually spent inside step calls.
func ticks_per_second() -> float:
	return total_ticks / maxf(stepping_seconds(), 1.0e-9)


func body_steps_per_second() -> float:
	return total_body_steps / maxf(stepping_seconds(), 1.0e-9)
