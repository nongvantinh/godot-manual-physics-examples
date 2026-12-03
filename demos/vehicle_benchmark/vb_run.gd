## VbRun: one scripted test scenario running in one world.
##
## A run owns (or adopts) a SimWorld built by VbTrack.build, a VbVehicle, a
## controller (the "scripted driver") and an observer that extracts the metrics.
## The per-tick protocol is the same everywhere:
##
##     run.pre_tick()      choose the input, apply the vehicle forces
##     world.step()        (or SimWorld.step_batch for many runs at once)
##     run.post_tick()     observe, check the finish condition
##
## Inputs are data: every tick's (throttle, brake, steer) is recorded into
## `inputs`. A run created with {"replay": inputs} replays exactly those inputs,
## so a recorded automated run can be replayed as a ghost, or reproduced bit for
## bit in another world. Nothing in the tick reads the keyboard or the clock.
class_name VbRun
extends RefCounted

const SCENARIOS := ["accel", "brake", "top", "corner", "slalom", "stability", "bump"]
const NAMES := {
	"accel": "0-100 km/h", "brake": "Brake 100-0", "top": "Top speed (20 s)", "corner": "Constant radius",
	"slalom": "Slalom", "stability": "Step steer", "bump": "Bump strip",
}
## Upper bounds of the run length in ticks, used for the progress estimate.
const NOMINAL_TICKS := {"accel": 560, "brake": 360, "top": 1260, "corner": 1700, "slalom": 1200, "stability": 360, "bump": 900}

const SETTLE_TICKS := 60         ## 1 s at rest so the suspension settles before every scenario
const V100 := 100.0 / 3.6
const STEP_STEER_DEG := 4.0
const STEP_SPEED := 80.0 / 3.6
const STEP_TIME := 1.0
const STEP_DURATION := 5.0
const TOP_DURATION := 20.0
const SERIES_EVERY := 3          ## record speed every 3 ticks (20 Hz)
const G := 9.8

var id := "accel"
var cfg: VbConfig
var world: SimWorld
var owns_world := true
var lay: Dictionary
var veh: VbVehicle
var tick := 0
var t := 0.0                     ## scenario time since the end of the settle phase
var done := false
var finished := false
var manual := false              ## true: the caller supplies the input every tick (human driver)
var inputs := PackedVector3Array()
var replay := PackedVector3Array()
var replaying := false
var record_traj := false
var traj := PackedVector3Array()
var metrics: Dictionary = {}
var series := PackedVector2Array()   ## (t, speed km/h) at 20 Hz
var final_hash := ""
var final_capture: Dictionary = {}
var model_usec := 0              ## time spent in vehicle forces + controller + observer
var step_usec := 0               ## this run's (apportioned) share of the world step cost
var last_input := Vector3.ZERO

# ---- controller / observer scratch state (deterministic, reset per run) ----
var _p0 := Vector3.ZERO
var _prev_v := 0.0
var _prev_disp := 0.0
var _prev_vy := 0.0
var _integ := 0.0
var _yaw := PackedFloat32Array()
var _ay_hist := [0.0, 0.0, 0.0]
var _ema_lat := 0.0
var _lat_g := 0.0
var _max_v := 0.0
var _min_up := 1.0
var _peak_ay := 0.0
var _last_exceed := -1.0
var _t_pass := -1.0
var _t_gate0 := -1.0
var _start_yaw := 0.0
var _v0 := 0.0


## opts: world (SimWorld to adopt, with `lay`), lay, veh (VbVehicle to reuse), replay (PackedVector3Array),
##       record_traj (bool), ramp (bool), manual (bool)
static func start(p_id: String, p_cfg: VbConfig, opts: Dictionary = {}) -> VbRun:
	var r := VbRun.new()
	r.id = p_id
	r.cfg = p_cfg.duplicate()
	if opts.has("world"):
		r.world = opts["world"]
		r.lay = opts["lay"]
		r.owns_world = false
	else:
		r.world = SimWorld.new("bench_%s_%s" % [p_id, p_cfg.label])
		r.lay = VbTrack.build(r.world, r.cfg, opts.get("ramp", false))
		r.world.commit()
	r.veh = opts["veh"] if opts.has("veh") else VbVehicle.new(r.cfg, r.lay["car"])
	r.manual = opts.get("manual", false)
	r.record_traj = opts.get("record_traj", false)
	if opts.has("replay"):
		r.replay = opts["replay"]
		r.replaying = true
	r._place()
	return r


## Start pose and initial speed of each scenario (equivalent initial conditions in every world).
func _place() -> void:
	var x := 0.0
	var z := 0.0
	var yaw := 0.0
	_v0 = 0.0
	match id:
		"accel", "top":
			x = VbTrack.LANE_ACCEL_X
		"brake":
			x = VbTrack.LANE_BRAKE_X
			_v0 = V100
		"corner":
			x = VbTrack.CIRCLE_CENTER.x
			z = VbTrack.CIRCLE_CENTER.z + VbTrack.CIRCLE_R
			yaw = -PI * 0.5
			_v0 = 6.0
		"slalom":
			x = VbTrack.SLALOM_X
			_v0 = slalom_speed(cfg)
		"stability":
			x = VbTrack.STAB_X
			_v0 = STEP_SPEED
		"bump":
			x = VbTrack.BUMP_X
			_v0 = 10.0
	_start_yaw = yaw
	VbTrack.reset_cones(world, lay)
	VbTrack.place_car(world, lay, cfg, x, z, yaw)
	veh.reset_state()


func owns_world_free() -> void:
	if owns_world and world and not world.freed:
		world.free_world()


# --------------------------------------------------------------- tick ---

func pre_tick(manual_input: Vector3 = Vector3.ZERO) -> void:
	var t0 := Time.get_ticks_usec()
	if tick == SETTLE_TICKS:
		_begin_phase()
	var inp := Vector3.ZERO
	if tick < SETTLE_TICKS:
		inp = Vector3.ZERO
	elif replaying:
		inp = replay[tick] if tick < replay.size() else Vector3(0.0, 1.0, 0.0)
	elif manual:
		inp = manual_input
	else:
		inp = _controller()
	last_input = inp
	if not replaying:
		inputs.append(inp)
	veh.apply(world, inp)
	model_usec += Time.get_ticks_usec() - t0


func post_tick() -> void:
	var t0 := Time.get_ticks_usec()
	tick += 1
	if record_traj:
		traj.append(world.get_pos(veh.body))
	if tick > SETTLE_TICKS and not done:
		t = (tick - SETTLE_TICKS) * SimWorld.DT
		_observe()
		if replaying and tick >= replay.size():
			done = true
	if done and not finished:
		_finish()
	model_usec += Time.get_ticks_usec() - t0


## Runs the scenario to completion alone, one world.step() per tick.
func run_alone() -> void:
	while not done:
		pre_tick()
		world.step()
		step_usec += world.last_step_usec
		post_tick()


func wall_usec() -> int:
	return model_usec + step_usec


func _begin_phase() -> void:
	var xf := world.get_xform(veh.body)
	_p0 = xf.origin
	if _v0 > 0.0:
		world.set_vel(veh.body, -xf.basis.z * _v0)
	_prev_v = _v0
	_prev_disp = 0.0
	_prev_vy = 0.0
	_integ = 0.0


func _speed() -> float:
	var v: Vector3 = world.get_vel(veh.body)
	return Vector2(v.x, v.z).length()


# ------------------------------------------------------------ controllers ---

func _speed_pi(target: float) -> Vector2:
	var vf: float = world.get_vel(veh.body).dot(-world.get_xform(veh.body).basis.z)
	var e := target - vf
	_integ = clampf(_integ + e * SimWorld.DT, -3.0, 3.0)
	var u := 0.45 * e + 0.25 * _integ
	var brake := clampf((-u - 0.15) * 0.6, 0.0, 1.0)
	return Vector2(clampf(u, 0.0, 1.0), brake)


## Pure pursuit: steering input (+ = right) toward a target point.
func _pursuit(target: Vector3) -> float:
	var xf := world.get_xform(veh.body)
	var fwd := -xf.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var right := fwd.cross(Vector3.UP)
	var to := target - xf.origin
	var lf := to.dot(fwd)
	var lr := to.dot(right)
	var ld := maxf(sqrt(lf * lf + lr * lr), 0.5)
	var alpha := atan2(lr, lf)
	var delta := atan(2.0 * VbVehicle.WHEELBASE * sin(alpha) / ld)
	return clampf(rad_to_deg(delta) / maxf(VbVehicle.steer_limit(cfg, _speed()), 1.0), -1.0, 1.0)


## The scripted driver knows the car's grip: it aims for 85 % of the lateral
## acceleration the tyres can give on the sharpest part of the slalom path.
static func slalom_speed(c: VbConfig) -> float:
	var kappa := VbTrack.SLALOM_AMP * pow(PI / VbTrack.SLALOM_SPACING, 2.0)
	return clampf(sqrt(0.85 * c.tyre_mu * G / kappa), 8.0, 24.0)


static func slalom_path_x(z: float) -> float:
	var ramp := clampf((VbTrack.SLALOM_Z0 + 40.0 - z) / 40.0, 0.0, 1.0)
	ramp = ramp * ramp * (3.0 - 2.0 * ramp)
	return VbTrack.SLALOM_X + VbTrack.SLALOM_AMP * ramp * cos(PI * (VbTrack.SLALOM_Z0 - z) / VbTrack.SLALOM_SPACING)


func _controller() -> Vector3:
	var pi := Vector2.ZERO
	var steer := 0.0
	match id:
		"accel", "top":
			return Vector3(1.0, 0.0, 0.0)
		"brake":
			return Vector3(0.0, 1.0, 0.0)
		"corner":
			pi = _speed_pi(6.0 + 0.8 * t)
			var p := world.get_pos(veh.body)
			var rel := Vector2(p.x - VbTrack.CIRCLE_CENTER.x, p.z - VbTrack.CIRCLE_CENTER.z)
			var phi := atan2(rel.y, rel.x) - maxf(5.0, 0.5 * _speed()) / VbTrack.CIRCLE_R
			var tgt := VbTrack.CIRCLE_CENTER + Vector3(cos(phi), 0.0, sin(phi)) * VbTrack.CIRCLE_R
			steer = _pursuit(tgt)
		"slalom":
			pi = _speed_pi(slalom_speed(cfg))
			var p2 := world.get_pos(veh.body)
			var zt := p2.z - maxf(6.0, 0.7 * _speed())
			steer = _pursuit(Vector3(slalom_path_x(zt), 0.0, zt))
		"stability":
			pi = _speed_pi(STEP_SPEED)
			if t >= STEP_TIME:
				steer = clampf(STEP_STEER_DEG / maxf(VbVehicle.steer_limit(cfg, _speed()), 1.0), -1.0, 1.0)
		"bump":
			pi = _speed_pi(10.0)
	return Vector3(pi.x, pi.y, steer)


# ---------------------------------------------------------------- observer ---

func _observe() -> void:
	var xf := world.get_xform(veh.body)
	var p := xf.origin
	var vel: Vector3 = world.get_vel(veh.body)
	var v := Vector2(vel.x, vel.z).length()
	var disp := Vector2(p.x - _p0.x, p.z - _p0.z).length()
	var up := xf.basis.y.y
	_min_up = minf(_min_up, up)
	_max_v = maxf(_max_v, v)
	if (tick - SETTLE_TICKS) % SERIES_EVERY == 0:
		series.append(Vector2(t, v * 3.6))
	match id:
		"accel":
			if v >= V100:
				var f := (V100 - _prev_v) / maxf(v - _prev_v, 1e-9)
				metrics["t_0_100"] = (t - SimWorld.DT) + f * SimWorld.DT
				metrics["dist_0_100"] = _prev_disp + f * (disp - _prev_disp)
				done = true
			elif t > 30.0:
				metrics["t_0_100"] = -1.0
				metrics["dist_0_100"] = -1.0
				done = true
		"brake":
			if v < 0.1 or t > 20.0:
				metrics["brake_dist"] = disp
				metrics["brake_time"] = t
				done = true
		"top":
			if t >= TOP_DURATION:
				metrics["top_kmh"] = _max_v * 3.6
				metrics["top_dist"] = disp
				done = true
		"corner":
			var rel := Vector2(p.x - VbTrack.CIRCLE_CENTER.x, p.z - VbTrack.CIRCLE_CENTER.z)
			var e := rel.length() - VbTrack.CIRCLE_R
			var ang: Vector3 = world.get_ang_vel(veh.body)
			_ema_lat = lerpf(_ema_lat, absf(ang.y) * v, 1.0 / 18.0)
			if absf(e) < 2.5:
				_lat_g = maxf(_lat_g, _ema_lat / G)
			var why := ""
			if up < 0.5:
				why = "rolled"
			elif absf(e) > 3.0:
				why = "slid"
			elif t > 40.0:
				why = "limit of test"
			if why != "":
				metrics["lat_g"] = _lat_g
				metrics["limit_kmh"] = v * 3.6
				metrics["corner_end"] = why
				metrics["rolled"] = up < 0.5
				done = true
		"slalom":
			var zl := VbTrack.SLALOM_Z0 - (VbTrack.SLALOM_COUNT - 1) * VbTrack.SLALOM_SPACING
			if _t_gate0 < 0.0 and p.z < VbTrack.SLALOM_Z0:
				_t_gate0 = t
			var rolled := up < 0.5
			if p.z < zl - 12.0 or t > 40.0 or rolled:
				var ok := p.z < zl - 12.0 and not rolled
				var t_end := t - (12.0 / maxf(v, 1.0))
				metrics["slalom_t"] = (t_end - _t_gate0) if ok else -1.0
				metrics["cones_hit"] = VbTrack.cones_hit(world, lay)
				metrics["rolled"] = rolled
				done = true
		"stability":
			var ang2: Vector3 = world.get_ang_vel(veh.body)
			_yaw.append(ang2.y)
			if t >= STEP_DURATION:
				_finish_stability()
				done = true
		"bump":
			var vy: float = vel.y
			var ay := (vy - _prev_vy) / SimWorld.DT
			_ay_hist.pop_front()
			_ay_hist.append(ay)
			var ay_f := absf(_ay_hist[0] + _ay_hist[1] + _ay_hist[2]) / 3.0
			var z_first := VbTrack.BUMP_Z0 + 3.0
			var z_last := VbTrack.BUMP_Z0 - (VbTrack.BUMP_COUNT - 1) * VbTrack.BUMP_SPACING
			if p.z < z_first and t > 0.2:
				_peak_ay = maxf(_peak_ay, ay_f)
			if p.z < z_last - 1.5:
				if _t_pass < 0.0:
					_t_pass = t
				if absf(vy) > 0.08:
					_last_exceed = t
			if p.z < z_last - 50.0 or t > 20.0:
				metrics["bump_peak_g"] = _peak_ay / G
				var settle := 0.0
				if _last_exceed > 0.0:
					settle = maxf(0.0, _last_exceed - _t_pass)
				metrics["bump_settle_s"] = settle
				done = true
	_prev_v = v
	_prev_disp = disp
	_prev_vy = vel.y


func _finish_stability() -> void:
	var n := _yaw.size()
	var win := int(0.75 / SimWorld.DT)
	var ss := 0.0
	for i in range(n - win, n):
		ss += absf(_yaw[i])
	ss /= win
	var i0 := int(STEP_TIME / SimWorld.DT)
	var peak := 0.0
	var t_rise := -1.0
	for i in range(i0, n):
		var y := absf(_yaw[i])
		peak = maxf(peak, y)
		if t_rise < 0.0 and y >= 0.9 * ss:
			t_rise = (i - i0) * SimWorld.DT
	metrics["yaw_ss"] = ss
	metrics["yaw_peak"] = peak
	metrics["yaw_overshoot_pct"] = maxf(0.0, (peak / maxf(ss, 1e-6) - 1.0) * 100.0)
	metrics["yaw_rise_s"] = t_rise
	metrics["rolled"] = _min_up < 0.5
	metrics["min_up"] = _min_up


func _finish() -> void:
	finished = true
	if series.size() > 8:
		var best := 0.0
		for i in range(2, series.size() - 2):
			var a := (series[i + 2].y - series[i - 2].y) / 3.6 / ((series[i + 2].x - series[i - 2].x))
			best = maxf(best, absf(a))
		metrics["peak_long_g"] = best / G
	metrics["ticks"] = tick
	metrics["sim_seconds"] = tick * SimWorld.DT
	final_hash = world.state_hash()
	final_capture = world.capture()


## Long-term record of a finished run (the world may already be freed).
func result() -> Dictionary:
	return {
		"id": id, "config": cfg.label, "metrics": metrics.duplicate(), "ticks": tick,
		"final_hash": final_hash, "wall_usec": wall_usec(), "model_usec": model_usec, "step_usec": step_usec,
		"inputs": inputs, "series": series,
	}


## Acceleration (m/s^2) from the 20 Hz speed series, central difference over ~0.3 s.
static func accel_series(speed_series: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(2, speed_series.size() - 2):
		var dt := speed_series[i + 2].x - speed_series[i - 2].x
		out.append(Vector2(speed_series[i].x, (speed_series[i + 2].y - speed_series[i - 2].y) / 3.6 / dt))
	return out
