## CannonAgent: an automated shot evaluation on top of speculative worlds.
##
## The agent has to hit a block target hidden behind a berm. It evaluates M
## candidate shots (angle x power). Each candidate runs in its own speculative
## world: built by the same recipe as the live world, state copied in with
## save_state/restore_state, the shot applied, then all candidates are stepped
## off-screen with one space_step_batch per tick. The best candidate is chosen
## and then fired in the live world. Because the candidates are exact copies
## stepped by the same engine, the live result equals the prediction exactly
## (verified by hash and by every recorded trajectory sample).
##
## The agent is application logic. The engine only supplies copy/step.
class_name CannonAgent
extends RefCounted

const START := Vector3(-12.0, 0.8, 0.0)
const BERM_X := -3.0
const ANGLE_RANGE := Vector2(15.0, 70.0)
const POWER_RANGE := Vector2(10.0, 24.0)

var horizon := 150
var candidates: Array[Dictionary] = []   ## {angle, power, world, traj (Array while planning, PackedVector3Array when ready), min_dist, score, hash}
var best: Dictionary = {}
var best_index := -1
var phase := "idle"                        ## idle | planning | ready
var ticks_done := 0
var plan_usec := 0
var world_ticks_simulated := 0
var _target_center := Vector3.ZERO
var _live: SimWorld


## The recipe. Same bodies, same order, every time (a precondition for state copy).
static func build_world(target_x: float, label: String = "cannon") -> SimWorld:
	var w := SimWorld.new(label)
	Scenarios.ground(w, 20.0, {"color": Color(0.20, 0.23, 0.29)})
	w.add_body("box", Vector3(1.0, 3.0, 5.0), Vector3(BERM_X, 1.5, 0), PhysicsServer3D.BODY_MODE_STATIC,
		{"color": Palette.STATIC, "tag": "berm"})
	for yi in 3:
		for zi in 3:
			w.add_body("box", Vector3.ONE * 0.96, Vector3(target_x, 0.5 + yi * 1.0, (zi - 1) * 1.0),
				PhysicsServer3D.BODY_MODE_RIGID, {"color": Palette.series(yi * 3 + zi).lerp(Palette.NEUTRAL, 0.4), "tag": "target", "mass": 1.0})
	w.add_body("sphere", Vector3.ONE * 0.35, START, PhysicsServer3D.BODY_MODE_RIGID,
		{"color": Palette.AUTHORITATIVE, "tag": "projectile", "mass": 3.0, "can_sleep": false, "ccd": true, "bounce": 0.2})
	w.commit()
	return w


static func projectile(w: SimWorld) -> int:
	return w.find_tag("projectile")


static func target_bodies(w: SimWorld) -> Array[int]:
	var out: Array[int] = []
	for i in w.body_info.size():
		if w.body_info[i]["tag"] == "target":
			out.append(i)
	return out


## The action: launch the projectile along +X at `angle_deg` above the horizon.
static func apply_shot(w: SimWorld, angle_deg: float, power: float) -> void:
	var p := projectile(w)
	var a := deg_to_rad(angle_deg)
	w.wake(p)
	w.set_vel(p, Vector3(cos(a), sin(a), 0.0) * power)


## M candidates as an angle x power grid, truncated to exactly m.
static func candidate_grid(m: int) -> Array[Vector2]:
	var out: Array[Vector2] = []
	var n_p := maxi(1, int(round(sqrt(m / 1.5))))
	var n_a := ceili(m / float(n_p))
	for ia in n_a:
		for ip in n_p:
			if out.size() >= m:
				break
			var fa := 0.5 if n_a == 1 else ia / float(n_a - 1)
			var fp := 0.5 if n_p == 1 else ip / float(n_p - 1)
			out.append(Vector2(lerpf(ANGLE_RANGE.x, ANGLE_RANGE.y, fa), lerpf(POWER_RANGE.x, POWER_RANGE.y, fp)))
	return out


## Starts a plan: builds one speculative world per candidate and copies the live
## world's complete state into it. Nothing is stepped yet and `live` is only read.
func begin_plan(live: SimWorld, target_x: float, m: int, p_horizon: int) -> void:
	free_candidates()
	_live = live
	horizon = p_horizon
	ticks_done = 0
	plan_usec = 0
	world_ticks_simulated = 0
	best = {}
	var blob := live.save_state()
	var tb := target_bodies(live)
	var c := Vector3.ZERO
	for i in tb:
		c += live.get_pos(i)
	_target_center = c / tb.size()
	for shot in candidate_grid(m):
		var w := build_world(target_x, "cand")
		w.restore_state(blob)
		w.tick = live.tick
		apply_shot(w, shot.x, shot.y)
		var p := projectile(w)
		var starts := PackedVector3Array()
		for i in tb:
			starts.append(w.get_pos(i))
		candidates.append({
			"angle": shot.x, "power": shot.y, "world": w, "traj": [w.get_pos(p)],
			"min_dist": w.get_pos(p).distance_to(_target_center), "score": 0.0, "hash": "", "starts": starts, "tb": tb,
		})
	phase = "planning"


## Steps all candidate worlds together, one space_step_batch per tick, until the
## time budget is used or the horizon is reached. Returns true when planning is done.
func advance(budget_usec: int) -> bool:
	if phase != "planning":
		return phase == "ready"
	var t0 := Time.get_ticks_usec()
	var worlds: Array = []
	for c in candidates:
		worlds.append(c["world"])
	while ticks_done < horizon:
		SimWorld.step_batch(worlds, SimWorld.DT)
		ticks_done += 1
		world_ticks_simulated += worlds.size()
		for c in candidates:
			var w: SimWorld = c["world"]
			var pos := w.get_pos(projectile(w))
			(c["traj"] as Array).append(pos)
			c["min_dist"] = minf(c["min_dist"], pos.distance_to(_target_center))
		if Time.get_ticks_usec() - t0 >= budget_usec:
			break
	plan_usec += Time.get_ticks_usec() - t0
	if ticks_done >= horizon:
		_finish()
		return true
	return false


func progress() -> float:
	return ticks_done / float(maxi(horizon, 1))


## Scores each candidate (knock-down distance of the target blocks minus half the
## closest approach), keeps the best, and frees every speculative world.
func _finish() -> void:
	var best_i := -1
	for i in candidates.size():
		var c := candidates[i]
		var w: SimWorld = c["world"]
		var disp := 0.0
		var tb: Array = c["tb"]
		var starts: PackedVector3Array = c["starts"]
		for j in tb.size():
			disp += w.get_pos(tb[j]).distance_to(starts[j])
		c["score"] = disp - 0.5 * float(c["min_dist"])
		c["hash"] = w.state_hash()
		c["final_projectile"] = w.get_pos(projectile(w))
		c["traj"] = PackedVector3Array(c["traj"])
		if best_i < 0 or c["score"] > candidates[best_i]["score"]:
			best_i = i
	for c in candidates:
		(c["world"] as SimWorld).free_world()
		c["world"] = null
	best_index = best_i
	best = candidates[best_i] if best_i >= 0 else {}
	phase = "ready"


## Convenience for tests and the headless path: plan to completion.
func plan(live: SimWorld, target_x: float, m: int, p_horizon: int) -> Dictionary:
	begin_plan(live, target_x, m, p_horizon)
	advance(1 << 40)
	return best


func free_candidates() -> void:
	for c in candidates:
		if c["world"] != null:
			(c["world"] as SimWorld).free_world()
	candidates.clear()
	best = {}
	best_index = -1
	phase = "idle"


## Fires the chosen shot in the live world and returns nothing; the caller steps
## the live world and compares with best["traj"] / best["hash"].
func fire(live: SimWorld) -> void:
	apply_shot(live, best["angle"], best["power"])
