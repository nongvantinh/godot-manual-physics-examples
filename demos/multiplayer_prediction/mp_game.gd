## MpGame: the arena recipe and the one gameplay function.
##
##   MpGame.build(world)                           the recipe: identical bodies in identical order
##   MpGame.simulate_tick(world, gs, inputs)       advances gameplay and physics by exactly one tick
##
## `simulate_tick` is called by the authoritative server, by every client's
## prediction, by the reconciliation re-simulation, by the reference simulation
## in the tests and by the scripted scenario. Only the world, the game state and
## the inputs differ between those callers; the code path is the same.
##
## Inputs are plain data: {move: Vector2, jump: bool, fire: bool, seq: int, tick: int}.
## Nothing here reads the keyboard, the clock or any global state.
##
## Object lifecycle: projectiles come from a FIXED POOL of bodies created by the
## recipe. "Spawning" takes a pooled body into play and records that in
## MpGameState; expiry parks it again. The set of bodies therefore never
## changes, which is what lets a physics blob restore into any client world.
class_name MpGame
extends RefCounted

const DT := SimWorld.DT
const N_PLAYERS := 2

# ---- body ordinals (creation order in build()) ----
const IDX_GROUND := 0
const IDX_P0 := 7
const IDX_SWEEPER := 9
const IDX_CRATE0 := 10
const N_CRATES := 8           ## light crates (10..17)
const N_HEAVY := 2            ## heavy boxes (18, 19)
const IDX_BALL := 20          ## heavy ball
const PUSHABLES := 11         ## crates + heavy boxes + ball
const IDX_PROJ0 := 21
const POOL := 6
const BODY_COUNT := 27

# collision layers
const LAYER_STATIC := 1
const LAYER_OBJECT := 2
const LAYER_PLAYER := 4
const LAYER_PROJ := 8
const MASK_ALL := 0xFFFFFFFF
const MASK_GROUND_RAY := LAYER_STATIC | LAYER_OBJECT

# ---- player controller ----
const CAP_RADIUS := 0.35
const CAP_HEIGHT := 1.8
const SPEED := 5.0
const ACCEL := 40.0
const AIR_ACCEL := 14.0
const JUMP_V := 6.5
const FIRE_COOLDOWN := 14
const PROJ_TTL := 100
const PROJ_SPEED := 15.0

# ---- arena ----
const HALF_X := 12.0
const HALF_Z := 8.0
const SWEEPER_PIVOT := Vector3(8.4, 0.35, -4.2)
const SWEEPER_OMEGA := 0.7            ## rad/s
const GOAL_MIN := Vector2(2.5, 0.5)   ## x, z
const GOAL_MAX := Vector2(5.5, 3.5)
const PARK := Vector3(40.0, -6.0, 0.0)
const PLAYER_START := [Vector3(-8.0, 0.92, 2.0), Vector3(8.0, 0.92, 5.0)]

const BOT_SEGMENT := 60


# ------------------------------------------------------------------ recipe ---

## Builds the arena. Calling it on any fresh SimWorld produces a structurally
## identical world, which is the precondition for restoring snapshot blobs
## between worlds.
static func build(w: SimWorld) -> void:
	Scenarios.ground(w, 14.0, {"layer": LAYER_STATIC, "mask": MASK_ALL, "friction": 0.8})
	var st := PhysicsServer3D.BODY_MODE_STATIC
	var wall := {"color": Palette.STATIC, "tag": "wall", "layer": LAYER_STATIC, "mask": MASK_ALL}
	w.add_body("box", Vector3(HALF_X * 2.0 + 1.0, 2.0, 0.5), Vector3(0, 1, -HALF_Z - 0.25), st, wall)
	w.add_body("box", Vector3(HALF_X * 2.0 + 1.0, 2.0, 0.5), Vector3(0, 1, HALF_Z + 0.25), st, wall)
	w.add_body("box", Vector3(0.5, 2.0, HALF_Z * 2.0), Vector3(-HALF_X - 0.25, 1, 0), st, wall)
	w.add_body("box", Vector3(0.5, 2.0, HALF_Z * 2.0), Vector3(HALF_X + 0.25, 1, 0), st, wall)
	w.add_body("box", Vector3(4.0, 0.6, 3.0), Vector3(-9.5, 0.3, -1.5), st,
		{"color": Palette.STATIC.lightened(0.12), "tag": "platform", "layer": LAYER_STATIC, "mask": MASK_ALL})
	w.add_body("box", Vector3(2.0, 1.2, 2.0), Vector3(0.0, 0.6, -6.5), st,
		{"color": Palette.STATIC.lightened(0.12), "tag": "block", "layer": LAYER_STATIC, "mask": MASK_ALL})
	# players (ordinals 7, 8): rigid capsules, rotation locked, driven by velocity
	for p in N_PLAYERS:
		w.add_body("capsule", Vector3(CAP_RADIUS, CAP_HEIGHT, 0), PLAYER_START[p], PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 4.0, "friction": 0.25, "lock_rotation": true, "can_sleep": false,
			"layer": LAYER_PLAYER, "mask": MASK_ALL, "tag": "player%d" % p,
			"color": Palette.CORRECTED if p == 0 else Palette.series(3)})
	# deterministic kinematic sweeper (ordinal 9), pose = f(tick)
	w.add_body("box", Vector3(5.0, 0.5, 0.35), SWEEPER_PIVOT, PhysicsServer3D.BODY_MODE_KINEMATIC, {
		"color": Palette.KINEMATIC, "tag": "sweeper", "layer": LAYER_STATIC, "mask": MASK_ALL, "friction": 0.5})
	# light crates (10..17)
	var crate_pos := [
		Vector3(-4.0, 0.5, 2.0), Vector3(-1.5, 0.5, 2.0),            # the scenario's pair
		Vector3(-2.0, 0.5, -3.0), Vector3(0.9, 0.5, -3.2), Vector3(-5.5, 0.5, -4.2),
		Vector3(3.2, 0.5, -1.6), Vector3(7.2, 0.5, -2.6), Vector3(-6.5, 0.5, 5.2)]
	for i in N_CRATES:
		w.add_body("box", Vector3.ONE, crate_pos[i], PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 1.0, "friction": 0.5, "bounce": 0.0, "layer": LAYER_OBJECT, "mask": MASK_ALL,
			"tag": "crate", "color": Palette.NEUTRAL.darkened(0.2)})
	# heavier dynamic objects (18, 19, 20)
	for pos in [Vector3(-9.0, 0.75, 5.0), Vector3(2.0, 0.75, 5.5)]:
		w.add_body("box", Vector3(1.5, 1.5, 1.5), pos, PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 7.0, "friction": 0.5, "layer": LAYER_OBJECT, "mask": MASK_ALL,
			"tag": "heavy", "color": Color(0.38, 0.44, 0.58)})
	w.add_body("sphere", Vector3(0.55, 0, 0), Vector3(6.0, 0.55, 0.5), PhysicsServer3D.BODY_MODE_RIGID, {
		"mass": 5.0, "friction": 0.4, "bounce": 0.15, "layer": LAYER_OBJECT, "mask": MASK_ALL,
		"tag": "ball", "color": Color(0.93, 0.93, 0.97)})
	# projectile pool (21..26), parked out of play
	for k in POOL:
		w.add_body("sphere", Vector3(0.16, 0, 0), park_pos(k), PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": 0.25, "friction": 0.3, "bounce": 0.2, "layer": LAYER_PROJ, "mask": MASK_ALL,
			"tag": "proj", "color": Color(1.0, 0.95, 0.75)})
	assert(w.bodies.size() == BODY_COUNT)


## A new world built by the recipe, committed (zero-dt step) and ready for save_state.
static func make_world(label: String) -> SimWorld:
	var w := SimWorld.new(label)
	build(w)
	w.commit()
	return w


static func park_pos(k: int) -> Vector3:
	return PARK + Vector3(k * 2.0, 0, 0)


static func sweeper_pose(tick: int) -> Transform3D:
	return Transform3D(Basis(Vector3.UP, float(tick) * SWEEPER_OMEGA * DT), SWEEPER_PIVOT)


# ------------------------------------------------------------------ inputs ---

static func quantize(v: Vector2) -> Vector2:
	if v.length() > 1.0:
		v = v.normalized()
	return Vector2(roundi(v.x * 127.0) / 127.0, roundi(v.y * 127.0) / 127.0)


static func make_input(move: Vector2, jump: bool, fire: bool, seq: int = -1, tick: int = -1) -> Dictionary:
	return {"move": quantize(move), "jump": jump, "fire": fire, "seq": seq, "tick": tick}


static func idle_input() -> Dictionary:
	return make_input(Vector2.ZERO, false, false)


## Input used when none is available: keep moving as before, no jump, no fire,
## no sequence number (so it acknowledges nothing).
static func hold_input(gs: MpGameState, p: int) -> Dictionary:
	return {"move": gs.last_move[p], "jump": false, "fire": false, "seq": -1, "tick": -1}


## Seeded bot: a pure function of (seed, tick), so any client or test can
## regenerate exactly the same input stream.
static func bot_input(seed_value: int, tick: int) -> Dictionary:
	var seg := tick / BOT_SEGMENT
	var phase := tick % BOT_SEGMENT
	var h := (seed_value * 2654435761 + seg * 40503 + 12345) & 0x7FFFFFFF
	var r: Array[float] = []
	for i in 3:
		h = (h * 1103515245 + 12345) & 0x7FFFFFFF
		r.append(float((h >> 8) & 0xFFFF) / 65535.0)
	var move := Vector2.ZERO
	if r[0] > 0.18:
		move = Vector2.from_angle(r[1] * TAU) * (0.6 if r[0] < 0.4 else 1.0)
	var jump := phase == 24 and r[2] > 0.55
	var fire := (phase >= 36 and phase < 38) and r[2] < 0.5
	return make_input(move, jump, fire)


## Scripted input for player 1 in the showcase scenario: walk right and push
## crate A into crate B (and B into the goal), fire, jump, then keep walking.
static func scenario_input(tick: int) -> Dictionary:
	if tick < 24:
		return idle_input()
	if tick < 170:
		return make_input(Vector2(1, 0), false, false)
	if tick < 200:
		return make_input(Vector2.ZERO, false, tick >= 176 and tick < 180)
	if tick < 215:
		return make_input(Vector2(-1, 0), tick == 205, false)
	if tick < 330:
		return make_input(Vector2(-0.7, -0.7), false, tick % 40 == 0)
	if tick < 450:
		return make_input(Vector2(0.9, 0.45), tick == 400, tick % 50 == 0)
	return make_input(Vector2(-0.5, 0.2), false, false)


# ----------------------------------------------------------- the one tick ---

## Advances the world and the game state by one tick. `inputs` maps player index
## to an input record; a missing entry means "hold the previous move".
static func simulate_tick(world: SimWorld, gs: MpGameState, inputs: Dictionary) -> void:
	var tick := world.tick
	# kinematic sweeper: pose is a pure function of the tick being simulated
	world.set_xform(IDX_SWEEPER, sweeper_pose(tick + 1))
	for p in N_PLAYERS:
		var rec: Dictionary = inputs.get(p, {})
		if rec.is_empty():
			rec = hold_input(gs, p)
		_apply_player(world, gs, p, rec)
	_maintain_pool(world, gs)
	world.step()
	_post_step(world, gs, tick + 1)


static func _apply_player(world: SimWorld, gs: MpGameState, p: int, rec: Dictionary) -> void:
	var idx := IDX_P0 + p
	var move: Vector2 = rec["move"]
	if int(rec["seq"]) >= 0:
		gs.ack[p] = int(rec["seq"])
	gs.last_move[p] = move
	if move.length_squared() > 0.0001:
		gs.facing[p] = move.normalized()
	var v := world.get_vel(idx)
	var grounded := is_grounded(world, idx)
	var cur := Vector2(v.x, v.z)
	cur = cur.move_toward(move * SPEED, (ACCEL if grounded else AIR_ACCEL) * DT)
	var vy := v.y
	if rec["jump"] and grounded and vy <= 0.5:
		vy = JUMP_V
	world.set_vel(idx, Vector3(cur.x, vy, cur.y))
	if gs.cooldown[p] > 0:
		gs.cooldown[p] -= 1
	if rec["fire"] and gs.cooldown[p] == 0:
		_fire(world, gs, p)


## Ground check: a ray query against the same world the player lives in.
static func is_grounded(world: SimWorld, idx: int) -> bool:
	var pos := world.get_pos(idx)
	var exclude: Array[RID] = [world.bodies[idx]]
	var hit := world.raycast(pos, pos + Vector3(0, -(CAP_HEIGHT * 0.5 + 0.12), 0), exclude, MASK_GROUND_RAY)
	return not hit.is_empty()


static func _fire(world: SimWorld, gs: MpGameState, p: int) -> void:
	var slot := -1
	for k in POOL:
		if gs.proj_active[k] == 0:
			slot = k
			break
	if slot < 0:
		return   # pool exhausted: the shot is simply not fired
	gs.proj_active[slot] = 1
	gs.proj_ttl[slot] = PROJ_TTL
	gs.proj_owner[slot] = p
	gs.cooldown[p] = FIRE_COOLDOWN
	gs.shots[p] += 1
	var f: Vector2 = gs.facing[p]
	var pid := IDX_PROJ0 + slot
	var pos := world.get_pos(IDX_P0 + p) + Vector3(f.x * 0.85, 0.25, f.y * 0.85)
	world.set_xform(pid, Transform3D(Basis(), pos))
	world.set_vel(pid, Vector3(f.x * PROJ_SPEED, 1.5, f.y * PROJ_SPEED))
	world.set_ang_vel(pid, Vector3.ZERO)
	world.wake(pid)


static func _maintain_pool(world: SimWorld, gs: MpGameState) -> void:
	for k in POOL:
		var pid := IDX_PROJ0 + k
		if gs.proj_active[k] == 1:
			gs.proj_ttl[k] -= 1
			if gs.proj_ttl[k] <= 0:
				gs.proj_active[k] = 0
		if gs.proj_active[k] == 0:
			world.set_xform(pid, Transform3D(Basis(), park_pos(k)))
			world.set_vel(pid, Vector3.ZERO)
			world.set_ang_vel(pid, Vector3.ZERO)


static func _post_step(world: SimWorld, gs: MpGameState, tick_after: int) -> void:
	for j in PUSHABLES:
		if gs.scored[j] >= 0:
			continue
		var pos := world.get_pos(IDX_CRATE0 + j)
		if pos.y < 1.3 and pos.x >= GOAL_MIN.x and pos.x <= GOAL_MAX.x and pos.z >= GOAL_MIN.y and pos.z <= GOAL_MAX.y:
			gs.scored[j] = tick_after
			var best := 0
			var best_d := INF
			for p in N_PLAYERS:
				var pp := world.get_pos(IDX_P0 + p)
				var d := Vector2(pp.x - pos.x, pp.z - pos.z).length_squared()
				if d < best_d:
					best_d = d
					best = p
			gs.scores[best] += 1


# ------------------------------------------------------------- measurement ---

## Largest position difference (metres) between two captures, for the given body ordinals.
static func max_pos_error(ca: Dictionary, cb: Dictionary, ordinals: Array) -> float:
	var m := 0.0
	var ba: Array = ca["bodies"]
	var bb: Array = cb["bodies"]
	for i in ordinals:
		var d: float = ((ba[i]["p"] as Vector3) - (bb[i]["p"] as Vector3)).length()
		m = maxf(m, d)
	return m


static func player_ordinals() -> Array:
	return [IDX_P0, IDX_P0 + 1]


static func crate_ordinals() -> Array:
	var a := []
	for j in PUSHABLES:
		a.append(IDX_CRATE0 + j)
	return a


static func dynamic_ordinals() -> Array:
	var a := player_ordinals() + crate_ordinals()
	for k in POOL:
		a.append(IDX_PROJ0 + k)
	return a
