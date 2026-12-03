## Spacecraft PID Laboratory: scene, UI and input handling.
## All simulation lives in SpacecraftSim / SpacecraftModel / PidOptimizer.
##
## What is on screen
##   amber-winged ship   the LIVE ship, flown by the live PID gains, never paused
##   cyan ghost          the commanded target attitude
##   yellow / grey dot   true centre of mass / the centre of mass the controller assumes
##   orange cones        thruster plumes scaled by the current (spooled) thrust
##   bottom graph        attitude error vs time of the TEST scenario (not the live ship):
##                       live gains (amber) against the top candidates
##   small ships         replays of the top candidates' simulated attitude
extends Node3D

const LIVE_BAD_GAINS := Vector3(1.2, 0.0, 0.15)
const PLUME_LEN_MAIN := 1.7
const PLUME_LEN_RCS := 0.8
const OPT_BUDGET_USEC := 6000
const TABLE_ROWS := 8
const GRAPH_H := 168.0

## Tests and tools can switch these off/on before the scene enters the tree.
var autostart := true
var showcase_quick := false

var cfg := SpacecraftConfig.new()
var model: SpacecraftModel
var gains := LIVE_BAD_GAINS
var live: SimWorld
var ref_world: SimWorld                 ## replays the same inputs; never sees the optimiser
var state: SpacecraftState
var ref_state: SpacecraftState
var opt: PidOptimizer
var results_sig := ""
var results_stale := false
var selected_rank := 0
var ref_checked := 0
var ref_mismatch := 0
var ref_checked_during_opt := 0
var opt_started_msec := 0
var opt_elapsed_msec := 0
var opt_last_pop := 16
var opt_last_gens := 5

var shell: DemoShell
var cam: OrbitCamera
var view: WorldView
var fx_root: Node3D
var plumes: Array[MeshInstance3D] = []
var plume_len := PackedFloat32Array()
var com_true: MeshInstance3D
var com_nominal: MeshInstance3D
var ghost_world: SimWorld
var ghost_view: WorldView
var preview_worlds: Array[SimWorld] = []
var preview_views: Array[WorldView] = []
var preview_labels: Array[Label3D] = []
var hud3d: Node3D
var preview_time := 0.0
var show_previews := true

var graph_err := LineGraph.new()
var graph_conv := LineGraph.new()
var graph_live := LineGraph.new()
var table: RichTextLabel
var rank_option: OptionButton
var progress_bar: ProgressBar
var gfx_layer: CanvasLayer
var apply_btn: Button
var run_btn: Button
var cancel_btn: Button

var yaw_deg := 60.0
var pitch_deg := 20.0
var roll_deg := -25.0
var position_hold := false

var _pending := {}                       ## inputs queued by the UI, consumed by the next tick
var _prev_keys := {}
var _cfg_timer := -1.0
var _syncing := false
var _sliders := {}
var _kick_rng := RandomNumberGenerator.new()
var _live_t := 0.0
var _cfg_options: OptionButton
var _auto_started := false
var _auto_delay := 0.6


func _ready() -> void:
	SceneKit.add_environment(self, Vector3(-40, -50, 0))
	for c in get_children():
		if c is WorldEnvironment:
			var env: Environment = (c as WorldEnvironment).environment
			env.fog_enabled = false
			env.glow_intensity = 0.55
	_build_starfield()
	cam = SceneKit.add_orbit_camera(self, Vector3.ZERO, 17.0, 38.0, -20.0)
	cam.min_distance = 6.0
	cam.max_distance = 40.0
	_build_shell()
	_build_graphs()
	hud3d = Node3D.new()
	add_child(hud3d)
	_kick_rng.seed = 424242
	_reset_all()


func _exit_tree() -> void:
	if opt:
		opt.free_worlds()
	for w in [live, ref_world, ghost_world]:
		if w:
			(w as SimWorld).free_world()
	for w in preview_worlds:
		w.free_world()
	live = null
	ref_world = null
	ghost_world = null
	preview_worlds.clear()
	opt = null


# ================================================================== scene ====

func _build_starfield() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	mat.no_depth_test = false
	quad.material = mat
	mm.mesh = quad
	mm.instance_count = 900
	for i in mm.instance_count:
		var d := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var s := rng.randf_range(0.25, 0.9) * (1.0 + 2.2 * pow(rng.randf(), 12.0))
		var t := Transform3D(Basis.from_scale(Vector3(s, s, s)), d * 220.0)
		mm.set_instance_transform(i, t)
		var warm := rng.randf()
		var c := Color(0.75, 0.82, 1.0).lerp(Color(1.0, 0.86, 0.7), warm)
		c.a = 1.0
		mm.set_instance_color(i, c * rng.randf_range(0.45, 1.0))
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = mm
	mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mmi)
	# A faint reference axis triad at the origin so rotation is easy to read.
	var axes := Trail.new()
	axes.add_line(PackedVector3Array([Vector3(-6, -3.2, 0), Vector3(6, -3.2, 0)]), Color(1, 1, 1, 0.07))
	axes.add_line(PackedVector3Array([Vector3(0, -3.2, -6), Vector3(0, -3.2, 6)]), Color(1, 1, 1, 0.07))
	axes.commit()
	add_child(axes)


func _make_ship_materials(w: SimWorld, v: WorldView, ghost_color: Variant = null) -> void:
	var info: Dictionary = w.body_info[0]
	var colors: Array = info["module_colors"]
	var node := v.node_for(0)
	for k in node.get_children().size():
		var mi := node.get_child(k) as MeshInstance3D
		var m := StandardMaterial3D.new()
		m.albedo_color = colors[k]
		m.roughness = 0.38
		m.metallic = 0.55
		mi.material_override = m
		if k == colors.size() - 1:
			mi.visible = cfg.ballast_mass > 1.0


func _rebuild_live_visuals() -> void:
	if view:
		view.queue_free()
	view = WorldView.create(live, self)
	_make_ship_materials(live, view)
	if fx_root == null:
		fx_root = Node3D.new()
		fx_root.name = "ShipFx"
		add_child(fx_root)
		var layout := SpacecraftConfig.thruster_layout()
		for j in layout.size():
			var mi := MeshInstance3D.new()
			var cone := CylinderMesh.new()
			cone.top_radius = 0.0
			var main: bool = layout[j]["group"] == "main"
			plume_len.append(PLUME_LEN_MAIN if main else PLUME_LEN_RCS)
			cone.bottom_radius = 0.2 if main else 0.1
			cone.height = 1.0
			cone.radial_segments = 14
			cone.rings = 1
			mi.mesh = cone
			var mat := StandardMaterial3D.new()
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			mat.albedo_color = Color(1.0, 0.55, 0.18, 0.85) if main else Color(1.0, 0.72, 0.35, 0.8)
			mat.cull_mode = BaseMaterial3D.CULL_DISABLED
			mi.material_override = mat
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.visible = false
			fx_root.add_child(mi)
			plumes.append(mi)
		com_true = _marker(Color(1.0, 0.95, 0.35), 0.17, "CoM")
		com_nominal = _marker(Color(0.62, 0.66, 0.74), 0.24, "")
		(com_nominal.mesh as SphereMesh).radius = 0.24
		var mat2 := com_nominal.material_override as StandardMaterial3D
		mat2.albedo_color = Color(0.7, 0.74, 0.82, 0.55)
		mat2.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var mp := cfg.mass_properties()
	com_true.position = mp["com"]
	com_nominal.position = SpacecraftConfig.stock().mass_properties()["com"]


func _marker(color: Color, radius: float, label: String) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var s := SphereMesh.new()
	s.radius = radius
	s.height = radius * 2.0
	s.radial_segments = 16
	s.rings = 8
	mi.mesh = s
	var m := SceneKit.material(color, false, 1.6)
	m.no_depth_test = true
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fx_root.add_child(mi)
	if label != "":
		var l := SceneKit.label3d(mi, label, Vector3(0, 0.45, 0), color, 32)
		l.pixel_size = 0.004
	return mi


func _rebuild_ghosts() -> void:
	if ghost_view:
		ghost_view.queue_free()
		ghost_view = null
	if ghost_world:
		ghost_world.free_world()
	ghost_world = SpacecraftSim.new_world("target_ghost", cfg)
	ghost_view = WorldView.create(ghost_world, self, {"ghost": true, "color": Palette.PREDICTED, "alpha": 0.14})
	for v in preview_views:
		v.queue_free()
	preview_views.clear()
	for l in preview_labels:
		l.queue_free()
	preview_labels.clear()
	for w in preview_worlds:
		w.free_world()
	preview_worlds.clear()
	for i in 3:
		var w := SpacecraftSim.new_world("preview_%d" % i, cfg)
		preview_worlds.append(w)
		var v := WorldView.create(w, hud3d, {"ghost": true, "color": Palette.series(i + 2), "alpha": 0.55})
		v.scale = Vector3.ONE * 0.22
		v.visible = false
		preview_views.append(v)
		var l := SceneKit.label3d(hud3d, "", Vector3.ZERO, Palette.series(i + 2), 40)
		l.pixel_size = 0.0045
		l.visible = false
		preview_labels.append(l)


# ==================================================================== UI =====

func _build_shell() -> void:
	var help := "[b]What this is[/b]\nA flight-controller laboratory. The ship with amber wings is the LIVE ship, flown by a PID attitude controller through a thruster-allocation step. [b]Optimise[/b] tunes Kp, Ki, Kd by simulating many candidates in independent physics worlds (one [code]space_step_batch[/code] per tick), while the live ship keeps flying untouched.\n\n"
	help += "[b]Try this[/b]\n1. Watch the live ship wobble: the starting gains are poor.\n2. Press [b]Run optimisation[/b] (O). Progress and the ranked table fill in.\n3. [b]Apply selected gains[/b] (A) and press Space to kick the ship.\n4. Change the ballast or kill a thruster: the results turn stale, run again and see different gains.\n\n"
	help += "[b]Objective[/b]\n%s\n\n" % PidObjective.description()
	help += "[b]Keys[/b]  Space disturbance · V stabilise · T random tumble · O run optimisation · A apply selected gains · P previews"
	shell = DemoShell.create(self, "Spacecraft PID Laboratory",
		"Auto-tune thruster PID gains by stepping many extra physics worlds, while the live ship keeps flying.", help)
	shell.reset_requested.connect(_reset_all)

	shell.add_section("Orientation target")
	_sliders["yaw"] = shell.add_slider("Yaw (°)", -180, 180, 1, yaw_deg, func(v): _set_target_ypr(v, pitch_deg, roll_deg), "%.0f")
	_sliders["pitch"] = shell.add_slider("Pitch (°)", -85, 85, 1, pitch_deg, func(v): _set_target_ypr(yaw_deg, v, roll_deg), "%.0f")
	_sliders["roll"] = shell.add_slider("Roll (°)", -180, 180, 1, roll_deg, func(v): _set_target_ypr(yaw_deg, pitch_deg, v), "%.0f")
	shell.add_option("Preset", ["(custom)", "Level", "Yaw 90°", "Pitch up 45°", "Roll 120°", "Tumble 150°"], 0, _on_preset)
	shell.add_button("Stabilise: kill rotation  [V]", func(): _pending["detumble"] = true, "Rate-damps the ship, then holds the attitude it ends up in.")
	shell.add_button("Disturbance impulse  [Space]", func(): _queue_kick())
	shell.add_button("Random tumble  [T]", func(): _queue_spin())

	shell.add_section("Live controller gains")
	_sliders["kp"] = shell.add_slider("Kp  (1/s²)", 0.2, 30.0, 0.05, gains.x, func(v): _set_gains(Vector3(v, gains.y, gains.z)), "%.2f")
	_sliders["ki"] = shell.add_slider("Ki  (1/s³)", 0.0, 10.0, 0.01, gains.y, func(v): _set_gains(Vector3(gains.x, v, gains.z)), "%.2f")
	_sliders["kd"] = shell.add_slider("Kd  (1/s)", 0.0, 30.0, 0.05, gains.z, func(v): _set_gains(Vector3(gains.x, gains.y, v)), "%.2f")
	shell.add_toggle("Position hold (PD+I on position)", false, func(v): position_hold = v; _config_changed())

	shell.add_section("Ship configuration")
	_sliders["mass"] = shell.add_slider("Total mass (kg)", 300, 1200, 10, cfg.total_mass, func(v): cfg.total_mass = v; _config_changed(), "%.0f")
	_sliders["ballast"] = shell.add_slider("Ballast mass (kg)", 0, 300, 5, cfg.ballast_mass, func(v): cfg.ballast_mass = v; _config_changed(), "%.0f")
	_sliders["bx"] = shell.add_slider("Ballast x (m)", -3, 3, 0.1, cfg.ballast_x, func(v): cfg.ballast_x = v; _config_changed(), "%.1f")
	_sliders["bz"] = shell.add_slider("Ballast z (m)", -2, 2.5, 0.1, cfg.ballast_z, func(v): cfg.ballast_z = v; _config_changed(), "%.1f")
	_sliders["wing"] = shell.add_slider("Wing imbalance", -0.8, 0.8, 0.05, cfg.wing_balance, func(v): cfg.wing_balance = v; _config_changed(), "%.2f")
	_sliders["thrust"] = shell.add_slider("Thrust scale", 0.4, 1.6, 0.05, cfg.thrust_scale, func(v): cfg.thrust_scale = v; _config_changed(), "%.2f")
	_sliders["degr"] = shell.add_slider("Left-side degradation", 0.0, 0.6, 0.05, cfg.side_degradation, func(v): cfg.side_degradation = v; _config_changed(), "%.2f")
	var names := ["none"]
	var layout := SpacecraftConfig.thruster_layout()
	for j in layout.size():
		var d: Vector3 = layout[j]["dir"]
		var p: Vector3 = layout[j]["pos"]
		names.append("#%d %s %s%s" % [j, layout[j]["group"], "+" if (d.x + d.y + d.z) > 0 else "-", "X" if absf(d.x) > 0.5 else ("Y" if absf(d.y) > 0.5 else "Z")] + (" L" if p.x < 0 else (" R" if p.x > 0 else "")))
	_cfg_options = shell.add_option("Failed thruster (known to the controller)", names, 0, func(i): cfg.failed_thruster = i - 1; _config_changed())

	shell.add_section("Optimiser")
	run_btn = shell.add_button("Run optimisation  [O]", func(): start_optimisation())
	cancel_btn = shell.add_button("Cancel", func(): cancel_optimisation())
	apply_btn = shell.add_button("Apply selected gains to live ship  [A]", func(): apply_selected())
	_sliders["pop"] = shell.add_slider("Candidates per generation", 8, 32, 1, 16, func(v): opt_last_pop = int(v), "%d")
	_sliders["gens"] = shell.add_slider("Generations", 2, 8, 1, 5, func(v): opt_last_gens = int(v), "%d")
	shell.add_toggle("Show candidate previews  [P]", true, func(v): show_previews = v)
	shell.add_note("Search: cross-entropy method in log10(Kp,Ki,Kd), fixed seed 20260603. Every candidate flies the same scenario: a 3-axis tumble and a large attitude step. The target sliders do not change it.")

	# ---- right panel
	progress_bar = ProgressBar.new()
	progress_bar.custom_minimum_size = Vector2(0, 16)
	progress_bar.max_value = 1.0
	progress_bar.step = 0.001
	shell.add_right(progress_bar)
	table = RichTextLabel.new()
	table.bbcode_enabled = true
	table.fit_content = true
	table.scroll_active = false
	table.mouse_filter = Control.MOUSE_FILTER_IGNORE
	table.add_theme_font_size_override("normal_font_size", 11)
	table.add_theme_font_size_override("bold_font_size", 11)
	shell.add_right(table)
	rank_option = OptionButton.new()
	rank_option.focus_mode = Control.FOCUS_NONE
	rank_option.item_selected.connect(func(i): selected_rank = i; _refresh_selected())
	shell.add_right(rank_option)
	shell.add_right(graph_conv)
	# The optimiser results come first in the right panel, the metrics grid below them.
	var order: Array[Control] = [progress_bar, table, rank_option, graph_conv]
	for i in order.size():
		shell.right_box.move_child(order[i], 1 + i)


func _build_graphs() -> void:
	gfx_layer = CanvasLayer.new()
	gfx_layer.layer = 5
	add_child(gfx_layer)
	graph_err.title = "Test scenario: attitude error vs time (amber = live gains, others = top candidates)"
	graph_err.x_label = "s"
	graph_err.y_label = "deg"
	graph_err.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gfx_layer.add_child(graph_err)
	graph_conv.title = "Objective J per generation (log10)"
	graph_conv.custom_minimum_size = Vector2(300, 130)
	graph_live.max_points = 720
	graph_live.title = "LIVE ship: error (deg), last 12 s"
	graph_live.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gfx_layer.add_child(graph_live)
	get_viewport().size_changed.connect(_layout_graphs)
	_layout_graphs()


func _layout_graphs() -> void:
	var s := get_viewport().get_visible_rect().size
	var x0 := 316.0
	var x1 := s.x - 366.0
	var w := maxf(200.0, x1 - x0)
	var y := s.y - 94.0 - GRAPH_H - 4.0
	graph_err.position = Vector2(x0, y)
	graph_err.size = Vector2(w * 0.63, GRAPH_H)
	graph_live.position = Vector2(x0 + w * 0.63 + 6.0, y)
	graph_live.size = Vector2(w * 0.37 - 6.0, GRAPH_H)


# ============================================================ world / state ===

func _reset_all() -> void:
	cancel_optimisation()
	if opt:
		opt.free_worlds()
	opt = null
	cfg = SpacecraftConfig.new()
	gains = LIVE_BAD_GAINS
	yaw_deg = 60.0
	pitch_deg = 20.0
	roll_deg = -25.0
	position_hold = false
	results_stale = false
	results_sig = ""
	selected_rank = 0
	_pending.clear()
	_syncing = true
	_set_slider("yaw", yaw_deg)
	_set_slider("pitch", pitch_deg)
	_set_slider("roll", roll_deg)
	_set_slider("kp", gains.x)
	_set_slider("ki", gains.y)
	_set_slider("kd", gains.z)
	_set_slider("mass", cfg.total_mass)
	_set_slider("ballast", cfg.ballast_mass)
	_set_slider("bx", cfg.ballast_x)
	_set_slider("bz", cfg.ballast_z)
	_set_slider("wing", cfg.wing_balance)
	_set_slider("thrust", cfg.thrust_scale)
	_set_slider("degr", cfg.side_degradation)
	if _cfg_options:
		_cfg_options.selected = 0
	_syncing = false
	graph_err.clear_series()
	graph_conv.clear_series()
	graph_live.clear_series()
	_live_t = 0.0
	_cfg_timer = -1.0
	_rebuild_worlds(true)
	_refresh_table()
	shell.set_status("Press [b]Run optimisation (O)[/b]. The live ship is flying with deliberately poor gains.")


func _set_slider(key: String, v: float) -> void:
	var s: HSlider = _sliders.get(key)
	if s:
		s.value = v


## Builds the live ship, its reference twin and the visual ghosts. When
## `fresh` is false the current pose/velocities and controller state are carried over
## (a config change keeps the ship flying).
func _rebuild_worlds(fresh: bool) -> void:
	var xf := Transform3D.IDENTITY
	var v := Vector3.ZERO
	var w := Vector3.ZERO
	var old_state: SpacecraftState = state
	if not fresh and live:
		xf = live.get_xform(0)
		v = live.get_vel(0)
		w = live.get_ang_vel(0)
	for x in [live, ref_world]:
		if x:
			(x as SimWorld).free_world()
	cfg.position_hold = position_hold
	model = SpacecraftModel.new(cfg)
	live = SpacecraftSim.new_world("live", model.cfg)
	ref_world = SpacecraftSim.new_world("reference", model.cfg)
	state = SpacecraftState.new()
	state.target_q = SpacecraftSim.attitude_from_ypr(yaw_deg, pitch_deg, roll_deg)
	if not fresh:
		if old_state:
			state = old_state.duplicate_state()
			state.first = true
		for x in [live, ref_world]:
			var sw := x as SimWorld
			sw.set_xform(0, xf)
			sw.set_vel(0, v)
			sw.set_ang_vel(0, w)
			sw.commit()
	else:
		state.target_pos = Vector3.ZERO
	ref_state = state.duplicate_state()
	ref_checked = 0
	ref_mismatch = 0
	ref_checked_during_opt = 0
	_rebuild_live_visuals()
	_rebuild_ghosts()
	_update_target_ghost()


func _config_changed() -> void:
	if _syncing:
		return
	_cfg_timer = 0.25


func _apply_config_now() -> void:
	_cfg_timer = -1.0
	var was_running := opt != null and not opt.done
	cancel_optimisation()
	_rebuild_worlds(false)
	if opt != null and results_sig != model.signature:
		results_stale = true
	var msg := "Ship configuration changed: mass %.0f kg, ballast %.0f kg, thrust x%.2f" % [cfg.total_mass, cfg.ballast_mass, cfg.thrust_scale]
	shell.log_event("[color=%s]%s[/color]" % [Palette.hex(Palette.TEXT_DIM), msg])
	if was_running:
		shell.log_event("[color=%s]optimisation cancelled: its results would describe the old ship[/color]" % Palette.hex(Palette.DIVERGENCE))
	if results_stale:
		shell.toast("Configuration changed: results are stale, run the optimiser again", Palette.DIVERGENCE)
	_refresh_table()


func _set_gains(g: Vector3) -> void:
	if _syncing:
		return
	gains = g


func _set_target_ypr(y: float, p: float, r: float) -> void:
	if _syncing:
		return
	yaw_deg = y
	pitch_deg = p
	roll_deg = r
	_pending["target"] = SpacecraftSim.attitude_from_ypr(y, p, r)


func _on_preset(i: int) -> void:
	var presets := {1: Vector3(0, 0, 0), 2: Vector3(90, 0, 0), 3: Vector3(0, 45, 0), 4: Vector3(0, 0, 120), 5: Vector3(150, 40, -60)}
	if not presets.has(i):
		return
	var p: Vector3 = presets[i]
	_syncing = true
	_set_slider("yaw", p.x)
	_set_slider("pitch", p.y)
	_set_slider("roll", p.z)
	_syncing = false
	_set_target_ypr(p.x, p.y, p.z)


func _queue_kick() -> void:
	var dirv := Vector3(_kick_rng.randf_range(-1, 1), _kick_rng.randf_range(-1, 1), _kick_rng.randf_range(-1, 1)).normalized()
	_pending["impulse"] = dirv * 260.0
	_pending["impulse_at"] = Vector3(_kick_rng.randf_range(-2.0, 2.0), 0.5, _kick_rng.randf_range(-1.5, 1.5))


func _queue_spin() -> void:
	_pending["spin"] = Vector3(_kick_rng.randf_range(-1, 1), _kick_rng.randf_range(-1, 1), _kick_rng.randf_range(-1, 1)).normalized() * 0.9


func _update_target_ghost() -> void:
	if ghost_world == null or live == null:
		return
	var t := Transform3D(Basis(state.target_q), live.get_pos(0))
	ghost_world.set_xform(0, t)
	ghost_world.commit()


# ============================================================== optimiser =====

func start_optimisation() -> void:
	if opt != null and not opt.done:
		return
	if opt:
		opt.free_worlds()
	opt = PidOptimizer.new(cfg_for_eval(), gains, {"pop": opt_last_pop, "gens": opt_last_gens})
	results_sig = opt.model.signature
	results_stale = false
	selected_rank = 0
	opt_started_msec = Time.get_ticks_msec()
	ref_checked_during_opt = 0
	graph_err.clear_series()
	graph_conv.clear_series()
	shell.log_event("[color=%s]optimiser started: %d candidates x %d generations, each in its own world[/color]" % [Palette.hex(Palette.PREDICTED), opt.pop, opt.gens])
	_refresh_table()


func cfg_for_eval() -> SpacecraftConfig:
	var c := cfg.duplicate_config()
	c.position_hold = position_hold
	return c


func cancel_optimisation() -> void:
	if opt != null and not opt.done:
		opt.free_worlds()
		opt = null
		results_sig = ""
		if shell:
			shell.log_event("optimiser cancelled")


func _on_optimisation_done() -> void:
	opt_elapsed_msec = Time.get_ticks_msec() - opt_started_msec
	opt.free_worlds()
	var b := opt.best()
	var base := opt.baseline
	shell.log_event("[color=%s]optimiser finished: %d candidates, %d candidate-ticks, best J %.2f vs live-gains J %.2f[/color]" % [
		Palette.hex(Palette.CORRECTED), opt.evaluated(), opt.sim_ticks, b["objective"], base["objective"]])
	selected_rank = 0
	_refresh_table()


func apply_selected() -> void:
	if opt == null or not opt.done:
		return
	var top := opt.top(TABLE_ROWS)
	if selected_rank >= top.size():
		return
	var g: Vector3 = top[selected_rank]["gains"]
	gains = g
	_syncing = true
	_set_slider("kp", clampf(g.x, 0.2, 30.0))
	_set_slider("ki", clampf(g.y, 0.0, 10.0))
	_set_slider("kd", clampf(g.z, 0.0, 30.0))
	_syncing = false
	shell.toast("Applied Kp %.2f  Ki %.3f  Kd %.2f to the live ship" % [g.x, g.y, g.z], Palette.CORRECTED)
	shell.log_event("[color=%s]live gains <- candidate #%d  Kp %.2f Ki %.3f Kd %.2f[/color]" % [Palette.hex(Palette.CORRECTED), selected_rank + 1, g.x, g.y, g.z])


func _refresh_table() -> void:
	var rows: Array[Dictionary] = []
	if opt != null:
		rows = opt.top(TABLE_ROWS)
	var title := "CANDIDATES RANKED BY OBJECTIVE"
	var col := Palette.hex(Palette.ACCENT)
	if opt == null:
		table.text = "[color=%s]%s[/color]\n[color=%s]No results yet. Press Run optimisation.[/color]" % [col, title, Palette.hex(Palette.TEXT_DIM)]
		rank_option.clear()
		graph_err.clear_series()
		return
	if results_stale:
		title += "  [color=%s]STALE: ship changed[/color]" % Palette.hex(Palette.DIVERGENCE)
	elif not opt.done:
		title += "  (running, partial)"
	var s := "[color=%s]%s[/color]\n[table=7]" % [col, title]
	for h in ["#", "Kp", "Ki", "Kd", "J", "ts s", "OS %"]:
		s += "[cell][color=%s]%s[/color]  [/cell]" % [Palette.hex(Palette.TEXT_DIM), h]
	rank_option.clear()
	for i in rows.size():
		var r := rows[i]
		var g: Vector3 = r["gains"]
		var c := Palette.hex(Palette.CORRECTED if i == 0 else Palette.TEXT)
		if i == selected_rank:
			c = Palette.hex(Palette.AUTHORITATIVE)
		var ts := "%.2f" % r["settling_time"] if r["settled"] else "N/A"
		for cell in ["%d" % (i + 1), "%.2f" % g.x, "%.3f" % g.y, "%.2f" % g.z, "%.2f" % r["objective"], ts, "%.1f" % (r["overshoot"] * 100.0)]:
			s += "[cell][color=%s]%s[/color]  [/cell]" % [c, cell]
		rank_option.add_item("#%d  Kp %.2f  Ki %.3f  Kd %.2f" % [i + 1, g.x, g.y, g.z])
	s += "[/table]"
	if not opt.baseline.is_empty():
		var b := opt.baseline
		var bg: Vector3 = b["gains"]
		s += "\n[color=%s]live gains: Kp %.2f Ki %.3f Kd %.2f  J %.2f  %s[/color]" % [Palette.hex(Palette.AUTHORITATIVE), bg.x, bg.y, bg.z, b["objective"], "settles %.2f s" % b["settling_time"] if b["settled"] else "does not settle"]
	table.text = s
	if not rows.is_empty():
		rank_option.select(mini(selected_rank, rows.size() - 1))
	_refresh_error_graph()
	_refresh_convergence_graph()


func _refresh_error_graph() -> void:
	graph_err.clear_series()
	if opt == null:
		return
	if not opt.baseline.is_empty():
		graph_err.set_series("live gains", _curve_deg(opt.baseline["curve"]), Palette.AUTHORITATIVE, 2.0)
	var rows := opt.top(TABLE_ROWS)
	var cols := [Palette.CORRECTED, Palette.PREDICTED, Palette.ACCENT]
	for i in rows.size():
		if i < 3 or i == selected_rank:
			var col: Color = cols[i] if i < 3 else Palette.series(4)
			graph_err.set_series("#%d" % (i + 1), _curve_deg(rows[i]["curve"]), col, 3.0 if i == selected_rank else 1.6)
	var th0: float = rad_to_deg(opt.scenario["theta0"])
	graph_err.h_lines = [{"y": th0 * opt.scenario["band"], "color": Color(1, 1, 1, 0.35), "label": "2 % band"}]
	graph_err.set_x_range(0.0, opt.scenario["horizon"] * SpacecraftSim.DT)
	graph_err.set_y_range(-2.0, th0 * 1.25)
	graph_err.queue_redraw()


static func _curve_deg(c: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(c.size())
	for i in c.size():
		out[i] = Vector2(c[i].x, rad_to_deg(c[i].y))
	return out


func _refresh_convergence_graph() -> void:
	graph_conv.clear_series()
	if opt == null or opt.gen_stats.is_empty():
		return
	var best := PackedVector2Array()
	var med := PackedVector2Array()
	for g in opt.gen_stats:
		best.append(Vector2(g["gen"] + 1, log(maxf(g["best_so_far"], 1e-3)) / log(10.0)))
		med.append(Vector2(g["gen"] + 1, log(maxf(g["median"], 1e-3)) / log(10.0)))
	graph_conv.set_series("best so far", best, Palette.CORRECTED, 2.5)
	graph_conv.set_series("generation median", med, Palette.PREDICTED, 1.6)
	graph_conv.x_label = "generation"


func _refresh_selected() -> void:
	_refresh_table()


# ============================================================= per-frame ======

func _physics_process(_d: float) -> void:
	if live == null:
		return
	# ---- inputs sampled ONCE per tick (never read inside the simulation core)
	var inputs := _pending
	_pending = {}
	var keys := {KEY_SPACE: "kick", KEY_V: "stab", KEY_T: "spin"}
	for k in keys:
		var down := Input.is_physical_key_pressed(k)
		if down and not _prev_keys.get(k, false):
			match keys[k]:
				"kick":
					_queue_kick()
				"stab":
					inputs["detumble"] = true
				"spin":
					_queue_spin()
		_prev_keys[k] = down
	for key in _pending:
		inputs[key] = _pending[key]
	_pending = {}
	if inputs.has("target"):
		_update_target_ghost_from(inputs["target"])
	# ---- one gameplay code path for the live ship and its reference twin
	SpacecraftSim.pre_step(model, live, state, gains, inputs)
	live.step()
	if ref_world:
		SpacecraftSim.pre_step(model, ref_world, ref_state, gains, inputs)
		ref_world.step()
		ref_checked += 1
		if opt != null and not opt.done:
			ref_checked_during_opt += 1
		if live.state_hash() != ref_world.state_hash() or state.hash_state() != ref_state.hash_state():
			ref_mismatch += 1
	_live_t += SpacecraftSim.DT
	graph_live.push("error", Vector2(_live_t, rad_to_deg(state.err_angle)), Palette.AUTHORITATIVE)
	graph_live.set_x_range(maxf(0.0, _live_t - 12.0), maxf(12.0, _live_t))


func _update_target_ghost_from(q: Quaternion) -> void:
	if ghost_world:
		ghost_world.set_xform(0, Transform3D(Basis(q), live.get_pos(0)))
		ghost_world.commit()


func _process(delta: float) -> void:
	if live == null:
		return
	if _cfg_timer >= 0.0:
		_cfg_timer -= delta
		if _cfg_timer < 0.0:
			_apply_config_now()
	if autostart and not _auto_started:
		_auto_delay -= delta
		if _auto_delay <= 0.0:
			_auto_started = true
			start_optimisation()
	# ---- optimiser time slice (the live ship is stepped in _physics_process)
	if opt != null and not opt.done:
		if opt.advance(OPT_BUDGET_USEC):
			_on_optimisation_done()
		else:
			progress_bar.value = opt.progress()
			if opt.gen_stats.size() != graph_conv.series.get("best so far", {"points": []})["points"].size():
				_refresh_table()
	elif opt != null:
		progress_bar.value = 1.0
	else:
		progress_bar.value = 0.0
	_sync_visuals(delta)
	_update_metrics()
	_update_buttons()


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_O:
			start_optimisation()
		KEY_A:
			apply_selected()
		KEY_P:
			show_previews = not show_previews


func _update_buttons() -> void:
	var running := opt != null and not opt.done
	run_btn.disabled = running
	cancel_btn.disabled = not running
	apply_btn.disabled = opt == null or not opt.done


func _sync_visuals(delta: float) -> void:
	view.sync()
	var xf := live.get_xform(0)
	fx_root.transform = xf
	cam.target = cam.target.lerp(xf.origin, 1.0 - exp(-6.0 * delta))
	cam._apply()
	for j in plumes.size():
		var mx: float = model.max_thrust[j]
		var f: float = state.thrust[j] / mx if mx > 0.0 else 0.0
		var mi := plumes[j]
		if f < 0.02:
			mi.visible = false
			continue
		mi.visible = true
		var d: Vector3 = model.dir[j]
		var l: float = plume_len[j] * clampf(f, 0.0, 1.0)
		var rot := Basis(Quaternion(Vector3.UP, -d))
		mi.transform = Transform3D(rot * Basis.from_scale(Vector3(1, l, 1)), model.pos[j] - d * (l * 0.5))
		(mi.material_override as StandardMaterial3D).albedo_color.a = 0.35 + 0.55 * clampf(f, 0.0, 1.0)
	# target ghost follows the ship's position (so a drifting ship keeps it in frame)
	ghost_world.set_xform(0, Transform3D(Basis(state.target_q), xf.origin))
	ghost_world.commit()
	ghost_view.sync()
	_sync_previews(delta)


func _sync_previews(delta: float) -> void:
	var rows: Array[Dictionary] = []
	if opt != null and show_previews and not results_stale:
		rows = opt.top(3)
	preview_time += delta
	var camera := cam.camera
	hud3d.global_transform = camera.global_transform
	for i in 3:
		var visible_i := i < rows.size()
		preview_views[i].visible = visible_i
		preview_labels[i].visible = visible_i
		if not visible_i:
			continue
		var tr: PackedFloat32Array = rows[i]["traj"]
		var n := tr.size() / 4
		if n < 2:
			continue
		var period := n / 30.0 + 1.0
		var t := fmod(preview_time, period)
		var idx := mini(int(t * 30.0), n - 1)
		var q := Quaternion(tr[idx * 4], tr[idx * 4 + 1], tr[idx * 4 + 2], tr[idx * 4 + 3]).normalized()
		preview_worlds[i].set_xform(0, Transform3D(Basis(q), Vector3.ZERO))
		preview_worlds[i].commit()
		var x := (float(i) - 1.0) * 4.6 - 0.3
		preview_views[i].position = Vector3(x, 5.0, -15.0)
		preview_views[i].sync()
		preview_labels[i].position = Vector3(x, 5.0 - 1.45, -15.0)
		preview_labels[i].text = "replay #%d  J %.2f" % [i + 1, rows[i]["objective"]]


func _update_metrics() -> void:
	shell.metric_section("Live ship")
	shell.metric("Controller", "Kp %.2f  Ki %.3f  Kd %.2f" % [gains.x, gains.y, gains.z], Palette.AUTHORITATIVE)
	shell.metric("Error to target", "%.2f°" % rad_to_deg(state.err_angle))
	shell.metric("Angular rate", "%.3f rad/s" % state.omega_len)
	shell.metric("Thrust sum", "%.0f N" % state.thrust_sum)
	shell.metric("Mode", "stabilising" if state.mode == SpacecraftState.Mode.DETUMBLE else "attitude hold")
	shell.metric("Live state hash", live.state_hash(), Palette.AUTHORITATIVE)
	var iso_col := Palette.CORRECTED if ref_mismatch == 0 else Palette.DIVERGENCE
	shell.metric("Reference twin", "%s over %d ticks (%d during evaluation)" % ["bit-identical" if ref_mismatch == 0 else "DIVERGED x%d" % ref_mismatch, ref_checked, ref_checked_during_opt], iso_col)
	shell.metric_section("Ship (true values)")
	var mp := model.mass_props
	var com: Vector3 = mp["com"]
	var inertia: Vector3 = mp["inertia"]
	shell.metric("Mass", "%.0f kg" % mp["mass"])
	shell.metric("CoM offset", "(%.2f, %.2f, %.2f) m" % [com.x, com.y, com.z])
	shell.metric("Inertia xyz", "%.0f %.0f %.0f kg·m²" % [inertia.x, inertia.y, inertia.z])
	shell.metric_section("Optimiser")
	if opt == null:
		shell.metric("Status", "idle")
	else:
		var status := "running  gen %d/%d" % [mini(opt.gen + 1, opt.gens), opt.gens] if not opt.done else ("finished (stale)" if results_stale else "finished")
		shell.metric("Status", status, Palette.PREDICTED if not opt.done else (Palette.DIVERGENCE if results_stale else Palette.CORRECTED))
		shell.metric("Candidates evaluated", "%d" % opt.evaluated())
		shell.metric("Worlds in a batch", "%d" % opt.pop)
		shell.metric("Candidate-ticks simulated", "%d" % opt.sim_ticks)
		shell.metric("Throughput (all)", "%s ticks/s" % _fmt_rate(opt.throughput_end_to_end()))
		shell.metric("Throughput (physics only)", "%s ticks/s" % _fmt_rate(opt.throughput_physics()))
		shell.metric("Busy time in advance()", "%.2f s" % (opt.wall_usec / 1e6))
		var elapsed := (Time.get_ticks_msec() - opt_started_msec) if not opt.done else opt_elapsed_msec
		shell.metric("Wall-clock incl. frames", "%.2f s" % (elapsed / 1000.0))
		if opt.evaluated() > 0:
			shell.metric("Per evaluation", "%.1f ms" % (opt.wall_usec / 1000.0 / opt.evaluated()))
		shell.metric("Saved start blob", "%d B" % opt.blob_size)
		var rows := opt.top(TABLE_ROWS)
		if not rows.is_empty():
			var r: Dictionary = rows[mini(selected_rank, rows.size() - 1)]
			shell.metric_section("Selected candidate")
			shell.metric("Objective J", "%.3f" % r["objective"], Palette.CORRECTED)
			shell.metric("Settling time (2%)", ("%.2f s" % r["settling_time"]) if r["settled"] else "never settles", Palette.TEXT if r["settled"] else Palette.DIVERGENCE)
			shell.metric("Overshoot", "%.1f %%" % (r["overshoot"] * 100.0))
			shell.metric("Steady-state error", "%.3f°" % rad_to_deg(r["sse"]))
			shell.metric("IAE / ITAE", "%.2f / %.2f" % [r["iae"], r["itae"]])
			shell.metric("Control effort", "%.0f N·s" % r["effort"])
			shell.metric("Stable", "yes" if r["stable"] else "NO", Palette.TEXT if r["stable"] else Palette.DIVERGENCE)
			shell.metric("Ticks simulated", "%d (%s)" % [r["ticks"], r["reason"]])
	_update_status()


static func _fmt_rate(v: float) -> String:
	if v >= 1e6:
		return "%.2f M" % (v / 1e6)
	if v >= 1e3:
		return "%.1f k" % (v / 1e3)
	return "%.0f" % v


func _update_status() -> void:
	var s := "[b]LIVE[/b] ship: error [b]%.1f°[/b] · gains Kp %.2f Ki %.2f Kd %.2f.  " % [rad_to_deg(state.err_angle), gains.x, gains.y, gains.z]
	if opt != null and not opt.done:
		s += "[color=%s]Optimiser %.0f %%: candidates are simulated in separate worlds; the live ship is unaffected.[/color]" % [Palette.hex(Palette.PREDICTED), opt.progress() * 100.0]
	elif opt != null and results_stale:
		s += "[color=%s]Results are stale: the ship changed. Press O to re-run.[/color]" % Palette.hex(Palette.DIVERGENCE)
	elif opt != null:
		var b := opt.best()
		s += "[color=%s]Best J %.2f vs %.2f for the live gains. Press A to apply, Space to kick.[/color]" % [Palette.hex(Palette.CORRECTED), b["objective"], opt.baseline["objective"]]
	else:
		s += "Press O to run the optimiser."
	shell.set_status(s)


# ============================================================ showcase ========

## Puts the demo into its most explanatory state for screenshots: a modified
## ship (ballast pod, wing imbalance), a finished optimisation, the best gains
## applied and the ship recovering from a kick.
func run_showcase_scenario() -> void:
	autostart = false
	_auto_started = true
	_syncing = true
	_set_slider("ballast", 140.0)
	_set_slider("bx", 1.8)
	_set_slider("bz", 0.6)
	_set_slider("wing", 0.25)
	_syncing = false
	cfg.ballast_mass = 140.0
	cfg.ballast_x = 1.8
	cfg.ballast_z = 0.6
	cfg.wing_balance = 0.25
	_apply_config_now()
	if opt:
		opt.free_worlds()
		opt = null
	opt_last_pop = 10 if showcase_quick else 16
	opt_last_gens = 3 if showcase_quick else 5
	start_optimisation()
	opt.run_to_completion()
	_on_optimisation_done()
	apply_selected()
	# A new, distant target: the ship swings round on the tuned gains (plumes lit,
	# cyan ghost showing where it is going).
	_syncing = true
	_set_slider("yaw", -75.0)
	_set_slider("pitch", -25.0)
	_set_slider("roll", 55.0)
	_syncing = false
	_set_target_ypr(-75.0, -25.0, 55.0)
