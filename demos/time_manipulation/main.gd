## Time manipulation: a playable world with pause, step, rewind, replay,
## scrubbing and timeline branching, built entirely on the application-level
## TimelineEngine (restore snapshot + re-execute recorded inputs). This file is
## scene, UI and input handling; the simulation lives in time_sim.gd and
## timeline_engine.gd, which the tests drive without a scene.
extends Node3D

const HELP := """[b]What you are looking at[/b]
A ball (amber) in a small level: a crate stack, loose crates, falling spheres, a rotating [color=#9e7af2]kinematic sweeper[/color], an elevator and a red [b]destroy pit[/b]. The world is advanced one tick at a time by [i]space_step_safe[/i]; the demo owns time.

[b]Every tick is recorded.[/b] The input of each tick is stored, and every [i]K[/i] ticks a physics snapshot ([i]space_save_state[/i]) is stored together with the game state (score, coins, timers, RNG, which pooled bodies are in play).
[b]Seeking to tick T[/b] restores the nearest snapshot at or before T ([i]space_restore_state[/i]) and then [b]re-executes the recorded inputs[/b] through the same gameplay function. Nothing is played back from stored transforms. The diagnostics show the restore and re-simulation cost.

[b]Branching.[/b] Rewind, press [b]T[/b] to take control, and give a different input than the one recorded: a new branch is created. The old future is kept (with its inputs and snapshots) and shown in the branch tree. Switch with [b]B[/b] or by clicking a branch bar. The cyan [b]ghost[/b] is the other branch's future, replayed in a second world built by the same recipe.

[b]Keys[/b]
WASD move · Space jump · E kick/push · F spawn a crate at the mouse cursor · X destroy the nearest crate
P pause/resume · [b].[/b] step forward · [b],[/b] step back (seek T-1) · hold [b]Backspace[/b] or [b]Q[/b] rewind
T take control (live) / replay recorded · B next branch · G ghost on/off · click or drag the timeline to scrub"""

var engine: TimelineEngine
var shell: DemoShell
var cam: OrbitCamera
var live_view: WorldView
var ghost_view: WorldView = null
var path_trail: Trail
var tl_view: TimelineView
var tl_layer: CanvasLayer
var cursor_mark: MeshInstance3D
var coin_nodes: Array[MeshInstance3D] = []
var content: Node3D

var interval := 10
var budget_mib := 16.0
var rewind_speed := 2
var paused := false
var control_live := true       ## true: the player's keys drive; false: recorded inputs drive (replay)
var rewinding := false
var show_trail := true
var _cursor_world := Vector3.ZERO
var _mouse_valid := false
var _fx_index := 0
var _last_branch_count := 1
var _branch_option: OptionButton
var _pause_btn: Button
var _verify_text := "-"
var _verify_color := Palette.TEXT_DIM
var _t := 0.0
var _last_seek_text := "no seek yet"
var _ghost_toggle: CheckButton


func _ready() -> void:
	content = Node3D.new()
	content.name = "Content"
	add_child(content)
	SceneKit.add_environment(content)
	SceneKit.add_grid(content, 24, 0.004, 1.0)
	cam = SceneKit.add_orbit_camera(content, Vector3(1.0, 0.0, 4.2), 27.0, 0.0, -56.0)
	_build_decor()
	shell = DemoShell.create(self, "Time manipulation",
		"Control time over a manually stepped world, restore and re-execute inputs, branch the timeline.",
		HELP)
	shell.reset_requested.connect(_reset)
	_build_ui()
	_new_engine()
	set_process(true)


func _exit_tree() -> void:
	if engine:
		engine.free_engine()
		engine = null


# ------------------------------------------------------------------- setup ---

func _new_engine() -> void:
	if engine:
		engine.free_engine()
	if live_view:
		live_view.queue_free()
		live_view = null
	if ghost_view:
		ghost_view.queue_free()
		ghost_view = null
	engine = TimelineEngine.new(interval, int(budget_mib * 1048576.0))
	engine.set_ghost_enabled(_ghost_toggle.button_pressed if _ghost_toggle else false)
	live_view = WorldView.create(engine.sim.world, content)
	tl_view.engine = engine
	paused = false
	control_live = true
	rewinding = false
	_fx_index = engine.sim.gs.event_count()
	_last_branch_count = 0
	_verify_text = "-"
	_verify_color = Palette.TEXT_DIM
	_last_seek_text = "no seek yet"
	_refresh_branch_option()
	_sync_views()


func _reset() -> void:
	_new_engine()
	shell.toast("Timeline reset", Palette.TEXT_DIM)


func _build_decor() -> void:
	# destroy pit: gap between the two floor slabs
	var pit := Trail.new()
	pit.add_box_outline(Vector3((TimeSim.PIT_X0 + TimeSim.PIT_X1) * 0.5, TimeSim.PIT_KILL_Y * 0.5, 0.0),
		Vector3((TimeSim.PIT_X1 - TimeSim.PIT_X0) * 0.5, -TimeSim.PIT_KILL_Y * 0.5, 7.0), Palette.DIVERGENCE)
	pit.commit()
	content.add_child(pit)
	var plane := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(TimeSim.PIT_X1 - TimeSim.PIT_X0, 14.0)
	plane.mesh = pm
	plane.position = Vector3((TimeSim.PIT_X0 + TimeSim.PIT_X1) * 0.5, TimeSim.PIT_KILL_Y, 0.0)
	plane.material_override = SceneKit.unshaded(Color(Palette.DIVERGENCE.r, Palette.DIVERGENCE.g, Palette.DIVERGENCE.b, 0.28))
	plane.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	content.add_child(plane)
	SceneKit.label3d(content, "DESTROY PIT", Vector3(0, 0.9, 0), Palette.DIVERGENCE, 64)
	SceneKit.label3d(content, "kinematic sweeper = f(tick)", Vector3(5.0, 0.6, 6.2), Palette.KINEMATIC, 52)
	SceneKit.label3d(content, "elevator = f(tick)", Vector3(9.5, 4.3, -4.5), Palette.KINEMATIC, 52)
	SceneKit.label3d(content, "stack", Vector3(-8.0, 5.6, -3.0), Palette.TEXT_DIM, 52)
	# coins (game-state items, not physics bodies)
	for c in TimeSim.COIN_POS.size():
		var mi := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = 0.32
		cm.bottom_radius = 0.32
		cm.height = 0.08
		mi.mesh = cm
		mi.material_override = SceneKit.material(Palette.series(4), false, 1.4)
		mi.position = TimeSim.COIN_POS[c]
		mi.rotation_degrees.x = 90.0
		content.add_child(mi)
		coin_nodes.append(mi)
	path_trail = Trail.new()
	content.add_child(path_trail)
	# mouse cursor marker (where F spawns a crate)
	cursor_mark = MeshInstance3D.new()
	var tm := TorusMesh.new()
	tm.inner_radius = 0.38
	tm.outer_radius = 0.48
	cursor_mark.mesh = tm
	cursor_mark.material_override = SceneKit.unshaded(Color(1, 1, 1, 0.8))
	cursor_mark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	content.add_child(cursor_mark)


func _build_ui() -> void:
	# timeline panel above the shell's bottom bar, between the side panels
	tl_layer = CanvasLayer.new()
	tl_layer.layer = 9
	add_child(tl_layer)
	var holder := Control.new()
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tl_layer.add_child(holder)
	tl_view = TimelineView.new()
	tl_view.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	tl_view.offset_left = 316
	tl_view.offset_right = -366
	tl_view.offset_bottom = -94
	tl_view.offset_top = -94 - 178
	tl_view.seek_requested.connect(_on_scrub)
	tl_view.scrub_released.connect(func() -> void: pass)
	tl_view.branch_clicked.connect(_on_branch_clicked)
	holder.add_child(tl_view)

	shell.add_section("Timeline engine")
	shell.add_option("Snapshot interval K (ticks)", [1, 5, 10, 30], 2, func(i: int) -> void:
		interval = [1, 5, 10, 30][i]
		_new_engine()
		shell.toast("Snapshot interval K = %d (timeline restarted)" % interval, Palette.CORRECTED))
	shell.add_slider("Snapshot memory budget (MiB)", 0.25, 32.0, 0.25, budget_mib, func(v: float) -> void:
		budget_mib = v
		if engine:
			engine.budget_bytes = int(v * 1048576.0)
			engine.enforce_budget(), "%.2f")
	shell.add_slider("Rewind speed (ticks / frame)", 1, 8, 1, rewind_speed, func(v: float) -> void: rewind_speed = int(v), "%d")
	shell.add_section("Time control")
	_pause_btn = shell.add_button("Pause  (P)", _toggle_pause)
	shell.add_button("Step back one tick  ( , )", func() -> void: _step_back())
	shell.add_button("Step forward one tick  ( . )", func() -> void: _step_forward())
	shell.add_button("Replay recorded inputs from here", func() -> void: _start_replay(false), "Re-executes the recorded inputs from the cursor.")
	shell.add_button("Replay from tick 0", func() -> void: _start_replay(true))
	shell.add_button("Take control here  (T)", _toggle_control, "Resume live play from this tick. A different input than the recorded one creates a branch.")
	shell.add_section("Branches")
	_branch_option = shell.add_option("Active branch  (B = next)", ["main"], 0, func(i: int) -> void: _switch_branch(i))
	_ghost_toggle = shell.add_toggle("Ghost of the other branch  (G)", false, func(v: bool) -> void: _set_ghost(v))
	shell.add_toggle("Show recorded path trail", true, func(v: bool) -> void: show_trail = v)
	shell.add_section("Verification")
	shell.add_button("Verify cursor state (replay from tick 0)", _verify, "Replays the current branch from tick 0 in a scratch world and compares it bit-for-bit with the live world.")


# ------------------------------------------------------------------- input ---

func _sample_input() -> int:
	var bits := 0
	if Input.is_physical_key_pressed(KEY_W): bits |= TimeSim.K_FWD
	if Input.is_physical_key_pressed(KEY_S): bits |= TimeSim.K_BACK
	if Input.is_physical_key_pressed(KEY_A): bits |= TimeSim.K_LEFT
	if Input.is_physical_key_pressed(KEY_D): bits |= TimeSim.K_RIGHT
	if Input.is_physical_key_pressed(KEY_SPACE): bits |= TimeSim.K_JUMP
	if Input.is_physical_key_pressed(KEY_E): bits |= TimeSim.K_KICK
	if Input.is_physical_key_pressed(KEY_F): bits |= TimeSim.K_SPAWN
	if Input.is_physical_key_pressed(KEY_X): bits |= TimeSim.K_DESTROY
	return TimeSim.make_input(bits, int(round(_cursor_world.x * 10.0)), int(round(_cursor_world.z * 10.0)))


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo or k.ctrl_pressed:
		return
	match k.keycode:
		KEY_P:
			_toggle_pause()
		KEY_PERIOD:
			_step_forward()
		KEY_COMMA:
			_step_back()
		KEY_T:
			_toggle_control()
		KEY_B:
			_switch_branch((engine.cur + 1) % engine.branches.size())
		KEY_G:
			_ghost_toggle.button_pressed = not _ghost_toggle.button_pressed
		_:
			return
	get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_t += delta
	# cursor marker (mouse projected on the ground plane)
	var m := get_viewport().get_mouse_position()
	var hit: Variant = cam.mouse_on_plane(m, 0.0) if cam and cam.camera and not _mouse_over_ui() else null
	_mouse_valid = hit != null
	if _mouse_valid:
		_cursor_world = hit
	cursor_mark.visible = _mouse_valid
	cursor_mark.position = Vector3(_cursor_world.x, 0.05, _cursor_world.z)
	for c in coin_nodes.size():
		coin_nodes[c].position.y = TimeSim.COIN_POS[c].y + 0.08 * sin(_t * 3.0 + c)
	_refresh_ui()


func _mouse_over_ui() -> bool:
	return shell.mouse_over_ui() or (tl_view and tl_view.get_global_rect().has_point(get_viewport().get_mouse_position()))


func _physics_process(_delta: float) -> void:
	var rewind_key := Input.is_physical_key_pressed(KEY_BACKSPACE) or Input.is_physical_key_pressed(KEY_Q)
	var count_before := engine.sim.gs.event_count()
	if rewind_key:
		if not rewinding:
			rewinding = true
		paused = true
		control_live = false
		_do_seek(engine.cursor() - rewind_speed)
	else:
		rewinding = false
		if not paused:
			if control_live:
				var r := engine.step_live(_sample_input())
				if r["forked"]:
					_on_forked()
			else:
				if not engine.step_replay():
					control_live = true
					shell.toast("End of recording: you have control (live)", Palette.AUTHORITATIVE)
			_fire_new_events(count_before)
	_sync_views()


# ------------------------------------------------------------ time control ---

func _toggle_pause() -> void:
	paused = not paused
	rewinding = false


func _do_seek(t: int, force: bool = false) -> void:
	var info := engine.seek(t, force)
	_last_seek_text = _describe_seek(info)
	_fx_index = engine.sim.gs.event_count()


func _describe_seek(info: Dictionary) -> String:
	var restored: String = "restored snapshot @%d, " % info["restored_from"] if info["restored_from"] >= 0 else "no restore (continued), "
	return "tick %d -> %d: %sre-simulated %d ticks in %d µs" % [info["from"], info["to"], restored, info["resim"], info["resim_usec"]]


func _step_back() -> void:
	paused = true
	control_live = false
	# backward = seek T-1: restore the nearest snapshot and re-execute inputs
	_do_seek(engine.cursor() - 1, true)


func _step_forward() -> void:
	paused = true
	var before := engine.sim.gs.event_count()
	if engine.cursor() < engine.head():
		engine.step_replay()
	else:
		var r := engine.step_live(_sample_input())
		if r["forked"]:
			_on_forked()
	_fire_new_events(before)
	_sync_views()


func _start_replay(from_zero: bool) -> void:
	if from_zero:
		_do_seek(0, true)
	control_live = false
	paused = false
	shell.toast("Replaying recorded inputs: the world re-executes them", Palette.PREDICTED)


func _toggle_control() -> void:
	control_live = not control_live
	paused = false
	if control_live and engine.cursor() < engine.head():
		shell.toast("You have control from tick %d. A different input forks a new branch." % engine.cursor(), Palette.AUTHORITATIVE, 2.6)
	elif not control_live:
		shell.toast("Replaying the recorded inputs", Palette.PREDICTED)


func _on_scrub(t: int) -> void:
	paused = true
	control_live = false
	_do_seek(t)
	_sync_views()


func _on_forked() -> void:
	var f: Dictionary = engine.fork_log.back()
	shell.toast("NEW BRANCH %d at tick %d: your input differs from the recording" % [f["to"], f["tick"]], Palette.DIVERGENCE, 3.0)
	shell.log_event("[color=%s]fork[/color] tick %d: branch %d created, old future kept as %s" % [Palette.hex(Palette.DIVERGENCE), f["tick"], f["to"], engine.branch_name(f["from"])])
	_refresh_branch_option()


func _switch_branch(id: int) -> void:
	if id == engine.cur or id >= engine.branches.size():
		_refresh_branch_option()
		return
	var info := engine.switch_branch(id)
	_last_seek_text = "switch: " + _describe_seek(info)
	_fx_index = engine.sim.gs.event_count()
	paused = true
	control_live = false
	shell.toast("Switched to %s (tick %d)" % [engine.branch_name(id), engine.cursor()], Palette.CORRECTED)
	_refresh_branch_option()
	_sync_views()


func _on_branch_clicked(id: int) -> void:
	_switch_branch(id)


func _set_ghost(v: bool) -> void:
	if engine == null:
		return
	engine.set_ghost_enabled(v)
	if v and engine.ghost_branch < 0 and engine.branches.size() > 1:
		engine.set_ghost_branch(0 if engine.cur != 0 else engine.branches.size() - 1)
	if v and ghost_view == null and engine.ghost:
		ghost_view = WorldView.create(engine.ghost.world, content, {"ghost": true, "color": Palette.PREDICTED, "alpha": 0.42, "hide_static": true})
	if ghost_view:
		ghost_view.visible = v


func _verify() -> void:
	var rep := engine.verify_cursor()
	var exact: bool = rep["result"] == StateCompare.Result.EXACT and rep["game_state_equal"]
	_verify_text = "%s at tick %d%s" % [StateCompare.result_name(rep["result"]), engine.cursor(), "; game state equal" if rep["game_state_equal"] else "; GAME STATE DIFFERS"]
	_verify_color = Palette.CORRECTED if exact else Palette.DIVERGENCE
	shell.toast("Verify: " + _verify_text, _verify_color)


func _refresh_branch_option() -> void:
	if engine == null or _branch_option == null:
		return
	_branch_option.clear()
	for b in engine.branches:
		_branch_option.add_item(engine.branch_name(b.id) + ("" if b.parent < 0 else "  (fork @%d)" % b.fork_tick))
	_branch_option.selected = engine.cur
	_last_branch_count = engine.branches.size()


# ------------------------------------------------------------------ visuals ---

func _fire_new_events(count_before: int) -> void:
	var gs := engine.sim.gs
	for i in range(maxi(count_before, _fx_index), gs.event_count()):
		var kind := gs.ev_kind[i]
		if kind == TimeGameState.Ev.KICK:
			continue
		var col := Palette.TEXT_DIM
		match kind:
			TimeGameState.Ev.SPAWN:
				col = Palette.CORRECTED
			TimeGameState.Ev.DESTROY:
				col = Palette.DIVERGENCE
			TimeGameState.Ev.COIN:
				col = Palette.series(4)
		shell.log_event("[color=%s]%s[/color]" % [Palette.hex(col), gs.event_id(i)])
	_fx_index = gs.event_count()


func _sync_views() -> void:
	if engine == null or live_view == null:
		return
	live_view.sync()
	var gs := engine.sim.gs
	for slot in TimeSim.POOL_SIZE:
		live_view.set_body_visible(TimeSim.POOL0 + slot, gs.pool_active[slot] == 1)
	for c in coin_nodes.size():
		coin_nodes[c].visible = (gs.coins & (1 << c)) == 0
	# ghost: other branch's future, in a separate world
	var ghost_on := engine.ghost_sync()
	if ghost_view == null and engine.ghost_enabled and engine.ghost:
		ghost_view = WorldView.create(engine.ghost.world, content, {"ghost": true, "color": Palette.PREDICTED, "alpha": 0.42, "hide_static": true})
	if ghost_view:
		ghost_view.visible = ghost_on
		if ghost_on:
			ghost_view.sync()
			var gg := engine.ghost.gs
			for slot in TimeSim.POOL_SIZE:
				ghost_view.set_body_visible(TimeSim.POOL0 + slot, gg.pool_active[slot] == 1)
			ghost_view.set_body_visible(TimeSim.B_SWEEPER, false)
			ghost_view.set_body_visible(TimeSim.B_ELEV, false)
	_update_trail(ghost_on)
	tl_view.queue_redraw()


func _update_trail(ghost_on: bool) -> void:
	path_trail.clear()
	if show_trail:
		var b := engine.branch()
		var cursor := engine.cursor()
		var lift := Vector3(0, -0.36, 0)
		var past := PackedVector3Array()
		for t in range(0, cursor + 1, 2):
			past.append(b.path[t] + lift)
		past.append(b.path[cursor] + lift)
		path_trail.add_line(past, Color(Palette.AUTHORITATIVE.r, Palette.AUTHORITATIVE.g, Palette.AUTHORITATIVE.b, 0.8))
		var future := PackedVector3Array()
		for t in range(cursor, b.head() + 1, 2):
			future.append(b.path[t] + lift)
		path_trail.add_line(future, Color(Palette.AUTHORITATIVE.r, Palette.AUTHORITATIVE.g, Palette.AUTHORITATIVE.b, 0.28))
		if ghost_on:
			var gb := engine.branches[engine.ghost_branch]
			var gp := PackedVector3Array()
			for t in range(0, gb.head() + 1, 2):
				gp.append(gb.path[t] + lift)
			path_trail.add_line(gp, Color(Palette.PREDICTED.r, Palette.PREDICTED.g, Palette.PREDICTED.b, 0.55))
		for br in engine.branches:
			if br.parent >= 0:
				path_trail.add_mark(br.path[br.fork_tick] + lift + Vector3(0, 0.3, 0), Palette.DIVERGENCE, 0.3)
	path_trail.commit()


func _refresh_ui() -> void:
	if engine == null:
		return
	if engine.branches.size() != _last_branch_count:
		_refresh_branch_option()
	if _pause_btn:
		_pause_btn.text = ("Resume  (P)" if paused else "Pause  (P)")
	var gs := engine.sim.gs
	var b := engine.branch()
	var cursor := engine.cursor()
	var mode := "LIVE"
	var mcol := Palette.AUTHORITATIVE
	if rewinding:
		mode = "REWINDING"
		mcol = Palette.DIVERGENCE
	elif paused:
		mode = "PAUSED"
		mcol = Palette.TEXT_DIM
	elif not control_live:
		mode = "REPLAY (recorded inputs)"
		mcol = Palette.PREDICTED
	var hist := cursor < b.head()

	shell.metric_section("Timeline")
	shell.metric("Mode", mode, mcol)
	shell.metric("Control", "you (live)" if control_live else "recorded inputs", Palette.AUTHORITATIVE if control_live else Palette.PREDICTED)
	shell.metric("Tick", "%d  (%.2f s)" % [cursor, cursor / 60.0])
	shell.metric("Recorded end", b.head(), Palette.TEXT if not hist else Palette.AUTHORITATIVE)
	shell.metric("Branch", "%s%s" % [engine.branch_name(engine.cur), "" if b.parent < 0 else "  (fork @%d from %s)" % [b.fork_tick, engine.branch_name(b.parent)]])
	shell.metric("Branches", engine.branches.size())

	var n_snap := engine.snapshot_count()
	var bytes := engine.snapshot_bytes()
	shell.metric_section("Snapshots and memory")
	shell.metric("Snapshots", "%d, every %d ticks" % [n_snap, engine.interval])
	shell.metric("Blob memory", "%s / %s" % [RollingStat.fmt_bytes(bytes), RollingStat.fmt_bytes(engine.budget_bytes)], Palette.CORRECTED if bytes <= engine.budget_bytes else Palette.DIVERGENCE)
	shell.metric("Blob size", RollingStat.fmt_bytes(float(bytes) / maxf(1.0, n_snap)) + " each")
	shell.metric("Game states", RollingStat.fmt_bytes(engine.game_state_bytes()) + " (est.)")
	shell.metric("Inputs", "%s, %d non-idle" % [RollingStat.fmt_bytes(engine.input_bytes()), engine.nonzero_inputs(b)])
	shell.metric("Evicted", engine.evicted_total)
	shell.metric("Save µs l/a/p95", _trio(engine.save_stat))

	shell.metric_section("Seek cost")
	shell.metric("Restore µs l/a/p95", _trio(engine.restore_stat))
	shell.metric("Replay µs l/a/p95", _trio(engine.replay_stat))
	shell.metric("Replay ticks", _trio(engine.replay_ticks_stat))
	shell.metric("Live tick µs", _trio(engine.live_step_stat))
	shell.metric("Last seek", _last_seek_text, Palette.TEXT)
	shell.metric("Verify", _verify_text, _verify_color)

	shell.metric_section("Game state")
	shell.metric("Score / coins", "%d  /  %d of %d" % [gs.score, _popcount(gs.coins), TimeSim.COIN_POS.size()])
	shell.metric("Timer left", "%d ticks" % gs.time_left)
	shell.metric("Deaths", gs.deaths)
	shell.metric("RNG state", gs.rng.state)
	shell.metric("Pool in play", "%d of %d" % [gs.active_count(), TimeSim.POOL_SIZE])
	shell.metric("Spawn/destroy", "%d / %d" % [gs.count_kind(TimeGameState.Ev.SPAWN), gs.count_kind(TimeGameState.Ev.DESTROY)])
	shell.metric("Event log", "%d records" % gs.event_count())
	var hp: PackedStringArray = engine.sim.state_hash().split("/")
	shell.metric("Hash phys/game", "%s / %s" % [hp[0].substr(0, 7), hp[1].substr(0, 7)], Palette.PREDICTED)

	var other := ""
	if engine.ghost_enabled and engine.ghost_branch >= 0 and engine.ghost_branch != engine.cur:
		other = "  ·  [color=%s]cyan ghost = %s[/color]" % [Palette.hex(Palette.PREDICTED), engine.branch_name(engine.ghost_branch)]
	var line: String
	if rewinding:
		line = "[b][color=%s]REWINDING[/color][/b]  tick %d: each frame restores the nearest snapshot and re-executes recorded inputs.%s" % [Palette.hex(Palette.DIVERGENCE), cursor, other]
	elif paused and hist:
		line = "[b]PAUSED in history[/b] at tick %d of %d. [b]T[/b] take control here (a different input forks a branch) · [b]P[/b] replay the recorded future · [b].[/b] / [b],[/b] step%s" % [cursor, b.head(), other]
	elif paused:
		line = "[b]PAUSED[/b] at tick %d (end of recording). [b]P[/b] resume · hold [b]Backspace[/b]/[b]Q[/b] to rewind · [b],[/b] step back%s" % [cursor, other]
	elif not control_live:
		line = "[b][color=%s]REPLAY[/color][/b] tick %d of %d: the recorded inputs are re-executed. [b]T[/b] takes control from here.%s" % [Palette.hex(Palette.PREDICTED), cursor, b.head(), other]
	elif hist:
		line = "[b][color=%s]LIVE from history[/color][/b] tick %d of %d: you drive. Same input as recorded = follow the recording, a different input forks a new branch.%s" % [Palette.hex(Palette.AUTHORITATIVE), cursor, b.head(), other]
	else:
		line = "[b][color=%s]LIVE[/color][/b] tick %d: WASD move, Space jump, E kick, F spawn crate at cursor. Every input is recorded. Hold [b]Backspace[/b]/[b]Q[/b] to rewind.%s" % [Palette.hex(Palette.AUTHORITATIVE), cursor, other]
	shell.set_status(line)


func _trio(st: RollingStat) -> String:
	if st.count == 0:
		return "-"
	return "%d / %d / %d" % [int(st.last), int(st.mean()), int(st.percentile(95))]


func _popcount(v: int) -> int:
	var n := 0
	while v:
		n += v & 1
		v >>= 1
	return n


# ---------------------------------------------------------------- scenario ---

## Scripted showcase for screenshots: play, rewind, fork with different inputs,
## show the ghost of the abandoned future and rewind to a historical tick.
func run_showcase_scenario() -> void:
	interval = 10
	_new_engine()
	_ghost_toggle.button_pressed = true
	for t in 330:
		engine.step_live(TimeScript.input(t, 0))
	_do_seek(150, true)
	for t in range(150, 300):
		var r := engine.step_live(TimeScript.input(t, 1))
		if r["forked"]:
			_on_forked()
	_do_seek(120, true)
	_do_seek(205, true)
	paused = true
	control_live = false
	_fx_index = engine.sim.gs.event_count()
	_refresh_branch_option()
	_verify()
	_sync_views()
	shell.log_event("[color=%s]scenario[/color] played 330 ticks, rewound to 150, forked, seeked back to tick 205" % Palette.hex(Palette.TEXT_DIM))
