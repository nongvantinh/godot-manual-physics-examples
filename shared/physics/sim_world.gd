## SimWorld: a thin, explicit wrapper around one PhysicsServer3D space that is
## advanced only by manual stepping.
##
## Why server-level bodies instead of RigidBody3D nodes?
##   * Snapshot/restore and cloning work on spaces and their bodies. Keeping the
##     bodies at the server level makes ownership, creation order and cleanup
##     explicit, which the state APIs depend on.
##   * RigidBody3D nodes only receive their transform when the space flushes its
##     queries (space_step_safe flushes before it steps), so after a manual step a
##     node shows the previous tick. Reading the server directly avoids that lag.
##     See docs/engine_api.md, "Node synchronisation".
##
## Every custom-engine call is written out in full (PhysicsServer3D.space_*) so
## you can copy the pattern straight into your own project.
##
## Engine calls used here:
##   space_set_stepping_mode(space, SPACE_STEPPING_MODE_MANUAL)
##   space_step_safe / space_step / space_step_batch
##   space_save_state / space_restore_state / space_clone_state
##   space_get_feature
class_name SimWorld
extends RefCounted

const DT := 1.0 / 60.0

# --- process-wide lifecycle accounting (used by leak tests and diagnostics) ---
static var live_spaces: int = 0
static var live_bodies: int = 0
static var live_shapes: int = 0
static var live_joints: int = 0
static var live_areas: int = 0
static var spaces_created_total: int = 0
static var spaces_freed_total: int = 0

var label: String = "world"
var space: RID
## Bodies in creation order. The index is the body's ordinal, and the ordinal is
## the identity used to match bodies between structurally identical worlds.
var bodies: Array[RID] = []
## Description of each body (same index as `bodies`); used by WorldView and comparisons.
var body_info: Array[Dictionary] = []
var shapes: Array[RID] = []
var joints: Array[RID] = []
var areas: Array[RID] = []
## Number of manual steps (dt > 0) this world has taken. The application owns
## this counter; manual steps do not advance Engine.get_physics_frames().
var tick: int = 0
var freed: bool = false

# --- last measured costs, in microseconds (wall clock, Time.get_ticks_usec) ---
var last_step_usec: int = 0
var last_save_usec: int = 0
var last_restore_usec: int = 0
var last_clone_usec: int = 0
var last_blob_size: int = 0
var total_step_usec: int = 0
var total_steps: int = 0


func _init(p_label: String = "world", gravity: Vector3 = Vector3(0, -9.8, 0)) -> void:
	label = p_label
	space = PhysicsServer3D.space_create()
	PhysicsServer3D.space_set_active(space, true)
	# The key line: the engine's automatic physics loop will never advance this
	# space. It moves only when we call space_step*/space_step_batch.
	PhysicsServer3D.space_set_stepping_mode(space, PhysicsServer3D.SPACE_STEPPING_MODE_MANUAL)
	# A space RID addresses the space's default area for gravity settings.
	PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY, gravity.length())
	if gravity.length() > 0.0:
		PhysicsServer3D.area_set_param(space, PhysicsServer3D.AREA_PARAM_GRAVITY_VECTOR, gravity.normalized())
	live_spaces += 1
	spaces_created_total += 1


## Reports the backend's support levels for this space (NONE=0, PARTIAL=1, FULL=2).
func features() -> Dictionary:
	return {
		"manual_step": PhysicsServer3D.space_get_feature(space, PhysicsServer3D.FEATURE_MANUAL_STEP),
		"snapshot": PhysicsServer3D.space_get_feature(space, PhysicsServer3D.FEATURE_STATE_SNAPSHOT),
		"clone": PhysicsServer3D.space_get_feature(space, PhysicsServer3D.FEATURE_STATE_CLONE),
	}


# ------------------------------------------------------------------ bodies ---

## Adds a body and returns its ordinal (index in `bodies`).
## kind: "box" (size = full extents), "sphere" (size.x = radius),
##       "capsule" (size.x = radius, size.y = total height), "cylinder" (same as capsule).
## mode: PhysicsServer3D.BODY_MODE_STATIC / KINEMATIC / RIGID / RIGID_LINEAR.
## opts: mass, friction, bounce, gravity_scale, linear_damp, angular_damp,
##       basis (Basis), lock_rotation (bool), can_sleep (bool), contacts (int),
##       ccd (bool), layer (int), mask (int), color (Color), tag (String),
##       center_of_mass (Vector3), shape_offset (Transform3D).
func add_body(kind: String, size: Vector3, pos: Vector3, mode: int = PhysicsServer3D.BODY_MODE_RIGID, opts: Dictionary = {}) -> int:
	var shape := _make_shape(kind, size)
	var body := PhysicsServer3D.body_create()
	PhysicsServer3D.body_set_mode(body, mode)
	PhysicsServer3D.body_add_shape(body, shape, opts.get("shape_offset", Transform3D.IDENTITY))
	_apply_body_opts(body, opts)
	PhysicsServer3D.body_set_space(body, space)
	PhysicsServer3D.body_set_state(body, PhysicsServer3D.BODY_STATE_TRANSFORM, Transform3D(opts.get("basis", Basis.IDENTITY), pos))
	bodies.append(body)
	body_info.append({
		"kind": kind, "size": size, "mode": mode,
		"color": opts.get("color", Color(0.75, 0.78, 0.85)),
		"tag": opts.get("tag", ""),
		"shapes": [{"kind": kind, "size": size, "xform": opts.get("shape_offset", Transform3D.IDENTITY)}],
	})
	live_bodies += 1
	return bodies.size() - 1


## Adds another shape to an existing body (compound bodies, e.g. a spacecraft).
func add_shape_to(index: int, kind: String, size: Vector3, xform: Transform3D) -> void:
	var shape := _make_shape(kind, size)
	PhysicsServer3D.body_add_shape(bodies[index], shape, xform)
	(body_info[index]["shapes"] as Array).append({"kind": kind, "size": size, "xform": xform})


func _make_shape(kind: String, size: Vector3) -> RID:
	var shape: RID
	match kind:
		"box":
			shape = PhysicsServer3D.box_shape_create()
			PhysicsServer3D.shape_set_data(shape, size * 0.5)
		"sphere":
			shape = PhysicsServer3D.sphere_shape_create()
			PhysicsServer3D.shape_set_data(shape, size.x)
		"capsule":
			shape = PhysicsServer3D.capsule_shape_create()
			PhysicsServer3D.shape_set_data(shape, {"radius": size.x, "height": size.y})
		"cylinder":
			shape = PhysicsServer3D.cylinder_shape_create()
			PhysicsServer3D.shape_set_data(shape, {"radius": size.x, "height": size.y})
		_:
			push_error("SimWorld: unknown shape kind '%s'" % kind)
			shape = PhysicsServer3D.sphere_shape_create()
			PhysicsServer3D.shape_set_data(shape, 0.5)
	shapes.append(shape)
	live_shapes += 1
	return shape


func _apply_body_opts(body: RID, opts: Dictionary) -> void:
	if opts.has("mass"):
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_MASS, opts["mass"])
	PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_FRICTION, opts.get("friction", 0.6))
	PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_BOUNCE, opts.get("bounce", 0.0))
	if opts.has("gravity_scale"):
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, opts["gravity_scale"])
	if opts.has("linear_damp"):
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_LINEAR_DAMP_MODE, PhysicsServer3D.BODY_DAMP_MODE_REPLACE)
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_LINEAR_DAMP, opts["linear_damp"])
	if opts.has("angular_damp"):
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_ANGULAR_DAMP_MODE, PhysicsServer3D.BODY_DAMP_MODE_REPLACE)
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_ANGULAR_DAMP, opts["angular_damp"])
	if opts.has("center_of_mass"):
		PhysicsServer3D.body_set_param(body, PhysicsServer3D.BODY_PARAM_CENTER_OF_MASS, opts["center_of_mass"])
	if opts.get("lock_rotation", false):
		for axis in [PhysicsServer3D.BODY_AXIS_ANGULAR_X, PhysicsServer3D.BODY_AXIS_ANGULAR_Y, PhysicsServer3D.BODY_AXIS_ANGULAR_Z]:
			PhysicsServer3D.body_set_axis_lock(body, axis, true)
	if opts.has("lock_axes"):
		for axis in opts["lock_axes"]:
			PhysicsServer3D.body_set_axis_lock(body, axis, true)
	if opts.has("can_sleep"):
		PhysicsServer3D.body_set_state(body, PhysicsServer3D.BODY_STATE_CAN_SLEEP, opts["can_sleep"])
	if opts.has("contacts"):
		PhysicsServer3D.body_set_max_contacts_reported(body, opts["contacts"])
	if opts.get("ccd", false):
		PhysicsServer3D.body_set_enable_continuous_collision_detection(body, true)
	if opts.has("layer"):
		PhysicsServer3D.body_set_collision_layer(body, opts["layer"])
	if opts.has("mask"):
		PhysicsServer3D.body_set_collision_mask(body, opts["mask"])


## Adds a pin joint between two bodies (ordinals). Joints are part of the
## Jolt snapshot (EStateRecorderState::All) but are not copied by space_clone_state.
func add_pin_joint(a: int, local_a: Vector3, b: int, local_b: Vector3) -> RID:
	var j := PhysicsServer3D.joint_create()
	PhysicsServer3D.joint_make_pin(j, bodies[a], local_a, bodies[b], local_b)
	joints.append(j)
	live_joints += 1
	return j


## Adds a monitoring area. `callback(status, rid, instance_id, body_shape, area_shape)`
## runs when the space flushes queries (space_step_safe does this before stepping,
## or call flush_queries()).
func add_area(size: Vector3, pos: Vector3, callback: Callable = Callable()) -> RID:
	var a := PhysicsServer3D.area_create()
	var shape := _make_shape("box", size)
	PhysicsServer3D.area_add_shape(a, shape)
	PhysicsServer3D.area_set_space(a, space)
	PhysicsServer3D.area_set_transform(a, Transform3D(Basis(), pos))
	PhysicsServer3D.area_set_monitorable(a, true)
	if callback.is_valid():
		PhysicsServer3D.area_set_monitor_callback(a, callback)
	areas.append(a)
	live_areas += 1
	return a


# ---------------------------------------------------------------- stepping ---

## Advances this world by exactly one tick. space_step_safe performs
## sync -> space_flush_queries -> space_step -> end_sync.
func step(dt: float = DT) -> void:
	var t0 := Time.get_ticks_usec()
	PhysicsServer3D.space_step_safe(space, dt)
	last_step_usec = Time.get_ticks_usec() - t0
	total_step_usec += last_step_usec
	total_steps += 1
	if dt > 0.0:
		tick += 1


## Advances many worlds by one tick under a single sync/end_sync handshake.
## Spaces are stepped serially, in array order, on the main thread.
static func step_batch(worlds: Array, dt: float = DT) -> int:
	var rids: Array[RID] = []
	for w in worlds:
		rids.append((w as SimWorld).space)
	var t0 := Time.get_ticks_usec()
	PhysicsServer3D.space_step_batch(rids, dt)
	var elapsed := Time.get_ticks_usec() - t0
	for w in worlds:
		if dt > 0.0:
			(w as SimWorld).tick += 1
	return elapsed


## Commits freshly created bodies into the backend without advancing time.
## Jolt adds new bodies on the next step, so a snapshot taken before the first
## step would not contain them. Call commit() once after building a world and
## before the first save_state(). Does not change `tick`.
func commit() -> void:
	PhysicsServer3D.space_step_safe(space, 0.0)


## Delivers deferred area / body monitor callbacks for this space now.
func flush_queries() -> void:
	PhysicsServer3D.space_flush_queries(space)


# --------------------------------------------------------- state transfer ---

## Captures the complete backend state (Jolt: EStateRecorderState::All, i.e.
## bodies, contact cache and constraints) into an opaque blob.
## The blob does not include `tick` or any gameplay state; store those yourself.
func save_state() -> PackedByteArray:
	var t0 := Time.get_ticks_usec()
	var blob := PhysicsServer3D.space_save_state(space)
	last_save_usec = Time.get_ticks_usec() - t0
	last_blob_size = blob.size()
	return blob


## Restores a blob. Transactional: on failure the space is left untouched.
## The blob must come from this space or from a structurally identical one
## (same bodies created in the same order); see docs/engine_api.md §4.3.
func restore_state(blob: PackedByteArray) -> bool:
	var t0 := Time.get_ticks_usec()
	var ok := PhysicsServer3D.space_restore_state(space, blob)
	last_restore_usec = Time.get_ticks_usec() - t0
	return ok


## EXACT transfer: copy another world's complete state into this one by saving
## a blob from `other` and restoring it here. Both worlds must have been built
## by the same recipe (same bodies, same order). Verified bit-exact on this
## engine build (tests/engine/test_state_transfer.gd). `other` is only read.
func copy_state_from(other: SimWorld) -> bool:
	var blob := other.save_state()
	var ok := restore_state(blob)
	last_clone_usec = other.last_save_usec + last_restore_usec
	return ok


## PARTIAL transfer with the engine's space_clone_state: transforms, velocities
## and sleep flags only, matched by creation order. Contact caches and joints
## are not copied, so later steps can diverge from the source (FEATURE_STATE_CLONE
## is PARTIAL). Use copy_state_from() when you need exact equivalence.
func clone_state_from(other: SimWorld) -> bool:
	var t0 := Time.get_ticks_usec()
	var ok := PhysicsServer3D.space_clone_state(other.space, space)
	last_clone_usec = Time.get_ticks_usec() - t0
	return ok


# ------------------------------------------------------ body state helpers ---

func get_xform(i: int) -> Transform3D:
	return PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_TRANSFORM)

func get_pos(i: int) -> Vector3:
	return get_xform(i).origin

func get_vel(i: int) -> Vector3:
	return PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)

func get_ang_vel(i: int) -> Vector3:
	return PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)

func is_sleeping(i: int) -> bool:
	return PhysicsServer3D.body_get_state(bodies[i], PhysicsServer3D.BODY_STATE_SLEEPING)

func set_xform(i: int, xf: Transform3D) -> void:
	PhysicsServer3D.body_set_state(bodies[i], PhysicsServer3D.BODY_STATE_TRANSFORM, xf)

func set_pos(i: int, p: Vector3) -> void:
	set_xform(i, Transform3D(get_xform(i).basis, p))

func set_vel(i: int, v: Vector3) -> void:
	PhysicsServer3D.body_set_state(bodies[i], PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, v)

func set_ang_vel(i: int, v: Vector3) -> void:
	PhysicsServer3D.body_set_state(bodies[i], PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, v)

func wake(i: int) -> void:
	PhysicsServer3D.body_set_state(bodies[i], PhysicsServer3D.BODY_STATE_SLEEPING, false)

func apply_impulse(i: int, impulse: Vector3, at: Vector3 = Vector3.ZERO) -> void:
	PhysicsServer3D.body_apply_impulse(bodies[i], impulse, at)

func apply_force(i: int, force: Vector3, at: Vector3 = Vector3.ZERO) -> void:
	PhysicsServer3D.body_apply_force(bodies[i], force, at)

func apply_torque(i: int, torque: Vector3) -> void:
	PhysicsServer3D.body_apply_torque(bodies[i], torque)

func set_param(i: int, param: int, value: Variant) -> void:
	PhysicsServer3D.body_set_param(bodies[i], param, value)

## Number of contacts reported for a body during the last step (requires opts.contacts > 0).
func contact_count(i: int) -> int:
	var ds := PhysicsServer3D.body_get_direct_state(bodies[i])
	return ds.get_contact_count() if ds else 0

func direct_body_state(i: int) -> PhysicsDirectBodyState3D:
	return PhysicsServer3D.body_get_direct_state(bodies[i])

func find_tag(tag: String) -> int:
	for i in body_info.size():
		if body_info[i]["tag"] == tag:
			return i
	return -1


# ----------------------------------------------------------------- queries ---

## Queries run against this space only, independently of the scene's default world.
func space_state() -> PhysicsDirectSpaceState3D:
	return PhysicsServer3D.space_get_direct_state(space)

func raycast(from: Vector3, to: Vector3, exclude: Array[RID] = [], mask: int = 0xFFFFFFFF) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to, mask, exclude)
	return space_state().intersect_ray(q)

## Returns the ordinal of a body RID, or -1.
func ordinal_of(rid: RID) -> int:
	return bodies.find(rid)


# -------------------------------------------------------- observable state ---

## Captures everything observable through the public body API, per body:
## position, rotation (quaternion), linear/angular velocity, sleeping.
## Not observable through the API (and therefore never claimed equal):
## contact manifolds, warm-start caches, broadphase layout, island state.
func capture() -> Dictionary:
	var out := []
	for i in bodies.size():
		var xf := get_xform(i)
		out.append({
			"p": xf.origin,
			"q": xf.basis.get_rotation_quaternion(),
			"v": get_vel(i),
			"w": get_ang_vel(i),
			"s": is_sleeping(i),
		})
	return {"tick": tick, "bodies": out}


## Bit-level fingerprint of the observable state (positions, rotations,
## velocities, sleep flags) as 16 hex chars of SHA-256. Equal hashes mean
## bit-identical observable state; they say nothing about unobservable state.
func state_hash() -> String:
	return StateCompare.hash_capture(capture())


# ----------------------------------------------------------------- cleanup ---

## Frees every RID this world owns. Order matters on Jolt: joints and bodies
## first, then areas and shapes, then the space. Freeing a space that still
## contains bodies crashes this engine build (verified, SIGSEGV).
func free_world() -> void:
	if freed:
		return
	freed = true
	for j in joints:
		PhysicsServer3D.free_rid(j)
	live_joints -= joints.size()
	for b in bodies:
		PhysicsServer3D.free_rid(b)
	live_bodies -= bodies.size()
	for a in areas:
		PhysicsServer3D.free_rid(a)
	live_areas -= areas.size()
	for s in shapes:
		PhysicsServer3D.free_rid(s)
	live_shapes -= shapes.size()
	PhysicsServer3D.free_rid(space)
	live_spaces -= 1
	spaces_freed_total += 1
	joints.clear()
	bodies.clear()
	areas.clear()
	shapes.clear()


static func lifecycle_counts() -> Dictionary:
	return {
		"spaces": live_spaces, "bodies": live_bodies, "shapes": live_shapes,
		"joints": live_joints, "areas": live_areas,
		"spaces_created_total": spaces_created_total, "spaces_freed_total": spaces_freed_total,
	}
