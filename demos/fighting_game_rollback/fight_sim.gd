## FightSim: the gameplay rules of the fighting game, as one function:
##
##     simulate_tick(fw: FightWorld, st: FightState, inputs: Array) -> void
##
## Live play, rollback re-simulation, the reference ("oracle") run and the tests
## all call exactly this function; only the world, the inputs and what is done
## with the result differ. It never reads Input, the clock or the scene tree.
##
## Physics is 3D (Jolt) constrained to a side-view plane: linear Z and every
## angular axis of the fighters are locked, the crate may only tumble about Z.
##
## What the ENGINE does here: exact manual stepping (space_step_safe), the
## per-world shape queries (intersect_shape / intersect_ray against this space),
## impulses, contacts and collision response.
## What THIS file does: frame data, the attack state machine, damage, stun,
## block, the round timer and the event list.
class_name FightSim
extends RefCounted

const TICK_RATE := 60
const MAX_HEALTH := 100
const ROUND_TICKS := 60 * 60

# --- input bits (one int per player per tick) ---
const IN_LEFT := 1
const IN_RIGHT := 2
const IN_JUMP := 4
const IN_LIGHT := 8
const IN_HEAVY := 16
const IN_BLOCK := 32

# --- fighter modes ---
const MODE_FREE := 0
const MODE_ATTACK := 1
const MODE_HITSTUN := 2
const MODE_BLOCKSTUN := 3
const MODE_KO := 4
const MODE_NAMES := ["idle", "attack", "hitstun", "blockstun", "KO"]
const NAMES := ["p1", "p2"]

# --- collision layers ---
const L_STATIC := 1
const L_P1 := 2
const L_P2 := 4
const L_CRATE := 8

# --- body ordinals (creation order; identical in every world) ---
const B_FLOOR := 0
const B_WALL_L := 1
const B_WALL_R := 2
const B_CEIL := 3
const B_P1 := 4
const B_P2 := 5
const B_CRATE := 6

const GRAVITY := Vector3(0, -32, 0)
const FIGHTER_R := 0.4
const FIGHTER_H := 1.8
const FIGHTER_MASS := 60.0
const CRATE_SIZE := 0.9
const CRATE_MASS := 4.0
const WALK_SPEED := 4.5
const JUMP_SPEED := 13.0
const STUN_DECAY := 0.88
const STAGE_HALF := 5.0

## Frame data (60 Hz). `frame` counts ticks since the press: frames
## [0, startup) are startup, [startup, startup+active) are active, the rest is
## recovery. box = hitbox full size, off = hitbox centre relative to the
## fighter (x is mirrored by facing), knock = (horizontal, vertical) velocity
## change in m/s that is delivered as an impulse of mass * knock.
const MOVES := {
	"light": {
		"startup": 6, "active": 3, "recovery": 9, "damage": 6, "hitstun": 15, "blockstun": 9,
		"chip": 1, "knock": Vector2(4.0, 0.0), "block_push": 2.0,
		"box": Vector3(1.0, 0.5, 1.0), "off": Vector2(0.95, 0.15),
	},
	"heavy": {
		"startup": 13, "active": 4, "recovery": 20, "damage": 14, "hitstun": 26, "blockstun": 16,
		"chip": 3, "knock": Vector2(9.5, 5.0), "block_push": 4.0,
		"box": Vector3(1.4, 0.8, 1.0), "off": Vector2(1.1, 0.1),
	},
}


# ------------------------------------------------------------------ recipe ---

## Builds one world. Every world (live, oracle, tests, bystanders) is built by
## this function, so bodies exist in the same order and blobs are portable.
## `opts` only sets initial positions (state), never structure.
static func build_world(label: String, opts: Dictionary = {}) -> FightWorld:
	var fw := FightWorld.new()
	var w := SimWorld.new(label, GRAVITY)
	fw.world = w
	var lock_fighter := [
		PhysicsServer3D.BODY_AXIS_LINEAR_Z, PhysicsServer3D.BODY_AXIS_ANGULAR_X,
		PhysicsServer3D.BODY_AXIS_ANGULAR_Y, PhysicsServer3D.BODY_AXIS_ANGULAR_Z]
	var stat := PhysicsServer3D.BODY_MODE_STATIC
	w.add_body("box", Vector3(14, 1, 3), Vector3(0, -0.5, 0), stat,
		{"friction": 0.6, "color": Color(0.27, 0.31, 0.40), "tag": "floor", "layer": L_STATIC})
	w.add_body("box", Vector3(1, 14, 3), Vector3(-5.5, 6.5, 0), stat,
		{"color": Palette.STATIC, "tag": "wall", "layer": L_STATIC})
	w.add_body("box", Vector3(1, 14, 3), Vector3(5.5, 6.5, 0), stat,
		{"color": Palette.STATIC, "tag": "wall", "layer": L_STATIC})
	w.add_body("box", Vector3(12, 1, 3), Vector3(0, 11.0, 0), stat,
		{"color": Palette.STATIC, "tag": "ceiling", "layer": L_STATIC})
	var y := FIGHTER_H * 0.5 + 0.005
	w.add_body("capsule", Vector3(FIGHTER_R, FIGHTER_H, 0), Vector3(opts.get("p1x", -2.5), y, 0),
		PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": FIGHTER_MASS, "friction": 0.0, "lock_axes": lock_fighter, "can_sleep": false,
			"layer": L_P1, "mask": 0xFFFF, "color": Color(0.20, 0.42, 0.92), "tag": "p1"})
	w.add_body("capsule", Vector3(FIGHTER_R, FIGHTER_H, 0), Vector3(opts.get("p2x", 2.5), y, 0),
		PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": FIGHTER_MASS, "friction": 0.0, "lock_axes": lock_fighter, "can_sleep": false,
			"layer": L_P2, "mask": 0xFFFF, "color": Color(0.88, 0.32, 0.66), "tag": "p2"})
	w.add_body("box", Vector3.ONE * CRATE_SIZE, Vector3(opts.get("cratex", 0.0), CRATE_SIZE * 0.5 + 0.005, 0),
		PhysicsServer3D.BODY_MODE_RIGID, {
			"mass": CRATE_MASS, "friction": 0.6, "can_sleep": false, "layer": L_CRATE, "mask": 0xFFFF,
			"lock_axes": [PhysicsServer3D.BODY_AXIS_LINEAR_Z, PhysicsServer3D.BODY_AXIS_ANGULAR_X, PhysicsServer3D.BODY_AXIS_ANGULAR_Y],
			"color": Color(0.58, 0.64, 0.76), "tag": "crate"})
	# Hitbox query shapes (owned by the world, freed with it).
	for m in MOVES:
		fw.hit_shapes[m] = w._make_shape("box", MOVES[m]["box"])
	w.commit()
	return fw


# ------------------------------------------------------------- the one tick ---

## Advances the game by one tick: inputs -> state machines -> hit queries on
## THIS world's space -> damage/knockback -> one physics step.
static func simulate_tick(fw: FightWorld, st: FightState, inputs: Array) -> void:
	var w := fw.world
	var ins: Array[int] = [int(inputs[0]), int(inputs[1])]
	if st.over:
		ins = [0, 0]
	var pos: Array[Vector3] = [w.get_pos(B_P1), w.get_pos(B_P2)]
	for i in 2:
		_update_fighter(fw, st, i, ins[i], pos)
	var hits: Array[Dictionary] = []
	if not st.over:
		for i in 2:
			if st.mode[i] == MODE_ATTACK:
				var h := _detect_hit(fw, st, i, pos)
				if not h.is_empty():
					hits.append(h)
	for h in hits:
		_apply_hit(fw, st, h, pos)
	w.step()
	if not st.over:
		st.timer -= 1
		if st.timer <= 0:
			st.over = true
			if st.health[0] == st.health[1]:
				st.winner = 2
			else:
				st.winner = 0 if st.health[0] > st.health[1] else 1
	st.tick += 1


static func _is_grounded(fw: FightWorld, i: int, vel: Vector3) -> bool:
	if vel.y > 1.0:
		return false
	var w := fw.world
	var idx := fw.fighter_body(i)
	var p := w.get_pos(idx)
	# Ray query on THIS world's space, excluding the fighter itself.
	var hit := w.raycast(p, p - Vector3(0, FIGHTER_H * 0.5 + 0.1, 0), [w.bodies[idx]])
	return not hit.is_empty()


static func _update_fighter(fw: FightWorld, st: FightState, i: int, btn: int, pos: Array[Vector3]) -> void:
	var w := fw.world
	var idx := fw.fighter_body(i)
	var vel := w.get_vel(idx)
	var gr := _is_grounded(fw, i, vel)
	st.grounded[i] = gr
	var pressed: int = btn & ~st.prev_buttons[i]
	st.prev_buttons[i] = btn
	st.blocking[i] = false
	match st.mode[i]:
		MODE_FREE:
			var ox := pos[1 - i].x
			if ox != pos[i].x:
				st.facing[i] = 1 if ox > pos[i].x else -1
			var dir := (1 if (btn & IN_RIGHT) != 0 else 0) - (1 if (btn & IN_LEFT) != 0 else 0)
			var guard := gr and (btn & IN_BLOCK) != 0
			st.blocking[i] = guard
			vel.x = 0.0 if guard else dir * WALK_SPEED
			if gr and not guard and (pressed & IN_JUMP) != 0:
				vel.y = JUMP_SPEED
			if not guard and (pressed & (IN_LIGHT | IN_HEAVY)) != 0:
				st.mode[i] = MODE_ATTACK
				st.move[i] = "light" if (pressed & IN_LIGHT) != 0 else "heavy"
				st.frame[i] = 0
				st.landed_hit[i] = false
				st.landed_crate[i] = false
				if gr:
					vel.x = 0.0
		MODE_ATTACK:
			st.frame[i] += 1
			var m: Dictionary = MOVES[st.move[i]]
			if gr:
				vel.x = 0.0
			if st.frame[i] >= int(m["startup"]) + int(m["active"]) + int(m["recovery"]):
				st.mode[i] = MODE_FREE
				st.move[i] = ""
				st.frame[i] = 0
		MODE_HITSTUN, MODE_BLOCKSTUN:
			st.blocking[i] = st.mode[i] == MODE_BLOCKSTUN
			st.stun[i] -= 1
			if gr:
				vel.x *= STUN_DECAY
			if st.stun[i] <= 0:
				st.mode[i] = MODE_FREE
		MODE_KO:
			if gr:
				vel.x *= STUN_DECAY
	# No standing on the opponent's head: a fighter that lands on top slides off
	# toward the side its centre is on, so the two never swap sides by accident.
	var dx := pos[i].x - pos[1 - i].x
	if not gr and absf(dx) < FIGHTER_R * 2.0 and pos[i].y > pos[1 - i].y + 1.0:
		vel.x = (3.0 if dx > 0.0 else -3.0) if dx != 0.0 else -3.0 * st.facing[i]
	w.set_vel(idx, vel)


## Queries THIS world's space with the active hitbox. Returns {} or
## {attacker, hit_fighter, hit_crate}.
static func _detect_hit(fw: FightWorld, st: FightState, a: int, pos: Array[Vector3]) -> Dictionary:
	var m: Dictionary = MOVES[st.move[a]]
	var f: int = st.frame[a]
	if f < int(m["startup"]) or f >= int(m["startup"]) + int(m["active"]):
		return {}
	if st.landed_hit[a] and st.landed_crate[a]:
		return {}
	var w := fw.world
	var off: Vector2 = m["off"]
	var q := PhysicsShapeQueryParameters3D.new()
	q.shape_rid = fw.hit_shapes[st.move[a]]
	q.transform = Transform3D(Basis(), pos[a] + Vector3(off.x * st.facing[a], off.y, 0))
	var v := 1 - a
	q.collision_mask = (L_P2 if a == 0 else L_P1) | L_CRATE
	q.margin = 0.0
	var res := w.space_state().intersect_shape(q, 8)
	var hit_f := false
	var hit_c := false
	for r in res:
		var rid: RID = r["rid"]
		if rid == w.bodies[fw.fighter_body(v)]:
			hit_f = true
		elif rid == w.bodies[B_CRATE]:
			hit_c = true
	hit_f = hit_f and not st.landed_hit[a]
	hit_c = hit_c and not st.landed_crate[a]
	if not hit_f and not hit_c:
		return {}
	return {"attacker": a, "hit_fighter": hit_f, "hit_crate": hit_c, "move": st.move[a], "dir": st.facing[a]}


static func rng_next(st: FightState) -> int:
	st.rng_state = st.rng_state * 6364136223846793005 + 1442695040888963407
	return (st.rng_state >> 33) & 0x7fffffff


static func _apply_hit(fw: FightWorld, st: FightState, h: Dictionary, pos: Array[Vector3]) -> void:
	var w := fw.world
	var a: int = h["attacker"]
	var v := 1 - a
	var move: String = h["move"]     # captured at detection: a trade may already have cancelled st.move
	var m: Dictionary = MOVES[move]
	var knock: Vector2 = m["knock"]
	var dir: int = h["dir"]
	if h["hit_crate"]:
		st.landed_crate[a] = true
		w.wake(B_CRATE)
		w.apply_impulse(B_CRATE, Vector3(dir * knock.x * 0.7, knock.y + 2.0, 0) * CRATE_MASS)
	if not h["hit_fighter"]:
		return
	st.landed_hit[a] = true
	var vidx := fw.fighter_body(v)
	var guarded: bool = st.blocking[v]
	var roll := rng_next(st) % 3                       # damage variance 0..2
	var dmg: int = int(m["chip"]) if guarded else int(m["damage"]) + roll
	var vel := w.get_vel(vidx)
	if guarded:
		st.mode[v] = MODE_BLOCKSTUN
		st.stun[v] = int(m["blockstun"])
		vel.x = 0.0
		w.set_vel(vidx, vel)
		w.apply_impulse(vidx, Vector3(dir * float(m["block_push"]), 0, 0) * FIGHTER_MASS)
	else:
		st.mode[v] = MODE_HITSTUN
		st.stun[v] = int(m["hitstun"])
		st.move[v] = ""
		vel.x = 0.0
		w.set_vel(vidx, vel)
		w.apply_impulse(vidx, Vector3(dir * knock.x, knock.y, 0) * FIGHTER_MASS)
	st.health[v] = maxi(0, st.health[v] - dmg)
	st.events.append({
		"id": "hit:%d:%s:%s" % [st.tick, NAMES[a], move],
		"tick": st.tick, "attacker": NAMES[a], "victim": NAMES[v], "move": move,
		"damage": dmg, "blocked": guarded, "pos": pos[v] + Vector3(0, 0.3, 0),
	})
	if st.health[v] <= 0:
		st.mode[v] = MODE_KO
		st.over = true
		st.winner = a if st.health[a] > 0 else 2


# ----------------------------------------------------------------- helpers ---

static func buttons_name(b: int) -> String:
	if b == 0:
		return "idle"
	var parts: Array[String] = []
	if (b & IN_LEFT) != 0:
		parts.append("left")
	if (b & IN_RIGHT) != 0:
		parts.append("right")
	if (b & IN_JUMP) != 0:
		parts.append("jump")
	if (b & IN_LIGHT) != 0:
		parts.append("light")
	if (b & IN_HEAVY) != 0:
		parts.append("heavy")
	if (b & IN_BLOCK) != 0:
		parts.append("block")
	return "+".join(parts)


## World-space centre and half-extent of a fighter's hurtbox (the capsule's
## bounding box; the real collider is the capsule in the physics space).
static func hurtbox(pos: Vector3) -> Array:
	return [pos, Vector3(FIGHTER_R, FIGHTER_H * 0.5, FIGHTER_R)]


## World-space centre and half-extent of the active/startup hitbox of fighter i.
static func hitbox(st: FightState, i: int, pos: Vector3) -> Array:
	var m: Dictionary = MOVES[st.move[i]]
	var off: Vector2 = m["off"]
	var box: Vector3 = m["box"]
	return [pos + Vector3(off.x * st.facing[i], off.y, 0), box * 0.5]


static func hitbox_active(st: FightState, i: int) -> bool:
	if st.mode[i] != MODE_ATTACK:
		return false
	var m: Dictionary = MOVES[st.move[i]]
	return st.frame[i] >= int(m["startup"]) and st.frame[i] < int(m["startup"]) + int(m["active"])
