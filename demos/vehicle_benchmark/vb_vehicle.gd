## VbVehicle: a custom raycast vehicle on a server-level rigid chassis.
##
## Why not VehicleBody3D?
##   * VehicleBody3D is a scene node. In a manually stepped space its transform
##     reaches the node one step late (nodes only sync when the space flushes
##     its queries), so a controller reading it would act on stale data.
##   * It needs a scene tree (and a World3D) for every simulated world, which is
##     exactly what an off-screen benchmark wants to avoid: dozens of throw-away
##     worlds, each built from the same recipe, none of them in the tree.
##   * It hides the force model. A benchmark must be able to state exactly what
##     the tyres, springs and engine did, and a determinism test must be able to
##     replay the same inputs. Plain GDScript on top of PhysicsServer3D runs
##     identically live and off-screen, and every force is visible below.
##
## Model (evaluated once per tick, before the world is stepped, on THE same
## world the chassis lives in):
##   1. every wheel casts a suspension ray with world.raycast() (collision mask
##      = ground layer only, so cones and the chassis are never hit);
##   2. spring-damper force along the ground normal, never pulling (>= 0), plus a
##      stiff bump stop at the end of the travel;
##   3. tyre forces in the ground plane: drive / brake (longitudinal) and slip
##      based lateral grip, clamped together by a friction circle (mu * load);
##   4. steering angle follows the target at a limited rate and a speed
##      dependent lock; engine force follows a power curve with a speed limiter;
##   5. aerodynamic drag acts at the centre of mass.
## All forces are applied with body_apply_force (cleared by the engine after the
## step) at the contact points, so weight transfer and body roll emerge from
## the rigid-body solver, not from a formula.
##
## Gameplay state (not part of the physics blob, must be saved with it):
## steer_deg and wheel_spin. Everything else is recomputed every tick.
class_name VbVehicle
extends RefCounted

const WHEEL_RADIUS := 0.32
const REST_LEN := 0.30           ## suspension travel (m)
const MOUNT_Y := -0.10           ## suspension mount height relative to the chassis origin
const HALF_TRACK := 0.82
const HALF_BASE := 1.30
const WHEELBASE := 2.6
const CHASSIS_SIZE := Vector3(1.8, 0.5, 4.1)
const RAY_MASK := 1              ## ground / bumps / ramp are on layer 1
const AIR_K := 0.5 * 1.2 * 0.65  ## 0.5 * rho * CdA
const ROLL_RES := 0.015
const BUMP_STOP_K := 160000.0
const LAT_STIFF := 7.0           ## lateral force saturates at about 8 degrees of slip
const LAT_V_FLOOR := 2.5
const BRAKE_SHARE := [0.3, 0.3, 0.2, 0.2]
const DRIVE_SHARE := 0.25        ## all-wheel drive, equal split
const MOUNTS: Array[Vector3] = [
	Vector3(-HALF_TRACK, MOUNT_Y, -HALF_BASE),  # 0 front left  (forward is -Z)
	Vector3(HALF_TRACK, MOUNT_Y, -HALF_BASE),   # 1 front right
	Vector3(-HALF_TRACK, MOUNT_Y, HALF_BASE),   # 2 rear left
	Vector3(HALF_TRACK, MOUNT_Y, HALF_BASE),    # 3 rear right
]

var cfg: VbConfig
var body: int = -1               ## chassis ordinal in the world

# ---- gameplay state: saved/restored together with the physics blob ----
var steer_deg := 0.0             ## + = right
var wheel_spin := PackedFloat64Array([0.0, 0.0, 0.0, 0.0])

# ---- per-tick observables (telemetry and visuals; recomputed every tick) ----
var compression := PackedFloat64Array([0.0, 0.0, 0.0, 0.0])
var grounded: Array[bool] = [false, false, false, false]
var wheel_load := PackedFloat64Array([0.0, 0.0, 0.0, 0.0])
var wheel_slip := PackedFloat64Array([0.0, 0.0, 0.0, 0.0])
var drive_force_total := 0.0
var rays_cast := 0
var no_exclude: Array[RID] = []


func _init(p_cfg: VbConfig, p_body: int) -> void:
	cfg = p_cfg
	body = p_body


# ------------------------------------------------------------ static model ---

## Steering lock available at a given speed (m/s): shrinks with speed.
static func steer_limit(c: VbConfig, speed: float) -> float:
	var r := speed / 30.0
	return c.max_steer_deg / (1.0 + r * r)


## Normalised engine power over the speed range: peak around 45 % of top speed.
static func power_fraction(s: float) -> float:
	return clampf(0.55 + 2.2 * s - 2.4 * s * s, 0.4, 1.0)


## Total drive force (N, + forward) for a throttle in [-1, 1] at signed forward speed.
static func drive_force(c: VbConfig, throttle: float, speed_f: float) -> float:
	if throttle >= 0.0:
		var vt := c.top_speed_kmh / 3.6
		var s := clampf(speed_f / vt, 0.0, 1.2)
		var fade := clampf((1.0 - s) / 0.08, 0.0, 1.0)  # limiter
		var p := c.power_kw * 1000.0 * power_fraction(s) * fade * throttle
		return p / maxf(speed_f, 2.0)
	# reverse: a third of the power, limited to 8 m/s backwards
	var back := clampf(-speed_f, 0.0, 8.0)
	var fade_r := clampf((8.0 - back) / 2.0, 0.0, 1.0)
	return throttle * c.power_kw * 1000.0 * 0.3 * fade_r / maxf(back, 2.0)


## Spawn height of the chassis origin so that the suspension starts near equilibrium.
static func ride_height(c: VbConfig) -> float:
	var x := clampf(c.mass * 9.8 * 0.25 / c.spring_k, 0.0, REST_LEN)
	return WHEEL_RADIUS + REST_LEN - x - MOUNT_Y


func com_local() -> Vector3:
	return Vector3(0.0, cfg.com_height, -cfg.com_shift)


# ------------------------------------------------------------- state ---

func reset_state() -> void:
	steer_deg = 0.0
	for i in 4:
		wheel_spin[i] = 0.0
		compression[i] = 0.0
		wheel_load[i] = 0.0
		wheel_slip[i] = 0.0
		grounded[i] = false


func save_state() -> Dictionary:
	return {"steer": steer_deg, "spin": wheel_spin.duplicate()}


func restore_state(d: Dictionary) -> void:
	steer_deg = d["steer"]
	wheel_spin = (d["spin"] as PackedFloat64Array).duplicate()


# ------------------------------------------------------------- per tick ---

## Applies all vehicle forces for one tick. `input` = (throttle -1..1, brake 0..1,
## steer -1..1 with + = right). Call before world.step().
func apply(world: SimWorld, input: Vector3, dt: float = SimWorld.DT) -> void:
	var xf := world.get_xform(body)
	var basis := xf.basis
	var origin := xf.origin
	var lin: Vector3 = world.get_vel(body)
	var ang: Vector3 = world.get_ang_vel(body)
	var com_w := origin + basis * com_local()
	var up := basis.y
	var fwd := -basis.z
	var speed_f := lin.dot(fwd)
	var throttle := clampf(input.x, -1.0, 1.0)
	var brake := clampf(input.y, 0.0, 1.0)
	var steer := clampf(input.z, -1.0, 1.0)

	# steering: target from the input and the speed-dependent lock, limited rate
	steer_deg = move_toward(steer_deg, steer * steer_limit(cfg, absf(speed_f)), cfg.steer_speed_deg * dt)

	drive_force_total = drive_force(cfg, throttle, speed_f)
	var wheel_mass := cfg.mass * 0.25
	var ray_len := REST_LEN + WHEEL_RADIUS
	var steer_rad := deg_to_rad(steer_deg)
	rays_cast = 0
	for i in 4:
		var mount_w := origin + basis * MOUNTS[i]
		var hit := world.raycast(mount_w, mount_w - up * ray_len, no_exclude, RAY_MASK)
		rays_cast += 1
		if hit.is_empty():
			grounded[i] = false
			compression[i] = 0.0
			wheel_load[i] = 0.0
			wheel_slip[i] = 0.0
			continue
		var p: Vector3 = hit["position"]
		var n: Vector3 = hit["normal"]
		if n.dot(up) < 0.0:
			n = -n
		var x := ray_len - mount_w.distance_to(p)
		x = clampf(x, 0.0, ray_len)
		# --- spring + damper (+ bump stop), along the ground normal, never pulling
		var v_mount := lin + ang.cross(mount_w - com_w)
		# damper acts on the mount's vertical speed (along the suspension axis, not the
		# ground normal): a point-sensor ray would otherwise see an absurd closing speed
		# on the flank of a hump
		var comp_rate := -v_mount.dot(up)
		var f_n := cfg.spring_k * x + cfg.damper_c * comp_rate
		if x > REST_LEN:
			f_n += BUMP_STOP_K * (x - REST_LEN)
		f_n = maxf(f_n, 0.0)
		grounded[i] = true
		compression[i] = minf(x, REST_LEN)
		wheel_load[i] = f_n
		# --- wheel frame on the ground plane
		var wf := fwd
		if i < 2:
			wf = fwd.rotated(up, -steer_rad)
		wf = (wf - n * wf.dot(n)).normalized()
		var wr := wf.cross(n)
		var v_c := lin + ang.cross(p - com_w)
		var v_long := v_c.dot(wf)
		var v_lat := v_c.dot(wr)
		# --- longitudinal request: drive, brake (cannot reverse the wheel), rolling resistance
		var f_req := drive_force_total * DRIVE_SHARE
		var f_brake: float = brake * cfg.brake_force * BRAKE_SHARE[i]
		if f_brake > 0.0:
			f_req -= signf(v_long) * minf(f_brake, wheel_mass * absf(v_long) / dt)
		f_req -= ROLL_RES * f_n * clampf(v_long, -1.0, 1.0)
		# --- lateral grip from slip, never more than needed to stop the slide in one tick
		var mu_n := cfg.tyre_mu * f_n
		var ratio := v_lat / maxf(absf(v_long), LAT_V_FLOOR)
		var f_lat := -mu_n * tanh(LAT_STIFF * ratio)
		var lat_cap := wheel_mass * absf(v_lat) / dt
		f_lat = clampf(f_lat, -lat_cap, lat_cap)
		# --- friction circle: the combined tyre force cannot exceed mu * load
		var hyp := sqrt(f_req * f_req + f_lat * f_lat)
		if hyp > mu_n and hyp > 0.0:
			var sc := mu_n / hyp
			f_req *= sc
			f_lat *= sc
		wheel_slip[i] = ratio
		world.apply_force(body, n * f_n + wf * f_req + wr * f_lat, p - origin)
		wheel_spin[i] += v_long / WHEEL_RADIUS * dt
	for i in 4:
		if not grounded[i]:
			wheel_spin[i] += speed_f / WHEEL_RADIUS * dt * 0.98
	# aerodynamic drag at the centre of mass
	PhysicsServer3D.body_apply_central_force(world.bodies[body], -AIR_K * lin.length() * lin)
