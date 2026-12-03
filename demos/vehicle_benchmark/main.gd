## Vehicle Benchmark Laboratory: scene, UI and input handling.
## All simulation lives in VbTrack / VbVehicle / VbRun / VbBenchmark (no scene
## tree needed, used by the tests too). This file only
##   * drives the LIVE world (keyboard -> input -> VbVehicle -> world.step),
##   * pumps the off-screen benchmark with a per-frame time budget,
##   * runs a MANUAL scenario next to a GHOST (the scripted run in its own world),
##   * draws everything.
extends Node3D

const HELP := """[b]What this is.[/b] A configurable raycast car (amber) on a server-level rigid chassis, and a laboratory that benchmarks it [i]without driving it[/i]. Vehicle configurations are evaluated in independent physics worlds.

[b]Drive.[/b] W/S throttle and brake (reverse when stopped), A/D steer, C switches the chase and orbit cameras, B runs the benchmark, M starts the manual run chosen on the left.

[b]Benchmark.[/b] Press [b]Run benchmark[/b]: configurations A, B, C and [b]Yours[/b] are each driven through 7 scripted tests (0-100, braking from 100, top speed over 20 s, constant radius circle, slalom, step steer, bump strip). Every run owns a SimWorld built by the same recipe as the live pad and is stepped with space_step_batch in chunks, within a per-frame budget (watch the progress bar). Your car keeps driving while it runs, and the live world is bit-identical to a run without a benchmark (tested).

[b]Manual run.[/b] Pick a test, press [b]Start manual run[/b] (or M). The car goes to the start line, a cyan [b]ghost[/b] replays the scripted run in its own world beside you, and the card compares your result with the automated one.

[b]Vehicle model.[/b] VehicleBody3D is not used: it is a scene node whose transform reaches the node one step late in manual spaces, it needs a scene tree per world, and it hides the force model. This car is plain GDScript: 4 suspension rays on the same world, spring-damper, friction-circle tyres, engine power curve with a limiter, steering rate limit. It runs identically live and off-screen."""

const METRIC_COLORS := [0, 2, 3]   ## series colours of A, B, C; "Yours" is amber

var shell: DemoShell
var hud: VbHud
var chase_cam: Camera3D
var orbit: OrbitCamera
var camera_mode := 0

var yours := VbConfig.preset(3)
var presets: Array[VbConfig] = [VbConfig.preset(0), VbConfig.preset(1), VbConfig.preset(2)]
var live: SimWorld
var live_lay: Dictionary
var live_veh: VbVehicle
var car_view: VbCarView
var pad_view: VbTrackView
var cone_view: VbTrackView
var with_ramp := false
var live_dirty := false

var bench := VbBenchmark.new()
var bench_running := false
var bench_configs: Array[VbConfig] = []
var budget_ms := 8.0
var progress_bar: ProgressBar
var progress_label: Label
var _sliders: Dictionary = {}
var _speed_graph := LineGraph.new()
var _accel_graph := LineGraph.new()
var _compare_note: RichTextLabel
var _stale_note: Label
var yours_changed_since_bench := false

var manual_run: VbRun
var manual_active := false
var manual_scn := "accel"
var ghost_run: VbRun
var ghost_view: VbCarView
var ghost_cones: VbTrackView
var ghost_visible := true
var manual_result_text := ""
var autopilot := false
var steer_in := 0.0
var last_input := Vector3.ZERO
var _frame := 0
var _live_hash := ""
var _chase_pos := Vector3.ZERO
const GHOST_OFFSET := Vector3(3.5, 0.0, 0.0)


func _ready() -> void:
	SceneKit.add_environment(self, Vector3(-48, -28, 0))
	orbit = SceneKit.add_orbit_camera(self, Vector3(0, 1, 0), 12.0, 30.0, -22.0)
	chase_cam = Camera3D.new()
	chase_cam.fov = 62.0
	chase_cam.far = 900.0
	add_child(chase_cam)
	chase_cam.make_current()
	_build_ui()
	pad_view = VbTrackView.new()
	pad_view.name = "Pad"
	add_child(pad_view)
	car_view = VbCarView.new(Palette.AUTHORITATIVE, false)
	add_child(car_view)
	_rebuild_live(false)
	_refresh_table()
	_update_compare_note()
	_snap_camera()


func _exit_tree() -> void:
	bench.free_all()
	_end_manual()
	if live:
		live.free_world()
		live = null


# ------------------------------------------------------------------- UI ---

func _build_ui() -> void:
	shell = DemoShell.create(self, "Vehicle Benchmark Laboratory",
		"Benchmark a customised car off-screen: 7 scripted tests per configuration, each in its own SimWorld, stepped in batches.", HELP)
	shell.reset_requested.connect(_reset)
	var hud_layer := CanvasLayer.new()
	hud_layer.layer = 5
	add_child(hud_layer)
	hud = VbHud.new()
	hud_layer.add_child(hud)

	shell.add_section("Off-screen benchmark")
	shell.add_button("Run benchmark  (A, B, C + Yours)   B", _start_benchmark,
		"Runs 7 scripted tests for 4 configurations in 28 off-screen worlds, in batches, within the frame budget.")
	shell.add_button("Cancel benchmark", _cancel_benchmark, "Stops the benchmark and frees its worlds.")
	progress_bar = ProgressBar.new()
	progress_bar.custom_minimum_size = Vector2(0, 16)
	progress_bar.show_percentage = false
	progress_bar.max_value = 1.0
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.1, 0.11, 0.15)
	bg.set_corner_radius_all(4)
	var fg := StyleBoxFlat.new()
	fg.bg_color = Palette.PREDICTED
	fg.set_corner_radius_all(4)
	progress_bar.add_theme_stylebox_override("background", bg)
	progress_bar.add_theme_stylebox_override("fill", fg)
	shell.add_left(progress_bar)
	progress_label = Label.new()
	progress_label.add_theme_font_size_override("font_size", 11)
	progress_label.add_theme_color_override("font_color", Palette.TEXT_DIM)
	progress_label.text = "idle"
	shell.add_left(progress_label)
	shell.add_slider("Per-frame budget (ms)", 1.0, 30.0, 1.0, budget_ms, func(v: float) -> void: budget_ms = v, "%.0f")

	shell.add_section("Manual run vs scripted ghost")
	shell.add_option("Test to drive yourself", ["0-100 km/h  (hold W)", "Brake from 100 km/h  (hold S)", "Slalom  (weave the cones)"], 0, _on_scn_selected)
	shell.add_button("Start manual run   M", func() -> void: _start_manual(manual_scn, false),
		"Resets the car and cones to the test start; a cyan ghost replays the scripted run beside you.")
	shell.add_toggle("Show ghost of the scripted run", true, func(v: bool) -> void:
		ghost_visible = v
		_update_ghost_visibility())
	shell.add_toggle("Jump ramp on the pad", false, func(v: bool) -> void:
		with_ramp = v
		pad_view.set_ramp_visible(v)
		live_dirty = true)

	shell.add_section("Your vehicle")
	shell.add_option("Load a preset into Yours", ["A  Economy", "B  Balanced", "C  Sport", "Start value"], 3, _on_preset_selected)
	for f in VbConfig.FIELDS:
		var key: String = f["key"]
		_sliders[key] = shell.add_slider(f["name"], f["min"], f["max"], f["step"], yours.get(key), _on_slider.bind(key), f["fmt"])
	_stale_note = Label.new()
	_stale_note.add_theme_font_size_override("font_size", 11)
	_stale_note.add_theme_color_override("font_color", Palette.AUTHORITATIVE)
	_stale_note.text = ""
	shell.add_left(_stale_note)

	_speed_graph.title = "Speed (km/h) vs time (s): 20 s full-throttle run"
	_speed_graph.x_label = "s"
	_speed_graph.custom_minimum_size = Vector2(320, 150)
	_accel_graph.title = "Acceleration (m/s2) vs time (s)"
	_accel_graph.x_label = "s"
	_accel_graph.custom_minimum_size = Vector2(320, 125)
	shell.add_right(_speed_graph)
	shell.add_right(_accel_graph)
	_compare_note = shell.add_note("", true)
	shell.metric_section("Benchmark")
	shell.metric("State", "idle")
	_style_metrics()


func _style_metrics() -> void:
	shell.set_status("[b]Drive[/b] the amber car with W A S D (C: camera).  [b]B[/b] runs the off-screen benchmark: 28 worlds stepped in batches while you keep driving.  [b]M[/b] starts a manual run against the cyan scripted ghost.")


func _update_status() -> void:
	if bench_running:
		shell.set_status("[b]Benchmark running[/b]: %d off-screen worlds, each its own SimWorld built by the same recipe, advanced with space_step_batch in chunks of %d inside a %.0f ms frame budget. The live world is untouched." % [bench.active.size(), bench.batch_size, budget_ms])
	elif manual_run != null:
		shell.set_status("[b]Manual run: %s[/b]. Your result (amber car) is compared with the scripted run replayed in its own world (cyan ghost). Cones that were knocked over are red." % VbRun.NAMES[manual_run.id])
	else:
		_style_metrics()


func _on_scn_selected(i: int) -> void:
	manual_scn = ["accel", "brake", "slalom"][i]


func _on_preset_selected(i: int) -> void:
	var p := VbConfig.preset(i if i < 3 else 3)
	var keep_label := "Yours"
	yours.copy_from(p)
	yours.label = keep_label
	for key in _sliders:
		(_sliders[key] as HSlider).set_value_no_signal(yours.get(key))
		_sync_slider_label(_sliders[key])
	live_dirty = true
	yours_changed_since_bench = true
	_update_stale()
	_update_compare_note()


## DemoShell sliders update their value label on value_changed only; refresh it after a silent set.
func _sync_slider_label(s: HSlider) -> void:
	s.value_changed.emit(s.value)


func _on_slider(v: float, key: String) -> void:
	yours.set(key, v)
	_on_config_changed(key)


func _on_config_changed(key: String) -> void:
	if key in ["mass", "com_shift", "com_height"]:
		live_dirty = true
	yours_changed_since_bench = true
	_update_stale()
	_update_compare_note()


func _update_stale() -> void:
	_stale_note.text = "Yours changed: run the benchmark again." if (yours_changed_since_bench and bench.finished_count > 0) else ""


func _update_compare_note() -> void:
	var cfgs: Array[VbConfig] = [presets[0], presets[1], presets[2], yours]
	var heads := ["", "A", "B", "C", "Yours"]
	var rows := [
		["mass kg", func(c: VbConfig) -> String: return "%.0f" % c.mass],
		["power kW", func(c: VbConfig) -> String: return "%.0f" % c.power_kw],
		["brake N", func(c: VbConfig) -> String: return "%.0f" % c.brake_force],
		["spring k", func(c: VbConfig) -> String: return "%.0fk" % (c.spring_k / 1000.0)],
		["damper c", func(c: VbConfig) -> String: return "%.1fk" % (c.damper_c / 1000.0)],
		["tyre mu", func(c: VbConfig) -> String: return "%.2f" % c.tyre_mu],
		["COM fwd/h", func(c: VbConfig) -> String: return "%+.2f/%+.2f" % [c.com_shift, c.com_height]],
		["steer deg, deg/s", func(c: VbConfig) -> String: return "%.0f, %.0f" % [c.max_steer_deg, c.steer_speed_deg]],
	]
	var t := "[color=%s]CONFIGURATIONS[/color]\n[table=5]" % Palette.hex(Palette.ACCENT)
	for h in heads:
		t += "[cell][color=%s]%s[/color]  [/cell]" % [Palette.hex(Palette.TEXT_DIM), h]
	for r in rows:
		t += "[cell][color=%s]%s[/color]  [/cell]" % [Palette.hex(Palette.TEXT_DIM), r[0]]
		for ci in 4:
			t += "[cell][color=%s]%s[/color]  [/cell]" % [Palette.hex(_config_color(ci)), (r[1] as Callable).call(cfgs[ci])]
	t += "[/table]"
	_compare_note.text = t


func _config_color(ci: int) -> Color:
	return Palette.AUTHORITATIVE if ci == 3 else Palette.series(METRIC_COLORS[ci])


# ------------------------------------------------------------- live world ---

func _rebuild_live(keep_pose: bool) -> void:
	var prev_xf := Transform3D.IDENTITY
	var prev_v := Vector3.ZERO
	var had := live != null and not live.freed
	if had and keep_pose:
		prev_xf = live.get_xform(live_lay["car"])
		prev_v = live.get_vel(live_lay["car"])
	_end_manual()
	if live:
		live.free_world()
	if cone_view:
		cone_view.queue_free()
	live = SimWorld.new("live")
	live_lay = VbTrack.build(live, yours, with_ramp)
	live.commit()
	live_veh = VbVehicle.new(yours, live_lay["car"])
	if had and keep_pose:
		live.set_xform(live_lay["car"], prev_xf)
		live.set_vel(live_lay["car"], prev_v)
	else:
		VbTrack.place_car(live, live_lay, yours, VbTrack.LANE_ACCEL_X, 0.0, 0.0)
	cone_view = VbTrackView.new()
	add_child(cone_view)
	cone_view.setup(live, live_lay, false, false, with_ramp)
	if pad_view.ramp_node == null:
		pad_view.setup(live, live_lay, false, true, with_ramp)
		pad_view.set_cones_visible(false)
	live_dirty = false
	car_view.sync(live, live_veh)


func _reset() -> void:
	_cancel_benchmark()
	_end_manual()
	manual_result_text = ""
	hud.hide_card()
	_rebuild_live(false)
	steer_in = 0.0
	_snap_camera()
	shell.log_event("[color=%s]reset[/color]: car back at the start line" % Palette.hex(Palette.TEXT_DIM))


# ----------------------------------------------------------------- input ---

func _sample_input() -> Vector3:
	var up := Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP)
	var down := Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN)
	var left := Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT)
	var right := Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT)
	var xf := live.get_xform(live_lay["car"])
	var vf: float = live.get_vel(live_lay["car"]).dot(-xf.basis.z)
	var thr := 1.0 if up else 0.0
	var brk := 0.0
	if down:
		if vf > 0.5:
			brk = 1.0
		else:
			thr = -1.0
	var target := (1.0 if right else 0.0) - (1.0 if left else 0.0)
	steer_in = move_toward(steer_in, target, 4.0 * SimWorld.DT)
	return Vector3(thr, brk, steer_in)


func _unhandled_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_B:
			_start_benchmark()
		KEY_M:
			_start_manual(manual_scn, false)
		KEY_C:
			camera_mode = 1 - camera_mode
			if camera_mode == 0:
				chase_cam.make_current()
			else:
				orbit.camera.make_current()


# ------------------------------------------------------------ simulation ---

func _physics_process(_delta: float) -> void:
	if live_dirty:
		_rebuild_live(true)
	_sim_tick()
	if bench_running:
		if bench.pump(int(budget_ms * 1000.0)):
			_on_benchmark_done()
	_frame += 1
	_sync_views()
	if _frame % 6 == 0:
		_update_diagnostics()


## One tick of the live world and (during a manual run) of the ghost world.
## The same function is used for real-time play and for fast-forwarding the showcase.
func _sim_tick() -> void:
	var inp := autopilot_input() if (autopilot and manual_active and ghost_run != null) else _sample_input()
	last_input = inp
	if ghost_run and not ghost_run.done:
		ghost_run.pre_tick()
		ghost_run.world.step()
		ghost_run.step_usec += ghost_run.world.last_step_usec
		ghost_run.post_tick()
	if manual_active:
		manual_run.pre_tick(inp)
	else:
		live_veh.apply(live, inp)
	live.step()
	if manual_active:
		manual_run.post_tick()
		if manual_run.done:
			manual_active = false
			_finish_manual_if_ready()
	elif manual_run != null and ghost_run != null and ghost_run.done and manual_result_text == "":
		_finish_manual_if_ready()


## Showcase "human": the automated driver's inputs, but 0.23 s late and a little less steering.
func autopilot_input() -> Vector3:
	var idx := manual_run.tick - 14
	if idx < VbRun.SETTLE_TICKS or idx >= ghost_run.inputs.size():
		return Vector3.ZERO
	var g: Vector3 = ghost_run.inputs[idx]
	return Vector3(g.x, g.y, g.z * 0.92)


# ------------------------------------------------------------ benchmark ---

func _start_benchmark() -> void:
	if bench_running:
		return
	bench_configs.clear()
	for p in presets:
		bench_configs.append(p)
	bench_configs.append(yours.duplicate())
	bench.start(bench_configs)
	bench_running = true
	yours_changed_since_bench = false
	_update_stale()
	_speed_graph.clear_series()
	_accel_graph.clear_series()
	_refresh_table()
	shell.log_event("[color=%s]benchmark started[/color]: %d off-screen worlds, step_batch chunks of %d, budget %.0f ms/frame" % [
		Palette.hex(Palette.PREDICTED), bench.runs.size(), bench.batch_size, budget_ms])


func _cancel_benchmark() -> void:
	if bench_running:
		bench.cancel()
		bench_running = false
		progress_bar.value = 0.0
		progress_label.text = "cancelled; all benchmark worlds freed"
		shell.log_event("benchmark cancelled, worlds freed")


func _on_benchmark_done() -> void:
	bench_running = false
	progress_bar.value = 1.0
	progress_label.text = "done: %d runs in %.1f s wall" % [bench.finished_count, bench.wall_seconds()]
	shell.log_event("[color=%s]benchmark done[/color]: %.0f s simulated in %.1f s compute (%.0fx real time), %d world-ticks/s" % [
		Palette.hex(Palette.CORRECTED), bench.total_sim_seconds(), float(bench.pump_usec_total) / 1.0e6, bench.realtime_factor(), int(bench.throughput_ticks_per_s())])
	_refresh_table()
	_fill_graphs()


func _fill_graphs() -> void:
	_speed_graph.clear_series()
	_accel_graph.clear_series()
	for ci in bench.configs.size():
		var s := bench.series(ci, "top")
		var col := _config_color(ci)
		_speed_graph.set_series(bench.configs[ci].label, s, col)
		_accel_graph.set_series(bench.configs[ci].label, VbRun.accel_series(s), col)
	_speed_graph.set_y_range(0.0, 210.0)
	_speed_graph.set_x_range(0.0, 20.0)
	_accel_graph.set_x_range(0.0, 20.0)
	_speed_graph.h_lines = [{"y": 100.0, "color": Palette.TEXT_DIM, "label": "100 km/h"}]
	_speed_graph.queue_redraw()
	_accel_graph.set_y_range(0.0, 12.0)
	_accel_graph.queue_redraw()


func _cell(t: String, c: Color = Palette.TEXT, w: float = 0.0) -> Dictionary:
	return {"t": t, "c": c, "w": w}


const COL_W := [92.0, 66.0, 76.0, 78.0, 84.0, 118.0, 84.0, 112.0]


func _refresh_table() -> void:
	var heads := ["Configuration", "0-100", "Brake 100-0", "Top speed", "Lat. accel", "Slalom", "Step steer", "Bump: peak, settle"]
	var rows: Array = []
	var hrow: Array = []
	for i in heads.size():
		hrow.append(_cell(heads[i], Palette.TEXT_DIM, COL_W[i]))
	rows.append(hrow)
	var names := ["A Economy", "B Balanced", "C Sport", "Yours"]
	var metrics_by_cfg: Array = []
	for ci in 4:
		metrics_by_cfg.append(bench.config_metrics(ci))
	for ci in 4:
		var m: Dictionary = metrics_by_cfg[ci]
		var row: Array = [_cell(names[ci], _config_color(ci), COL_W[0])]
		if m.is_empty():
			for i in 7:
				row.append(_cell("running..." if bench_running and i == 0 else "-", Palette.TEXT_DIM, COL_W[i + 1]))
		else:
			row.append(_cell(_fmt_t(m.get("t_0_100", -1.0)), Palette.TEXT, COL_W[1]))
			row.append(_cell("%.1f m" % m["brake_dist"] if m.has("brake_dist") else "-", Palette.TEXT, COL_W[2]))
			row.append(_cell("%.0f km/h" % m["top_kmh"] if m.has("top_kmh") else "-", Palette.TEXT, COL_W[3]))
			if m.has("lat_g"):
				row.append(_cell("%.2f g%s" % [m["lat_g"], " ROLL" if m.get("rolled", false) and m.get("corner_end", "") == "rolled" else ""],
					Palette.DIVERGENCE if m.get("corner_end", "") == "rolled" else Palette.TEXT, COL_W[4]))
			else:
				row.append(_cell("-", Palette.TEXT, COL_W[4]))
			if m.has("slalom_t"):
				var hits: int = m["cones_hit"]
				row.append(_cell("%s  %d cones" % [_fmt_t(m["slalom_t"]), hits], Palette.DIVERGENCE if hits > 0 else Palette.TEXT, COL_W[5]))
			else:
				row.append(_cell("-", Palette.TEXT, COL_W[5]))
			if m.has("yaw_overshoot_pct"):
				row.append(_cell("ROLLED" if m.get("rolled", false) and m.get("min_up", 1.0) < 0.5 else "%.0f %% overshoot" % m["yaw_overshoot_pct"],
					Palette.TEXT, COL_W[6]))
			else:
				row.append(_cell("-", Palette.TEXT, COL_W[6]))
			if m.has("bump_peak_g"):
				row.append(_cell("%.2f g, %.2f s" % [m["bump_peak_g"], m["bump_settle_s"]], Palette.TEXT, COL_W[7]))
			else:
				row.append(_cell("-", Palette.TEXT, COL_W[7]))
		rows.append(row)
	# comparison row: Yours against B (percentage, green = better)
	var base: Dictionary = metrics_by_cfg[1]
	var you: Dictionary = metrics_by_cfg[3]
	var crow: Array = [_cell("Yours vs B", Palette.TEXT_DIM, COL_W[0])]
	if base.has("t_0_100") and you.has("t_0_100"):
		crow.append(_delta(you["t_0_100"], base["t_0_100"], true, COL_W[1]))
		crow.append(_delta(you["brake_dist"], base["brake_dist"], true, COL_W[2]))
		crow.append(_delta(you["top_kmh"], base["top_kmh"], false, COL_W[3]))
		crow.append(_delta(you["lat_g"], base["lat_g"], false, COL_W[4]))
		crow.append(_delta(you["slalom_t"], base["slalom_t"], true, COL_W[5]))
		crow.append(_delta(you["yaw_overshoot_pct"], base["yaw_overshoot_pct"], true, COL_W[6], true))
		crow.append(_delta(you["bump_peak_g"], base["bump_peak_g"], true, COL_W[7]))
	else:
		for i in 7:
			crow.append(_cell("-", Palette.TEXT_DIM, COL_W[i + 1]))
	rows.append(crow)
	hud.set_table(8, rows)


func _fmt_t(v: float) -> String:
	return "DNF" if v < 0.0 else "%.2f s" % v


func _delta(a: float, b: float, lower_better: bool, w: float, points: bool = false) -> Dictionary:
	if a < 0.0 or b < 0.0:
		return _cell("-", Palette.TEXT_DIM, w)
	var d := (a - b) if points else ((a - b) / maxf(absf(b), 1e-9) * 100.0)
	var better := (d < 0.0) == lower_better
	var col := Palette.TEXT_DIM if absf(d) < 0.05 else (Palette.CORRECTED if better else Palette.DIVERGENCE)
	return _cell(("%+.1f pts" if points else "%+.1f %%") % d, col, w)


# ------------------------------------------------------------ manual run ---

func _end_manual() -> void:
	manual_active = false
	manual_run = null
	if ghost_run:
		ghost_run.owns_world_free()
		ghost_run = null
	if ghost_view:
		ghost_view.queue_free()
		ghost_view = null
	if ghost_cones:
		ghost_cones.queue_free()
		ghost_cones = null


func _start_manual(scn: String, use_autopilot: bool) -> void:
	if live_dirty:
		_rebuild_live(true)
	_end_manual()
	autopilot = use_autopilot
	manual_result_text = ""
	manual_run = VbRun.start(scn, yours, {"world": live, "lay": live_lay, "veh": live_veh, "manual": true})
	manual_active = true
	ghost_run = VbRun.start(scn, yours, {})
	ghost_view = VbCarView.new(Palette.PREDICTED, true)
	ghost_view.offset = GHOST_OFFSET
	add_child(ghost_view)
	ghost_cones = VbTrackView.new()
	add_child(ghost_cones)
	ghost_cones.setup(ghost_run.world, ghost_run.lay, true, false, false)
	ghost_cones.offset = GHOST_OFFSET
	ghost_cones.set_cones_visible(scn == "slalom")
	_update_ghost_visibility()
	steer_in = 0.0
	_snap_camera()
	shell.log_event("[color=%s]manual run[/color]: %s. The cyan ghost replays the scripted run in its own world." % [Palette.hex(Palette.AUTHORITATIVE), VbRun.NAMES[scn]])


func _update_ghost_visibility() -> void:
	if ghost_view:
		ghost_view.visible = ghost_visible
	if ghost_cones:
		ghost_cones.visible = ghost_visible


func _finish_manual_if_ready() -> void:
	if manual_run == null or not manual_run.done or ghost_run == null or not ghost_run.done:
		return
	var key := {"accel": "t_0_100", "brake": "brake_dist", "slalom": "slalom_t"}[manual_run.id] as String
	var unit := {"accel": "s", "brake": "m", "slalom": "s"}[manual_run.id] as String
	var mv: float = manual_run.metrics.get(key, -1.0)
	var av: float = ghost_run.metrics.get(key, -1.0)
	var text := "manual %s  |  scripted %s" % [_fmt_unit(mv, unit), _fmt_unit(av, unit)]
	if mv > 0.0 and av > 0.0:
		text += "  |  %+.0f %%" % ((mv - av) / av * 100.0)
	if manual_run.id == "slalom":
		text += "  |  cones hit: you %d, scripted %d" % [manual_run.metrics.get("cones_hit", 0), ghost_run.metrics.get("cones_hit", 0)]
	manual_result_text = text
	shell.log_event("[color=%s]manual vs automated[/color]: %s" % [Palette.hex(Palette.CORRECTED), text])
	shell.toast("Manual run finished", Palette.CORRECTED)


func _fmt_unit(v: float, unit: String) -> String:
	return "DNF" if v < 0.0 else "%.2f %s" % [v, unit]


func _update_card() -> void:
	if manual_run == null:
		hud.hide_card()
		return
	var title := "MANUAL RUN: %s%s" % [VbRun.NAMES[manual_run.id], "  (showcase autopilot)" if autopilot else ""]
	if manual_active:
		if manual_run.tick < VbRun.SETTLE_TICKS:
			hud.show_card(title, "GET READY", "Car settling on its springs. GO in %.1f s." % ((VbRun.SETTLE_TICKS - manual_run.tick) * SimWorld.DT), Palette.AUTHORITATIVE)
		else:
			var gap := ""
			if ghost_run:
				var d_live := absf(live.get_pos(live_lay["car"]).z - manual_run._p0.z)
				var d_ghost := absf(ghost_run.world.get_pos(ghost_run.lay["car"]).z - ghost_run._p0.z)
				gap = "\nahead of scripted ghost: [b]%+.1f m[/b]" % (d_live - d_ghost)
			hud.show_card(title, "t = %.2f s" % manual_run.t, "Cyan ghost = scripted run beside you.%s" % gap, Palette.AUTHORITATIVE)
	elif manual_result_text != "":
		hud.show_card(title + "  FINISHED", "", "[color=%s]%s[/color]\nPress M for another run." % [Palette.hex(Palette.CORRECTED), manual_result_text.replace("  |  ", "\n")], Palette.CORRECTED)
	else:
		hud.show_card(title, "t = %.2f s" % manual_run.t, "Waiting for the scripted run to finish...", Palette.AUTHORITATIVE)


# ----------------------------------------------------------------- views ---

func _sync_views() -> void:
	if live == null or live.freed:
		return
	car_view.sync(live, live_veh)
	cone_view.sync()
	if ghost_run and ghost_view:
		ghost_view.sync(ghost_run.world, ghost_run.veh)
		ghost_cones.sync()
	var car := live.get_xform(live_lay["car"])
	if camera_mode == 1:
		orbit.target = car.origin
		orbit._apply()


func _process(delta: float) -> void:
	if live == null or live.freed:
		return
	var car := live.get_xform(live_lay["car"])
	var vel: Vector3 = live.get_vel(live_lay["car"])
	if camera_mode == 0:
		var yaw_basis := _yaw_basis(car)
		var want := car.origin + yaw_basis * Vector3(1.6, 4.4, 10.5)
		_chase_pos = _chase_pos.lerp(want, 1.0 - exp(-7.0 * delta))
		chase_cam.global_position = _chase_pos
		chase_cam.look_at(car.origin + yaw_basis * Vector3(1.6, 0.4, -6.0), Vector3.UP)
	var speed := Vector2(vel.x, vel.z).length() * 3.6
	hud.set_dials(speed, last_input.x, last_input.y, live_veh.steer_deg, yours.top_speed_kmh)
	if bench_running:
		progress_bar.value = bench.progress()
		progress_label.text = "%d%%  %d/%d runs finished  %d worlds alive" % [int(bench.progress() * 100.0), bench.finished_count, bench.runs.size(), bench.active.size()]
		if _frame % 12 == 0:
			_refresh_table()
	_update_card()


func _yaw_basis(xf: Transform3D) -> Basis:
	var f := -xf.basis.z
	f.y = 0.0
	if f.length() < 0.01:
		f = Vector3(0, 0, -1)
	f = f.normalized()
	return Basis(Vector3.UP, atan2(-f.x, -f.z))


func _snap_camera() -> void:
	if live == null or live.freed:
		return
	var car := live.get_xform(live_lay["car"])
	var yb := _yaw_basis(car)
	_chase_pos = car.origin + yb * Vector3(1.6, 4.4, 10.5)
	chase_cam.global_position = _chase_pos
	chase_cam.look_at(car.origin + yb * Vector3(1.6, 0.4, -6.0), Vector3.UP)


func _update_diagnostics() -> void:
	_update_status()
	shell.metric_section("Benchmark")
	var state := "idle"
	if bench_running:
		state = "running %d %%" % int(bench.progress() * 100.0)
	elif bench.finished_count > 0:
		state = "done"
	shell.metric("State", state, Palette.PREDICTED if bench_running else (Palette.CORRECTED if bench.finished_count > 0 else Palette.TEXT_DIM))
	if bench.finished_count > 0 or bench_running:
		shell.metric("Runs finished", "%d / %d" % [bench.finished_count, bench.runs.size()])
		shell.metric("Worlds alive", "%d (+ 1 live%s)" % [bench.active.size(), " + 1 ghost" if ghost_run and not ghost_run.done else ""])
		shell.metric("Simulated", "%.0f s of driving" % bench.total_sim_seconds())
		shell.metric("Compute time", "%.2f s (%s)" % [float(bench.pump_usec_total) / 1.0e6, "wall %.1f s" % bench.wall_seconds()])
		shell.metric("Throughput", "%d world-ticks/s" % int(bench.throughput_ticks_per_s()), Palette.PREDICTED)
		shell.metric("Real-time factor", "%.0fx" % bench.realtime_factor())
		shell.metric("step_batch calls", "%d (chunks of %d)" % [bench.batch_calls, bench.batch_size])
		shell.metric_section("Per configuration (7 tests)")
		for ci in bench.configs.size():
			if bench.config_ticks(ci) > 0 and not bench_running:
				shell.metric(["A", "B", "C", "Yours"][ci], "%.0f s sim / %.2f s wall" % [bench.config_sim_seconds(ci), float(bench.config_wall_usec(ci)) / 1.0e6], _config_color(ci))
	shell.metric_section("Live car")
	var vel: Vector3 = live.get_vel(live_lay["car"])
	shell.metric("Speed", "%.0f km/h" % (Vector2(vel.x, vel.z).length() * 3.6))
	var loads := live_veh.wheel_load
	shell.metric("Wheel loads N", "%.0f %.0f / %.0f %.0f" % [loads[0], loads[1], loads[2], loads[3]])
	shell.metric("Rays per tick", "%d on the live world" % live_veh.rays_cast)
	if _frame % 30 == 0:
		_live_hash = live.state_hash()
	shell.metric("Live state hash", _live_hash, Palette.AUTHORITATIVE)
	shell.metric("Live ticks", live.tick)
	if manual_result_text != "":
		shell.metric_section("Manual vs automated")
		shell.metric("Result", manual_result_text.replace("  |  ", "\n"), Palette.CORRECTED)


# ------------------------------------------------------------ showcase ---

## Puts the demo in its most explanatory state: the full benchmark finished (table and graphs),
## and a slalom manual run in progress beside its scripted ghost (cones knocked down in red).
func run_showcase_scenario() -> void:
	_cancel_benchmark()
	_end_manual()
	bench_configs.clear()
	for p in presets:
		bench_configs.append(p)
	bench_configs.append(yours.duplicate())
	bench.run_blocking(bench_configs)
	_on_benchmark_done()
	manual_scn = "slalom"
	_start_manual("slalom", true)
	# fast-forward both worlds through the settle phase and about 7 s into the slalom
	for i in VbRun.SETTLE_TICKS + 410:
		_sim_tick()
	_sync_views()
	_snap_camera()
	_update_diagnostics()
	_update_card()
	hud.set_dials(Vector2(live.get_vel(live_lay["car"]).x, live.get_vel(live_lay["car"]).z).length() * 3.6, last_input.x, last_input.y, live_veh.steer_deg, yours.top_speed_kmh)


## Test hook: runs the current manual run (and its ghost) to the end and returns the comparison text.
func finish_manual_run_for_test(max_ticks: int = 4000) -> String:
	var n := 0
	while manual_result_text == "" and n < max_ticks and manual_run != null:
		_sim_tick()
		n += 1
	_sync_views()
	return manual_result_text
