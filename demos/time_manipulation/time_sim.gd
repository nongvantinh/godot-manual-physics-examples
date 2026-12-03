## TimeSim: one playable world plus its gameplay state, with one gameplay code
## path (`tick_once`) shared by live play, replay, rewind re-execution, the ghost
## world and the tests.
##
## Recipe (identical for every instance, so blobs transfer between instances):
##   0 floor left (static)   1 floor right (static)   2 ledge (static)
##   3 player ball (rigid)   4 sweeper (kinematic)    5 elevator (kinematic)
##   6.. object POOL: 16 crates (boxes) then 8 falling spheres, parked far away
##
## Object creation/destruction never creates or frees a body. "Spawn" brings a
## pooled body into play, "destroy" parks it; the pool membership and the event
## records live in TimeGameState, not in the engine.
class_name TimeSim
extends RefCounted

# --- input encoding: one int64 per tick ---------------------------------------
const K_FWD := 1
const K_BACK := 2
const K_LEFT := 4
const K_RIGHT := 8
const K_JUMP := 16
const K_KICK := 32
const K_SPAWN := 64
const K_DESTROY := 128

# --- recipe constants ----------------------------------------------------------
const B_FLOOR_L := 0
const B_FLOOR_R := 1
const B_LEDGE := 2
const B_PLAYER := 3
const B_SWEEPER := 4
const B_ELEV := 5
const POOL0 := 6
const POOL_BOXES := 16
const POOL_SPHERES := 8
const POOL_SIZE := 24
const BOX := 0.8
const SPHERE_R := 0.35
const PLAYER_R := 0.45
const PLAYER_MASS := 2.0
const PLAYER_START := Vector3(-10.5, 0.6, 0.0)
const MOVE_SPEED := 5.0
const FALL_INTERVAL := 110
const SPHERE_LIFETIME := 540
const PIT_KILL_Y := -3.0
const PIT_X0 := -1.5
const PIT_X1 := 1.5
const SWEEP_CENTER := Vector3(5.0, 0.6, 2.5)
const SWEEP_W := 0.025            ## rad per tick (1.5 rad/s)
const ELEV_POS := Vector3(9.5, 0.0, -4.5)
const ELEV_PERIOD := 420
const COIN_POS := [
	Vector3(-4.0, 0.7, -4.0), Vector3(-10.0, 0.7, 5.0), Vector3(6.5, 0.7, -1.0),
	Vector3(4.5, 0.7, 5.5), Vector3(12.0, 2.4, -4.5), Vector3(-6.0, 0.7, 4.0)]
const COIN_R := 0.95
const SEED := 20261203
const ARENA := Rect2(-12.0, -7.0, 25.0, 14.0)

var world: SimWorld
var gs: TimeGameState


static func create(label: String) -> TimeSim:
	var s := TimeSim.new()
	s.world = SimWorld.new(label)
	s._build()
	return s


func free_sim() -> void:
	if world:
		world.free_world()


# ------------------------------------------------------------------ recipe ---

static func park_pos(slot: int) -> Vector3:
	return Vector3(-400.0 + slot * 8.0, -80.0, -400.0)


func pool_body(slot: int) -> int:
	return POOL0 + slot


func _build() -> void:
	var w := world
	w.add_body("box", Vector3(10.5, 1.0, 14.0), Vector3(-6.75, -0.5, 0), PhysicsServer3D.BODY_MODE_STATIC, {"color": Palette.GROUND, "tag": "ground", "friction": 0.8})
	w.add_body("box", Vector3(11.5, 1.0, 14.0), Vector3(7.25, -0.5, 0), PhysicsServer3D.BODY_MODE_STATIC, {"color": Palette.GROUND, "tag": "ground", "friction": 0.8})
	w.add_body("box", Vector3(2.0, 1.8, 3.0), Vector3(12.0, 0.9, -4.5), PhysicsServer3D.BODY_MODE_STATIC, {"color": Palette.STATIC, "tag": "ledge", "friction": 0.8})
	w.add_body("sphere", Vector3(PLAYER_R, 0, 0), PLAYER_START, PhysicsServer3D.BODY_MODE_RIGID, {
		"mass": PLAYER_MASS, "friction": 0.9, "color": Palette.AUTHORITATIVE, "tag": "player",
		"angular_damp": 2.0, "linear_damp": 0.15, "can_sleep": false})
	w.add_body("box", Vector3(5.0, 0.6, 0.45), SWEEP_CENTER, PhysicsServer3D.BODY_MODE_KINEMATIC, {"color": Palette.KINEMATIC, "tag": "sweeper", "friction": 0.7})
	w.add_body("box", Vector3(3.0, 0.3, 3.0), ELEV_POS + Vector3(0, 0.15, 0), PhysicsServer3D.BODY_MODE_KINEMATIC, {"color": Palette.KINEMATIC, "tag": "elevator", "friction": 0.9})
	for slot in POOL_BOXES:
		w.add_body("box", Vector3.ONE * BOX, park_pos(slot), PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 1.0, "friction": 0.7, "color": Palette.series(slot).lerp(Palette.NEUTRAL, 0.4), "tag": "pool",
			"gravity_scale": 0.0})
	for k in POOL_SPHERES:
		w.add_body("sphere", Vector3(SPHERE_R, 0, 0), park_pos(POOL_BOXES + k), PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 0.6, "friction": 0.5, "bounce": 0.35, "color": Palette.series(3), "tag": "pool",
			"gravity_scale": 0.0})
	gs = TimeGameState.new(POOL_SIZE, SEED)
	w.commit()
	for slot in POOL_SIZE:
		_park(slot)
	# Initial population: a 6-crate stack and four loose crates, brought in play
	# through the same spawn function the game uses later.
	for i in 6:
		_spawn(i, Vector3(-8.0 + 0.03 * i, BOX * 0.5 + i * (BOX + 0.01), -3.0 + 0.02 * i), 0)
	for k in 4:
		var p: Vector3 = [Vector3(-5.0, 0.4, 2.0), Vector3(-4.0, 0.4, 3.6), Vector3(-7.0, 0.4, 0.5), Vector3(3.5, 0.4, -3.0)][k]
		_spawn(6 + k, p, 0)
	_set_mechanisms(0)
	apply_pool_config()


# ------------------------------------------------------------ pool lifecycle ---

func _park(slot: int) -> void:
	var i := pool_body(slot)
	world.set_xform(i, Transform3D(Basis(), park_pos(slot)))
	world.set_vel(i, Vector3.ZERO)
	world.set_ang_vel(i, Vector3.ZERO)
	PhysicsServer3D.body_set_state(world.bodies[i], PhysicsServer3D.BODY_STATE_SLEEPING, true)
	gs.pool_active[slot] = 0


func _spawn(slot: int, pos: Vector3, reason: int) -> void:
	var i := pool_body(slot)
	world.set_xform(i, Transform3D(Basis(), pos))
	world.set_vel(i, Vector3.ZERO)
	world.set_ang_vel(i, Vector3.ZERO)
	world.set_param(i, PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 1.0)
	world.wake(i)
	gs.pool_active[slot] = 1
	gs.pool_born[slot] = gs.tick
	gs.add_event(TimeGameState.Ev.SPAWN, slot, reason)


func _destroy(slot: int, reason: int) -> void:
	gs.add_event(TimeGameState.Ev.DESTROY, slot, reason)
	_park(slot)
	world.set_param(pool_body(slot), PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 0.0)


func _free_slot(first: int, count: int) -> int:
	for s in range(first, first + count):
		if gs.pool_active[s] == 0:
			return s
	return -1


## Re-derives the per-body configuration that is not part of the physics snapshot
## from the pool membership in game state (parked bodies get gravity scale 0).
## Call after every restore.
func apply_pool_config() -> void:
	for slot in POOL_SIZE:
		world.set_param(pool_body(slot), PhysicsServer3D.BODY_PARAM_GRAVITY_SCALE, 1.0 if gs.pool_active[slot] == 1 else 0.0)


# -------------------------------------------------------------- mechanisms ---

## Kinematic mechanisms are pure functions of the tick: nothing to restore.
static func sweeper_basis(t: int) -> Basis:
	return Basis(Vector3.UP, t * SWEEP_W)


static func elevator_y(t: int) -> float:
	return 0.15 + 1.5 * (0.5 - 0.5 * cos(TAU * float(t) / ELEV_PERIOD))


func _set_mechanisms(t: int) -> void:
	world.set_xform(B_SWEEPER, Transform3D(sweeper_basis(t), SWEEP_CENTER))
	world.set_xform(B_ELEV, Transform3D(Basis(), Vector3(ELEV_POS.x, elevator_y(t), ELEV_POS.z)))


# ----------------------------------------------------------------- inputs ---

static func make_input(bits: int, cx: int = 0, cz: int = 0) -> int:
	var v := bits & 0xFF
	if v & K_SPAWN:
		v |= ((cx + 2048) & 0xFFF) << 8
		v |= ((cz + 2048) & 0xFFF) << 20
	return v


static func input_cursor(v: int) -> Vector3:
	var cx := ((v >> 8) & 0xFFF) - 2048
	var cz := ((v >> 20) & 0xFFF) - 2048
	return Vector3(cx / 10.0, 0.0, cz / 10.0)


# ---------------------------------------------------------- gameplay tick ---

## THE gameplay function. Live play, replay, seek re-execution, the ghost and the
## tests all call exactly this. It never reads the keyboard or the clock.
func tick_once(input: int) -> void:
	var t := gs.tick
	var bits := input & 0xFF
	if gs.kick_cd > 0:
		gs.kick_cd -= 1
	if gs.act_cd > 0:
		gs.act_cd -= 1
	_set_mechanisms(t + 1)

	# scheduled falling object (RNG state is part of the game state)
	if t >= gs.next_fall:
		gs.next_fall += FALL_INTERVAL
		var px := gs.rng.randf_range(-9.0, 12.0)
		var pz := gs.rng.randf_range(-5.0, 5.0)
		var s := _free_slot(POOL_BOXES, POOL_SPHERES)
		if s >= 0:
			_spawn(s, Vector3(px, 7.0, pz), 1)
		else:
			gs.add_event(TimeGameState.Ev.SPAWN_FAIL, -1, 1)
	# lifetime expiry of falling objects
	for s in range(POOL_BOXES, POOL_SIZE):
		if gs.pool_active[s] == 1 and t - gs.pool_born[s] >= SPHERE_LIFETIME:
			_destroy(s, 1)

	_player_actions(bits, input)
	world.step()
	gs.tick = world.tick

	# post-step bookkeeping
	for slot in POOL_SIZE:
		if gs.pool_active[slot] == 1 and world.get_pos(pool_body(slot)).y < PIT_KILL_Y:
			_destroy(slot, 0)
	var pp := world.get_pos(B_PLAYER)
	if pp.y < -4.0:
		gs.add_event(TimeGameState.Ev.RESPAWN, -1, 0)
		gs.deaths += 1
		gs.score = maxi(0, gs.score - 5)
		world.set_pos(B_PLAYER, PLAYER_START)
		world.set_vel(B_PLAYER, Vector3.ZERO)
		world.set_ang_vel(B_PLAYER, Vector3.ZERO)
		pp = PLAYER_START
	for c in COIN_POS.size():
		if (gs.coins & (1 << c)) == 0 and pp.distance_to(COIN_POS[c]) < COIN_R:
			gs.coins |= 1 << c
			gs.score += 10
			gs.add_event(TimeGameState.Ev.COIN, c, 0)
	if gs.time_left > 0:
		gs.time_left -= 1


func _player_actions(bits: int, input: int) -> void:
	var p := B_PLAYER
	var pos := world.get_pos(p)
	var vel := world.get_vel(p)
	var dir := Vector3(
		(1.0 if (bits & K_RIGHT) else 0.0) - (1.0 if (bits & K_LEFT) else 0.0), 0.0,
		(1.0 if (bits & K_BACK) else 0.0) - (1.0 if (bits & K_FWD) else 0.0))
	if dir.length_squared() > 0.0:
		dir = dir.normalized()
		gs.facing = Vector2(dir.x, dir.z)
		var want := dir * MOVE_SPEED
		world.apply_impulse(p, Vector3(want.x - vel.x, 0.0, want.z - vel.z) * PLAYER_MASS * 0.2)
	if bits & K_JUMP and vel.y < 1.0:
		var hit := world.raycast(pos, pos + Vector3(0, -(PLAYER_R + 0.12), 0), [world.bodies[p]])
		if not hit.is_empty():
			world.apply_impulse(p, Vector3(0, PLAYER_MASS * 5.5, 0))
	if bits & K_KICK and gs.kick_cd == 0:
		gs.kick_cd = 15
		gs.add_event(TimeGameState.Ev.KICK, -1, 0)
		var f := Vector3(gs.facing.x, 0.0, gs.facing.y)
		for slot in POOL_SIZE:
			if gs.pool_active[slot] == 0:
				continue
			var d := world.get_pos(pool_body(slot)) - pos
			d.y = 0.0
			if d.length() < 2.8 and d.normalized().dot(f) > 0.3:
				world.wake(pool_body(slot))
				world.apply_impulse(pool_body(slot), f * 7.0 + Vector3(0, 2.5, 0))
	if bits & K_SPAWN and gs.act_cd == 0:
		gs.act_cd = 12
		var c := input_cursor(input)
		var s := _free_slot(0, POOL_BOXES)
		if s >= 0:
			_spawn(s, Vector3(clampf(c.x, ARENA.position.x, ARENA.end.x), 4.5, clampf(c.z, ARENA.position.y, ARENA.end.y)), 2)
		else:
			gs.add_event(TimeGameState.Ev.SPAWN_FAIL, -1, 2)
	if bits & K_DESTROY and gs.act_cd == 0:
		gs.act_cd = 12
		var best := -1
		var bd := 4.0
		for slot in POOL_BOXES:
			if gs.pool_active[slot] == 1:
				var dd := world.get_pos(pool_body(slot)).distance_to(pos)
				if dd < bd:
					bd = dd
					best = slot
		if best >= 0:
			_destroy(best, 2)


# ----------------------------------------------------------- state transfer ---

## Restores a timeline snapshot: physics (all bodies, in one engine call) plus the
## application-level parts (game state, tick counter, pool configuration).
func restore(blob: PackedByteArray, g: TimeGameState) -> bool:
	var ok := world.restore_state(blob)
	gs = g.duplicate()
	world.tick = gs.tick
	apply_pool_config()
	return ok


## Exact copy of another instance (same recipe): physics via copy_state_from.
func copy_from(other: TimeSim) -> bool:
	var ok := world.copy_state_from(other.world)
	gs = other.gs.duplicate()
	world.tick = gs.tick
	apply_pool_config()
	return ok


func player_pos() -> Vector3:
	return world.get_pos(B_PLAYER)


## Bit-level fingerprint of physics and gameplay state.
func state_hash() -> String:
	return world.state_hash() + "/" + gs.digest()


func compare_to(other: TimeSim) -> Dictionary:
	return StateCompare.compare_worlds(world, other.world)


## Reference run: a fresh instance replayed from tick 0 with the given inputs.
static func reference_run(inputs: PackedInt64Array, to_tick: int, label: String = "reference") -> TimeSim:
	var s := TimeSim.create(label)
	for t in mini(to_tick, inputs.size()):
		s.tick_once(inputs[t])
	return s
