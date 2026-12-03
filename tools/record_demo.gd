## Records a scripted demonstration using Godot's movie writer.
extends SceneTree

var demo_id := ""
var duration := 0.0
var fps := 30
var demo: Node
var caption: Label

func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--demo="):
			demo_id = arg.substr(7)
		elif arg.begins_with("--seconds="):
			duration = float(arg.substr(10))
		elif arg.begins_with("--fps="):
			fps = int(arg.substr(6))
	_run.call_deferred()

func _hold(seconds: float) -> void:
	for i in maxi(1, roundi(seconds * fps)):
		await process_frame

func _say(message: String) -> void:
	caption.text = message
	print("RECORD: ", message)

func _run() -> void:
	var entry: Dictionary = {}
	for d in DemoCatalog.DEMOS:
		if d["id"] == demo_id:
			entry = d
			break
	if entry.is_empty() or fps < 1:
		printerr("Invalid demo or frame rate")
		quit(2)
		return
	change_scene_to_file(DemoCatalog.scene_path(demo_id))
	await process_frame
	await process_frame
	demo = current_scene
	if demo == null or not demo.has_method("run_showcase_scenario"):
		quit(1)
		return
	var layer := CanvasLayer.new()
	layer.layer = 100
	root.add_child(layer)
	var panel := PanelContainer.new()
	layer.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	panel.offset_left = -480
	panel.offset_right = 480
	panel.offset_top = -142
	panel.offset_bottom = -100
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.09, 0.94)
	style.set_corner_radius_all(6)
	panel.add_theme_stylebox_override("panel", style)
	caption = Label.new()
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.add_theme_font_size_override("font_size", 19)
	panel.add_child(caption)
	_say(entry["title"])
	await _hold(2.0)
	if duration > 0.0:
		demo.call("run_showcase_scenario")
		_say("Running the example")
		await _hold(duration)
	else:
		await _record_story()
	layer.queue_free()
	demo.queue_free()
	await process_frame
	await process_frame
	print("RECORD lifecycle: ", SimWorld.lifecycle_counts())
	quit(0 if SimWorld.live_spaces == 0 else 1)

func _record_story() -> void:
	match demo_id:
		"multiplayer_prediction":
			demo.set("scenario_active", true)
			demo.call("_apply_preset", "Bad")
			demo.preset_option.select(MpSession.PRESET_NAMES.find("Bad"))
			demo.call("_reset")
			_say("Predict local interactions under latency, jitter and packet loss")
			await _hold(8)
			_say("Server snapshots correct the prediction by replaying pending inputs")
			await _hold(8)
		"fighting_game_rollback":
			demo.call("run_showcase_scenario")
			_say("Late remote inputs trigger rollback and historical hit detection")
			await _hold(10)
			_say("Corrected hits and damage are replayed without duplicate effects")
			await _hold(8)
		"trajectory_prediction":
			demo.call("run_aiming_scenario")
			_say("Preview the trajectory using an independent physics world")
			await _hold(4)
			demo.call("_do_launch")
			_say("Launch with the same initial conditions and compare the paths")
			await _hold(6)
			demo.call("run_aiming_scenario")
			await _hold(2)
			demo.call("_do_launch")
			await _hold(0.5)
			demo.call("_do_disturb")
			_say("A change to the live world can invalidate a previous prediction")
			await _hold(5)
		"spacecraft_pid":
			demo.set("autostart", false)
			demo.call("cancel_optimisation")
			demo.set("opt_last_pop", 10)
			demo.set("opt_last_gens", 3)
			demo.call("start_optimisation")
			_say("Evaluate controller candidates in separate physics worlds")
			await _hold(6)
			if not demo.opt.done:
				_say("Complete the remaining candidate simulations")
				demo.opt.run_to_completion()
				demo.call("_on_optimisation_done")
			_say("Compare the measured controller results")
			await _hold(3)
			demo.call("apply_selected")
			demo.call("_set_target_ypr", -75.0, -25.0, 55.0)
			_say("Apply the selected gains and observe the live spacecraft")
			await _hold(7)
		"vehicle_benchmark":
			demo.call("_start_benchmark")
			_say("Run scripted vehicle tests in off-screen worlds")
			await _hold(6)
			if demo.bench_running:
				while not demo.bench.pump(100000):
					pass
				demo.call("_on_benchmark_done")
			_say("Compare the measured results for four vehicle configurations")
			await _hold(3)
			demo.call("_start_manual", "slalom", true)
			_say("Drive beside the scripted benchmark ghost")
			await _hold(9)
		"time_manipulation":
			demo.call("_new_engine")
			demo.paused = true
			demo.control_live = false
			demo._ghost_toggle.button_pressed = true
			_say("Record inputs and periodic physics snapshots")
			for t in 330:
				demo.engine.step_live(TimeScript.input(t, 0))
				if t % 2 == 1:
					await _hold(1.0 / fps)
			await _hold(2)
			_say("Rewind by restoring snapshots and re-executing recorded inputs")
			for t in range(330, 149, -3):
				demo.call("_do_seek", t, true)
				await _hold(1.0 / fps)
			demo.call("_do_seek", 150, true)
			await _hold(2)
			_say("Different inputs create a new branch without losing the old future")
			for t in range(150, 300):
				var result: Dictionary = demo.engine.step_live(TimeScript.input(t, 1))
				if result["forked"]:
					demo.call("_on_forked")
				if t % 2 == 1:
					await _hold(1.0 / fps)
			demo.call("_verify")
			_say("Compare the branched simulation with its reference")
			await _hold(5)
		"determinism":
			demo.call("run_showcase_scenario")
			demo.call("_on_grid_click", "stacks", "snapshot")
			_say("Save, restore and replay one world against an independent reference")
			await _hold(9)
			demo.call("_on_grid_click", "stacks", "clone_partial")
			_say("Partial cloning is measured separately from exact snapshot transfer")
			await _hold(9)
		"batch_simulation":
			demo.call("run_showcase_scenario")
			demo.call("_clear_forks")
			_say("Independent worlds advance at different rates")
			await _hold(4)
			demo.call("_toggle_pause_selected")
			_say("Pause one world while the others keep running")
			await _hold(3)
			demo.call("_toggle_pause_selected")
			demo.call("_reset_selected")
			demo.call("_fork_selected")
			_say("Create speculative worlds from an identical starting state")
			await _hold(8)
