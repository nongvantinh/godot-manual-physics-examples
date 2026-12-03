## PidCandidate: one (Kp, Ki, Kd) trial: its own world, its own controller
## state, and the online metric accumulators. It never touches any other world.
##
## Life cycle (driven by PidOptimizer or by PidCandidate.evaluate_gains):
##   begin(world, blob, scenario, gains)   restore the shared initial blob
##   loop:  pre_step(model)                run the controller; observe() records metrics
##          if not finished: the CALLER steps the world (single or batched)
##   result()                              metrics dictionary + objective
##
## Metrics are sampled at the START of every tick (t = k * dt, k = 0 ... H-1),
## i.e. the first sample is the initial error theta0.
class_name PidCandidate
extends RefCounted

const DT := 1.0 / 60.0
const RING := 30                 ## 0.5 s window for the steady-state error
const CONVERGED_TICKS := 45      ## 0.75 s at |err| < 0.5 % theta0 and |omega| < 0.005
const OMEGA_UNSTABLE := 15.0
const STALL_TICK := 240          ## after 4 s ...
const STALL_FRACTION := 0.3      ## ... an error still above 30 % of the step is "stalled" and the run stops

var gains := Vector3.ZERO
var tag := ""
var world: SimWorld
var state: SpacecraftState
var scenario: Dictionary
var k := 0                       ## index of the next sample
var steps := 0                   ## physics steps taken
var finished := false
var reason := ""                 ## "horizon" | "converged" | "unstable"
var record_traj := true

var _iae := 0.0
var _itae := 0.0
var _effort := 0.0
var _theta_max := 0.0
var _omega_max := 0.0
var _peak_after := 0.0
var _first_in := -1
var _last_out := -1
var _conv := 0
var _ring := PackedFloat64Array()
var _th_now := 0.0
var _thrust_now := 0.0
var _finite := true
var curve := PackedVector2Array()   ## (t, error angle) every 2nd tick
var traj := PackedFloat32Array()    ## attitude quaternion (x,y,z,w) every 2nd tick


## Restores the shared initial blob into `p_world` and resets the controller.
func begin(p_world: SimWorld, blob: PackedByteArray, p_scenario: Dictionary, p_gains: Vector3, p_tag: String = "") -> bool:
	world = p_world
	scenario = p_scenario
	gains = p_gains
	tag = p_tag
	var ok := world.restore_state(blob)
	state = SpacecraftState.new()
	state.target_q = scenario["target"]
	k = 0
	steps = 0
	finished = false
	reason = ""
	_iae = 0.0
	_itae = 0.0
	_effort = 0.0
	_theta_max = 0.0
	_omega_max = 0.0
	_peak_after = 0.0
	_first_in = -1
	_last_out = -1
	_conv = 0
	_ring.resize(RING)
	_ring.fill(0.0)
	_th_now = 0.0
	_thrust_now = 0.0
	_finite = true
	curve = PackedVector2Array()
	traj = PackedFloat32Array()
	return ok


func pre_step(model: SpacecraftModel) -> void:
	SpacecraftSim.pre_step(model, world, state, gains)
	_observe()


func _observe() -> void:
	var th := state.err_angle
	var om := state.omega_len
	var t := k * DT
	var th0: float = scenario["theta0"]
	var band: float = scenario["band"]
	if not (is_finite(th) and is_finite(om)):
		_finite = false
		finished = true
		reason = "unstable"
		return
	_iae += th * DT
	_itae += t * th * DT
	_effort += state.thrust_sum * DT
	_theta_max = maxf(_theta_max, th)
	_omega_max = maxf(_omega_max, om)
	_ring[k % RING] = th
	_th_now = th
	_thrust_now = state.thrust_sum
	if th > band * th0:
		_last_out = k
	elif _first_in < 0:
		_first_in = k
	if _first_in >= 0:
		_peak_after = maxf(_peak_after, th)
	if k % 2 == 0:
		curve.append(Vector2(t, th))
		if record_traj:
			var q := state.att
			traj.append(q.x)
			traj.append(q.y)
			traj.append(q.z)
			traj.append(q.w)
	if om > OMEGA_UNSTABLE:
		finished = true
		reason = "unstable"
		return
	if th < 0.005 * th0 and om < 0.005:
		_conv += 1
	else:
		_conv = 0
	if _conv >= CONVERGED_TICKS:
		finished = true
		reason = "converged"
		return
	if k == STALL_TICK and th > STALL_FRACTION * th0:
		finished = true
		reason = "stalled"
		return
	k += 1
	if k >= int(scenario["horizon"]):
		finished = true
		reason = "horizon"


func result() -> Dictionary:
	var horizon: int = scenario["horizon"]
	var th0: float = scenario["theta0"]
	var band: float = scenario["band"]
	var big_t := horizon * DT
	var iae := _iae
	var itae := _itae
	var effort := _effort
	var sse := _th_now
	var settled := false
	if reason == "converged" or reason == "stalled":
		# Frozen-tail extrapolation: the remaining time is spent at the last
		# error and thrust. Documented in the README.
		var t_end := (k + 1) * DT
		itae += _th_now * (big_t * big_t - t_end * t_end) * 0.5
		iae += _th_now * (big_t - t_end)
		effort += _thrust_now * (big_t - t_end)
		settled = reason == "converged"
	elif reason == "horizon":
		var s := 0.0
		for i in RING:
			s += _ring[i]
		sse = s / RING
		settled = _last_out <= horizon - 1 - RING
	var stable := _finite and reason != "unstable"
	var peak_over := _peak_after if (_first_in >= 0 and _peak_after > band * th0) else 0.0
	var m := {
		"gains": gains,
		"theta0": th0,
		"finite": _finite,
		"stable": stable,
		"settled": settled and stable,
		"settling_time": (_last_out + 1) * DT if (settled and stable) else big_t,
		"rise_time": _first_in * DT if _first_in >= 0 else big_t,
		"overshoot": peak_over / th0,
		"sse": sse,
		"iae": iae,
		"itae": itae,
		"effort": effort,
		"theta_max": _theta_max,
		"omega_max": _omega_max,
		"reason": reason,
		"ticks": steps,
		"samples": k + 1 if reason != "horizon" else k,
	}
	m["objective"] = PidObjective.score(m)
	return m


## Convenience used by the tests and the README measurements: evaluates one
## gains vector in a fresh world, returns {metrics, curve, traj, usec}.
## `batch_with` optionally adds other gains to the same step_batch call.
static func evaluate_gains(model: SpacecraftModel, scenario: Dictionary, blob: PackedByteArray, g: Vector3, batch_with: Array = [], batched: bool = true) -> Dictionary:
	var all_gains: Array = [g]
	all_gains.append_array(batch_with)
	var cands: Array[PidCandidate] = []
	for gi in all_gains:
		var c := PidCandidate.new()
		c.begin(SpacecraftSim.new_world("eval", model.cfg), blob, scenario, gi)
		cands.append(c)
	var t0 := Time.get_ticks_usec()
	while true:
		var active: Array = []
		for c in cands:
			if not c.finished:
				c.pre_step(model)
				if not c.finished:
					active.append(c.world)
					c.steps += 1
		if active.is_empty():
			break
		if batched:
			SimWorld.step_batch(active)
		else:
			for w in active:
				(w as SimWorld).step()
	var usec := Time.get_ticks_usec() - t0
	var first := cands[0]
	var out := {"metrics": first.result(), "curve": first.curve, "traj": first.traj, "usec": usec,
		"all": cands.map(func(c): return c.result())}
	for c in cands:
		c.world.free_world()
	return out
