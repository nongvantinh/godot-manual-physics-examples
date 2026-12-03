## Scenarios: deterministic world "recipes".
## A recipe is a function that adds the same bodies, in the same order, every
## time it runs. Two worlds built from the same recipe are structurally
## identical, which is the precondition for exact state transfer between them
## (SimWorld.copy_state_from) and for space_clone_state ordinal pairing.
class_name Scenarios
extends RefCounted


static func ground(w: SimWorld, half: float = 30.0, opts: Dictionary = {}) -> int:
	var o := {"color": Palette.GROUND, "tag": "ground", "friction": 0.8}
	o.merge(opts, true)
	return w.add_body("box", Vector3(half * 2.0, 1.0, half * 2.0), Vector3(0, -0.5, 0), PhysicsServer3D.BODY_MODE_STATIC, o)


## A slightly offset tower of boxes, sensitive to solver state and a good
## stress case for exactness (small errors grow quickly).
static func box_stack(w: SimWorld, count: int = 10, origin: Vector3 = Vector3.ZERO) -> Array[int]:
	var ids: Array[int] = []
	for i in count:
		ids.append(w.add_body("box", Vector3.ONE, origin + Vector3(0.04 * i, 0.5 + i * 1.02, 0.03 * i), PhysicsServer3D.BODY_MODE_RIGID,
			{"color": Palette.series(i).lerp(Palette.NEUTRAL, 0.35), "tag": "stack"}))
	return ids


## Seeded mix of spheres, boxes and capsules dropped onto the ground.
static func rain(w: SimWorld, count: int, seed_value: int, area: float = 6.0, height: float = 4.0) -> Array[int]:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var ids: Array[int] = []
	for i in count:
		var p := Vector3(rng.randf_range(-area, area), height + i * 0.6, rng.randf_range(-area, area))
		var kind: String = ["box", "sphere", "capsule"][i % 3]
		var size := Vector3.ONE * rng.randf_range(0.5, 1.0)
		if kind == "sphere":
			size = Vector3.ONE * rng.randf_range(0.25, 0.5)
		elif kind == "capsule":
			size = Vector3(rng.randf_range(0.2, 0.35), rng.randf_range(0.9, 1.4), 0)
		var basis := Basis.from_euler(Vector3(rng.randf() * TAU, rng.randf() * TAU, rng.randf() * TAU))
		ids.append(w.add_body(kind, size, p, PhysicsServer3D.BODY_MODE_RIGID, {
			"basis": basis, "color": Palette.series(i), "bounce": rng.randf_range(0.0, 0.5),
			"friction": rng.randf_range(0.3, 0.9), "tag": "rain"}))
	return ids
