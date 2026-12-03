## DetSim: one laboratory world: a SimWorld built by a scenario recipe plus the
## gameplay state that goes with it.
##
## One gameplay code path: `pre_tick()` applies the scripted inputs of the
## scenario for the tick about to be simulated, the caller advances the world
## (single step or batch), and `post_tick()` delivers queued callbacks and records
## the observation. Reference runs, replays, clones and tests all use these same
## three calls; only the stepping call differs.
##
## Physics state vs gameplay state:
##   physics   -> the engine blob (SimWorld.save_state / restore_state)
##   gameplay  -> `game` (a Dictionary: pool flags, timers, controller state ...)
##   A snapshot is {tick, blob, game}. Restoring only one of the two is a bug.
class_name DetSim
extends RefCounted

var scenario: String = ""
var world: SimWorld
var game: Dictionary = {}
## Recipe outputs (ordinals of special bodies, pool list ...). Identical for every
## world built from the same recipe, never mutated after build; not snapshot state.
var roles: Dictionary = {}
var tags: PackedStringArray = PackedStringArray()
## Area events collected by the monitor callback since the last observation.
var events: PackedInt32Array = PackedInt32Array()
var record_contacts: bool = true
## Exposed so tests can prove nothing is observed twice.
var observations: int = 0
## Raw monitor-callback events ignored in "derived" area mode (diagnostic only).
var raw_events_seen: int = 0


static func create(p_scenario: String, p_label: String, opts: Dictionary = {}) -> DetSim:
	var s := DetSim.new()
	s.scenario = p_scenario
	s.world = SimWorld.new(p_label)
	s.game = {"agitate": opts.get("agitate", false), "area_mode": opts.get("area_mode", "raw")}
	DetScenarios.build(s)
	s.world.commit()
	for i in s.world.body_info.size():
		s.tags.append(str(s.world.body_info[i]["tag"]))
	return s


func free_sim() -> void:
	if world:
		world.free_world()


# ------------------------------------------------------------------- ticks ---

## Scripted inputs for the tick that is about to be simulated (world.tick).
func pre_tick() -> void:
	DetScenarios.pre_tick(self, world.tick)


## Single-step convenience: pre_tick, space_step_safe, post_tick.
func step_single() -> DetObs:
	pre_tick()
	world.step()
	return post_tick()


## Delivers deferred monitor callbacks (space_step_safe only flushes before its
## step, so the events of this tick would otherwise arrive one tick late) and
## records the observation.
func post_tick() -> DetObs:
	world.flush_queries()
	if roles.has("area_shape") and game.get("area_mode", "raw") == "derived":
		derive_area_events()
	return observe()


## Monitor callback target. In "raw" area mode (default) the engine's own enter/exit
## events are recorded exactly as delivered. In "derived" mode they are ignored and
## the events are computed from a shape query against the area volume instead
## (see derive_area_events), which does not depend on the engine's overlap
## bookkeeping and is therefore safe across restore and transfer.
func on_area_event(status: int, rid: RID) -> void:
	if world == null or world.freed:
		return
	if game.get("area_mode", "raw") == "derived":
		raw_events_seen += 1
		return
	events.append(status)
	events.append(world.ordinal_of(rid))


## Restore-safe area events: ordinals of dynamic bodies overlapping the area box
## are queried every tick and diffed against `game["inside"]` (snapshot state).
func derive_area_events() -> void:
	var qp := PhysicsShapeQueryParameters3D.new()
	qp.shape_rid = roles["area_shape"]
	qp.transform = Transform3D(Basis(), roles["area_pos"])
	var now: Array = []
	for h in world.space_state().intersect_shape(qp, 32):
		var o := world.ordinal_of(h["rid"])
		if o >= 0 and world.body_info[o]["mode"] == PhysicsServer3D.BODY_MODE_RIGID:
			now.append(o)
	now.sort()
	var inside: Array = game["inside"]
	for o in now:
		if not inside.has(o):
			events.append(PhysicsServer3D.AREA_BODY_ADDED)
			events.append(o)
	for o in inside:
		if not now.has(o):
			events.append(PhysicsServer3D.AREA_BODY_REMOVED)
			events.append(o)
	game["inside"] = now


# ------------------------------------------------------------- observation ---

func observe() -> DetObs:
	observations += 1
	var o := DetObs.new()
	o.tick = world.tick
	var n := world.bodies.size()
	o.f.resize(n * DetObs.STRIDE)
	var contacts := PackedInt32Array()
	if record_contacts:
		contacts.resize(n)
	for i in n:
		var b := world.bodies[i]
		var xf: Transform3D = PhysicsServer3D.body_get_state(b, PhysicsServer3D.BODY_STATE_TRANSFORM)
		var q := xf.basis.get_rotation_quaternion()
		var v: Vector3 = PhysicsServer3D.body_get_state(b, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
		var w: Vector3 = PhysicsServer3D.body_get_state(b, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
		var k := i * DetObs.STRIDE
		o.f[k] = xf.origin.x
		o.f[k + 1] = xf.origin.y
		o.f[k + 2] = xf.origin.z
		o.f[k + 3] = q.x
		o.f[k + 4] = q.y
		o.f[k + 5] = q.z
		o.f[k + 6] = q.w
		o.f[k + 7] = v.x
		o.f[k + 8] = v.y
		o.f[k + 9] = v.z
		o.f[k + 10] = w.x
		o.f[k + 11] = w.y
		o.f[k + 12] = w.z
		o.f[k + 13] = 1.0 if PhysicsServer3D.body_get_state(b, PhysicsServer3D.BODY_STATE_SLEEPING) else 0.0
		if record_contacts and world.body_info[i]["mode"] != PhysicsServer3D.BODY_MODE_STATIC:
			var ds := PhysicsServer3D.body_get_direct_state(b)
			# A sleeping body keeps reporting the contact count of its last awake
			# step, which is history, not state (it is not in the snapshot): -1 = not meaningful.
			if PhysicsServer3D.body_get_state(b, PhysicsServer3D.BODY_STATE_SLEEPING):
				contacts[i] = -1
			else:
				contacts[i] = ds.get_contact_count() if ds else -1
	if record_contacts:
		o.x["contacts"] = contacts
	if roles.has("pool"):
		var flags := PackedInt32Array()
		for a in game["active"]:
			flags.append(int(a))
		o.x["exist"] = flags
	if DetScenarios.records_queries(scenario):
		o.x["queries"] = DetScenarios.run_queries(self)
	o.x["events"] = events.duplicate()
	events.clear()
	o.finalize()
	return o


# --------------------------------------------------------------- snapshots ---

## {tick, blob, game}. Costs are left in world.last_save_usec / last_blob_size.
func snapshot() -> Dictionary:
	return {"tick": world.tick, "blob": world.save_state(), "game": game.duplicate(true)}


## Restores physics and gameplay state. Returns false if the engine rejected the blob.
func restore(snap: Dictionary) -> bool:
	var ok := world.restore_state(snap["blob"])
	world.tick = snap["tick"]
	game = (snap["game"] as Dictionary).duplicate(true)
	events.clear()
	DetScenarios.after_restore(self)
	return ok


## EXACT transfer (save_state -> restore_state into an identically built world).
func copy_exact_from(src: DetSim) -> bool:
	var ok := world.copy_state_from(src.world)
	world.tick = src.world.tick
	game = src.game.duplicate(true)
	events.clear()
	DetScenarios.after_restore(self)
	return ok


## PARTIAL transfer with space_clone_state (transforms, velocities, sleep flags).
func clone_partial_from(src: DetSim) -> bool:
	var ok := world.clone_state_from(src.world)
	world.tick = src.world.tick
	game = src.game.duplicate(true)
	events.clear()
	DetScenarios.after_restore(self)
	return ok


## Applies a deliberate perturbation to one body (used by the first-divergence
## check). Returns the actual change that reached the physics server.
func perturb(ordinal: int, delta: Vector3) -> Vector3:
	var before := world.get_pos(ordinal)
	world.set_pos(ordinal, before + delta)
	return world.get_pos(ordinal) - before
