## VbTrack: the test pad as a deterministic world recipe.
##
## `build()` adds the same bodies in the same order every time, so the live
## world, every off-screen benchmark world and every replay world are
## structurally identical. Each scenario then puts the car at its own start pose
## (place_car) and resets the dynamic cones (reset_cones).
##
## Layout (forward is -Z; every lane is a different X so scenarios never meet):
##   x =   0   straight: 0-100 and top-speed runs   (z 0 .. -1500)
##   x = -18   braking lane: start at 100 km/h at z = 0
##   x = -45   slalom: 8 dynamic cones, 20 m apart, from z = -40
##   x = +30   bump strip: 4 round humps, 6 m apart, from z = -60
##   (60,-150) cornering circle, radius 30 m
##   x = 120   stability lane (step steer)
##   x = -90   optional jump ramp (build option)
class_name VbTrack
extends RefCounted

const LAYER_GROUND := 1
const LAYER_CHASSIS := 2
const LAYER_CONE := 4

const LANE_ACCEL_X := 0.0
const LANE_BRAKE_X := -18.0
const SLALOM_X := -45.0
const SLALOM_Z0 := -40.0
const SLALOM_SPACING := 20.0
const SLALOM_COUNT := 8
const SLALOM_AMP := 1.8      ## the driver's path passes this far to alternate sides of the cones
const BUMP_X := 30.0
const BUMP_Z0 := -60.0
const BUMP_SPACING := 6.0
const BUMP_COUNT := 4
const BUMP_R := 6.3
const BUMP_H := 0.08
const BUMP_LEN := 12.0
const CIRCLE_CENTER := Vector3(60.0, 0.0, -150.0)
const CIRCLE_R := 30.0
const STAB_X := 120.0
const RAMP_X := -90.0
const RAMP_Z := -60.0
const RAMP_ANGLE := 0.21
const CONE_R := 0.17
const CONE_H := 0.5
const GROUND_SIZE := Vector3(900.0, 1.0, 1800.0)
const GROUND_CENTER := Vector3(0.0, -0.5, -750.0)


## Builds the pad and the car. Returns the ordinals:
## {ground, bumps:[...], ramp, cones:[...], car}
static func build(world: SimWorld, cfg: VbConfig, with_ramp: bool = false) -> Dictionary:
	var lay := {"bumps": [], "cones": [], "ramp": -1}
	lay["ground"] = world.add_body("box", GROUND_SIZE, GROUND_CENTER, PhysicsServer3D.BODY_MODE_STATIC,
		{"color": Palette.GROUND, "tag": "ground", "friction": 1.0, "layer": LAYER_GROUND, "mask": 0})
	for i in BUMP_COUNT:
		var pos := Vector3(BUMP_X, BUMP_H - BUMP_R, BUMP_Z0 - i * BUMP_SPACING)
		(lay["bumps"] as Array).append(world.add_body("cylinder", Vector3(BUMP_R, BUMP_LEN, 0.0), pos, PhysicsServer3D.BODY_MODE_STATIC,
			{"color": Palette.STATIC, "tag": "bump", "friction": 1.0, "layer": LAYER_GROUND, "mask": 0,
			"basis": Basis(Vector3.BACK, PI * 0.5)}))
	if with_ramp:
		var len := 9.0
		var bas := Basis(Vector3.RIGHT, RAMP_ANGLE)
		# top surface starts at ground level at z = RAMP_Z and rises toward -Z
		var centre := Vector3(RAMP_X, 0.0, RAMP_Z) + bas * Vector3(0.0, -0.3, -len * 0.5)
		lay["ramp"] = world.add_body("box", Vector3(5.0, 0.6, len), centre, PhysicsServer3D.BODY_MODE_STATIC,
			{"color": Palette.KINEMATIC, "tag": "ramp", "friction": 1.0, "layer": LAYER_GROUND, "mask": 0, "basis": bas})
	for i in SLALOM_COUNT:
		(lay["cones"] as Array).append(world.add_body("cylinder", Vector3(CONE_R, CONE_H, 0.0), cone_home(i),
			PhysicsServer3D.BODY_MODE_RIGID, {"mass": 2.0, "color": Color(1.0, 0.5, 0.15), "tag": "cone", "friction": 0.5,
			"layer": LAYER_CONE, "mask": LAYER_GROUND | LAYER_CHASSIS | LAYER_CONE}))
	var car := world.add_body("box", VbVehicle.CHASSIS_SIZE, Vector3(0.0, VbVehicle.ride_height(cfg), 0.0), PhysicsServer3D.BODY_MODE_RIGID, {
		"mass": cfg.mass, "center_of_mass": Vector3(0.0, cfg.com_height, -cfg.com_shift), "friction": 0.2,
		"can_sleep": false, "linear_damp": 0.0, "angular_damp": 0.05, "color": Palette.AUTHORITATIVE, "tag": "car",
		"layer": LAYER_CHASSIS, "mask": LAYER_GROUND | LAYER_CONE})
	lay["car"] = car
	return lay


static func cone_home(i: int) -> Vector3:
	return Vector3(SLALOM_X, CONE_H * 0.5 + 0.003, SLALOM_Z0 - i * SLALOM_SPACING)


## Heading basis: forward (-Z local) points to (-sin yaw, 0, -cos yaw).
static func heading_basis(yaw: float) -> Basis:
	return Basis(Vector3.UP, yaw)


## Puts the car upright on the ground at (x, z), heading `yaw`, at rest, suspension near equilibrium.
static func place_car(world: SimWorld, lay: Dictionary, cfg: VbConfig, x: float, z: float, yaw: float) -> void:
	var car: int = lay["car"]
	world.set_xform(car, Transform3D(heading_basis(yaw), Vector3(x, VbVehicle.ride_height(cfg), z)))
	world.set_vel(car, Vector3.ZERO)
	world.set_ang_vel(car, Vector3.ZERO)
	world.wake(car)


## Returns every cone to its home pose, at rest.
static func reset_cones(world: SimWorld, lay: Dictionary) -> void:
	var cones: Array = lay["cones"]
	for i in cones.size():
		world.set_xform(cones[i], Transform3D(Basis.IDENTITY, cone_home(i)))
		world.set_vel(cones[i], Vector3.ZERO)
		world.set_ang_vel(cones[i], Vector3.ZERO)
		world.wake(cones[i])


## A cone counts as hit when it moved more than 0.25 m or tipped by more than ~25 degrees.
static func cones_hit(world: SimWorld, lay: Dictionary) -> int:
	var n := 0
	var cones: Array = lay["cones"]
	for i in cones.size():
		var xf := world.get_xform(cones[i])
		var home := cone_home(i)
		var moved := Vector2(xf.origin.x - home.x, xf.origin.z - home.z).length()
		if moved > 0.25 or xf.basis.y.y < 0.9:
			n += 1
	return n


static func cone_is_hit(world: SimWorld, lay: Dictionary, i: int) -> bool:
	var xf := world.get_xform((lay["cones"] as Array)[i])
	var home := cone_home(i)
	return Vector2(xf.origin.x - home.x, xf.origin.z - home.z).length() > 0.25 or xf.basis.y.y < 0.9
