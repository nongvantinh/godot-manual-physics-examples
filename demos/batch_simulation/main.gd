## Batch Simulation demo: scene, UI and input handling.
## The simulation core lives in batch_sim.gd / batch_world.gd / batch_recipes.gd /
## cannon_agent.gd / batch_bench.gd and is used identically by the tests and by
## headless_batch.gd.
##
## Worlds are advanced only by BatchSim.frame() (called from _physics_process at
## 60 Hz). They are stepped sequentially on the main thread: all space_* calls
## are main-thread only in this engine build, so this is scheduling, not
## concurrency.
extends Node3D

const SPACING := 12.6
const RATES: Array[float] = [0.0, 0.5, 1.0, 4.0, 16.0]
const RATE_PRESETS := {
	"all 1x": [1.0],
	"mixed": [1.0, 4.0, 0.5, 16.0, 1.0, 0.0],
	"all 4x": [4.0],
	"staircase": [0.5, 1.0, 4.0, 16.0],
}
const HZ_CHOICES: Array[int] = [60, 120, 30]
const VIS_GRID := 0
const VIS_FOCUS := 1
const VIS_OFFSCREEN := 2
const HELP := """[b]Independent worlds.[/b] Every cell is its own PhysicsServer3D space in MANUAL stepping mode, built by the same recipe with a different seed. Nothing here is stepped by Godot's own loop.

[b]Different rates.[/b] Each world has a rate (0x, 0.5x, 1x, 4x, 16x). Every frame it earns [i]rate[/i] ticks into a fractional accumulator and takes the whole ticks due. Click a cell to select it, then pause, resume, reset or change its rate without touching the others.

[b]Step budget.[/b] The scheduler can stop a frame early (a world-tick cap or a time budget). Unmet ticks stay as debt ('behind') so the UI stays responsive.

[b]Sequential, not concurrent.[/b] All space_* calls are main-thread only in this build (a worker-thread call is rejected). Worlds are stepped one after another on the main thread. space_step_batch steps many spaces under one sync/end_sync handshake; it does not use more cores.

[b]Fork.[/b] 'Fork from selected' builds K worlds by the same recipe, copies the selected world's complete state into each (save_state / restore_state), applies a different impulse to each and advances them: K outcomes from identical initial conditions.

[b]Cannon agent.[/b] Switch the workload. The agent evaluates M candidate shots, each in its own speculative copy of the live world, stepped off-screen with space_step_batch, picks the best and fires it in the live world. The live result equals the prediction exactly.

[b]Benchmark.[/b] Measures aggregate throughput versus the number of worlds (batch call versus per-world space_step_safe) and memory growth over create/destroy cycles. All numbers are real measurements.

[b]Keys.[/b] Click select · Space pause/resume · Q/E rate down/up · X reset selected · F fork from selected · P plan and fire (cannon) · R rebuild everything."""

var shell: DemoShell
var cam: OrbitCamera
var sim := BatchSim.new()
var agent := CannonAgent.new()
var outline := Trail.new()
var cannon_trail := Trail.new()
var overlay: Label
var scaling_graph := LineGraph.new()
var cycles_graph := LineGraph.new()
var fork_note: RichTextLabel
var rate_option: OptionButton
var _ctl: Dictionary = {}

# configuration
var workload := 0
var cfg_worlds := 6
var cfg_bodies := 14
var cfg_kind := 0
var cfg_horizon := 600
var cfg_hz_idx := 0
var cfg_preset := "mixed"
var cfg_vis := VIS_GRID
var cfg_budget := BatchSim.Budget.TIME
var cfg_tick_cap := 64
var cfg_time_ms := 14.0
var cfg_fork_k := 6
var cfg_fork_h := 240
var cfg_bench_ticks := 120
var cfg_cannon_m := 32
var cfg_cannon_h := 150

var selected: BatchWorld = null
var _views: Dictionary = {}
var _labels: Dictionary = {}
var _label_text: Dictionary = {}
var _pos: Dictionary = {}
var _sig := ""
var _bench_running := false
var _last_build_usec := 0
var _win_t0 := 0
var _win_ticks := 0
var _win_bsteps := 0
var _realised_tps := 0.0
var _realised_bsps := 0.0
var _last_bench: Array = []
var _last_cycles: Dictionary = {}

# cannon workload
var cannon_live: SimWorld
var cannon_view: WorldView
var cannon_label: Label3D
var cannon_target_x := 11.0
var cannon_state := "idle"        ## idle | planning | firing | verified
var live_traj := PackedVector3Array()
var fire_start_tick := 0
var verdict := ""
var verdict_ok := false
var _target_cycle := 0


func _ready() -> void:
	SceneKit.add_environment(self)
	cam = SceneKit.add_orbit_camera(self, Vector3.ZERO, 40.0, 0.0, -62.0)
	cam.max_distance = 400.0
	cam.camera.fov = 40.0
	add_child(outline)
	add_child(cannon_trail)
	_build_overlay()
	shell = DemoShell.create(self, "Batch Simulation",
		"Many independent spaces, per-world rates, speculative forks, an agent that evaluates shots in copies, and measured throughput.", HELP)
	shell.reset_requested.connect(_reset)
	_build_controls()
	_reset()


func _build_overlay() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	overlay = Label.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	overlay.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	overlay.add_theme_font_size_override("font_size", 22)
	overlay.add_theme_color_override("font_color", Palette.TEXT)
	overlay.visible = false
	layer.add_child(overlay)


# ------------------------------------------------------------------- UI ---

func _build_controls() -> void:
	shell.add_note("[color=%s][b]Worlds run sequentially on the main thread, not concurrently.[/b][/color] Every space_* call is main-thread only; a worker-thread call is rejected." % Palette.hex(Palette.AUTHORITATIVE))
	_ctl["workload"] = shell.add_option("Workload", ["Independent worlds grid", "Cannon agent (speculative shots)"], 0, _on_workload)
	shell.add_section("Worlds")
	_ctl["worlds"] = shell.add_slider("Independent worlds", 1, 64, 1, cfg_worlds, func(v: float) -> void: cfg_worlds = int(v), "%d")
	_ctl["bodies"] = shell.add_slider("Bodies per world", 1, 40, 1, cfg_bodies, func(v: float) -> void: cfg_bodies = int(v), "%d")
	_ctl["kind"] = shell.add_option("Scenario", BatchRecipes.KINDS, cfg_kind, func(i: int) -> void: cfg_kind = i)
	_ctl["horizon"] = shell.add_slider("Horizon (ticks, 0 = endless)", 0, 3600, 60, cfg_horizon, func(v: float) -> void: cfg_horizon = int(v), "%d")
	shell.add_option("Fixed timestep", ["60 Hz", "120 Hz", "30 Hz"], cfg_hz_idx, func(i: int) -> void:
		cfg_hz_idx = i
		sim.dt = 1.0 / HZ_CHOICES[i])
	_ctl["preset"] = shell.add_option("Rate preset", RATE_PRESETS.keys(), 1, func(i: int) -> void: cfg_preset = RATE_PRESETS.keys()[i])
	shell.add_button("Rebuild worlds", _reset, "Free all worlds and build them again from the configuration")
	shell.add_section("Scheduling")
	shell.add_option("Visualisation", ["Grid of all worlds", "Focus selected world", "Off-screen (stats only)"], 0, func(i: int) -> void:
		cfg_vis = i
		_apply_vis())
	shell.add_option("Step call", ["space_step_batch (one handshake)", "space_step_safe per world"], 0, func(i: int) -> void: sim.use_batch = (i == 0))
	shell.add_option("Step budget", ["Unlimited", "World-tick cap per frame", "Time budget per frame"], int(cfg_budget), func(i: int) -> void:
		cfg_budget = i
		sim.budget_mode = i)
	shell.add_slider("Tick cap (world-ticks/frame)", 1, 512, 1, cfg_tick_cap, func(v: float) -> void:
		cfg_tick_cap = int(v)
		sim.tick_cap = cfg_tick_cap, "%d")
	shell.add_slider("Time budget (ms/frame)", 0.5, 30.0, 0.5, cfg_time_ms, func(v: float) -> void:
		cfg_time_ms = v
		sim.time_budget_usec = int(v * 1000.0), "%.1f")
	shell.add_section("Selected world  (click a cell)")
	shell.add_button("Pause / resume   [Space]", _toggle_pause_selected)
	shell.add_button("Reset selected   [X]", _reset_selected)
	rate_option = shell.add_option("Rate of selected", ["0x (stopped)", "0.5x", "1x", "4x", "16x"], 2, func(i: int) -> void:
		if selected:
			selected.rate = RATES[i])
	shell.add_section("Speculative fork")
	shell.add_slider("Forks K", 2, 12, 1, cfg_fork_k, func(v: float) -> void: cfg_fork_k = int(v), "%d")
	shell.add_slider("Fork horizon (ticks)", 60, 600, 30, cfg_fork_h, func(v: float) -> void: cfg_fork_h = int(v), "%d")
	shell.add_button("Fork from selected   [F]", _fork_selected, "K worlds from the same recipe, state copied from the selected world, one impulse direction each")
	shell.add_button("Clear forks", _clear_forks)
	shell.add_section("Cannon agent")
	shell.add_slider("Candidate shots M", 4, 96, 1, cfg_cannon_m, func(v: float) -> void: cfg_cannon_m = int(v), "%d")
	shell.add_slider("Evaluation horizon (ticks)", 60, 240, 10, cfg_cannon_h, func(v: float) -> void: cfg_cannon_h = int(v), "%d")
	shell.add_button("Plan and fire   [P]", _cannon_plan)
	shell.add_button("New target distance", _cannon_new_target)
	shell.add_section("Benchmark")
	shell.add_slider("Benchmark ticks per world", 30, 600, 30, cfg_bench_ticks, func(v: float) -> void: cfg_bench_ticks = int(v), "%d")
	shell.add_button("Run scaling benchmark (1..64 worlds)", func() -> void: run_benchmark([1, 2, 4, 8, 16, 32, 64], cfg_bench_ticks, true))
	shell.add_button("Run create/destroy cycles", func() -> void: run_cycles(30, 8, true))

	fork_note = shell.add_note("", true)
	scaling_graph.title = "Aggregate world-ticks/s vs worlds"
	scaling_graph.x_label = "independent worlds"
	scaling_graph.custom_minimum_size = Vector2(300, 150)
	shell.add_right(scaling_graph)
	cycles_graph.title = "Static memory over baseline per cycle (KiB)"
	cycles_graph.x_label = "create/destroy cycle"
	cycles_graph.custom_minimum_size = Vector2(300, 150)
	shell.add_right(cycles_graph)


func _on_workload(i: int) -> void:
	workload = i
	_reset()


# ---------------------------------------------------------- build / reset ---

func _reset() -> void:
	_free_cells()
	_cannon_free()
	outline.clear()
	outline.commit()
	cannon_trail.clear()
	cannon_trail.commit()
	if workload == 0:
		var t0 := Time.get_ticks_usec()
		sim.build(cfg_worlds, BatchRecipes.KINDS[cfg_kind], cfg_bodies, cfg_horizon)
		_last_build_usec = Time.get_ticks_usec() - t0
		sim.dt = 1.0 / HZ_CHOICES[cfg_hz_idx]
		sim.set_rates(RATE_PRESETS[cfg_preset])
		sim.budget_mode = cfg_budget
		sim.tick_cap = cfg_tick_cap
		sim.time_budget_usec = int(cfg_time_ms * 1000.0)
		for bw in sim.worlds:
			_make_cell(bw)
		selected = sim.worlds[0] if not sim.worlds.is_empty() else null
		_layout(true)
	else:
		sim.clear()
		selected = null
		_cannon_build()
	_win_t0 = Time.get_ticks_msec()
	_win_ticks = sim.total_ticks
	_win_bsteps = sim.total_body_steps
	_apply_vis()
	_sync_rate_option()
	_update_fork_note()


func _make_cell(bw: BatchWorld) -> void:
	var v := WorldView.create(bw.world, self, {})
	_views[bw] = v
	var color := Palette.PREDICTED if bw.group == "fork" else Palette.AUTHORITATIVE
	var l := SceneKit.label3d(self, "", Vector3.ZERO, color, 40)
	_labels[bw] = l
	_label_text[bw] = ""


func _free_cells() -> void:
	for bw in _views.keys():
		(_views[bw] as WorldView).queue_free()
	for bw in _labels.keys():
		(_labels[bw] as Label3D).queue_free()
	_views.clear()
	_labels.clear()
	_label_text.clear()
	_pos.clear()
	sim.clear()


## Positions every cell (main grid, then the forks as a second block below it),
## fits the camera and refreshes the views.
func _layout(refit: bool) -> void:
	_pos.clear()
	var n := sim.worlds.size()
	var cols := maxi(1, ceili(sqrt(float(n))))
	var rows := ceili(n / float(cols))
	var k := sim.forks.size()
	var fcols := maxi(cols, ceili(sqrt(float(k)))) if k > 0 else cols
	var frows := ceili(k / float(fcols)) if k > 0 else 0
	var total_rows := float(rows) + (frows + 0.35 if k > 0 else 0.0)
	var z0 := -(total_rows - 1.0) * SPACING * 0.5
	for i in n:
		var c := i % cols
		var r := floori(i / float(cols))
		_pos[sim.worlds[i]] = Vector3((c - (cols - 1) * 0.5) * SPACING, 0, z0 + r * SPACING)
	for j in k:
		var c := j % fcols
		var r := floori(j / float(fcols))
		_pos[sim.forks[j]] = Vector3((c - (fcols - 1) * 0.5) * SPACING, 0, z0 + (rows + 0.35 + r) * SPACING)
	for bw in _pos.keys():
		var v: WorldView = _views[bw]
		v.offset = _pos[bw]
		v.sync()
	if refit:
		var half := Vector3(maxi(cols, fcols) * SPACING * 0.5, 3.0, total_rows * SPACING * 0.5)
		_fit_camera(Vector3.ZERO, half, 0.0, deg_to_rad(-62.0))
	_sig = ""


## Chooses the camera distance so that the bounding box of the stage fits the
## free area between the left (300 px) and right (350 px) panels.
func _fit_camera(center: Vector3, half: Vector3, yaw: float, pitch: float) -> void:
	var d := 70.0
	cam.set_view(center, d, rad_to_deg(yaw), rad_to_deg(pitch))
	if cam.camera == null or not cam.camera.is_inside_tree():
		return
	var vp := get_viewport().get_visible_rect().size
	var usable := Rect2(Vector2(332, 96), Vector2(vp.x - 332 - 384, vp.y - 96 - 104))
	var target := center
	for it in 10:
		var minp := Vector2(INF, INF)
		var maxp := Vector2(-INF, -INF)
		for sx in [-1.0, 1.0]:
			for sy in [0.0, 1.0]:
				for sz in [-1.0, 1.0]:
					var wp := center + Vector3(sx * half.x, sy * half.y, sz * half.z)
					if cam.camera.is_position_behind(wp):
						continue
					var sp := cam.camera.unproject_position(wp)
					minp = minp.min(sp)
					maxp = maxp.max(sp)
		if minp.x == INF:
			break
		var s := maxf((maxp.x - minp.x) / usable.size.x, (maxp.y - minp.y) / usable.size.y)
		d = clampf(d * s * 1.02, 8.0, 400.0)
		var shift := (minp + maxp) * 0.5 - usable.get_center()
		var p: Variant = cam.mouse_on_plane(vp * 0.5 + shift, 0.0)
		if p != null:
			target = p
		cam.set_view(target, d, rad_to_deg(yaw), rad_to_deg(pitch))
	var px := 0.0135 * clampf(cam.distance / 60.0, 1.0, 1.6)
	for bw in _labels.keys():
		(_labels[bw] as Label3D).pixel_size = px


# --------------------------------------------------------------- per frame ---

func _physics_process(_d: float) -> void:
	if workload == 0:
		if not _bench_running:
			sim.frame()
		_update_visuals(false)
		_update_window()
	else:
		_cannon_step()
	_update_metrics()


func _update_window() -> void:
	var now := Time.get_ticks_msec()
	if now - _win_t0 >= 1000:
		var secs := (now - _win_t0) / 1000.0
		_realised_tps = (sim.total_ticks - _win_ticks) / secs
		_realised_bsps = (sim.total_body_steps - _win_bsteps) / secs
		_win_t0 = now
		_win_ticks = sim.total_ticks
		_win_bsteps = sim.total_body_steps


func _rate_text(r: float) -> String:
	return "%sx" % (str(int(r)) if is_equal_approx(r, round(r)) else str(r))


func _update_visuals(force: bool) -> void:
	var sig_parts: Array[String] = []
	for bw in sim.all():
		if not _views.has(bw):
			continue
		var v: WorldView = _views[bw]
		var shown := _is_shown(bw)
		if shown and (force or bw.frame_ticks > 0):
			v.sync()
		var l: Label3D = _labels[bw]
		if shown:
			var st := bw.state_name()
			var tick_txt := "tick %d" % (bw.world.tick - bw.start_tick) if bw.group == "fork" else "tick %d" % bw.world.tick
			if bw.horizon > 0:
				tick_txt += "/%d" % ((bw.horizon - bw.start_tick) if bw.group == "fork" else bw.horizon)
			var head := "W%d  %s" % [bw.id, _rate_text(bw.rate)]
			if bw.group == "fork":
				head = "fork %d  dir %d°" % [bw.id, int(bw.action.get("angle_deg", 0.0))]
			var tail := "%s · %s" % [tick_txt, st]
			if bw.behind() > 0:
				tail += " · behind %d" % bw.behind()
			var text := head + "\n" + tail
			if _label_text.get(bw, "") != text:
				l.text = text
				_label_text[bw] = text
			l.modulate = _state_color(bw)
			l.position = _pos[bw] + Vector3(0, 0.4, BatchRecipes.TILE_HALF + 1.2)
		sig_parts.append("%d%s%s%d" % [bw.id, bw.group, bw.state_name(), 1 if bw == selected else 0])
	var sig := ",".join(sig_parts) + str(cfg_vis)
	if sig != _sig:
		_sig = sig
		_redraw_outlines()


func _is_shown(bw: BatchWorld) -> bool:
	if workload != 0 or cfg_vis == VIS_OFFSCREEN:
		return false
	if cfg_vis == VIS_FOCUS:
		return bw == selected
	return true


func _state_color(bw: BatchWorld) -> Color:
	var st := bw.state_name()
	if bw.group == "fork":
		return Palette.PREDICTED
	match st:
		"running":
			return Palette.AUTHORITATIVE
		"finished":
			return Palette.CORRECTED
	return Palette.TEXT_DIM


func _redraw_outlines() -> void:
	outline.clear()
	if workload == 0 and cfg_vis != VIS_OFFSCREEN:
		var h := BatchRecipes.TILE_HALF + 0.35
		for bw in sim.all():
			if not _is_shown(bw):
				continue
			var p: Vector3 = _pos[bw]
			var col := _state_color(bw)
			col.a = 0.55
			var sel := bw == selected
			if sel:
				col = Palette.ACCENT
				col.a = 1.0
			var rings := 3 if sel else 1
			for r in rings:
				var e := h + r * 0.12
				var y := 0.03
				outline.add_line(PackedVector3Array([
					p + Vector3(-e, y, -e), p + Vector3(e, y, -e), p + Vector3(e, y, e),
					p + Vector3(-e, y, e), p + Vector3(-e, y, -e)]), col)
	outline.commit()


func _apply_vis() -> void:
	overlay.visible = workload == 0 and cfg_vis == VIS_OFFSCREEN
	for bw in _views.keys():
		var shown := _is_shown(bw)
		(_views[bw] as WorldView).visible = shown
		(_labels[bw] as Label3D).visible = shown
		if shown:
			(_views[bw] as WorldView).sync()
	if workload == 0 and not _pos.is_empty():
		if cfg_vis == VIS_FOCUS and selected and _pos.has(selected):
			_fit_camera(_pos[selected], Vector3(BatchRecipes.TILE_HALF + 1.0, 4.0, BatchRecipes.TILE_HALF + 1.0), 0.0, deg_to_rad(-45.0))
		elif cfg_vis == VIS_GRID:
			_layout(true)
	_sig = ""


func _sync_rate_option() -> void:
	if selected and rate_option:
		rate_option.selected = RATES.find(selected.rate)


# --------------------------------------------------------------- metrics ---

func _update_metrics() -> void:
	if workload == 1:
		_update_cannon_metrics()
	else:
		shell.metric_section("Scheduler")
		shell.metric("Worlds (main + forks)", "%d + %d" % [sim.worlds.size(), sim.forks.size()])
		shell.metric("Step call", "space_step_batch" if sim.use_batch else "space_step_safe x N")
		shell.metric("Budget", ["unlimited", "%d world-ticks/frame" % sim.tick_cap, "%.1f ms/frame" % (sim.time_budget_usec / 1000.0)][sim.budget_mode])
		shell.metric("Step cost last/avg/p95", "%.1f / %.1f / %.1f ms" % [sim.frame_usec.last / 1000.0, sim.frame_usec.mean() / 1000.0, sim.frame_usec.percentile(95) / 1000.0])
		var owed := 0
		for bw in sim.all():
			owed += bw.behind()
		shell.metric("Owed ticks (budget debt)", owed, Palette.DIVERGENCE if owed > 0 else Palette.TEXT)
		shell.metric_section("Throughput (measured)")
		shell.metric("Total world-ticks", sim.total_ticks)
		shell.metric("Aggregate ticks/s (in step)", "%.0f" % sim.ticks_per_second())
		shell.metric("Body-steps/s (in step)", "%.0f" % sim.body_steps_per_second())
		shell.metric("Realised ticks/s (wall)", "%.0f" % _realised_tps)
		shell.metric_section("Selected world")
		if selected:
			shell.metric("State", "W%d %s %s · tick %d" % [selected.id, selected.state_name(), _rate_text(selected.rate), selected.world.tick])
			shell.metric("State hash", selected.world.state_hash(), Palette.PREDICTED)
		else:
			shell.metric("State", "none")
	shell.metric_section("Resources")
	var live := SimWorld.lifecycle_counts()
	shell.metric("Static memory (OS)", RollingStat.fmt_bytes(OS.get_static_memory_usage()))
	shell.metric("Live spaces / bodies", "%d / %d" % [live["spaces"], live["bodies"]])
	if workload == 0:
		shell.metric("Last build cost", "%s for %d worlds" % [RollingStat.fmt_usec(_last_build_usec), sim.worlds.size()])
	if overlay.visible:
		overlay.text = "OFF-SCREEN\n%d worlds simulating, nothing is rendered\n%.0f world-ticks/s · %.0f body-steps/s (measured)\ntotal %d world-ticks" % [
			sim.worlds.size() + sim.forks.size(), sim.ticks_per_second(), sim.body_steps_per_second(), sim.total_ticks]
	if workload == 0:
		var running := 0
		var paused := 0
		var finished := 0
		for bw in sim.all():
			match bw.state_name():
				"running":
					running += 1
				"paused":
					paused += 1
				_:
					finished += 1
		shell.set_status("[b]%d independent worlds[/b] on one stage: [color=%s]%d running[/color] · [color=%s]%d paused[/color] · [color=%s]%d finished[/color]. Stepped [b]sequentially on the main thread[/b] with %s (not concurrent). Click a cell to control it." % [
			sim.all().size(), Palette.hex(Palette.AUTHORITATIVE), running, Palette.hex(Palette.TEXT_DIM), paused,
			Palette.hex(Palette.CORRECTED), finished, "space_step_batch" if sim.use_batch else "space_step_safe"])


func _update_fork_note() -> void:
	if sim.forks.is_empty():
		fork_note.text = "[color=%s]No forks. Select a world and press F.[/color]" % Palette.hex(Palette.TEXT_DIM)
		return
	var lines: Array[String] = ["[b]Forks of W%d[/b] · all start at hash %s" % [sim.forks[0].parent_id, sim.forks[0].start_hash.substr(0, 8)]]
	for f in sim.forks:
		lines.append("[color=%s]fork %d  dir %3d°  probe moved %.2f m  %s  %s[/color]" % [
			Palette.hex(Palette.PREDICTED), f.id, int(f.action["angle_deg"]), f.probe_displacement(), f.state_name(), f.world.state_hash().substr(0, 6)])
	fork_note.text = "\n".join(lines)


# ----------------------------------------------------------------- input ---

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and workload == 0:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed and not shell.mouse_over_ui():
			var hit := _pick(mb.position)
			if hit:
				selected = hit
				_sig = ""
				_sync_rate_option()
				if cfg_vis == VIS_FOCUS:
					_apply_vis()
	elif event is InputEventKey:
		var k := event as InputEventKey
		if not k.pressed or k.echo or k.ctrl_pressed:
			return
		match k.keycode:
			KEY_SPACE:
				_toggle_pause_selected()
			KEY_Q:
				_change_rate(-1)
			KEY_E:
				_change_rate(1)
			KEY_X:
				_reset_selected()
			KEY_F:
				_fork_selected()
			KEY_P:
				_cannon_plan()


func _pick(mouse: Vector2) -> BatchWorld:
	var p: Variant = cam.mouse_on_plane(mouse, 0.0)
	if p == null:
		return null
	var pp: Vector3 = p
	for bw in sim.all():
		if not _pos.has(bw) or not _is_shown(bw):
			continue
		var c: Vector3 = _pos[bw]
		if absf(pp.x - c.x) <= SPACING * 0.5 and absf(pp.z - c.z) <= SPACING * 0.5:
			return bw
	return null


func _toggle_pause_selected() -> void:
	if selected == null or workload != 0:
		return
	selected.paused = not selected.paused
	shell.log_event("W%d %s" % [selected.id, "paused" if selected.paused else "resumed"])
	_sig = ""


func _reset_selected() -> void:
	if selected == null or workload != 0:
		return
	selected.reset()
	_views[selected].sync()
	shell.log_event("W%d reset to tick %d (state restored from its own initial blob)" % [selected.id, selected.start_tick])
	_sig = ""


func _change_rate(dir: int) -> void:
	if selected == null or workload != 0:
		return
	var i := clampi(RATES.find(selected.rate) + dir, 0, RATES.size() - 1)
	selected.rate = RATES[i]
	_sync_rate_option()


func _fork_selected() -> void:
	if selected == null or workload != 0 or selected.group != "main":
		return
	for bw in sim.forks:
		(_views[bw] as WorldView).queue_free()
		(_labels[bw] as Label3D).queue_free()
		_views.erase(bw)
		_labels.erase(bw)
		_label_text.erase(bw)
		_pos.erase(bw)
	var t0 := Time.get_ticks_usec()
	var forks := sim.fork(selected, cfg_fork_k, 2.0, cfg_fork_h, 4.0)
	var usec := Time.get_ticks_usec() - t0
	for f in forks:
		_make_cell(f)
	_layout(cfg_vis == VIS_GRID)
	_apply_vis()
	_update_fork_note()
	shell.log_event("[color=%s]forked W%d at tick %d into %d worlds in %s, all starting bit-identical[/color]" % [
		Palette.hex(Palette.PREDICTED), selected.id, selected.world.tick, forks.size(), RollingStat.fmt_usec(usec)])


func _clear_forks() -> void:
	for bw in sim.forks:
		if _views.has(bw):
			(_views[bw] as WorldView).queue_free()
			(_labels[bw] as Label3D).queue_free()
			_views.erase(bw)
			_labels.erase(bw)
			_label_text.erase(bw)
			_pos.erase(bw)
	sim.clear_forks()
	_layout(cfg_vis == VIS_GRID)
	_update_fork_note()


func _process(_d: float) -> void:
	if workload == 0 and not sim.forks.is_empty() and Engine.get_process_frames() % 10 == 0:
		_update_fork_note()


# ------------------------------------------------------------- benchmarks ---

## Scaling sweep: aggregate throughput versus world count, batch call versus
## per-world space_step_safe. With yield_frames=false it runs synchronously.
func run_benchmark(counts: Array, ticks: int, yield_frames: bool) -> void:
	if _bench_running:
		return
	_bench_running = true
	scaling_graph.clear_series()
	var pb := PackedVector2Array()
	var ps := PackedVector2Array()
	_last_bench.clear()
	var ymax := 1.0
	for c in counts:
		if yield_frames:
			shell.set_status("Benchmark: %d worlds x %d ticks, batch then per-world..." % [c, ticks])
			await get_tree().process_frame
			if not is_inside_tree():
				return
		var r: Dictionary = BatchBench.run_scaling([c], ticks, cfg_bodies, BatchRecipes.KINDS[cfg_kind])[0]
		_last_bench.append(r)
		pb.append(Vector2(c, r["batch_ticks_per_s"]))
		ps.append(Vector2(c, r["safe_ticks_per_s"]))
		ymax = maxf(ymax, maxf(r["batch_ticks_per_s"], r["safe_ticks_per_s"]))
		scaling_graph.set_series("step_batch", pb, Palette.AUTHORITATIVE)
		scaling_graph.set_series("step_safe x N", ps, Palette.ACCENT)
		scaling_graph.set_y_range(0.0, ymax * 1.2)
	_bench_running = false
	var last: Dictionary = _last_bench.back()
	shell.log_event("benchmark: %d worlds -> %.0f world-ticks/s (batch) vs %.0f (safe); hashes equal: %s" % [
		last["worlds"], last["batch_ticks_per_s"], last["safe_ticks_per_s"], str(last["hashes_equal"])])


func run_cycles(cycles: int, worlds: int, yield_frames: bool) -> void:
	if _bench_running:
		return
	_bench_running = true
	if yield_frames:
		shell.set_status("Create/destroy cycles: %d x %d worlds..." % [cycles, worlds])
		await get_tree().process_frame
		if not is_inside_tree():
			return
	_last_cycles = BatchBench.run_cycles(cycles, worlds, cfg_bodies, BatchRecipes.KINDS[cfg_kind])
	var pts := PackedVector2Array()
	var base: int = _last_cycles["mem_baseline"]
	for s in _last_cycles["samples"]:
		pts.append(Vector2(s["cycle"], (s["static_mem"] - base) / 1024.0))
	cycles_graph.clear_series()
	cycles_graph.set_series("static memory growth", pts, Palette.CORRECTED)
	var back: Dictionary = _last_cycles["samples"].back()
	_bench_running = false
	shell.log_event("%d cycles x %d worlds: live spaces back to %d, static memory %+.1f KiB over baseline" % [
		cycles, worlds, back["spaces"], (back["static_mem"] - base) / 1024.0])


# ------------------------------------------------------------ cannon agent ---

func _cannon_build() -> void:
	cannon_live = CannonAgent.build_world(cannon_target_x, "cannon_live")
	for i in 30:
		cannon_live.step()   # let the target blocks settle: a non-trivial live state
	cannon_view = WorldView.create(cannon_live, self, {})
	cannon_label = SceneKit.label3d(self, "", Vector3(0, 0.3, 7.5), Palette.TEXT, 40)
	agent.free_candidates()
	cannon_state = "idle"
	verdict = ""
	live_traj = PackedVector3Array([cannon_live.get_pos(CannonAgent.projectile(cannon_live))])
	_fit_camera(Vector3(0, 2.0, 0), Vector3(17, 6, 3), 0.0, deg_to_rad(-20.0))
	cannon_label.pixel_size = 0.022
	_cannon_draw()


func _cannon_free() -> void:
	agent.free_candidates()
	if cannon_view:
		cannon_view.queue_free()
		cannon_view = null
	if cannon_label:
		cannon_label.queue_free()
		cannon_label = null
	if cannon_live:
		cannon_live.free_world()
		cannon_live = null


func _cannon_new_target() -> void:
	_target_cycle += 1
	cannon_target_x = [11.0, 8.5, 13.5, 10.0, 12.5][_target_cycle % 5]
	if workload == 1:
		_cannon_free()
		_cannon_build()


func _cannon_plan() -> void:
	if workload != 1 or cannon_live == null or cannon_state == "planning" or cannon_state == "firing":
		return
	if cannon_state == "verified":
		_cannon_free()
		_cannon_build()
	agent.begin_plan(cannon_live, cannon_target_x, cfg_cannon_m, cfg_cannon_h)
	cannon_state = "planning"
	shell.log_event("agent: %d candidate worlds created, live state copied into each" % agent.candidates.size())


func _cannon_step() -> void:
	if cannon_live == null:
		return
	match cannon_state:
		"planning":
			var budget := int(cfg_time_ms * 1000.0)
			if agent.advance(budget):
				agent.fire(cannon_live)
				fire_start_tick = cannon_live.tick
				cannon_state = "firing"
				shell.log_event("[color=%s]agent chose %.1f° @ %.1f m/s (score %.2f); firing in the live world[/color]" % [
					Palette.hex(Palette.PREDICTED), agent.best["angle"], agent.best["power"], agent.best["score"]])
			_cannon_draw()
		"firing":
			cannon_live.step()
			live_traj.append(cannon_live.get_pos(CannonAgent.projectile(cannon_live)))
			cannon_view.sync()
			if cannon_live.tick - fire_start_tick >= agent.horizon:
				_cannon_verify()
			_cannon_draw()
		_:
			cannon_view.sync()


func _cannon_verify() -> void:
	var pred: PackedVector3Array = agent.best["traj"]
	var same_traj := pred.size() == live_traj.size()
	if same_traj:
		for i in pred.size():
			if pred[i] != live_traj[i]:
				same_traj = false
				break
	var live_hash := cannon_live.state_hash()
	var same_hash: bool = live_hash == agent.best["hash"]
	verdict_ok = same_traj and same_hash
	if verdict_ok:
		verdict = "live == prediction: EXACT (state hash %s, %d trajectory samples bit-identical)" % [live_hash.substr(0, 10), pred.size()]
	else:
		verdict = "live != prediction: MISMATCH (hash %s vs %s)" % [live_hash.substr(0, 10), String(agent.best["hash"]).substr(0, 10)]
	cannon_state = "verified"
	shell.log_event("[color=%s]%s[/color]" % [Palette.hex(Palette.CORRECTED if verdict_ok else Palette.DIVERGENCE), verdict])


func _cannon_draw() -> void:
	cannon_trail.clear()
	var faint := Palette.PREDICTED
	faint.a = 0.16
	for ci in agent.candidates.size():
		if ci != agent.best_index:
			cannon_trail.add_line(PackedVector3Array(agent.candidates[ci]["traj"]), faint)
	if not agent.best.is_empty():
		var bright := Palette.PREDICTED
		for dy in [0.0, 0.03, -0.03]:
			var pts := PackedVector3Array()
			for p in (agent.best["traj"] as PackedVector3Array):
				pts.append(p + Vector3(0, dy, 0))
			cannon_trail.add_line(pts, bright)
		cannon_trail.add_mark((agent.best["traj"] as PackedVector3Array)[-1], bright, 0.35)
	if live_traj.size() >= 2:
		var amber := Palette.AUTHORITATIVE
		for dz in [0.0, 0.04]:
			var pts2 := PackedVector3Array()
			for p in live_traj:
				pts2.append(p + Vector3(0, 0, dz))
			cannon_trail.add_line(pts2, amber)
	cannon_trail.add_mark(CannonAgent.START + Vector3(0, 0.3, 0), Palette.AUTHORITATIVE, 0.5)
	cannon_trail.commit()
	if cannon_label:
		match cannon_state:
			"idle":
				cannon_label.text = "Cannon agent  ·  press P: evaluate %d shots in %d speculative worlds" % [cfg_cannon_m, cfg_cannon_m]
				cannon_label.modulate = Palette.TEXT
			"planning":
				cannon_label.text = "planning: %d candidate worlds, space_step_batch  %d%%" % [agent.candidates.size(), int(agent.progress() * 100.0)]
				cannon_label.modulate = Palette.PREDICTED
			"firing":
				cannon_label.text = "firing the chosen shot in the LIVE world (amber) · prediction bright cyan"
				cannon_label.modulate = Palette.AUTHORITATIVE
			"verified":
				cannon_label.text = verdict
				cannon_label.modulate = Palette.CORRECTED if verdict_ok else Palette.DIVERGENCE


func _update_cannon_metrics() -> void:
	for k in ["Worlds (main + forks)", "Step call", "Budget", "Step cost last/avg/p95", "Owed ticks (budget debt)", "Total world-ticks",
			"Aggregate ticks/s (in step)", "Body-steps/s (in step)", "Realised ticks/s (wall)", "State", "State hash", "Last build cost"]:
		if shell.metric_value(k) != "" and shell.metric_value(k) != "-":
			shell.metric(k, "-", Palette.TEXT_DIM)
	shell.metric_section("Cannon agent")
	shell.metric("State", cannon_state)
	shell.metric("Candidates M", agent.candidates.size() if not agent.candidates.is_empty() else cfg_cannon_m)
	shell.metric("Horizon (ticks)", agent.horizon)
	shell.metric("World-ticks simulated", agent.world_ticks_simulated)
	shell.metric("Planning wall time", "%.1f ms" % (agent.plan_usec / 1000.0))
	if agent.plan_usec > 0:
		shell.metric("Evaluation rate", "%.0f world-ticks/s" % (agent.world_ticks_simulated / (agent.plan_usec / 1.0e6)))
	if not agent.best.is_empty():
		shell.metric("Chosen shot", "%.1f° @ %.1f m/s" % [agent.best["angle"], agent.best["power"]], Palette.PREDICTED)
		shell.metric("Chosen score", "%.2f" % agent.best["score"])
		shell.metric("Predicted hash", String(agent.best["hash"]).substr(0, 12), Palette.PREDICTED)
	if cannon_state == "verified":
		shell.metric("Live hash", cannon_live.state_hash().substr(0, 12), Palette.CORRECTED if verdict_ok else Palette.DIVERGENCE)
	shell.set_status("[b]Cannon agent[/b]: each candidate shot runs in its own speculative copy of the live world, stepped off-screen with [b]space_step_batch[/b] (sequential, main thread). [color=%s]faint cyan = candidates[/color], [color=%s]bright cyan = chosen prediction[/color], [color=%s]amber = the live shot[/color]." % [
		Palette.hex(Palette.PREDICTED), Palette.hex(Palette.PREDICTED), Palette.hex(Palette.AUTHORITATIVE)])


# --------------------------------------------------------------- showcase ---

## Puts the demo in its most explanatory state for screenshots: six worlds at
## mixed rates (one already finished, one stopped), a fork from W0 with six
## outcomes side by side, and a measured scaling graph.
func run_showcase_scenario() -> void:
	workload = 0
	cfg_worlds = 6
	cfg_bodies = 14
	cfg_kind = 2
	cfg_horizon = 1800
	cfg_preset = "mixed"
	cfg_vis = VIS_GRID
	cfg_budget = BatchSim.Budget.UNLIMITED
	(_ctl["workload"] as OptionButton).selected = 0
	(_ctl["worlds"] as HSlider).value = cfg_worlds
	(_ctl["bodies"] as HSlider).value = cfg_bodies
	(_ctl["horizon"] as HSlider).value = cfg_horizon
	(_ctl["kind"] as OptionButton).selected = cfg_kind
	(_ctl["preset"] as OptionButton).selected = 1
	_reset()
	sim.budget_mode = BatchSim.Budget.UNLIMITED
	for i in 45:
		sim.frame()
	selected = sim.worlds[0]
	_fork_selected()
	run_benchmark([1, 2, 4, 8, 16, 32], 40, false)
	run_cycles(20, 8, false)
	_sig = ""
	_update_visuals(true)
	_update_fork_note()


## Cannon workload in its most explanatory state: 32 candidates planned, the
## chosen shot already fired in the live world and in flight.
func run_cannon_scenario() -> void:
	cfg_cannon_m = 32
	cfg_cannon_h = 150
	(_ctl["workload"] as OptionButton).selected = 1
	_on_workload(1)
	var saved_ms := cfg_time_ms
	cfg_time_ms = 60000.0
	_cannon_plan()
	while cannon_state == "planning":
		_cannon_step()
	cfg_time_ms = saved_ms
	for i in 55:
		_cannon_step()


func _exit_tree() -> void:
	_cannon_free()
	sim.clear()
