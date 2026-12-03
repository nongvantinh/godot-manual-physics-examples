## SpacecraftState: the gameplay state of one ship, stored next to (but not
## inside) its physics state. A snapshot of a ship is
##   { physics_blob (SimWorld.save_state), SpacecraftState.duplicate_state() }
## and restoring only one of the two is a bug: the PID integrators and the
## thruster spool-up values decide the next forces just like velocities do.
class_name SpacecraftState
extends RefCounted

enum Mode { HOLD, DETUMBLE }

# --- controller state ---------------------------------------------------------
var mode: int = Mode.HOLD
var target_q := Quaternion.IDENTITY     ## commanded attitude (world frame)
var target_pos := Vector3.ZERO          ## used only when position hold is on
var integ := Vector3.ZERO               ## attitude error integral (body frame, rad*s)
var prev_err := Vector3.ZERO            ## previous attitude error (body frame, rad)
var d_filt := Vector3.ZERO              ## filtered error derivative (rad/s)
var pos_integ := Vector3.ZERO           ## position-hold integral
var first := true                       ## true -> prev_err is re-seeded (no derivative kick)
# --- actuator state -------------------------------------------------------------
var thrust := PackedFloat64Array()      ## current (spooled) thrust per thruster, N
var tick := 0                           ## controller ticks executed
# --- outputs of the last pre_step (derived, recomputed every tick) ------------
var err_angle := 0.0                    ## rad, angle between attitude and target
var att := Quaternion.IDENTITY          ## attitude read at the start of the tick
var omega_len := 0.0                    ## rad/s
var thrust_sum := 0.0                   ## sum of thrust actually applied this tick, N
var cmd := PackedFloat64Array()         ## last allocation output (scratch)


func _init() -> void:
	thrust.resize(SpacecraftModel.N)
	cmd.resize(SpacecraftModel.N)


func duplicate_state() -> SpacecraftState:
	var s := SpacecraftState.new()
	s.mode = mode
	s.target_q = target_q
	s.target_pos = target_pos
	s.integ = integ
	s.prev_err = prev_err
	s.d_filt = d_filt
	s.pos_integ = pos_integ
	s.first = first
	s.thrust = thrust.duplicate()
	s.tick = tick
	s.att = att
	s.err_angle = err_angle
	s.omega_len = omega_len
	s.thrust_sum = thrust_sum
	return s


## Bit-level fingerprint of the controller + actuator state (16 hex chars).
func hash_state() -> String:
	var f := PackedFloat64Array([
		float(mode), target_q.x, target_q.y, target_q.z, target_q.w,
		target_pos.x, target_pos.y, target_pos.z, integ.x, integ.y, integ.z,
		prev_err.x, prev_err.y, prev_err.z, d_filt.x, d_filt.y, d_filt.z,
		pos_integ.x, pos_integ.y, pos_integ.z, 1.0 if first else 0.0, float(tick)])
	f.append_array(thrust)
	return StateCompare.hash_bytes(f.to_byte_array())
