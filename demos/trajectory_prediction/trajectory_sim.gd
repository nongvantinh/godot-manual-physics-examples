## TrajectorySim: the world recipe and the one-tick gameplay function of the
## trajectory-prediction demo. Pure data + static functions: no scene tree.
##
## The same functions build the LIVE world and every PREDICTION world, and the
## same `simulate_tick` advances all of them (live play, prediction, tests).
## That is what makes the prediction the physics engine's real answer and not
## an approximation: there is no ballistic formula anywhere in this demo.
##
## Structural identity (required by SimWorld.copy_state_from): `build()` always
## creates exactly the same bodies in exactly the same order. Things that appear
## or disappear in play (the projectile, player-placed crates) are pooled bodies
## that are MOVED in or out of play, never created or destroyed.
class_name TrajectorySim
extends RefCounted

const DT := SimWorld.DT
const LAUNCH_POS := Vector3(-11.0, 1.5, 0.0)
const PROJ_RADIUS := 0.35
const POOL_COUNT := 6
const TARGET_CENTER := Vector3(16.2, 0.0, 0.0)
const TARGET_RADIUS := 1.9

# Moving gate (kinematic): its transform is a pure function of `mover_time`.
const GATE_X := -1.6
const GATE_Y0 := 3.0
const GATE_AMP := 2.0
const GATE_PERIOD := 4.5
const GATE_SIZE := Vector3(0.4, 2.0, 5.0)

# Parking spots far outside the camera view (on the "storage yard").
const PARK_PROJECTILE := Vector3(50.0, 1.36, 6.0)
const YARD_POOL_ORIGIN := Vector3(50.0, 0.52, -6.0)

## Where the "Add crate" button puts the pooled crates: a barrier in front of the stack.
const DEFAULT_SPOTS := [
	Vector3(11.0, 0.52, 0.0), Vector3(11.0, 0.52, -1.1), Vector3(11.0, 0.52, 1.1),
	Vector3(11.0, 1.52, 0.0), Vector3(11.0, 0.52, -2.2), Vector3(11.0, 0.52, 2.2),
]

## Projectile material presets: restitution, friction and mass are set on the
## projectile at launch (body_set_param) in the live and the prediction world.
const MATERIALS := [
	{"name": "Rubber", "bounce": 0.85, "friction": 0.9, "mass": 0.5},
	{"name": "Steel", "bounce": 0.30, "friction": 0.35, "mass": 6.0},
	{"name": "Clay", "bounce": 0.02, "friction": 0.95, "mass": 2.0},
]

const TAG_NAMES := {
	"ground": "ground", "wall": "wall", "pad": "bouncy pad", "ramp_ice": "ice ramp",
	"ramp_rough": "rough ramp", "gate": "moving gate", "domino": "domino", "crate": "crate",
	"ball": "ball", "pool": "placed crate", "ped_ball": "pedestal", "yard": "yard",
}


## The recipe. Returns the ordinals of the interesting bodies. ALWAYS adds the
## same bodies in the same order.
static func build(w: SimWorld) -> Dictionary:
	var ids := {}
	var STATIC := PhysicsServer3D.BODY_MODE_STATIC
	var KIN := PhysicsServer3D.BODY_MODE_KINEMATIC
	var RIGID := PhysicsServer3D.BODY_MODE_RIGID

	ids["ground"] = Scenarios.ground(w, 26.0, {"friction": 0.8})
	ids["yard"] = w.add_body("box", Vector3(30, 1, 30), Vector3(60, -0.5, 0), STATIC,
		{"color": Palette.GROUND, "tag": "yard"})
	# Arena walls: a backstop and two side rails so a strong shot cannot leave the map.
	ids["wall_back"] = w.add_body("box", Vector3(0.6, 2.6, 22), Vector3(21.5, 1.3, 0), STATIC,
		{"color": Palette.STATIC, "tag": "wall", "friction": 0.5, "bounce": 0.2})
	ids["wall_l"] = w.add_body("box", Vector3(36, 1.6, 0.5), Vector3(4.0, 0.8, -10.5), STATIC,
		{"color": Palette.STATIC, "tag": "wall", "friction": 0.5, "bounce": 0.2})
	ids["wall_r"] = w.add_body("box", Vector3(36, 1.6, 0.5), Vector3(4.0, 0.8, 10.5), STATIC,
		{"color": Palette.STATIC, "tag": "wall", "friction": 0.5, "bounce": 0.2})

	# Materials on the course.
	ids["pad"] = w.add_body("box", Vector3(3.6, 0.3, 4.6), Vector3(-6.6, 0.15, 0), STATIC,
		{"color": Color(0.93, 0.42, 0.78), "tag": "pad", "bounce": 1.0, "friction": 0.3})
	var tilt := Basis(Vector3.BACK, deg_to_rad(12.0))
	ids["ramp_ice"] = w.add_body("box", Vector3(4.2, 0.3, 2.8), Vector3(3.0, 0.58, -2.6), STATIC,
		{"color": Color(0.55, 0.8, 0.95), "tag": "ramp_ice", "friction": 0.02, "basis": tilt})
	ids["ramp_rough"] = w.add_body("box", Vector3(4.2, 0.3, 2.8), Vector3(3.0, 0.58, 2.6), STATIC,
		{"color": Color(0.62, 0.45, 0.3), "tag": "ramp_rough", "friction": 1.6, "basis": tilt})

	# The moving obstacle: kinematic, transform set every tick from gs.mover_time.
	ids["gate"] = w.add_body("box", GATE_SIZE, gate_xform(0.0).origin, KIN,
		{"color": Palette.KINEMATIC, "tag": "gate", "friction": 0.4, "bounce": 0.3})

	# Dominoes, a ball on a pedestal and a crate pyramid: the things a shot can hit.
	var doms: Array[int] = []
	for i in 6:
		doms.append(w.add_body("box", Vector3(0.24, 1.3, 1.1), Vector3(5.6 + 0.85 * i, 0.652, 0), RIGID,
			{"color": Color(0.86, 0.88, 0.94), "tag": "domino", "mass": 0.4, "friction": 0.5}))
	ids["dominoes"] = doms
	ids["ped_ball"] = w.add_body("box", Vector3(1.0, 1.2, 1.0), Vector3(9.0, 0.6, 3.6), STATIC,
		{"color": Palette.STATIC, "tag": "ped_ball"})
	ids["ball"] = w.add_body("sphere", Vector3(0.5, 0, 0), Vector3(9.0, 1.702, 3.6), RIGID,
		{"color": Color(0.5, 0.88, 0.62), "tag": "ball", "mass": 1.2, "bounce": 0.6, "friction": 0.5})
	var crates: Array[int] = []
	var layout := [[-1.1, 0], [0.0, 0], [1.1, 0], [-0.55, 1], [0.55, 1], [0.0, 2]]
	for c in layout:
		crates.append(w.add_body("box", Vector3.ONE, Vector3(12.6, 0.502 + 1.0 * c[1], c[0]), RIGID,
			{"color": Color(0.78, 0.6, 0.4), "tag": "crate", "mass": 1.0, "friction": 0.6}))
	ids["crates"] = crates

	# Pool of crates the player can place (parked on the yard until used).
	var pool: Array[int] = []
	for i in POOL_COUNT:
		pool.append(w.add_body("box", Vector3.ONE, YARD_POOL_ORIGIN + Vector3(1.6 * i, 0, 0), RIGID,
			{"color": Color(0.98, 0.84, 0.35), "tag": "pool", "mass": 1.0, "friction": 0.6}))
	ids["pool"] = pool

	# The projectile: part of the recipe from the start (structural identity),
	# parked on a hidden pedestal far away until launched.
	w.add_body("box", Vector3(1.2, 1.0, 1.2), Vector3(50.0, 0.5, 6.0), STATIC, {"color": Palette.STATIC, "tag": "yard"})
	ids["proj"] = w.add_body("sphere", Vector3(PROJ_RADIUS, 0, 0), PARK_PROJECTILE, RIGID,
		{"color": Palette.AUTHORITATIVE, "tag": "projectile", "mass": 1.0, "contacts": 8, "ccd": true,
		"bounce": 0.5, "friction": 0.6})

	# Every dynamic body, in ordinal order (positions are recorded for these).
	var dyn: Array[int] = []
	for i in w.body_info.size():
		if w.body_info[i]["mode"] == RIGID:
			dyn.append(i)
	ids["dyn"] = dyn
	ids["proj_di"] = dyn.find(ids["proj"])
	return ids


static func gate_xform(mover_time: float) -> Transform3D:
	var y := GATE_Y0 + GATE_AMP * sin(TAU * mover_time / GATE_PERIOD)
	return Transform3D(Basis(), Vector3(GATE_X, y, 0.0))


## Gameplay state that is not in the physics blob. Snapshots are {physics blob, this}.
static func new_state() -> Dictionary:
	var pool_active: Array = []
	for i in POOL_COUNT:
		pool_active.append(false)
	return {"tick": 0, "mover_on": true, "mover_time": 0.0, "pool_active": pool_active, "launches": 0}


static func launch_params(speed: float, elev_deg: float, azim_deg: float, material: int) -> Dictionary:
	var el := deg_to_rad(elev_deg)
	var az := deg_to_rad(azim_deg)
	var dir := Vector3(cos(el) * cos(az), sin(el), cos(el) * sin(az))
	return {"pos": LAUNCH_POS, "vel": dir * speed, "material": material}


## THE gameplay function. Called identically by live play, prediction and tests.
## `inputs` is plain data keyed by what happens this tick (never read from Input):
##   launch: {pos, vel, material}   place: [{slot, pos}]   remove: [slot]
##   mover: bool                    nudge: [{body, impulse}]
static func simulate_tick(w: SimWorld, ids: Dictionary, gs: Dictionary, inputs: Dictionary, dt: float) -> void:
	for p in inputs.get("place", []):
		_place(w, ids, gs, p["slot"], p["pos"])
	for s in inputs.get("remove", []):
		_remove(w, ids, gs, s)
	if inputs.has("mover"):
		gs["mover_on"] = inputs["mover"]
	for n in inputs.get("nudge", []):
		w.wake(n["body"])
		w.apply_impulse(n["body"], n["impulse"])
	if inputs.has("launch"):
		apply_launch(w, ids, inputs["launch"])
		gs["launches"] += 1
	# The moving gate: kinematic, position = f(mover_time). the engine derives its
	# velocity from the transform change, so it pushes what it touches.
	if gs["mover_on"]:
		gs["mover_time"] += dt
	w.set_xform(ids["gate"], gate_xform(gs["mover_time"]))
	w.step(dt)
	gs["tick"] += 1


static func apply_launch(w: SimWorld, ids: Dictionary, l: Dictionary) -> void:
	var p: int = ids["proj"]
	var m: Dictionary = MATERIALS[l["material"]]
	w.set_param(p, PhysicsServer3D.BODY_PARAM_BOUNCE, m["bounce"])
	w.set_param(p, PhysicsServer3D.BODY_PARAM_FRICTION, m["friction"])
	w.set_param(p, PhysicsServer3D.BODY_PARAM_MASS, m["mass"])
	w.set_xform(p, Transform3D(Basis(), l["pos"]))
	w.set_vel(p, l["vel"])
	w.set_ang_vel(p, Vector3.ZERO)
	w.wake(p)


static func _place(w: SimWorld, ids: Dictionary, gs: Dictionary, slot: int, pos: Vector3) -> void:
	var b: int = ids["pool"][slot]
	w.set_xform(b, Transform3D(Basis(), pos))
	w.set_vel(b, Vector3.ZERO)
	w.set_ang_vel(b, Vector3.ZERO)
	w.wake(b)
	gs["pool_active"][slot] = true


static func _remove(w: SimWorld, ids: Dictionary, gs: Dictionary, slot: int) -> void:
	var b: int = ids["pool"][slot]
	w.set_xform(b, Transform3D(Basis(), YARD_POOL_ORIGIN + Vector3(1.6 * slot, 0, 0)))
	w.set_vel(b, Vector3.ZERO)
	w.set_ang_vel(b, Vector3.ZERO)
	w.wake(b)
	gs["pool_active"][slot] = false


## Reads the projectile's contacts after a step (real engine contact data from
## body_set_max_contacts_reported + PhysicsDirectBodyState3D). Appends one event
## per NEW contact with a collider (a body that touched last tick is not reported
## again) and returns the set of colliders in contact now.
static func collect_contacts(w: SimWorld, ids: Dictionary, prev: Dictionary, step_index: int,
		dt: float, events: Array) -> Dictionary:
	var now := {}
	var ds := w.direct_body_state(ids["proj"])
	if ds == null:
		return now
	var fresh := {}
	for i in ds.get_contact_count():
		var col: int = w.ordinal_of(ds.get_contact_collider(i))
		var imp: float = ds.get_contact_impulse(i).length()
		now[col] = true
		if prev.has(col):
			continue
		if fresh.has(col):
			var ev: Dictionary = events[fresh[col]]
			ev["impulse"] = maxf(ev["impulse"], imp)
			continue
		fresh[col] = events.size()
		events.append({
			"step": step_index, "t": (step_index + 1) * dt, "collider": col,
			"tag": w.body_info[col]["tag"] if col >= 0 else "?",
			"pos": ds.get_contact_collider_position(i), "normal": ds.get_contact_local_normal(i),
			"impulse": imp,
		})
	return now


static func tag_name(tag: String) -> String:
	return TAG_NAMES.get(tag, tag)
