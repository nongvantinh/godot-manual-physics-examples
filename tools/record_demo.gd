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
	panel.offset_top = -100
	panel.offset_bottom = -58
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.04, 0.06, 0.09, 0.98)
	style.set_corner_radius_all(6)
	panel.add_theme_stylebox_override("panel", style)
	caption = Label.new()
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.add_theme_font_size_override("font_size", 19)
	panel.add_child(caption)
	_say(entry["title"])
	await _hold(3.0)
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
			for preset in ["LAN", "Bad", "Hostile"]:
				demo.scenario_active = true
				demo.call("_apply_preset", preset)
				demo.preset_option.select(MpSession.PRESET_NAMES.find(preset))
				demo.call("_reset")
				match preset:
					"LAN": _say("Baseline: 20 ms latency. Move, push crates and fire a projectile.")
					"Bad": _say("180 ms latency, 8% packet loss: predict locally, then reconcile.")
					"Hostile": _say("300 ms latency, 20% loss: replay unacknowledged inputs in isolation.")
				await _hold(10)
				_say("Inspect prediction error, correction counts and the authoritative state.")
				await _hold(4)
		"fighting_game_rollback":
			demo.call("_start_scenario", 0, false)
			_say("Case A: the remote fighter steps back, but its input arrives six ticks late.")
			await _hold(5)
			_say("A speculative hit is removed when the corrected input is replayed.")
			await _hold(8)
			demo.call("_start_scenario", 1, false)
			_say("Case B: the remote fighter steps in, but the initial prediction misses.")
			await _hold(5)
			_say("Rollback corrects the miss to a confirmed hit and damage.")
			await _hold(8)
			demo.call("run_showcase_scenario")
			_say("Both cases use historical physics queries and an event ledger.")
			await _hold(12)
		"trajectory_prediction":
			demo.call("run_aiming_scenario")
			_say("Cyan dots show future collisions from an independent physics space.")
			await _hold(5)
			demo.call("_set_aim", 16.0, 45.0, 0.0)
			_say("Change the aim. The predicted path updates without advancing the live world.")
			await _hold(5)
			demo.call("_do_launch")
			_say("Fire the projectile. Amber actual samples should overlap the predicted path.")
			await _hold(7)
			_say("Read the measured path error and the live-world isolation checks.")
			await _hold(5)
			demo.call("run_aiming_scenario")
			demo.call("_set_aim", 16.0, 45.0, 0.0)
			_say("Repeat the shot with a deliberate change after launch.")
			await _hold(5)
			demo.call("_do_launch")
			await _hold(1)
			demo.call("_do_disturb")
			_say("The changed inputs invalidate the prediction; the divergence is measured.")
			await _hold(10)
		"spacecraft_pid":
			demo.autostart = false
			demo.call("cancel_optimisation")
			_say("The live spacecraft has a controller with adjustable PID gains.")
			await _hold(5)
			demo.call("_set_slider", "ballast", 140.0)
			demo.call("_set_slider", "bx", 1.8)
			demo.call("_set_slider", "bz", 0.6)
			await _hold(3)
			demo.call("cancel_optimisation")
			demo.opt_last_pop = 10
			demo.opt_last_gens = 3
			demo.call("start_optimisation")
			_say("After changing mass distribution, evaluate new gains in independent worlds.")
			await _hold(10)
			if not demo.opt.done:
				_say("Finish the remaining evaluations before comparing their results.")
				demo.opt.run_to_completion()
				demo.call("_on_optimisation_done")
			_say("Compare objective scores, settling time and overshoot. The live ship is isolated.")
			await _hold(8)
			demo.call("apply_selected")
			demo.call("_set_slider", "yaw", -75.0)
			demo.call("_set_slider", "pitch", -25.0)
			demo.call("_set_slider", "roll", 55.0)
			demo.call("_set_target_ypr", -75.0, -25.0, 55.0)
			_say("Apply the chosen gains and command a new attitude on the live spacecraft.")
			await _hold(14)
		"vehicle_benchmark":
			_say("Compare four vehicle configurations on the same test track.")
			await _hold(5)
			demo.call("_start_benchmark")
			_say("Run acceleration, braking, handling and suspension tests in off-screen worlds.")
			await _hold(10)
			if demo.bench_running:
				_say("Complete the remaining scripted runs.")
				while not demo.bench.pump(100000):
					pass
				demo.call("_on_benchmark_done")
			_say("Inspect the measured results and compare vehicle configurations.")
			await _hold(10)
			demo.call("_start_manual", "slalom", true)
			_say("The live car drives beside the independently simulated benchmark ghost.")
			await _hold(16)
		"time_manipulation":
			demo.call("_new_engine")
			demo.paused = true
			demo.control_live = false
			demo._ghost_toggle.button_pressed = true
			_say("Record gameplay inputs and save physics snapshots every ten ticks.")
			for t in 330:
				demo.engine.step_live(TimeScript.input(t, 0))
				if t % 2 == 1:
					await _hold(1.0 / fps)
			await _hold(5)
			_say("Rewind the world by restoring snapshots and replaying recorded inputs.")
			for t in range(330, 149, -2):
				demo.call("_do_seek", t, true)
				await _hold(1.0 / fps)
			demo.call("_do_seek", 150, true)
			await _hold(5)
			_say("New inputs create a separate branch. The original future remains available.")
			for t in range(150, 300):
				var result: Dictionary = demo.engine.step_live(TimeScript.input(t, 1))
				if result["forked"]:
					demo.call("_on_forked")
				if t % 2 == 1:
					await _hold(1.0 / fps)
			demo.call("_verify")
			await _hold(6)
			_say("Switch to the original branch and verify its restored state.")
			demo.call("_switch_branch", 0)
			demo.call("_do_seek", 300, true)
			demo.call("_verify")
			await _hold(6)
			_say("Return to the alternative branch and verify its state independently.")
			demo.call("_switch_branch", 1)
			demo.call("_do_seek", 300, true)
			demo.call("_verify")
			await _hold(6)
		"determinism":
			demo.call("run_showcase_scenario")
			demo.call("_on_grid_click", "stacks", "batch")
			_say("Compare single and batched stepping. Inspect the per-tick state comparison.")
			await _hold(10)
			demo.call("_on_grid_click", "stacks", "snapshot")
			_say("Save, advance, restore and replay against an independent reference.")
			await _hold(10)
			demo.call("_on_grid_click", "stacks", "clone_exact")
			_say("Transfer a snapshot to an identically constructed independent world.")
			await _hold(10)
			demo.call("_on_grid_click", "stacks", "clone_partial")
			_say("Compare partial cloning with exact transfer and locate the first divergence.")
			await _hold(10)
		"batch_simulation":
			demo.call("run_showcase_scenario")
			demo.call("_clear_forks")
			_say("Six independent physics spaces advance according to their own step budgets.")
			await _hold(8)
			demo.call("_toggle_pause_selected")
			_say("Pause one world while the other simulations continue.")
			await _hold(6)
			demo.call("_toggle_pause_selected")
			demo.call("_reset_selected")
			_say("Resume and reset one world independently of the others.")
			await _hold(6)
			demo.call("_fork_selected")
			_say("Fork independent futures from an identical initial state.")
			await _hold(8)
			demo.call("run_cannon_scenario")
			_say("Evaluate candidate shots in isolated worlds and execute the chosen action.")
			await _hold(12)
