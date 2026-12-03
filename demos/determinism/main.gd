## Determinism Laboratory: scene, UI and input handling.
## All simulation logic lives in DetRun / DetSim / DetScenarios; this script only
## builds the stage, forwards UI choices and draws what the experiment reports.
extends Node3D

const OFFSET := 9.7          ## A is drawn at x = -OFFSET, B at x = +OFFSET (arena half width 9)
const HELP := """[b]What this is.[/b] A laboratory that tests the custom physics implementation instead of trusting it. Pick a [b]scenario[/b] (13 recipes) and a [b]comparison[/b] (7 kinds). World [color=#ffa83d]A[/color] is the reference, stepped one tick at a time with [i]space_step_safe[/i]. World [color=#40d9f2]B[/color] is the subject. After every tick the full observation of B is compared with A: transforms, velocities, sleeping flags, contact counts, query results, area events and pool membership. Bodies that differ turn [color=#ff5c5c]red[/color].

[b]Comparisons.[/b] Batch: B uses space_step_batch in mixed groups next to other worlds. Restore: B saves, runs on, restores the blob and the gameplay state, re-executes. Xfer: B joins late through save_state/restore_state. Clone: B joins late through space_clone_state (PARTIAL, expected to diverge). Isolation: clones are mutated and advanced, the source must stay bit-identical. Life: repeated create/clone/restore/destroy with resource counters. Long: thousands of ticks with periodic restore/replay, watching NaN, blow-up, memory and timing.

[b]Results.[/b] EXACT = bit-identical. TOLERANCE = differs by less than the tolerance. MISMATCH = differs more, or a discrete state differs. UNSUPPORTED = the backend cannot do it. [i]Run all checks[/i] fills the grid on the left; click a cell to run it.

[b]What is verified (see GUARANTEES.md).[/b] Same binary, same machine, same Jolt settings, same dt, same build configuration: bit-exact, also across separate processes. [b]Not verified, not claimed:[/b] other binaries, compilers, CPU architectures or operating systems; other Jolt settings; single vs double precision builds; the GodotPhysics backend. Cross-platform determinism is neither claimed nor tested; never read this lab as such.

[b]Not observable, so not claimed:[/b] contact manifold internals, warm-start, broadphase.

[b]Keys.[/b] Space pause/resume · N step once · I inject the perturbation now · G run all checks · right-drag orbit, wheel zoom."""

const KIND_COLORS := {"EXACT": Color(0.36, 0.86, 0.48), "TOLERANCE": Color(0.96, 0.80, 0.30), "MISMATCH": Color(1.0, 0.36, 0.36), "UNSUPPORTED": Color(0.6, 0.63, 0.7)}

var shell: DemoShell
var cam: OrbitCamera
var run: DetRun
var view_a: WorldView
var view_b: WorldView
var overlay: Trail
var label_a: Label3D
var label_b: Label3D
var grid: DetGrid
var timeline: DetTimeline
var graph: LineGraph
var perturb_slider: HSlider
var perturb_row: Control
var scenario_opt: OptionButton
var kind_opt: OptionButton
var ticks_slider: HSlider

var sel_scenario := "stacks"
var sel_kind := "snapshot"
var ticks := 240
var tol_exp := -4.0
var speed := 2
var paused := false
var perturb_on := false
var perturb_tick := 60
var area_derived := false

var _red: Dictionary = {}
var _frame := 0
var _matrix_active := false
var _matrix_queue: Array = []
var _matrix_total := 0
var _matrix_t0 := 0
var _matrix_quick := false
var _grid_note := "grid: no matrix run yet"
var _announced_done := false
var _building_ui := true


func _ready() -> void:
	SceneKit.add_environment(self)
	cam = SceneKit.add_orbit_camera(self, Vector3(0, 1.0, 0), 46.0, 0.0, -34.0)
	overlay = Trail.new()
	add_child(overlay)
	label_a = SceneKit.label3d(self, "A  reference", Vector3(-OFFSET, 10.2, 0), Palette.AUTHORITATIVE, 110)
	label_b = SceneKit.label3d(self, "B  subject", Vector3(OFFSET, 10.2, 0), Palette.PREDICTED, 110)
	_draw_arena_rims()
	shell = DemoShell.create(self, "Determinism Laboratory",
		"Checking the correctness of the custom manual-stepping physics: reference A vs subject B, compared every tick.", HELP)
	shell.reset_requested.connect(func() -> void: _start(sel_scenario, sel_kind))
	_build_ui()
	_building_ui = false
	_start(sel_scenario, sel_kind)


func _draw_arena_rims() -> void:
	var rim := Trail.new()
	add_child(rim)
	for s in [[-OFFSET, Palette.AUTHORITATIVE], [OFFSET, Palette.PREDICTED]]:
		var x: float = s[0]
		var c: Color = s[1]
		c.a = 0.75
		var h := 9.0
		rim.add_line(PackedVector3Array([Vector3(x - h, 0.02, -h), Vector3(x + h, 0.02, -h), Vector3(x + h, 0.02, h), Vector3(x - h, 0.02, h), Vector3(x - h, 0.02, -h)]), c)
	rim.commit()


# ---------------------------------------------------------------- UI build ---

func _build_ui() -> void:
	var names: Array = []
	for id in DetScenarios.IDS:
		names.append(DetScenarios.INFO[id]["name"])
	scenario_opt = shell.add_option("Scenario", names, DetScenarios.IDS.find(sel_scenario), func(i: int) -> void:
		sel_scenario = DetScenarios.IDS[i]
		_on_choice())
	var kinds: Array = []
	for k in DetRun.KINDS:
		kinds.append(DetRun.KIND_INFO[k]["name"])
	kind_opt = shell.add_option("Comparison", kinds, DetRun.KINDS.find(sel_kind), func(i: int) -> void:
		sel_kind = DetRun.KINDS[i]
		ticks = DetRun.KIND_INFO[sel_kind]["ticks"]
		ticks_slider.set_value_no_signal(ticks)
		_on_choice())
	ticks_slider = shell.add_slider("Length (ticks; cycles for Life)", 20, 5000, 10, ticks, func(v: float) -> void:
		ticks = int(v)
		_on_choice(), "%d")
	shell.add_slider("Tolerance 10^x", -9, -2, 1, tol_exp, func(v: float) -> void:
		tol_exp = v
		_on_choice(), "1e%d")
	shell.add_slider("Speed (units per frame)", 1, 20, 1, speed, func(v: float) -> void: speed = int(v), "%d")
	shell.add_toggle("Inject 1e-6 perturbation into B", perturb_on, func(on: bool) -> void:
		perturb_on = on
		perturb_row.visible = on
		_on_choice())
	perturb_slider = shell.add_slider("  ... at tick", 2, 400, 1, perturb_tick, func(v: float) -> void:
		perturb_tick = int(v)
		_on_choice(), "%d")
	perturb_row = perturb_slider.get_parent()
	perturb_row.visible = perturb_on
	shell.add_toggle("Areas: restore-safe derived events", area_derived, func(on: bool) -> void:
		area_derived = on
		_on_choice())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	for spec in [["Restart", func() -> void: _start(sel_scenario, sel_kind)],
			["Pause", func() -> void: _toggle_pause()], ["Step", func() -> void: _step_once()]]:
		var b := Button.new()
		b.text = spec[0]
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(spec[1])
		row.add_child(b)
	shell.add_left(row)
	shell.add_button("Run all checks (13 x 7 matrix)", _start_matrix, "Runs every scenario against every comparison, progressively.")
	shell.add_section("Results grid")
	grid = DetGrid.new()
	grid.cell_clicked.connect(_on_grid_click)
	shell.add_left(grid)
	timeline = DetTimeline.new()
	shell.add_right(timeline)
	# The shell creates its metrics grid first; move the timeline right under the header.
	shell.right_box.move_child(timeline, 1)
	graph = LineGraph.new()
	graph.custom_minimum_size = Vector2(330, 140)
	shell.add_right(graph)
	shell.add_section("Not observable (so not claimed)", true)
	shell.add_note(DetCompare.NOT_CLAIMED + ".\nSame binary + machine + Jolt settings + dt ⇒ bit-exact is what is verified. Other binaries, CPUs, OSes, precision or backends: not verified, not claimed.", true)


func _on_choice() -> void:
	if _building_ui:
		return
	_start(sel_scenario, sel_kind)


func _on_grid_click(scn: String, kind: String) -> void:
	_matrix_active = false
	sel_scenario = scn
	sel_kind = kind
	ticks = DetRun.KIND_INFO[kind]["ticks"]
	ticks_slider.set_value_no_signal(ticks)
	scenario_opt.select(DetScenarios.IDS.find(scn))
	kind_opt.select(DetRun.KINDS.find(kind))
	_start(scn, kind)


# ------------------------------------------------------------ run control ---

func _start(scn: String, kind: String) -> void:
	_stop_run()
	sel_scenario = scn
	sel_kind = kind
	run = DetRun.create(kind, scn, {
		"ticks": ticks, "tol": pow(10.0, tol_exp), "perturb": perturb_on and not _matrix_active,
		"perturb_tick": mini(perturb_tick, maxi(2, ticks - 2)),
		"area_mode": "derived" if area_derived else "raw"})
	_announced_done = false
	view_a = WorldView.create(run.a.world, self, {"offset": Vector3(-OFFSET, 0, 0)})
	view_b = WorldView.create(run.b.world, self, {"offset": Vector3(OFFSET, 0, 0)})
	_red.clear()
	timeline.run = run
	grid.selected = "%s|%s" % [scn, kind]
	label_b.text = "B  subject\n" + _subject_verb(kind)
	_static_overlay()
	_refresh_all()


func _subject_verb(kind: String) -> String:
	return {"batch": "(space_step_batch, mixed groups)", "snapshot": "(save, restore, replay)", "clone_exact": "(joins via save/restore)",
		"clone_partial": "(joins via space_clone_state)", "isolation": "(source of mutated clones)", "lifecycle": "(rebuilt each cycle)",
		"extended": "(restore/replay, long run)"}[kind]


func _stop_run() -> void:
	if view_a:
		view_a.queue_free()
		view_a = null
	if view_b:
		view_b.queue_free()
		view_b = null
	if run:
		run.free_run()
		run = null


func _toggle_pause() -> void:
	paused = not paused
	shell.toast("paused" if paused else "running", Palette.TEXT_DIM)


func _step_once() -> void:
	if run and not run.done:
		run.step()
		_refresh_all()


func _start_matrix() -> void:
	_matrix_queue.clear()
	for scn in DetScenarios.IDS:
		for kind in DetRun.KINDS:
			_matrix_queue.append([scn, kind])
	_matrix_total = _matrix_queue.size()
	_matrix_active = true
	_matrix_quick = false
	_matrix_t0 = Time.get_ticks_msec()
	grid.clear_results()
	_grid_note = "full matrix, default lengths"
	shell.log_event("[color=%s]matrix started: %d runs[/color]" % [Palette.hex(Palette.ACCENT), _matrix_total])
	_matrix_next()


func _matrix_next() -> void:
	if _matrix_queue.is_empty():
		_matrix_active = false
		var c := grid.counts()
		shell.log_event("matrix finished in %.1f s: %d exact, %d tolerance, %d mismatch, %d unsupported" % [
			(Time.get_ticks_msec() - _matrix_t0) / 1000.0, c[0], c[1], c[2], c[3]])
		shell.toast("matrix finished", Palette.CORRECTED)
		return
	var next: Array = _matrix_queue.pop_front()
	ticks = DetRun.KIND_INFO[next[1]]["ticks"]
	if _matrix_quick:
		ticks = mini(ticks, 60 if next[1] != "lifecycle" else 8)
	_start(next[0], next[1])
	grid.running = "%s|%s" % [next[0], next[1]]
	scenario_opt.select(DetScenarios.IDS.find(next[0]))
	kind_opt.select(DetRun.KINDS.find(next[1]))
	ticks_slider.set_value_no_signal(ticks)


func _unhandled_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_SPACE: _toggle_pause()
		KEY_N: _step_once()
		KEY_G: _start_matrix()
		KEY_I:
			if run and not run.done and run.kind != "lifecycle":
				run.perturb_enabled = true
				run.perturb_tick = run.b.world.tick
				shell.toast("perturbation injected into B", Palette.DIVERGENCE)


func _physics_process(_delta: float) -> void:
	if run == null:
		return
	if not run.done and not paused:
		if _matrix_active:
			run.advance(14000)
		else:
			for i in speed:
				if not run.step():
					break
	if run.done and not _announced_done:
		_announced_done = true
		_on_run_done()
	_refresh_all()
	if run.done and _matrix_active:
		_matrix_next()


func _on_run_done() -> void:
	var text := run.verdict()
	for c in run.checks:
		if not c["ok"]:
			text += "\nFAILED CHECK: %s (%s)" % [c["name"], c["detail"]]
	grid.set_result(run.scenario, run.kind, run.result, "%s\nblob %s, throughput %.0f ticks/s" % [text, RollingStat.fmt_bytes(run.blob_size), run.throughput()])
	grid.running = ""
	if not _matrix_active:
		var col: Color = KIND_COLORS[run.result_name()]
		shell.toast("%s: %s" % [run.result_name(), DetRun.KIND_INFO[run.kind]["name"]], col, 2.2)
	shell.log_event("[color=%s]%s[/color] %s x %s: %s" % [Palette.hex(KIND_COLORS[run.result_name()]), run.result_name(),
		DetScenarios.INFO[run.scenario]["name"], DetRun.KIND_INFO[run.kind]["short"], run.verdict().substr(0, 110)])


# --------------------------------------------------------------- drawing ---

func _refresh_all() -> void:
	_frame += 1
	if run == null:
		return
	view_a.sync()
	view_b.sync()
	_highlight()
	_pool_visibility()
	if _frame % 3 == 0 or run.done:
		_dynamic_overlay()
		_update_metrics()
		_update_graph()
		_update_status()
		timeline.queue_redraw()
		grid.queue_redraw()


func _highlight() -> void:
	var now := {}
	if run.compared > 0:
		for i in run.current_divergent:
			now[i] = true
	for i in _red.keys():
		if not now.has(i):
			view_b.set_body_color(i, run.b.world.body_info[i]["color"])
			_red.erase(i)
	for i in now.keys():
		if not _red.has(i):
			view_b.set_body_color(i, Palette.DIVERGENCE)
			_red[i] = true


func _pool_visibility() -> void:
	if not run.a.roles.has("pool"):
		return
	var pool: Array = run.a.roles["pool"]
	for k in pool.size():
		view_a.set_body_visible(pool[k], run.a.game["active"][k])
		view_b.set_body_visible(pool[k], run.b.game["active"][k])


func _static_overlay() -> void:
	pass


func _dynamic_overlay() -> void:
	overlay.clear()
	if run.scenario == "areas":
		var half := DetScenarios.area_half()
		overlay.add_box_outline(Vector3(-OFFSET, 1.5, 0), half, Color(0.45, 0.85, 0.95, 0.8))
		overlay.add_box_outline(Vector3(OFFSET, 1.5, 0), half, Color(0.45, 0.85, 0.95, 0.8))
	elif run.scenario == "queries":
		var oa: DetObs = run.hist_a[mini(run.a.world.tick, run.hist_a.size() - 1)] if run.hist_a.size() > 0 else null
		for side in [[-OFFSET, oa], [OFFSET, run.last_obs_b]]:
			var ox: float = side[0]
			var o: DetObs = side[1]
			for x in [-4.0, -2.0, 0.0, 2.0, 4.0]:
				overlay.add_line(PackedVector3Array([Vector3(ox + x, 12, 0), Vector3(ox + x, -1, 0)]), Color(0.45, 0.85, 0.95, 0.25))
			overlay.add_line(PackedVector3Array([Vector3(ox - 8, 1, 0), Vector3(ox + 8, 1, 0)]), Color(0.45, 0.85, 0.95, 0.25))
			if o != null and o.x.has("queries"):
				var q: PackedFloat64Array = o.x["queries"]
				for r in 6:
					if q[r * 6] > 0.5:
						overlay.add_mark(Vector3(ox + q[r * 6 + 2], q[r * 6 + 3], q[r * 6 + 4]), Palette.CORRECTED, 0.25)
	overlay.commit()


func _update_status() -> void:
	var col: String = Palette.hex(KIND_COLORS[run.result_name()])
	var l1 := "[b][color=%s]A[/color][/b] reference (space_step_safe)  vs  [b][color=%s]B[/color][/b] %s   ·   %s" % [
		Palette.hex(Palette.AUTHORITATIVE), Palette.hex(Palette.PREDICTED), DetRun.KIND_INFO[run.kind]["name"], DetScenarios.INFO[run.scenario]["name"]]
	var prog := "%d / %d %s" % [run._cycle if run.kind == "lifecycle" else run.b.world.tick, run.ticks, "cycles" if run.kind == "lifecycle" else "ticks"]
	var l2 := "[font_size=12][color=%s]%s %s[/color][/font_size]" % [Palette.hex(Palette.TEXT_DIM), DetScenarios.INFO[run.scenario]["desc"], DetRun.KIND_INFO[run.kind]["desc"]]
	var l3 := "%s   [color=%s][b]%s[/b][/color]   %s" % [prog, col, run.result_name() if run.compared > 0 else "-", ("done. " if run.done else "") + run.verdict().substr(0, 130)]
	if _matrix_active:
		l3 = "[color=%s]matrix %d / %d[/color]   " % [Palette.hex(Palette.ACCENT), _matrix_total - _matrix_queue.size(), _matrix_total] + l3
	shell.set_status(l1 + "\n" + l2 + "\n" + l3)


func _update_metrics() -> void:
	var rn := run
	var rc: Color = KIND_COLORS[rn.result_name()]
	shell.metric_section("Comparison result")
	shell.metric("Verdict", (rn.result_name() + (" (done)" if rn.done else "")) if rn.compared > 0 else "-", rc)
	shell.metric("Compared", "%d: %d exact, %d tol, %d diff" % [rn.compared, rn.exact_n, rn.tol_n, rn.mismatch_n])
	if rn.first_div.is_empty():
		shell.metric("First divergence", "none", Palette.CORRECTED if rn.compared > 0 else Palette.TEXT_DIM)
		shell.metric("Divergent object", "-")
		shell.metric("Property / error", "-")
	else:
		var rep: Dictionary = rn.first_div["report"]
		shell.metric("First divergence", "tick %d" % rn.first_div["tick"], Palette.DIVERGENCE)
		shell.metric("Divergent object", ("#%d  %s" % [rep["body"], rep["tag"]]) if rep["body"] >= 0 else "(%s)" % rep["kind"], Palette.DIVERGENCE)
		shell.metric("Property / error", "%s, %s" % [str(rep["property"]).get_slice(" (", 0), StateCompare.fmt_err(rep["max_error"]) if not is_inf(rep["max_error"]) else "inf"], Palette.DIVERGENCE)
	shell.metric("Max error (tol %s)" % StateCompare.sci(rn.tol), StateCompare.fmt_err(rn.max_error) if not is_inf(rn.max_error) else "inf")
	if rn.perturb_enabled:
		shell.metric("Injected", "%s, body #%d, tick %d" % [StateCompare.sci(rn.perturb_applied.x) if rn._injected else "pending", rn.perturb_body, rn.perturb_tick], Palette.DIVERGENCE)
	var tick_a := rn.a.world.tick
	var ha: String = rn.hist_a[tick_a].hash if tick_a < rn.hist_a.size() and rn.hist_a[tick_a] != null else "-"
	var hb: String = rn.last_obs_b.hash if rn.last_obs_b != null else "-"
	shell.metric_section("State hash, current tick")
	shell.metric("A  (reference)", ha, Palette.AUTHORITATIVE)
	shell.metric("B  (subject)", hb, Palette.CORRECTED if ha == hb else Palette.PREDICTED)
	shell.metric("Extra checks", "%d / %d pass" % [_checks_pass(), rn.checks.size()], Palette.CORRECTED if rn.checks_ok() else Palette.DIVERGENCE)
	shell.metric_section("Costs (last, avg, p95)")
	shell.metric("Snapshot size", RollingStat.fmt_bytes(rn.blob_size) if rn.blob_size > 0 else "-")
	shell.metric("save_state", rn.save_stat.describe("µs"))
	shell.metric("restore_state", rn.restore_stat.describe("µs"))
	shell.metric("transfer / clone", rn.transfer_stat.describe("µs"))
	shell.metric("B step", rn.step_stat.describe("µs"))
	shell.metric("Throughput", "%.0f units/s" % rn.throughput())
	shell.metric("Stale contact reads", "%d (not in blob)" % rn.stale_contact_reads)
	shell.metric_section("Resources")
	var lc := SimWorld.lifecycle_counts()
	shell.metric("Live worlds", "%d spaces, %d bodies" % [lc["spaces"], lc["bodies"]])
	shell.metric("Shapes/joints/areas", "%d / %d / %d" % [lc["shapes"], lc["joints"], lc["areas"]])
	shell.metric("Spaces made / freed", "%d / %d" % [lc["spaces_created_total"], lc["spaces_freed_total"]])
	shell.metric("Static memory", RollingStat.fmt_bytes(OS.get_static_memory_usage()))
	shell.metric("Objects / resources", "%d / %d" % [Performance.get_monitor(Performance.OBJECT_COUNT), Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)])
	if rn.kind == "lifecycle":
		shell.metric("Cycle time", RollingStat.fmt_usec(rn.cycle_usec[rn.cycle_usec.size() - 1]) if not rn.cycle_usec.is_empty() else "-")
		shell.metric("Memory growth", ("%.0f B/cycle" % rn.growth_per_cycle) if rn.done else "measuring")
	if rn.kind == "extended":
		shell.metric("Max speed / |pos|", "%.1f m/s / %.1f m" % [rn.max_speed, rn.max_abs_pos], Palette.CORRECTED if rn.max_speed < DetRun.SPEED_LIMIT else Palette.DIVERGENCE)
		shell.metric("NaN / infinity", "none" if rn.nonfinite_tick < 0 else "tick %d" % rn.nonfinite_tick, Palette.CORRECTED if rn.nonfinite_tick < 0 else Palette.DIVERGENCE)
		var d := rn.step_drift()
		shell.metric("Step drift (median)", "%d µs to %d µs" % [d.x, d.y] if d.x > 0 else "measuring")
		shell.metric("Restores", "%d, replays exact: %s" % [rn.restores, "yes" if rn.mismatch_n == 0 and rn.tol_n == 0 else "NO"])


func _checks_pass() -> int:
	var n := 0
	for c in run.checks:
		if c["ok"]:
			n += 1
	return n


func _update_graph() -> void:
	graph.clear_series()
	graph.fixed_y = null
	graph.fixed_x = null
	if run.kind == "lifecycle" and run.mem_series.size() > 1:
		graph.title = "Static memory growth (KiB since cycle 0) per cycle"
		var pts := PackedVector2Array()
		for i in run.mem_series.size():
			pts.append(Vector2(i, (run.mem_series[i] - run.mem_series[0]) / 1024.0))
		graph.set_series("memory", pts, Palette.PREDICTED)
	elif run.kind == "extended" and run.step_us_series.size() > 50:
		graph.title = "B step time (µs, median of 25 ticks) vs tick"
		var pts := PackedVector2Array()
		var n := run.step_us_series.size()
		var i := 0
		while i + 25 <= n:
			var s := PackedInt32Array()
			for j in 25:
				s.append(run.step_us_series[i + j])
			s.sort()
			pts.append(Vector2(i, s[12]))
			i += 25
		graph.set_series("step", pts, Palette.AUTHORITATIVE)
	else:
		graph.title = "log10 of the largest difference, per tick (-10 = exact)"
		graph.set_y_range(-10.5, 2.5)
		var pts := PackedVector2Array()
		var n := run.err_log.size()
		var stride := maxi(1, n / 330)
		var i := 0
		while i < n:
			if run.cells[i] != 0:
				pts.append(Vector2(i, run.err_log[i]))
			i += stride
		graph.set_series("max error", pts, Palette.DIVERGENCE)
		graph.h_lines = [{"y": log(run.tol) / log(10.0), "color": Palette.CORRECTED, "label": "tolerance"}]
		graph.set_x_range(0, maxi(1, n - 1))
	graph.queue_redraw()


# ------------------------------------------------------------- screenshot ---

## Most explanatory state for the README screenshot: the grid filled by a quick
## matrix run, then a space_clone_state comparison on the stacks scenario.
func run_showcase_scenario() -> void:
	_stop_run()
	grid.clear_results()
	for scn in DetScenarios.IDS:
		for kind in DetRun.KINDS:
			var t: int = mini(DetRun.KIND_INFO[kind]["ticks"], 60 if kind != "lifecycle" else 8)
			var r := DetRun.create(kind, scn, {"ticks": t, "tol": pow(10.0, tol_exp)})
			r.run_to_end()
			grid.set_result(scn, kind, r.result, r.verdict())
			r.free_run()
	_grid_note = "quick matrix (90 ticks, 12 cycles)"
	ticks = 240
	ticks_slider.set_value_no_signal(ticks)
	sel_scenario = "stacks"
	sel_kind = "clone_partial"
	scenario_opt.select(DetScenarios.IDS.find(sel_scenario))
	kind_opt.select(DetRun.KINDS.find(sel_kind))
	_start(sel_scenario, sel_kind)
	var guard := 0
	while run.b.world.tick < 150 and guard < 400:
		run.step()
		guard += 1
	_refresh_all()


func _exit_tree() -> void:
	_stop_run()
