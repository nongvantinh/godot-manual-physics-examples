## Trajectory Prediction: aim a projectile and see its real predicted future.
##
## Scene, UI and input handling. The simulation lives in trajectory_sim.gd (recipe
## and one-tick function) and trajectory_session.gd (live world, prediction worlds,
## flight bookkeeping), which the automated tests use directly.
##
## Engine functionality used here: manual-stepped spaces, save/restore of a whole
## space, contact reporting. Application logic: everything else (the incremental
## prediction scheduler, the error comparison, the drawing).
extends Node3D

const HELP := """[b]What you are looking at[/b]
You aim a shot. Before you fire, the game already knows where it will go, including every bounce, every domino it topples and every crate it shoves. It does [b]not[/b] use a formula. It makes a hidden [b]copy[/b] of the whole world, fires the shot in the copy, and [b]fast-forwards the copy[/b] with the same physics engine (240 ticks in a fraction of a second). The recorded path is the prediction.

[color=#40d9f2][b]Cyan[/b][/color]: the prediction. Dots are one physics tick (1/60 s) apart; big dots every half second; rings and [b]t=..[/b] labels are predicted collisions; translucent cyan bodies are where things will end up.
[color=#ffa83d][b]Amber[/b][/color]: what the live world really does after you fire.
[color=#ff5c5c][b]Red[/b][/color]: reality left the prediction.

[b]Why it matches exactly[/b]
The copy is built by the same recipe as the live world and receives the live state byte for byte (space_save_state then space_restore_state). Same state, same inputs, same engine: the same result, to the last bit. The badge [b]LIVE WORLD UNCHANGED[/b] compares the live world's saved state, hash and tick before and after every slice of prediction work. Predicting never touches the real world.

[b]Prediction is only as good as its assumptions[/b]
A prediction assumes nothing else will happen. Press [b]Disturb the world after launch[/b] to shove a body and flip the gate during the flight: the world no longer follows the prediction and the error graph turns red from that moment. If real future inputs differ, the future differs. The same happens if the prediction uses a coarser time step than the live world ([b]Prediction time step[/b]): the physics is then a different computation.

[b]Controls[/b]
Left-drag: aim (direction from the launcher = elevation, distance = speed). Arrow keys: Up/Down elevation, Left/Right azimuth. [b]Space[/b]: launch. [b]Shift+click[/b] ground (or Edit mode): place or remove a crate from the fixed pool of 6. Sliders and toggles on the left. R resets everything."""

const AIM_BUDGET_USEC := 7000
const LABEL_FONT := 56
const LABEL_PIXEL := 0.0066

var sess: TrajectorySession
var shell: DemoShell
var cam: OrbitCamera
var overlay: TrajOverlay
var live_view: WorldView
var ghost_views: Array[WorldView] = []
var error_graph := LineGraph.new()

# --- user parameters ---
var speed := 16.0
var elev := 45.0
var azim := 0.0
var mat_idx := 1
var horizon := 4.0
var max_steps := 480
var dt_mult := 1
var continuous := true
var edit_mode := false

var _speed_slider: HSlider
var _elev_slider: HSlider
var _azim_slider: HSlider
var _mover_toggle: CheckButton
var _aiming := false
var _launch_requested := false
var _disturb_requested := false
var _launch_ms := 0.0

# --- 3D visuals ---
var dots_pred: TrajDots
var dots_act: TrajDots
var lines := Trail.new()
var barrel: MeshInstance3D
var loaded_ball: MeshInstance3D
var target_disc: MeshInstance3D
var target_label: Label3D
var gate_label: Label3D
var event_marks: Array[MeshInstance3D] = []
var event_labels: Array[Label3D] = []
var time_labels: Array[Label3D] = []
var div_mark: MeshInstance3D
var div_label: Label3D
var _shown_job: TrajectorySession.Job = null
var _shown_flight: TrajectorySession.Flight = null
var _shown_actual_n := -1
var _shown_err_n := -1

# --- scenario helper (screenshots) ---
var _scenario_log := ""


func _ready() -> void:
	SceneKit.add_environment(self)
	SceneKit.add_grid(self, 24)
	cam = SceneKit.add_orbit_camera(self, Vector3(4.9, 1.8, 0.0), 28.0, 6.0, -17.0)
	_build_static_visuals()
	shell = DemoShell.create(self, "Trajectory Prediction",
		"See the real future of a shot before you fire it: the physics engine, run ahead in a copy of the world.", HELP)
	shell.reset_requested.connect(_reset)
	overlay = TrajOverlay.new()
	shell.root.add_child(overlay)
	shell.root.move_child(overlay, 0)
	_build_panels()
	_reset()


# =================================================================== setup ===

func _build_static_visuals() -> void:
	dots_pred = TrajDots.new()
	add_child(dots_pred)
	dots_act = TrajDots.new()
	dots_act.set_on_top()
	add_child(dots_act)
	add_child(lines)
	# launcher
	barrel = MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = 0.2
	cm.bottom_radius = 0.26
	cm.height = 1.5
	barrel.mesh = cm
	barrel.material_override = SceneKit.material(Color(0.35, 0.38, 0.45))
	add_child(barrel)
	var base := MeshInstance3D.new()
	var bm := CylinderMesh.new()
	bm.top_radius = 0.5
	bm.bottom_radius = 0.7
	bm.height = 1.1
	base.mesh = bm
	base.material_override = SceneKit.material(Color(0.25, 0.27, 0.33))
	base.position = TrajectorySim.LAUNCH_POS - Vector3(0, 0.95, 0)
	add_child(base)
	loaded_ball = MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = TrajectorySim.PROJ_RADIUS
	sm.height = TrajectorySim.PROJ_RADIUS * 2.0
	loaded_ball.mesh = sm
	loaded_ball.material_override = SceneKit.material(Palette.AUTHORITATIVE, false, 0.6)
	loaded_ball.position = TrajectorySim.LAUNCH_POS
	add_child(loaded_ball)
	# target zone
	target_disc = MeshInstance3D.new()
	var td := CylinderMesh.new()
	td.top_radius = TrajectorySim.TARGET_RADIUS
	td.bottom_radius = TrajectorySim.TARGET_RADIUS
	td.height = 0.04
	target_disc.mesh = td
	target_disc.material_override = SceneKit.material(Color(0.36, 0.86, 0.48, 0.5), true)
	target_disc.position = TrajectorySim.TARGET_CENTER + Vector3(0, 0.03, 0)
	add_child(target_disc)
	var ring := PackedVector3Array()
	for i in 49:
		var a := TAU * i / 48.0
		ring.append(TrajectorySim.TARGET_CENTER + Vector3(cos(a), 0.06, sin(a)) * TrajectorySim.TARGET_RADIUS)
	lines.add_line(ring, Palette.CORRECTED)
	lines.commit()
	# scenery labels
	_label("Launcher", Vector3(-9.8, 0.35, 2.2))
	_label("Bouncy pad: restitution 1.0", Vector3(-6.6, 0.35, 3.9))
	gate_label = _label("Moving gate", Vector3(TrajectorySim.GATE_X, 0.35, 3.9))
	_label("Ice ramp: friction 0.02", Vector3(3.0, 2.4, -2.6))
	_label("Rough ramp: friction 1.6", Vector3(3.0, 0.35, 4.4))
	_label("Dominoes", Vector3(7.6, 0.35, 1.7))
	_label("Ball", Vector3(9.0, 0.35, 4.9))
	_label("Crates", Vector3(12.6, 0.35, 2.4))
	target_label = _label("TARGET", TrajectorySim.TARGET_CENTER + Vector3(-0.8, 0.35, 2.7), Palette.CORRECTED)
	# prediction markers
	for i in 9:
		var m := MeshInstance3D.new()
		var s := SphereMesh.new()
		s.radius = 0.17
		s.height = 0.34
		m.mesh = s
		m.material_override = SceneKit.material(Color(0.9, 1.0, 1.0), false, 2.0)
		m.visible = false
		add_child(m)
		event_marks.append(m)
		var l := _label("", Vector3.ZERO, Palette.PREDICTED)
		l.pixel_size = 0.0082
		l.visible = false
		event_labels.append(l)
	for i in 8:
		var l := _label("", Vector3.ZERO, Color(0.55, 0.9, 0.97))
		l.font_size = 40
		l.visible = false
		time_labels.append(l)
	div_mark = MeshInstance3D.new()
	var dm := SphereMesh.new()
	dm.radius = 0.3
	dm.height = 0.6
	div_mark.mesh = dm
	div_mark.material_override = SceneKit.material(Palette.DIVERGENCE, false, 2.0)
	div_mark.visible = false
	add_child(div_mark)
	div_label = _label("", Vector3.ZERO, Palette.DIVERGENCE)
	div_label.visible = false


func _label(text: String, pos: Vector3, color: Color = Palette.TEXT_DIM) -> Label3D:
	var l := SceneKit.label3d(self, text, pos, color, LABEL_FONT)
	l.pixel_size = LABEL_PIXEL
	l.font_size = LABEL_FONT
	return l


func _build_panels() -> void:
	shell.add_section("1  AIM  (left-drag, or sliders)")
	_speed_slider = shell.add_slider("Launch speed (m/s)", 3, 30, 0.5, speed, func(v): speed = v; _aim_changed(), "%.1f")
	_elev_slider = shell.add_slider("Elevation (deg)", 0, 85, 1, elev, func(v): elev = v; _aim_changed(), "%d")
	_azim_slider = shell.add_slider("Azimuth (deg, left/right)", -30, 30, 1, azim, func(v): azim = v; _aim_changed(), "%d")
	var mats: Array = []
	for m in TrajectorySim.MATERIALS:
		mats.append("%s  e=%.2f  mu=%.2f  %.1f kg" % [m["name"], m["bounce"], m["friction"], m["mass"]])
	shell.add_option("Projectile material", mats, mat_idx, func(i): mat_idx = i; _aim_changed())
	var lb := shell.add_button("LAUNCH   (Space)", func(): _launch_requested = true, "Fire the shot in the live world")
	lb.add_theme_color_override("font_color", Palette.AUTHORITATIVE)
	shell.add_button("Disturb the world after launch", func(): _disturb_requested = true,
		"Shoves the body your shot will hit and flips the gate while the shot is in flight. The prediction did not know about it.")
	shell.add_note("The shot is launched in the real world. The prediction was computed beforehand in a copy.")

	shell.add_section("2  PREDICTION")
	shell.add_slider("Horizon (seconds)", 0.5, 8.0, 0.5, horizon, func(v): horizon = v; _pred_params_changed(), "%.1f")
	shell.add_slider("Max prediction steps", 30, 900, 10, max_steps, func(v): max_steps = int(v); _pred_params_changed(), "%d")
	shell.add_option("Prediction time step", [
		"1/60 s (= live, exact)", "1/30 s (2x coarser)", "1/20 s (3x coarser)", "1/10 s (6x coarser)"], 0,
		func(i): dt_mult = [1, 2, 3, 6][i]; _pred_params_changed())
	shell.add_toggle("Continuous prediction", continuous, func(v): continuous = v)
	shell.add_button("Predict now", func(): sess.request_refresh(), "Recompute the prediction from the current live state")

	shell.add_section("3  WORLD")
	_mover_toggle = shell.add_toggle("Moving gate runs", true, func(v): sess.queue_mover(v); sess.request_refresh())
	shell.add_toggle("Edit mode: click places / removes crates", edit_mode, func(v): edit_mode = v)
	shell.add_button("Add a crate (from the pool of 6)", _add_crate)
	shell.add_button("Remove the last placed crate", _remove_crate)
	shell.add_note("Shift+click the ground also places or removes a crate. Pool bodies are moved in and out of play; the recipe never changes, so the prediction stays exact.")

	error_graph.title = "Prediction error vs time (m)"
	error_graph.x_label = "t (s)"
	shell.add_right(error_graph)
	shell.right_box.move_child(error_graph, 1)
	shell.add_note("Error = distance between the predicted and the real position at the same tick. Flat zero means bit-exact.", true)


func _reset() -> void:
	if sess != null:
		sess.free_all()
	for v in ghost_views:
		v.queue_free()
	ghost_views.clear()
	if live_view != null:
		live_view.queue_free()
	sess = TrajectorySession.new()
	live_view = WorldView.create(sess.live, self, {"hidden_tags": ["yard"]})
	for p in sess.preds:
		ghost_views.append(WorldView.create(p, self, {"ghost": true, "color": Palette.PREDICTED, "alpha": 0.5, "hide_static": true}))
		ghost_views[-1].visible = false
	_shown_job = null
	_shown_flight = null
	_shown_actual_n = -1
	_shown_err_n = -1
	_aiming = false
	_launch_requested = false
	_disturb_requested = false
	error_graph.clear_series()
	dots_pred.clear()
	dots_act.clear()
	if _mover_toggle != null:
		_mover_toggle.set_pressed_no_signal(true)
	_hide_marks()
	_update_aim_visual()
	shell.log_event("Course rebuilt. Aim, then press Space.")


# ================================================================== aiming ===

func _launch_params() -> Dictionary:
	return TrajectorySim.launch_params(speed, elev, azim, mat_idx)


func _pred_steps() -> int:
	var dt := TrajectorySim.DT * dt_mult
	return clampi(int(ceil(horizon / dt)), 1, max_steps)


func _aim_changed() -> void:
	if sess == null:
		return
	sess.request_refresh()
	if sess.flight != null and not sess.flight.active:
		sess.clear_flight()
	_update_aim_visual()


func _pred_params_changed() -> void:
	if sess == null:
		return
	sess.request_refresh()


func _update_aim_visual() -> void:
	var dir := (_launch_params()["vel"] as Vector3).normalized()
	barrel.transform = Transform3D(Basis(Quaternion(Vector3.UP, dir)), TrajectorySim.LAUNCH_POS + dir * 0.7)
	loaded_ball.position = TrajectorySim.LAUNCH_POS + dir * 1.6


func _set_aim(p_speed: float, p_elev: float, p_azim: float) -> void:
	speed = clampf(p_speed, 3.0, 30.0)
	elev = clampf(p_elev, 0.0, 85.0)
	azim = clampf(p_azim, -30.0, 30.0)
	_speed_slider.set_value_no_signal(speed)
	_elev_slider.set_value_no_signal(elev)
	_azim_slider.set_value_no_signal(azim)
	# the labels next to the sliders only update on value_changed; emit to refresh them
	_speed_slider.value_changed.emit(speed)
	_elev_slider.value_changed.emit(elev)
	_azim_slider.value_changed.emit(azim)


func _aim_to(mouse: Vector2) -> void:
	var o := cam.camera.unproject_position(TrajectorySim.LAUNCH_POS)
	var v := mouse - o
	if v.length() < 10.0:
		return
	_set_aim(v.length() / 16.0, rad_to_deg(atan2(-v.y, v.x)), azim)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if shell.mouse_over_ui():
					return
				if edit_mode or mb.shift_pressed:
					_edit_click(mb.position)
				else:
					_aiming = true
					_aim_to(mb.position)
			else:
				_aiming = false
	elif event is InputEventMouseMotion and _aiming:
		_aim_to((event as InputEventMouseMotion).position)
	elif event is InputEventKey:
		var k := event as InputEventKey
		if k.pressed and not k.echo and k.keycode == KEY_SPACE:
			_launch_requested = true
			get_viewport().set_input_as_handled()


func _edit_click(mouse: Vector2) -> void:
	var hit: Variant = cam.mouse_on_plane(mouse, 0.0)
	if hit == null:
		return
	var p: Vector3 = hit
	var x := roundf(p.x * 2.0) / 2.0
	var z := roundf(p.z * 2.0) / 2.0
	var near := sess.slot_near(p.x, p.z, 0.9)
	if near >= 0:
		sess.queue_remove(near)
		sess.request_refresh()
		shell.log_event("Crate removed: pool slot %d returns to the yard." % (near + 1))
		return
	_place_crate_at(Vector3(x, 0.52, z))


func _place_crate_at(pos: Vector3) -> bool:
	if pos.x < -9.0 or pos.x > 19.0 or absf(pos.z) > 9.0:
		shell.toast("Outside the course", Palette.DIVERGENCE)
		return false
	var slot := sess.first_free_slot()
	if slot < 0:
		shell.toast("The pool of %d crates is used up. Click a crate to remove it." % TrajectorySim.POOL_COUNT, Palette.DIVERGENCE)
		return false
	if not sess.spot_is_free(pos):
		shell.toast("That spot is occupied", Palette.DIVERGENCE)
		return false
	sess.queue_place(slot, pos)
	sess.request_refresh()
	shell.log_event("Crate placed from pool slot %d (a pooled body moved into play)." % (slot + 1))
	return true


func _add_crate() -> void:
	for spot in TrajectorySim.DEFAULT_SPOTS:
		if _place_crate_at(spot):
			return


func _remove_crate() -> void:
	var active := sess._slots_after_pending()
	for i in range(TrajectorySim.POOL_COUNT - 1, -1, -1):
		if active[i]:
			sess.queue_remove(i)
			sess.request_refresh()
			return


func _handle_held_keys(delta: float) -> void:
	var de := 0.0
	var da := 0.0
	if Input.is_physical_key_pressed(KEY_UP):
		de += 1.0
	if Input.is_physical_key_pressed(KEY_DOWN):
		de -= 1.0
	if Input.is_physical_key_pressed(KEY_RIGHT):
		da += 1.0
	if Input.is_physical_key_pressed(KEY_LEFT):
		da -= 1.0
	if de != 0.0 or da != 0.0:
		_set_aim(speed, elev + de * 30.0 * delta, azim + da * 20.0 * delta)


# ============================================================ simulation tick ===

func _physics_process(_delta: float) -> void:
	if _launch_requested:
		_launch_requested = false
		_do_launch()
	if _disturb_requested:
		_disturb_requested = false
		_do_disturb()
	sess.step_live()
	live_view.sync()
	sess.pump(AIM_BUDGET_USEC, _pred_steps(), dt_mult, _launch_params(), continuous)


func _do_launch() -> void:
	var t0 := Time.get_ticks_usec()
	var f := sess.launch(_launch_params(), _pred_steps(), dt_mult)
	_launch_ms = (Time.get_ticks_usec() - t0) / 1000.0
	shell.log_event("Fired at tick %d. Prediction computed first (%d steps, %.0f ms), then applied to the live world." % [f.launch_tick, f.pred.steps, _launch_ms])


func _do_disturb() -> void:
	var f := sess.flight
	if f == null or not f.active:
		shell.toast("Fire a shot first, then disturb the world while it is in flight", Palette.DIVERGENCE)
		return
	# Shove the first dynamic body the prediction says the shot will hit (or a crate)
	var target: int = sess.ids["crates"][0]
	for e in f.pred.events:
		var tag: String = e["tag"]
		if tag in ["domino", "crate", "ball", "pool"]:
			target = e["collider"]
			break
	var mass: float = PhysicsServer3D.body_get_param(sess.live.bodies[target], PhysicsServer3D.BODY_PARAM_MASS)
	sess.queue_nudge(target, Vector3(1.4, 1.8, 1.2) * mass)
	var gate_on: bool = sess.gs["mover_on"]
	sess.queue_mover(not gate_on)
	if _mover_toggle != null:
		_mover_toggle.set_pressed_no_signal(not gate_on)
	shell.log_event("[color=%s]Mid-flight: %s shoved, gate flipped. The prediction could not know.[/color]" % [
		Palette.hex(Palette.DIVERGENCE), TrajectorySim.tag_name(sess.live.body_info[target]["tag"])])


# ================================================================== visuals ===

func _process(delta: float) -> void:
	_handle_held_keys(delta)
	_update_visuals()
	_update_hud()


func _hide_marks() -> void:
	for m in event_marks:
		m.visible = false
	for l in event_labels:
		l.visible = false
	for l in time_labels:
		l.visible = false
	div_mark.visible = false
	div_label.visible = false
	lines.clear()
	var ring := PackedVector3Array()
	for i in 49:
		var a := TAU * i / 48.0
		ring.append(TrajectorySim.TARGET_CENTER + Vector3(cos(a), 0.06, sin(a)) * TrajectorySim.TARGET_RADIUS)
	lines.add_line(ring, Palette.CORRECTED)
	lines.commit()


func _update_visuals() -> void:
	var f := sess.flight
	var j: TrajectorySession.Job = f.pred if f != null else sess.last_job
	if j != _shown_job:
		_draw_prediction(j)
		_shown_job = j
		_shown_actual_n = -1
	if f != _shown_flight:
		_shown_flight = f
		_shown_actual_n = -1
		_shown_err_n = -1
		error_graph.clear_series()
	loaded_ball.visible = f == null or not f.active
	for v in ghost_views:
		if v.visible:
			v.sync()
	if f != null:
		var n := f.actual.size() + f.err_proj.size() * 1000
		if n != _shown_actual_n:
			_draw_actual(f)
			_shown_actual_n = n
		if f.err_proj.size() != _shown_err_n:
			_update_graph(f)
			_shown_err_n = f.err_proj.size()
	else:
		dots_act.clear()
		div_mark.visible = false
		div_label.visible = false
		error_graph.set_y_range(0.0, 0.05)
		error_graph.set_x_range(0.0, horizon)
		error_graph.queue_redraw()


func _draw_prediction(j: TrajectorySession.Job) -> void:
	_hide_marks()
	dots_pred.clear()
	for v in ghost_views:
		v.visible = false
	target_label.text = "TARGET"
	(target_disc.material_override as StandardMaterial3D).albedo_color = Color(0.36, 0.86, 0.48, 0.4)
	if j == null:
		return
	var pts: Array = []
	var radii: Array = []
	var cols: Array = []
	var pos: Array = j.body_pos[j.proj_di]
	var last_drawn := Vector3(INF, INF, INF)
	var tick_secs := 0
	for i in pos.size():
		var p: Vector3 = pos[i]
		if p.y < -1.0:
			break
		var big := (i * j.mult) % 30 == 0
		if not big and p.distance_to(last_drawn) < 0.06:
			continue
		last_drawn = p
		pts.append(p)
		radii.append(0.13 if big else 0.075)
		cols.append(Color(0.75, 1.0, 1.0, 1.0) if big else Palette.PREDICTED)
		if big and (i * j.mult) % 60 == 0 and i > 0 and tick_secs < time_labels.size():
			var l := time_labels[tick_secs]
			l.text = "%d s" % int(round(i * j.dt))
			l.position = p + Vector3(0, 0.5, 0.0)
			l.visible = true
			tick_secs += 1
	dots_pred.set_dots(pts, radii, cols)
	# predicted contacts: a marker and a short "t=.. s" label in 3D; names in the overlay list
	var groups := _group_events(j)
	var placed: Array[Vector3] = []
	for gi in mini(groups.size(), event_marks.size()):
		var g: Dictionary = groups[gi]
		var at: Vector3 = pos[mini(g["step"] + 1, pos.size() - 1)]
		event_marks[gi].position = at
		event_marks[gi].visible = true
		var lp := at + Vector3(0, 1.0, 0.5)
		var moved := true
		while moved:
			moved = false
			for q in placed:
				if absf(q.x - lp.x) < 2.6 and absf(q.y - lp.y) < 0.62:
					lp.y = q.y + 0.66
					moved = true
		placed.append(lp)
		var l := event_labels[gi]
		l.position = lp
		l.text = "t=%.2f s" % g["t"]
		l.visible = true
	overlay.event_lines = []
	for gi in mini(groups.size(), 7):
		var g: Dictionary = groups[gi]
		overlay.event_lines.append("t=%.2f s   %s%s   impulse %.1f N\u00b7s" % [
			g["t"], TrajectorySim.tag_name(g["tag"]), (" x%d" % g["count"]) if g["count"] > 1 else "", g["impulse"]])
	# bodies the shot will move: cyan paths and translucent end poses
	var gv := ghost_views[j.world_idx]
	gv.visible = true
	for i in gv.world.bodies.size():
		gv.set_body_visible(i, j.affected.has(i))
	for b in j.affected:
		var di: int = sess.ids["dyn"].find(b)
		var arr: Array = j.body_pos[di]
		var path := PackedVector3Array()
		for s in range(0, arr.size(), 3):
			path.append(arr[s])
		path.append(arr[arr.size() - 1])
		lines.add_line(path, Color(0.25, 0.85, 0.95, 0.55))
	lines.commit()
	# target
	if j.hit_step >= 0:
		target_label.text = "TARGET: HIT"
		(target_disc.material_override as StandardMaterial3D).albedo_color = Color(0.36, 0.95, 0.5, 0.75)


## Merges bursts of contacts with the same kind of body (a domino chain) into one entry.
func _group_events(j: TrajectorySession.Job) -> Array:
	var out: Array = []
	var last_tag := ""
	var last_t := -10.0
	for e in j.events:
		var tag: String = e["tag"]
		if e["impulse"] < 0.05:
			continue
		if tag == last_tag and e["t"] - last_t < 0.8:
			last_t = e["t"]
			out[-1]["count"] += 1
			out[-1]["impulse"] = maxf(out[-1]["impulse"], e["impulse"])
			continue
		if not out.is_empty() and e["t"] - out[-1]["t"] < 0.1:
			continue   # a second contact of the same instant (e.g. pad and ground at once)
		last_tag = tag
		last_t = e["t"]
		out.append({"t": e["t"], "step": e["step"], "tag": tag, "count": 1, "impulse": e["impulse"]})
	return out


func _draw_actual(f: TrajectorySession.Flight) -> void:
	var pts: Array = []
	var radii: Array = []
	var cols: Array = []
	var last_drawn := Vector3(INF, INF, INF)
	for i in f.actual.size():
		var p := f.actual[i]
		if p.y < -1.0:
			break
		var diverged := i > 0 and i - 1 < f.err_proj.size() and f.err_proj[i - 1] > 1e-5
		var big := i % 30 == 0
		if not big and p.distance_to(last_drawn) < 0.06:
			continue
		last_drawn = p
		pts.append(p)
		radii.append(0.07 if big else 0.042)
		cols.append(Palette.DIVERGENCE if diverged else Palette.AUTHORITATIVE)
	dots_act.set_dots(pts, radii, cols)
	if f.disturb_step >= 0:
		div_mark.position = f.disturb_pos + Vector3(0, 0.9, 0)
		div_mark.visible = true
		div_label.position = f.disturb_pos + Vector3(0, 1.8, 0)
		div_label.text = "world changed, t=%.2f s" % ((f.disturb_step + 1) * TrajectorySim.DT)
		div_label.visible = true
	elif f.first_div_proj >= 0:
		div_mark.position = f.actual[f.first_div_proj + 1]
		div_mark.visible = true
		div_label.position = div_mark.position + Vector3(0, 0.9, 0)
		div_label.text = "diverges t=%.2f s" % ((f.first_div_proj + 1) * TrajectorySim.DT)
		div_label.visible = true


func _update_graph(f: TrajectorySession.Flight) -> void:
	var a := PackedVector2Array()
	var b := PackedVector2Array()
	for i in f.err_proj.size():
		var t := (i + 1) * TrajectorySim.DT
		a.append(Vector2(t, f.err_proj[i]))
		b.append(Vector2(t, f.err_world[i]))
	error_graph.set_series("worst body", b, Palette.ACCENT, 1.5)
	error_graph.set_series("projectile", a, Palette.DIVERGENCE, 2.0)
	var mx := maxf(f.max_err_world, f.max_err_proj)
	error_graph.set_y_range(0.0, maxf(0.05, mx * 1.1))
	error_graph.set_x_range(0.0, f.pred.steps * f.pred.dt)
	error_graph.markers.clear()
	if f.disturb_step >= 0:
		error_graph.markers.append({"x": (f.disturb_step + 1) * TrajectorySim.DT, "color": Palette.DIVERGENCE, "label": "disturbed"})


# ==================================================================== HUD ===

func _fmt_err(e: float) -> String:
	return "0 (bit-exact)" if e == 0.0 else StateCompare.fmt_err(e) + " m"


func _update_hud() -> void:
	var live := sess.live
	var ok := sess.last_check_ok and sess.checks_failed == 0
	overlay.proof_ok = ok
	overlay.proof_title = "LIVE WORLD UNCHANGED" if ok else "LIVE WORLD WAS MODIFIED"
	overlay.proof_sub = "Prediction ran in a copy. Live state compared before/after: %d checks, %d failed" % [sess.checks_ok, sess.checks_failed]

	var f := sess.flight
	var j: TrajectorySession.Job = f.pred if f != null else sess.last_job
	var jb := sess.job
	# pipeline strip
	if jb != null:
		overlay.stage = 2
		overlay.progress = float(jb.done_steps) / maxf(1.0, jb.steps)
		overlay.steps_text = "Computing: %d / %d ticks of the copy (%.1f s of future). The live world keeps running (tick %d)." % [jb.done_steps, jb.steps, jb.done_steps * jb.dt, live.tick]
	else:
		overlay.stage = 3
		overlay.progress = 1.0
		if j != null:
			overlay.steps_text = "Last refresh: %d ticks (%.1f s of future) computed in %s. Made at tick %d; live is at tick %d." % [j.done_steps, j.done_steps * j.dt, RollingStat.fmt_usec(j.usec_total()), j.start_tick, live.tick]
		else:
			overlay.steps_text = "No prediction yet."
	# verdict banner
	var status := ""
	if f != null:
		var n := f.err_proj.size()
		var mismatch := f.pred.mult > 1
		var t_now := f.steps * TrajectorySim.DT
		if f.max_err_world == 0.0:
			overlay.verdict_color = Palette.CORRECTED
			overlay.verdict_title = ("REALITY MATCHES THE PREDICTION, BIT FOR BIT" if not f.active else "Flying: reality coincides with the prediction so far")
			overlay.verdict_sub = "max error 0 over %d ticks (%.2f s) · %d predicted contacts, %d real, same ticks: %s" % [
				n, n * TrajectorySim.DT, f.pred.events.size(), f.events.size(), "yes" if _same_events(f) else "NO"]
			status = "[b]Reality = prediction.[/b] The amber dots land exactly inside the cyan ones: same state, same inputs, same engine, so the same future."
		elif f.disturb_step >= 0:
			overlay.verdict_color = Palette.DIVERGENCE
			overlay.verdict_title = "DIVERGED: the world changed after the prediction"
			overlay.verdict_sub = "world differs from t=%.2f s; projectile %s; max error %s" % [
				(f.first_div_world + 1) * TrajectorySim.DT,
				("differs from t=%.2f s" % ((f.first_div_proj + 1) * TrajectorySim.DT)) if f.first_div_proj >= 0 else "not (yet) affected",
				_fmt_err(maxf(f.max_err_proj, 0.0))]
			status = "[b]The prediction assumed nothing else would change.[/b] You changed the world at t=%.2f s, so the real future left the cyan line (red dots). Predictions are only valid for the inputs they assumed." % ((f.disturb_step + 1) * TrajectorySim.DT)
		elif mismatch:
			overlay.verdict_color = Color(1.0, 0.7, 0.3)
			overlay.verdict_title = "TIME-STEP MISMATCH: prediction used dt = 1/%d s, live uses 1/60 s" % (60 / f.pred.mult)
			overlay.verdict_sub = "different integration steps are a different computation: max error %s over %d ticks" % [_fmt_err(f.max_err_world), n]
			status = "[b]Same physics, different time step, different result.[/b] Always predict with the same dt as the live world. The graph shows how the error grows, especially after collisions."
		else:
			overlay.verdict_color = Palette.DIVERGENCE
			overlay.verdict_title = "DIVERGED"
			overlay.verdict_sub = "max error %s" % _fmt_err(f.max_err_world)
		status += "  [color=%s]t=%.2f s into the flight.[/color]" % [Palette.hex(Palette.TEXT_DIM), t_now]
	elif j != null:
		overlay.verdict_color = Palette.PREDICTED
		var tail := ""
		var sub := ""
		var ep: Vector3 = j.body_pos[j.proj_di][j.body_pos[j.proj_di].size() - 1]
		if j.hit_step >= 0:
			tail = "Predicted: HITS the target at t=%.2f s" % ((j.hit_step + 1) * j.dt)
		else:
			tail = "Predicted: MISSES the target"
			if ep.y > -1.0:
				sub = "rests near x=%.1f, z=%.1f  |  " % [ep.x, ep.z]
		overlay.verdict_title = tail
		overlay.verdict_sub = sub + "%d contacts, %d bodies move  |  Space = fire" % [j.events.size(), j.affected.size()]
		status = "[b]Aiming.[/b] The [color=%s]cyan dots[/color] are not a formula: a copy of the world was fast-forwarded %d ticks by the physics engine. Drag to re-aim; the copy is recomputed. [color=%s]Space = fire.[/color]" % [
			Palette.hex(Palette.PREDICTED), j.steps, Palette.hex(Palette.AUTHORITATIVE)]
		if sess.gs["mover_on"] and not continuous:
			status += "  [color=#ff9a5c]Gate is moving and continuous prediction is off: this prediction is going stale.[/color]"
	else:
		overlay.event_lines = []
		overlay.verdict_title = "Computing the first prediction..."
		overlay.verdict_sub = ""
		status = "Preparing the first prediction."
	if dt_mult > 1 and f == null:
		status += "  [color=#ff9a5c]Prediction dt is coarser than the live dt: expect a different (wrong) future.[/color]"
	shell.set_status(status)
	_update_metrics(f, j)


func _same_events(f: TrajectorySession.Flight) -> bool:
	if f.pred.mult != 1:
		return false
	var n := mini(f.events.size(), f.pred.events.size())
	for i in n:
		if f.events[i]["step"] != f.pred.events[i]["step"] or f.events[i]["collider"] != f.pred.events[i]["collider"]:
			return false
	return f.active or f.events.size() == f.pred.events.size()


func _update_metrics(f: TrajectorySession.Flight, j: TrajectorySession.Job) -> void:
	var live := sess.live
	shell.metric_section("Isolation proof")
	var ok := sess.last_check_ok and sess.checks_failed == 0
	shell.metric("Live world", "UNCHANGED ✓" if ok else "MODIFIED ✗", Palette.CORRECTED if ok else Palette.DIVERGENCE)
	shell.metric("Checks passed / failed", "%d / %d" % [sess.checks_ok, sess.checks_failed])
	shell.metric("Last check", sess.last_check_text)
	shell.metric("Live state hash", live.state_hash(), Palette.AUTHORITATIVE)
	shell.metric("Live tick", live.tick)
	shell.metric_section("Prediction")
	if j != null:
		shell.metric("Made at tick", "%d (age %d ticks)" % [j.start_tick, live.tick - j.start_tick])
		shell.metric("Steps per refresh", "%d x %.4f s = %.1f s" % [j.done_steps, j.dt, j.done_steps * j.dt], Palette.PREDICTED)
		shell.metric("Predicted contacts", j.events.size())
		shell.metric("Bodies it moves", j.affected.size())
		shell.metric("State blob", RollingStat.fmt_bytes(j.blob_size))
	shell.metric("Refreshes done", sess.jobs_completed)
	shell.metric_section("Cost of a refresh")
	if sess.stat_total.count > 0:
		shell.metric("Total (last)", RollingStat.fmt_usec(sess.stat_total.last))
		shell.metric("Total (avg / p95)", "%s / %s" % [RollingStat.fmt_usec(sess.stat_total.mean()), RollingStat.fmt_usec(sess.stat_total.percentile(95))])
		shell.metric("Engine steps (avg)", RollingStat.fmt_usec(sess.stat_steps.mean()))
		shell.metric("State copy (avg)", RollingStat.fmt_usec(sess.stat_copy.mean()))
		shell.metric("Recording (avg)", RollingStat.fmt_usec(sess.stat_record.mean()))
		var per := sess.stat_steps.mean() / maxf(1.0, sess.stat_steps_n.mean())
		shell.metric("Per step (avg)", RollingStat.fmt_usec(per))
		shell.metric("Steps / second", "%.0f" % (sess.stat_steps_n.mean() / maxf(1e-9, (sess.stat_steps.mean() + sess.stat_record.mean()) / 1e6)))
	shell.metric_section("Accuracy (after launch)")
	if f != null:
		shell.metric("Ticks compared", f.err_proj.size())
		shell.metric("Max error, projectile", _fmt_err(f.max_err_proj), Palette.CORRECTED if f.max_err_proj == 0.0 else Palette.DIVERGENCE)
		shell.metric("Max error, any body", _fmt_err(f.max_err_world), Palette.CORRECTED if f.max_err_world == 0.0 else Palette.DIVERGENCE)
		shell.metric("World diverged at", "never" if f.first_div_world < 0 else "t=%.2f s" % ((f.first_div_world + 1) * TrajectorySim.DT))
		shell.metric("Projectile diverged at", "never" if f.first_div_proj < 0 else "t=%.2f s" % ((f.first_div_proj + 1) * TrajectorySim.DT))
	else:
		shell.metric("Ticks compared", "launch first")


# ================================================================ scenarios ===

## Most explanatory state for screenshots: a shot that skims over the moving
## gate, topples the dominoes and the crates and reaches the target, fired
## ~2.5 s earlier (the live world is fast-forwarded here, then keeps playing).
func run_showcase_scenario() -> void:
	_reset()
	_mover_toggle.set_pressed_no_signal(true)
	_set_aim(16.0, 45.0, 0.0)
	mat_idx = 1
	dt_mult = 1
	horizon = 4.0
	for i in 20:
		sess.step_live()
	_add_crate()
	for i in 30:
		sess.step_live()
	_do_launch()
	for i in 150:
		sess.step_live()
	live_view.sync()


## Same shot, but the world is disturbed mid-flight: the actual path leaves the prediction.
func run_divergence_scenario() -> void:
	_reset()
	_set_aim(14.0, 45.0, 0.0)
	mat_idx = 1
	dt_mult = 1
	horizon = 4.0
	for i in 20:
		sess.step_live()
	_do_launch()
	for i in 55:
		sess.step_live()
	_do_disturb()
	for i in 90:
		sess.step_live()
	live_view.sync()


## Aiming state before any shot: the prediction preview with a crate barrier.
func run_aiming_scenario() -> void:
	_reset()
	_set_aim(16.0, 20.0, 0.0)
	mat_idx = 0
	for i in 20:
		sess.step_live()
	_add_crate()
	_add_crate()
	for i in 40:
		sess.step_live()
	sess.predict_sync(_launch_params(), _pred_steps())
	live_view.sync()


## Opens the help overlay over the aiming state (documentation screenshot).
func run_help_scenario() -> void:
	run_aiming_scenario()
	shell.help_panel.visible = true


func _exit_tree() -> void:
	if sess != null:
		sess.free_all()
		sess = null
