## DetScenarios: the thirteen laboratory scenarios.
##
## Each scenario is a recipe (`build`: adds the same bodies in the same order
## every time, so two worlds built from it are structurally identical) plus a
## scripted INPUT function (`pre_tick`: a pure function of the tick number and
## the gameplay state in `sim.game`). Nothing is random at run time; seeded
## generators are used only inside `build`.
class_name DetScenarios
extends RefCounted

const IDS: Array[String] = [
	"falling", "stacks", "balls_box", "friction", "restitution", "pendulum", "sleeping",
	"platform", "character", "queries", "contacts", "areas", "lifecycle",
]

const INFO := {
	"falling": {"name": "Falling rigid bodies", "ticks": 240,
		"desc": "14 boxes, spheres and capsules dropped in random poses onto the ground."},
	"stacks": {"name": "Stacks (tower + pyramid)", "ticks": 300,
		"desc": "A wobbly tower and a pyramid, each hit by a heavy ball at a scripted tick."},
	"balls_box": {"name": "Repeated collisions (balls in a box)", "ticks": 300,
		"desc": "16 bouncy balls with seeded velocities in a walled box: thousands of contacts."},
	"friction": {"name": "Friction (blocks on a ramp)", "ticks": 240,
		"desc": "Five blocks with friction 0.05 .. 0.8 slide down the same ramp."},
	"restitution": {"name": "Restitution (bounce 0..1)", "ticks": 240,
		"desc": "Six balls with bounce 0.0 .. 1.0 dropped from the same height."},
	"pendulum": {"name": "Constraints (pin-joint chains)", "ticks": 240,
		"desc": "Two six-link chains of pin joints. Joints are part of the engine snapshot."},
	"sleeping": {"name": "Sleeping and waking", "ticks": 300,
		"desc": "Boxes settle, are put to sleep at tick 100 (this build never sleeps MANUAL spaces by itself); a ball launched at tick 180 wakes them."},
	"platform": {"name": "Moving platform (kinematic)", "ticks": 300,
		"desc": "A kinematic platform driven by the tick number carries boxes and a ball."},
	"character": {"name": "Character interaction", "ticks": 300,
		"desc": "A velocity-driven capsule with scripted inputs (walk, jump, reverse) pushes boxes."},
	"queries": {"name": "Physics queries", "ticks": 240,
		"desc": "Rays, a shape query, a point query and a shape cast are recorded every tick as compared state."},
	"contacts": {"name": "Contact events (contact counts)", "ticks": 240,
		"desc": "A pile in a V-trough; the contact count of every body is recorded every tick."},
	"areas": {"name": "Area interactions", "ticks": 240,
		"desc": "Bouncing balls cross an Area3D volume; enter/exit events are recorded per tick."},
	"lifecycle": {"name": "Dynamic object lifecycle (pool)", "ticks": 300,
		"desc": "A fixed pool of 10 bodies is spawned and despawned at scripted ticks."},
}

const SLEEP_POLICY_TICK := 100
const POOL_SIZE := 10
const POOL_LIFETIME := 150
const POOL_SPAWN_EVERY := 18


static func info(id: String) -> Dictionary:
	return INFO[id]


static func records_queries(id: String) -> bool:
	return id == "queries"


# ------------------------------------------------------------------ build ---

static func _rigid(sim: DetSim, kind: String, size: Vector3, pos: Vector3, opts: Dictionary = {}) -> int:
	var o := {"contacts": 4}
	o.merge(opts, true)
	return sim.world.add_body(kind, size, pos, PhysicsServer3D.BODY_MODE_RIGID, o)


static func _static(sim: DetSim, size: Vector3, pos: Vector3, opts: Dictionary = {}) -> int:
	var o := {"color": Palette.STATIC, "tag": "wall", "friction": 0.6}
	o.merge(opts, true)
	return sim.world.add_body("box", size, pos, PhysicsServer3D.BODY_MODE_STATIC, o)


static func build(sim: DetSim) -> void:
	var w := sim.world
	Scenarios.ground(w, 9.0, {"bounce": 0.0})
	match sim.scenario:
		"falling": _build_falling(sim)
		"stacks": _build_stacks(sim)
		"balls_box": _build_balls_box(sim)
		"friction": _build_friction(sim)
		"restitution": _build_restitution(sim)
		"pendulum": _build_pendulum(sim)
		"sleeping": _build_sleeping(sim)
		"platform": _build_platform(sim)
		"character": _build_character(sim)
		"queries": _build_queries(sim)
		"contacts": _build_contacts(sim)
		"areas": _build_areas(sim)
		"lifecycle": _build_lifecycle(sim)
		_: push_error("unknown scenario " + sim.scenario)
	var dyn: Array[int] = []
	for i in w.body_info.size():
		if w.body_info[i]["mode"] == PhysicsServer3D.BODY_MODE_RIGID:
			dyn.append(i)
	sim.roles["dynamic"] = dyn


static func _build_falling(sim: DetSim) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	for i in 14:
		var kind: String = ["box", "sphere", "capsule"][i % 3]
		var size := Vector3.ONE * rng.randf_range(0.5, 1.0)
		if kind == "sphere":
			size = Vector3.ONE * rng.randf_range(0.3, 0.5)
		elif kind == "capsule":
			size = Vector3(rng.randf_range(0.25, 0.35), rng.randf_range(1.0, 1.4), 0.0)
		var pos := Vector3(rng.randf_range(-5.0, 5.0), 1.5 + i * 0.9, rng.randf_range(-3.0, 3.0))
		var basis := Basis.from_euler(Vector3(rng.randf() * TAU, rng.randf() * TAU, rng.randf() * TAU))
		_rigid(sim, kind, size, pos, {"basis": basis, "color": Palette.series(i), "tag": "%s#%d" % [kind, i],
			"bounce": rng.randf_range(0.0, 0.4), "friction": rng.randf_range(0.3, 0.9)})


static func _build_stacks(sim: DetSim) -> void:
	for i in 8:
		_rigid(sim, "box", Vector3.ONE, Vector3(-4.0 + 0.04 * i, 0.5 + i * 1.02, 0.03 * i),
			{"color": Palette.series(i).lerp(Palette.NEUTRAL, 0.35), "tag": "tower#%d" % i})
	for r in 4:
		var count := 4 - r
		for j in count:
			_rigid(sim, "box", Vector3.ONE, Vector3(3.5 + (j - (count - 1) * 0.5) * 1.05 + 0.02 * r, 0.5 + r * 1.02, 0.015 * j),
				{"color": Palette.series(r + 2).lerp(Palette.NEUTRAL, 0.35), "tag": "pyr#%d.%d" % [r, j]})
	sim.roles["ball1"] = _rigid(sim, "sphere", Vector3.ONE * 0.5, Vector3(-0.5, 0.5, 0.0), {"mass": 8.0, "color": Palette.AUTHORITATIVE, "tag": "wrecker#1"})
	sim.roles["ball2"] = _rigid(sim, "sphere", Vector3.ONE * 0.5, Vector3(0.5, 0.5, 0.3), {"mass": 8.0, "color": Palette.AUTHORITATIVE, "tag": "wrecker#2"})


static func _build_balls_box(sim: DetSim) -> void:
	for spec in [[-7.0, 0.0, 0.5, 14.5], [7.0, 0.0, 0.5, 14.5]]:
		_static(sim, Vector3(spec[2], 2.0, spec[3]), Vector3(spec[0], 1.0, spec[1]), {"bounce": 0.6})
	for spec in [[0.0, -7.0], [0.0, 7.0]]:
		_static(sim, Vector3(14.5, 2.0, 0.5), Vector3(spec[0], 1.0, spec[1]), {"bounce": 0.6})
	var rng := RandomNumberGenerator.new()
	rng.seed = 23
	for i in 16:
		var gx := (i % 4) - 1.5
		var gz := (i / 4) - 1.5
		var pos := Vector3(gx * 2.6 + rng.randf_range(-0.3, 0.3), 0.6 + (i % 5) * 0.5, gz * 2.6 + rng.randf_range(-0.3, 0.3))
		var b := _rigid(sim, "sphere", Vector3.ONE * 0.4, pos, {"bounce": 0.7, "friction": 0.2, "color": Palette.series(i), "tag": "ball#%d" % i})
		sim.world.set_vel(b, Vector3(rng.randf_range(-6, 6), rng.randf_range(0, 3), rng.randf_range(-6, 6)))


static func _build_friction(sim: DetSim) -> void:
	var tilt := Basis(Vector3.BACK, deg_to_rad(-20.0))
	var center := Vector3(0, 2.7, 0)
	_static(sim, Vector3(12, 0.4, 8.5), center, {"basis": tilt, "tag": "ramp", "friction": 0.6, "color": Palette.STATIC.lightened(0.15)})
	var frictions := [0.05, 0.2, 0.35, 0.5, 0.8]
	for k in frictions.size():
		var lz: float = (k - 2) * 1.55
		var local := Vector3(-4.2, 0.2 + 0.5 + 0.02, lz)
		_rigid(sim, "box", Vector3.ONE, center + tilt * local, {"basis": tilt, "friction": frictions[k],
			"color": Palette.series(k), "tag": "block f=%.2f" % frictions[k]})


static func _build_restitution(sim: DetSim) -> void:
	for k in 6:
		var b := k / 5.0
		_rigid(sim, "sphere", Vector3.ONE * 0.5, Vector3(-6.0 + k * 2.4, 6.0, 0.0), {"bounce": b, "friction": 0.4,
			"color": Palette.series(k), "tag": "ball b=%.1f" % b})


static func _build_pendulum(sim: DetSim) -> void:
	for chain in 2:
		var z := -1.4 if chain == 0 else 1.4
		var prev := _static(sim, Vector3.ONE * 0.3, Vector3(-3.0, 7.0, z), {"tag": "anchor%d" % (chain + 1), "color": Palette.STATIC.lightened(0.2)})
		for k in range(1, 7):
			var pos := Vector3(-3.0 + k, 7.0, z)
			var b: int
			if chain == 0:
				b = _rigid(sim, "sphere", Vector3.ONE * 0.25, pos, {"mass": 1.0 if k < 6 else 3.0, "color": Palette.series(k), "tag": "chain%d#%d" % [chain + 1, k]})
			else:
				b = _rigid(sim, "box", Vector3(0.7, 0.3, 0.3), pos, {"mass": 1.0, "color": Palette.series(k + 3), "tag": "chain%d#%d" % [chain + 1, k]})
			sim.world.add_pin_joint(prev, Vector3(0.5, 0, 0), b, Vector3(-0.5, 0, 0))
			prev = b


static func _build_sleeping(sim: DetSim) -> void:
	for i in 3:
		_rigid(sim, "box", Vector3.ONE, Vector3(-2.0, 0.5 + i * 1.0, 0.0), {"color": Palette.series(i), "tag": "stack#%d" % i})
	_rigid(sim, "box", Vector3.ONE, Vector3(0.8, 0.5, 1.2), {"color": Palette.series(3), "tag": "box#3"})
	_rigid(sim, "box", Vector3(1.2, 1.0, 1.2), Vector3(2.2, 0.5, -0.8), {"color": Palette.series(4), "tag": "box#4"})
	_rigid(sim, "box", Vector3.ONE, Vector3(4.0, 0.5, 0.4), {"color": Palette.series(5), "tag": "box#5"})
	sim.roles["ball"] = _rigid(sim, "sphere", Vector3.ONE * 0.5, Vector3(-7.5, 0.5, 0.0), {"mass": 4.0, "color": Palette.AUTHORITATIVE, "tag": "wake-ball"})
	sim.game["put_to_sleep"] = 0


static func _build_platform(sim: DetSim) -> void:
	sim.roles["platform"] = sim.world.add_body("box", Vector3(5.0, 0.3, 4.0), Vector3(0, 1.0, 0), PhysicsServer3D.BODY_MODE_KINEMATIC,
		{"color": Palette.KINEMATIC, "tag": "platform", "friction": 0.9})
	for i in 3:
		_rigid(sim, "box", Vector3.ONE * 0.7, Vector3(-1.2 + i * 1.2, 1.15 + 0.35 + 0.02, 0.2 * (i - 1)), {"color": Palette.series(i), "tag": "rider#%d" % i, "friction": 0.9})
	_rigid(sim, "sphere", Vector3.ONE * 0.35, Vector3(0.0, 2.2, 1.0), {"color": Palette.AUTHORITATIVE, "tag": "rider-ball", "friction": 0.9})


static func platform_xform(t: int) -> Transform3D:
	var ph := TAU * t / 300.0
	return Transform3D(Basis(Vector3.UP, 0.25 * sin(ph * 2.0)), Vector3(3.5 * sin(ph), 1.0 + 0.4 * (1.0 - cos(ph)) * 0.5, 0.0))


static func _build_character(sim: DetSim) -> void:
	sim.roles["char"] = _rigid(sim, "capsule", Vector3(0.4, 1.8, 0), Vector3(-6.5, 0.92, 0.0),
		{"mass": 60.0, "lock_rotation": true, "friction": 0.3, "color": Palette.AUTHORITATIVE, "tag": "character"})
	game_defaults_character(sim)
	for i in 4:
		_rigid(sim, "box", Vector3.ONE * 0.8, Vector3(-1.5 + (i % 2) * 3.0, 0.4 + (i / 2) * 0.82, 0.3 * (i / 2)),
			{"mass": 4.0, "color": Palette.series(i), "tag": "crate#%d" % i})


static func game_defaults_character(sim: DetSim) -> void:
	sim.game["grounded"] = false
	sim.game["jumps"] = 0


static func _char_input(t: int) -> Vector3:
	var p := t % 300
	if p < 30:
		return Vector3.ZERO
	if p < 150:
		return Vector3(1.0, 0.0, 0.12)
	if p == 150:
		return Vector3(0.0, 1.0, 0.0)
	if p < 165:
		return Vector3(1.0, 0.0, 0.0)
	if p < 285:
		return Vector3(-1.0, 0.0, -0.1)
	return Vector3.ZERO


static func _build_queries(sim: DetSim) -> void:
	_static(sim, Vector3(3.0, 0.4, 3.0), Vector3(0, 3.0, 0), {"tag": "target", "color": Palette.STATIC.lightened(0.25)})
	var rng := RandomNumberGenerator.new()
	rng.seed = 31
	for i in 8:
		var kind: String = "sphere" if i % 2 == 0 else "box"
		var size := Vector3.ONE * (0.4 if kind == "sphere" else 0.7)
		var pos := Vector3(rng.randf_range(-4.0, 4.0), 5.0 + i * 1.2, rng.randf_range(-1.0, 1.0))
		_rigid(sim, kind, size, pos, {"color": Palette.series(i), "tag": "%s#%d" % [kind, i], "bounce": 0.3})
	sim.roles["qshape"] = sim.world._make_shape("sphere", Vector3(1.8, 0, 0))


static func _build_contacts(sim: DetSim) -> void:
	var left := Basis(Vector3.BACK, deg_to_rad(-28.0))
	var right := Basis(Vector3.BACK, deg_to_rad(28.0))
	_static(sim, Vector3(8.0, 0.5, 8.0), Vector3(-3.7, 2.0, 0), {"basis": left, "tag": "trough-left", "friction": 0.5})
	_static(sim, Vector3(8.0, 0.5, 8.0), Vector3(3.7, 2.0, 0), {"basis": right, "tag": "trough-right", "friction": 0.5})
	var rng := RandomNumberGenerator.new()
	rng.seed = 41
	for i in 14:
		var pos := Vector3(rng.randf_range(-1.5, 1.5), 4.5 + i * 0.7, rng.randf_range(-1.5, 1.5))
		if i % 2 == 0:
			_rigid(sim, "box", Vector3.ONE * 0.7, pos, {"basis": Basis.from_euler(Vector3(rng.randf() * TAU, rng.randf() * TAU, 0)),
				"color": Palette.series(i), "tag": "box#%d" % i})
		else:
			_rigid(sim, "sphere", Vector3.ONE * 0.4, pos, {"color": Palette.series(i), "tag": "ball#%d" % i, "bounce": 0.2})


static func area_half() -> Vector3:
	return Vector3(2.5, 1.5, 2.5)


static func _build_areas(sim: DetSim) -> void:
	var wr: WeakRef = weakref(sim)
	sim.roles["area_pos"] = Vector3(0, 1.5, 0)
	sim.world.add_area(area_half() * 2.0, Vector3(0, 1.5, 0), func(status: int, rid: RID, _id: int, _bs: int, _as: int) -> void:
		var s: DetSim = wr.get_ref()
		if s:
			s.on_area_event(status, rid))
	sim.roles["area_shape"] = sim.world.shapes[sim.world.shapes.size() - 1]
	sim.game["inside"] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 53
	for i in 8:
		_rigid(sim, "sphere", Vector3.ONE * 0.4, Vector3(rng.randf_range(-1.8, 1.8), 4.0 + i * 1.1, rng.randf_range(-1.8, 1.8)),
			{"bounce": 0.78, "friction": 0.3, "color": Palette.series(i), "tag": "ball#%d" % i})


static func pool_park(k: int) -> Vector3:
	return Vector3(-30.0 + 2.5 * k, -40.0, 0.0)


static func _build_lifecycle(sim: DetSim) -> void:
	var pool: Array[int] = []
	for k in POOL_SIZE:
		var kind := "sphere" if k % 2 == 0 else "box"
		var size := Vector3.ONE * (0.4 if kind == "sphere" else 0.7)
		pool.append(_rigid(sim, kind, size, pool_park(k), {"color": Palette.series(k), "tag": "pool#%d" % k, "bounce": 0.35, "gravity_scale": 0.0, "layer": 0, "mask": 0}))
	sim.roles["pool"] = pool
	var active := []
	var born := []
	for k in POOL_SIZE:
		active.append(false)
		born.append(-1)
	sim.game["active"] = active
	sim.game["born"] = born
	sim.game["spawned"] = 0
	sim.game["despawned"] = 0


# ------------------------------------------------------------------- tick ---

static func pre_tick(sim: DetSim, t: int) -> void:
	var w := sim.world
	match sim.scenario:
		"stacks":
			if t == 90:
				w.set_vel(sim.roles["ball1"], Vector3(-13.0, 1.0, 0.0))
			elif t == 200:
				w.set_vel(sim.roles["ball2"], Vector3(13.0, 1.0, 0.0))
		"sleeping":
			if t == SLEEP_POLICY_TICK:
				_sleep_policy(sim)
			elif t == 180:
				w.wake(sim.roles["ball"])
				w.set_vel(sim.roles["ball"], Vector3(11.0, 0.0, 0.15))
		"platform":
			w.set_xform(sim.roles["platform"], platform_xform(t))
		"character":
			_pre_character(sim, t)
		"lifecycle":
			_pre_lifecycle(sim, t)
	if sim.game.get("agitate", false):
		_agitate(sim, t)


## Application-level sleep policy: puts every dynamic body that is at rest to sleep.
## Needed because this engine build never lets bodies of a MANUAL space fall asleep
## on their own (measured, see the README); BODY_STATE_SLEEPING = true is honoured,
## is part of the snapshot, and the sleeping bodies wake on contact.
static func _sleep_policy(sim: DetSim) -> void:
	var w := sim.world
	var n := 0
	for k in sim.roles["dynamic"]:
		if w.get_vel(k).length() < 0.05 and w.get_ang_vel(k).length() < 0.05:
			PhysicsServer3D.body_set_state(w.bodies[k], PhysicsServer3D.BODY_STATE_SLEEPING, true)
			n += 1
	sim.game["put_to_sleep"] = n


static func _pre_character(sim: DetSim, t: int) -> void:
	var w := sim.world
	var c: int = sim.roles["char"]
	var inp := _char_input(t)
	var pos := w.get_pos(c)
	var ex: Array[RID] = [w.bodies[c]]
	var grounded := not w.raycast(pos, pos + Vector3(0, -1.15, 0), ex).is_empty()
	sim.game["grounded"] = grounded
	var v := w.get_vel(c)
	v.x = inp.x * 3.0
	v.z = inp.z * 3.0
	if inp.y > 0.5 and grounded:
		v.y = 6.5
		sim.game["jumps"] = int(sim.game["jumps"]) + 1
	w.set_vel(c, v)


static func _pre_lifecycle(sim: DetSim, t: int) -> void:
	var w := sim.world
	var pool: Array = sim.roles["pool"]
	var active: Array = sim.game["active"]
	var born: Array = sim.game["born"]
	for k in pool.size():
		if active[k] and t - int(born[k]) >= POOL_LIFETIME:
			active[k] = false
			_apply_pool_slot(sim, k)
			sim.game["despawned"] = int(sim.game["despawned"]) + 1
	if t % POOL_SPAWN_EVERY == 0:
		var n := t / POOL_SPAWN_EVERY
		var k := n % pool.size()
		if not active[k]:
			active[k] = true
			born[k] = t
			var pos := Vector3(float((k * 5 + n) % 9) - 4.0, 7.0, float((k * 3 + n) % 5) - 2.0)
			_apply_pool_slot(sim, k)
			w.set_xform(pool[k], Transform3D(Basis(Vector3.UP, 0.3 * k), pos))
			w.set_vel(pool[k], Vector3(0.4 * ((k % 3) - 1), -1.0, 0.0))
			w.set_ang_vel(pool[k], Vector3(0.5, 0.2 * k, 0.0))
			w.wake(pool[k])
			sim.game["spawned"] = int(sim.game["spawned"]) + 1


## Moves a pool slot in or out of play. Collision layer/mask and gravity scale are
## not part of the engine snapshot, so after_restore() re-applies them from `game`.
static func _apply_pool_slot(sim: DetSim, k: int) -> void:
	var w := sim.world
	var b: int = sim.roles["pool"][k]
	var on: bool = sim.game["active"][k]
	PhysicsServer3D.body_set_collision_layer(w.bodies[b], 1 if on else 0)
	PhysicsServer3D.body_set_collision_mask(w.bodies[b], 1 if on else 0)
	w.set_param(b, PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 1.0 if on else 0.0)
	if not on:
		w.set_xform(b, Transform3D(Basis(), pool_park(k)))
		w.set_vel(b, Vector3.ZERO)
		w.set_ang_vel(b, Vector3.ZERO)


## Re-applies gameplay-side configuration after a restore or transfer.
static func after_restore(sim: DetSim) -> void:
	if sim.roles.has("pool"):
		var pool: Array = sim.roles["pool"]
		for k in pool.size():
			var b: int = pool[k]
			var on: bool = sim.game["active"][k]
			PhysicsServer3D.body_set_collision_layer(sim.world.bodies[b], 1 if on else 0)
			PhysicsServer3D.body_set_collision_mask(sim.world.bodies[b], 1 if on else 0)
			sim.world.set_param(b, PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 1.0 if on else 0.0)


## Deterministic periodic kick that keeps a world busy for the extended
## re-simulation (otherwise most scenarios fall asleep). A pure function of the tick.
static func _agitate(sim: DetSim, t: int) -> void:
	if t % 60 != 59:
		return
	var dyn: Array = sim.roles["dynamic"]
	if dyn.is_empty():
		return
	_respawn_strays(sim, dyn)
	var k: int = dyn[(t / 60) % dyn.size()]
	if sim.roles.has("pool"):
		var slot: int = (sim.roles["pool"] as Array).find(k)
		if slot >= 0 and not sim.game["active"][slot]:
			return
	if sim.roles.get("char", -1) == k:
		return
	var w := sim.world
	var m: float = PhysicsServer3D.body_get_param(w.bodies[k], PhysicsServer3D.BODY_PARAM_MASS)
	var p := w.get_pos(k)
	w.apply_impulse(k, Vector3(-p.x * 0.25, 4.0, -p.z * 0.25) * m)


## Bodies that left the arena are put back at a fixed spot (a gameplay rule, a pure
## function of state), so the long run measures stability and not free fall.
static func _respawn_strays(sim: DetSim, dyn: Array) -> void:
	var w := sim.world
	for k in dyn:
		if sim.roles.has("pool"):
			var slot: int = (sim.roles["pool"] as Array).find(k)
			if slot >= 0 and not sim.game["active"][slot]:
				continue
		var p := w.get_pos(k)
		if p.y < -3.0 or absf(p.x) > 9.5 or absf(p.z) > 9.5:
			w.set_pos(k, Vector3(float(k % 5) - 2.0, 7.0, float(k % 3) - 1.0))
			w.set_vel(k, Vector3.ZERO)
			w.set_ang_vel(k, Vector3.ZERO)
			w.wake(k)


# ---------------------------------------------------------------- queries ---

static func run_queries(sim: DetSim) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	var w := sim.world
	for x in [-4.0, -2.0, 0.0, 2.0, 4.0]:
		_ray(out, w, Vector3(x, 12, 0), Vector3(x, -1, 0))
	_ray(out, w, Vector3(-8, 1, 0), Vector3(8, 1, 0))
	var st := w.space_state()
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape_rid = sim.roles["qshape"]
	q.transform = Transform3D(Basis(), Vector3(0, 1.2, 0))
	# The order of query results depends on the broadphase layout, which is not
	# restored by a snapshot (unobservable, not claimed); results are compared as sets.
	var hits := st.intersect_shape(q, 16)
	out.append(hits.size())
	var ords := PackedFloat64Array()
	for h in hits:
		ords.append(w.ordinal_of(h["rid"]))
	ords.sort()
	out.append_array(ords)
	var pq := PhysicsPointQueryParameters3D.new()
	pq.position = Vector3(0, 0.3, 0)
	var ph := st.intersect_point(pq, 8)
	out.append(ph.size())
	var pords := PackedFloat64Array()
	for h in ph:
		pords.append(w.ordinal_of(h["rid"]))
	pords.sort()
	out.append_array(pords)
	var cq := PhysicsShapeQueryParameters3D.new()
	cq.shape_rid = sim.roles["qshape"]
	cq.transform = Transform3D(Basis(), Vector3(-7, 2.0, 0))
	cq.motion = Vector3(14, 0, 0)
	var cm := st.cast_motion(cq)
	out.append(cm[0] if cm.size() > 0 else -1.0)
	out.append(cm[1] if cm.size() > 1 else -1.0)
	return out


static func _ray(out: PackedFloat64Array, w: SimWorld, from: Vector3, to: Vector3) -> void:
	var hit := w.raycast(from, to)
	if hit.is_empty():
		out.append_array(PackedFloat64Array([0, -1, 0, 0, 0, 0]))
		return
	var p: Vector3 = hit["position"]
	var n: Vector3 = hit["normal"]
	out.append_array(PackedFloat64Array([1, w.ordinal_of(hit["rid"]), p.x, p.y, p.z, n.y]))
