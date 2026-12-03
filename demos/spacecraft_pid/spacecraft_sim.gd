## SpacecraftSim: the simulation core of the demo (no scene tree needed).
##
##   build_ship(world, cfg)          the ship recipe: one compound rigid body
##   pre_step(model, world, state, gains, inputs)
##                                   one controller tick: apply inputs, run the
##                                   PID, allocate thrusters, apply forces
##   the caller then steps the world (SimWorld.step) or many worlds at once
##   (SimWorld.step_batch). The two are bit-identical in this engine build, so
##   live flight and candidate evaluation run exactly the same gameplay code.
##
## Engine calls used here: body_set_param (MASS, INERTIA, CENTER_OF_MASS),
## body_apply_force (per thruster, at an offset), body_apply_impulse,
## body_get_state / body_set_state.
class_name SpacecraftSim
extends RefCounted

const DT := 1.0 / 60.0

## Pitch/yaw/roll in degrees -> world attitude. Yaw about Y, pitch about X, roll about Z.
static func attitude_from_ypr(yaw_deg: float, pitch_deg: float, roll_deg: float) -> Quaternion:
	return Quaternion.from_euler(Vector3(deg_to_rad(pitch_deg), deg_to_rad(yaw_deg), deg_to_rad(roll_deg)))


## The fixed test scenario every candidate (and the live-gain baseline) flies:
## the ship starts level but tumbling, and the commanded attitude is a large
## step. It is independent of the live target so results stay comparable.
static func default_scenario() -> Dictionary:
	var target := attitude_from_ypr(60.0, 25.0, -35.0)
	return {
		"omega0": Vector3(0.30, -0.45, 0.35),   # rad/s initial tumble (world == body at identity)
		"target": target,
		"theta0": 2.0 * acos(minf(1.0, absf(target.w))),   # rad, size of the step from level
		"horizon": 420,                          # ticks (7 s)
		"band": 0.02,                            # 2% settling band
	}


# ------------------------------------------------------------------ recipe ---

## Adds the ship to `world` and returns its ordinal (always 0). Same function for
## every world, so any two ships built from the same config are structurally
## identical and can exchange state blobs.
static func build_ship(world: SimWorld, cfg: SpacecraftConfig, at: Vector3 = Vector3.ZERO) -> int:
	var mods := cfg.modules()
	var mp := cfg.mass_properties()
	var m0: Dictionary = mods[0]
	var i := world.add_body(m0["kind"], m0["size"], at, PhysicsServer3D.BODY_MODE_RIGID, {
		"mass": mp["mass"], "linear_damp": 0.0, "angular_damp": 0.0, "can_sleep": false,   # keep the ship awake so applied forces always act
		"shape_offset": m0["xform"], "color": m0["color"], "tag": "ship", "friction": 0.0})
	for k in range(1, mods.size()):
		var m: Dictionary = mods[k]
		world.add_shape_to(i, m["kind"], m["size"], m["xform"])
	# Explicit mass properties. The shapes alone would give Jolt a uniform-density
	# compound; the configured ship has modules of very different masses and a
	# ballast pod, so mass, centre of mass and the (diagonal) inertia are set.
	var b := world.bodies[i]
	PhysicsServer3D.body_set_param(b, PhysicsServer3D.BODY_PARAM_MASS, mp["mass"])
	PhysicsServer3D.body_set_param(b, PhysicsServer3D.BODY_PARAM_INERTIA, mp["inertia"])
	PhysicsServer3D.body_set_param(b, PhysicsServer3D.BODY_PARAM_CENTER_OF_MASS, mp["com"])
	var colors: Array = []
	for m in mods:
		colors.append(m["color"])
	world.body_info[i]["module_colors"] = colors
	world.body_info[i]["module_names"] = mods.map(func(m): return m["name"])
	return i


## A fresh world with the ship, committed (ready for save_state / stepping).
static func new_world(label: String, cfg: SpacecraftConfig) -> SimWorld:
	var w := SimWorld.new(label, Vector3.ZERO)
	build_ship(w, cfg)
	w.commit()
	return w


## The initial conditions of the evaluation scenario, built ONCE and saved as a
## blob (space_save_state). Every candidate world restores this same blob.
static func make_initial_blob(cfg: SpacecraftConfig, scenario: Dictionary) -> PackedByteArray:
	var tmpl := new_world("template", cfg)
	tmpl.set_ang_vel(0, scenario["omega0"])
	var blob := tmpl.save_state()
	tmpl.free_world()
	return blob


# ------------------------------------------------------------- control law ---

## Attitude error as a rotation vector in the BODY frame (rad). `out[1]` = angle.
static func attitude_error(q: Quaternion, target: Quaternion) -> Array:
	var qe := q.inverse() * target
	if qe.w < 0.0:
		qe = Quaternion(-qe.x, -qe.y, -qe.z, -qe.w)
	var v := Vector3(qe.x, qe.y, qe.z)
	var s := v.length()
	var ang := 2.0 * atan2(s, qe.w)
	var e := v * (ang / s) if s > 1e-9 else v * 2.0
	return [e, ang]


static func _apply_inputs(world: SimWorld, st: SpacecraftState, inputs: Dictionary) -> void:
	if inputs.has("target"):
		st.target_q = inputs["target"]
		st.mode = SpacecraftState.Mode.HOLD
		st.first = true
	if inputs.has("target_pos"):
		st.target_pos = inputs["target_pos"]
	if inputs.get("detumble", false):
		st.mode = SpacecraftState.Mode.DETUMBLE
		st.integ = Vector3.ZERO
		st.first = true
	if inputs.get("reset_integrators", false):
		st.integ = Vector3.ZERO
		st.pos_integ = Vector3.ZERO
	if inputs.has("spin"):
		world.set_ang_vel(0, world.get_ang_vel(0) + (inputs["spin"] as Vector3))
	if inputs.has("impulse"):
		world.apply_impulse(0, inputs["impulse"], inputs.get("impulse_at", Vector3.ZERO))


## One controller tick. Reads the body state, runs the PID, allocates thrusters,
## spools the thrusters and applies body_apply_force at each thruster offset.
## Does not step the world.
static func pre_step(model: SpacecraftModel, world: SimWorld, st: SpacecraftState, gains: Vector3, inputs: Dictionary = {}) -> void:
	if not inputs.is_empty():
		_apply_inputs(world, st, inputs)
	var body := world.bodies[0]
	var xf: Transform3D = PhysicsServer3D.body_get_state(body, PhysicsServer3D.BODY_STATE_TRANSFORM)
	var wv: Vector3 = PhysicsServer3D.body_get_state(body, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
	var basis := xf.basis
	var inv_b := basis.transposed()
	var q := basis.get_rotation_quaternion()

	# --- attitude error (quaternion difference, expressed in the body frame)
	var qe := q.inverse() * st.target_q
	if qe.w < 0.0:
		qe = Quaternion(-qe.x, -qe.y, -qe.z, -qe.w)
	var vv := Vector3(qe.x, qe.y, qe.z)
	var s := vv.length()
	var ang := 2.0 * atan2(s, qe.w)
	var e := vv * (ang / s) if s > 1e-9 else vv * 2.0

	var acc := Vector3.ZERO     # commanded angular acceleration, rad/s^2
	if st.mode == SpacecraftState.Mode.DETUMBLE:
		acc = -SpacecraftModel.DETUMBLE_KD * (inv_b * wv)
		st.first = true
		if wv.length() < SpacecraftModel.DETUMBLE_DONE:
			st.mode = SpacecraftState.Mode.HOLD
			st.target_q = q
			st.integ = Vector3.ZERO
			acc = Vector3.ZERO
	else:
		if st.first:
			st.prev_err = e          # re-seed so a target step causes no derivative kick
			st.d_filt = Vector3.ZERO
			st.first = false
		var de := (e - st.prev_err) / DT
		st.d_filt += (de - st.d_filt) * model.d_alpha
		st.prev_err = e
		if ang < SpacecraftModel.I_SEPARATION:
			var lim := SpacecraftModel.I_LIMIT
			st.integ = (st.integ + e * DT).clamp(Vector3(-lim, -lim, -lim), Vector3(lim, lim, lim))
		acc = gains.x * e + gains.z * st.d_filt + gains.y * st.integ
	var tau := acc * model.j_ref      # N*m, body frame (stock-ship inertia scaling)

	# --- optional position hold -> body-frame force request
	var f_body := Vector3.ZERO
	if model.cfg.position_hold:
		var ep := st.target_pos - xf.origin
		var vel: Vector3 = PhysicsServer3D.body_get_state(body, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
		st.pos_integ = (st.pos_integ + ep * DT).limit_length(5.0)
		var a_w := (SpacecraftModel.POS_KP * ep - SpacecraftModel.POS_KD * vel + SpacecraftModel.POS_KI * st.pos_integ).limit_length(SpacecraftModel.POS_ACC_MAX)
		f_body = inv_b * (a_w * model.m_ref)

	# --- thruster allocation, spool-up, force application
	var fw := SpacecraftModel.FORCE_W
	model.allocate(f_body.x * fw, f_body.y * fw, f_body.z * fw, tau.x, tau.y, tau.z, st.cmd)
	var tot := 0.0
	var alpha := model.lag_alpha
	for j in SpacecraftModel.N:
		var th: float = st.thrust[j]
		th += (st.cmd[j] - th) * alpha
		st.thrust[j] = th
		if th > 1e-6:
			tot += th
			# Force at an offset: both vectors are expressed in the world frame,
			# the offset is measured from the body origin (verified in the tests).
			PhysicsServer3D.body_apply_force(body, basis * (model.dir[j] * (th * model.eff[j])), basis * model.pos[j])
	st.att = q
	st.err_angle = ang
	st.omega_len = wv.length()
	st.thrust_sum = tot
	st.tick += 1
