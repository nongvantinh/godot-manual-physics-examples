## BatchRecipes: the deterministic world recipes used by the batch demo.
## A recipe adds the same bodies, in the same order, for the same (kind, bodies,
## seed). Two worlds built by one recipe are structurally identical, which is
## what makes exact state transfer (fork) and exact reset (restore) possible.
## Every world is one 10 m x 10 m arena (ground + four low walls) so that many of
## them tile cleanly on one stage.
class_name BatchRecipes
extends RefCounted

const KINDS: Array[String] = ["rain", "stack", "ramp"]
const TILE_HALF := 5.0
const WALL_COLOR := Color(0.30, 0.33, 0.40)


static func build(kind: String, bodies: int, seed_value: int, label: String = "world") -> SimWorld:
	var w := SimWorld.new(label)
	Scenarios.ground(w, TILE_HALF, {"color": Color(0.20, 0.23, 0.29)})
	_walls(w)
	match kind:
		"stack":
			_stack(w, bodies, seed_value)
		"ramp":
			_ramp(w, bodies, seed_value)
		_:
			Scenarios.rain(w, bodies, seed_value, 3.6, 3.0)
	# New bodies join Jolt on the next step; commit() makes them part of the
	# first snapshot without advancing time.
	w.commit()
	return w


static func _walls(w: SimWorld) -> void:
	var h := 0.8
	var t := 0.3
	var s := TILE_HALF
	var o := {"color": WALL_COLOR, "tag": "wall", "friction": 0.4}
	w.add_body("box", Vector3(2 * s + t, h, t), Vector3(0, h * 0.5, -s), PhysicsServer3D.BODY_MODE_STATIC, o)
	w.add_body("box", Vector3(2 * s + t, h, t), Vector3(0, h * 0.5, s), PhysicsServer3D.BODY_MODE_STATIC, o)
	w.add_body("box", Vector3(t, h, 2 * s), Vector3(-s, h * 0.5, 0), PhysicsServer3D.BODY_MODE_STATIC, o)
	w.add_body("box", Vector3(t, h, 2 * s), Vector3(s, h * 0.5, 0), PhysicsServer3D.BODY_MODE_STATIC, o)


## Columns of six slightly jittered boxes. The jitter is seeded, so each world
## topples differently and at a different time.
static func _stack(w: SimWorld, bodies: int, seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var per := 6
	var cols := ceili(bodies / float(per))
	var made := 0
	for c in cols:
		var cx := float((c % 3) - 1) * 2.6
		var cz := (float(floori(c / 3.0)) - 0.5) * 2.6
		var n := mini(per, bodies - made)
		for i in n:
			var pos := Vector3(cx + rng.randf_range(-0.14, 0.14), 0.4 + i * 0.82, cz + rng.randf_range(-0.14, 0.14))
			var yaw := rng.randf_range(-0.12, 0.12)
			w.add_body("box", Vector3.ONE * 0.8, pos, PhysicsServer3D.BODY_MODE_RIGID, {
				"basis": Basis(Vector3.UP, yaw),
				"color": Palette.series(made).lerp(Palette.NEUTRAL, 0.35), "tag": "stack"})
			made += 1


## A static ramp with seeded spheres and boxes released at the top.
static func _ramp(w: SimWorld, bodies: int, seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var tilt := deg_to_rad(20.0)
	w.add_body("box", Vector3(7.0, 0.3, 4.4), Vector3(-1.2, 2.0, 0), PhysicsServer3D.BODY_MODE_STATIC,
		{"basis": Basis(Vector3.BACK, -tilt), "color": Palette.STATIC, "tag": "ramp", "friction": 0.5})
	for i in bodies:
		var p := Vector3(rng.randf_range(-4.4, -3.0), 4.4 + i * 0.5, rng.randf_range(-1.5, 1.5))
		if i % 3 == 1:
			w.add_body("box", Vector3.ONE * rng.randf_range(0.45, 0.7), p, PhysicsServer3D.BODY_MODE_RIGID,
				{"basis": Basis(Vector3.UP, rng.randf() * TAU), "color": Palette.series(i), "tag": "ramp_piece", "friction": 0.5})
		else:
			w.add_body("sphere", Vector3.ONE * rng.randf_range(0.28, 0.45), p, PhysicsServer3D.BODY_MODE_RIGID,
				{"color": Palette.series(i), "tag": "ramp_piece", "bounce": rng.randf_range(0.1, 0.5), "friction": 0.3})


## The body a fork pushes: the last body in creation order (always dynamic).
static func probe_body(w: SimWorld) -> int:
	return w.bodies.size() - 1
