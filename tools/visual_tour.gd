## Graphical validation tour (requires a display; do not use --headless).
##   godot --path . -s res://tools/visual_tour.gd -- [--rounds=2] [--shots=docs/screenshots] [--previews=assets/previews]
## Starts at the launcher, opens every demo THROUGH the launcher (open_demo),
## triggers its showcase scenario, lets it run with real rendering, saves a
## screenshot on the first round, returns to the launcher with the same code
## path as the Esc key (DemoShell.go_to_launcher), and repeats. Fails (exit 1)
## on missing scenes, script errors that prevent startup, or leaked spaces.
extends SceneTree

var rounds := 2
var shots_dir := ""
var previews_dir := ""
var frames_per_demo := 240


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--rounds="):
			rounds = int(a.substr(9))
		elif a.begins_with("--shots="):
			shots_dir = a.substr(8)
		elif a.begins_with("--previews="):
			previews_dir = a.substr(11)
		elif a.begins_with("--frames="):
			frames_per_demo = int(a.substr(9))
	_run.call_deferred()


func _wait(n: int) -> void:
	for i in n:
		await process_frame


func _shot(path: String, preview: String) -> void:
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	if path != "":
		img.save_png(path)
	if preview != "":
		var small := img.duplicate() as Image
		small.resize(480, 270, Image.INTERPOLATE_LANCZOS)
		small.save_png(preview)


func _run() -> void:
	DisplayServer.window_set_size(Vector2i(1600, 900))
	var failures := 0
	change_scene_to_file("res://launcher/launcher.tscn")
	await _wait(5)
	if shots_dir != "":
		await _shot(ProjectSettings.globalize_path("res://").path_join(shots_dir).path_join("launcher.png"), "")
	for r in rounds:
		for d in DemoCatalog.DEMOS:
			var launcher := current_scene
			if launcher == null or not launcher.has_method("open_demo"):
				printerr("TOUR: launcher not current before ", d["id"])
				failures += 1
				change_scene_to_file("res://launcher/launcher.tscn")
				await _wait(4)
				launcher = current_scene
			var t0 := Time.get_ticks_msec()
			launcher.call("open_demo", d["id"])
			await _wait(4)
			var demo := current_scene
			if demo == null or demo.scene_file_path != DemoCatalog.scene_path(d["id"]):
				printerr("TOUR: failed to open ", d["id"])
				failures += 1
				continue
			if demo.has_method("run_showcase_scenario"):
				demo.call("run_showcase_scenario")
			await _wait(frames_per_demo)
			var fps := Engine.get_frames_per_second()
			if r == 0 and shots_dir != "":
				var base := ProjectSettings.globalize_path("res://")
				await _shot(base.path_join(shots_dir).path_join(d["id"] + ".png"),
					base.path_join(previews_dir).path_join(d["id"] + ".png") if previews_dir != "" else "")
			var spaces := SimWorld.live_spaces
			var shell := demo.find_child("DemoShell", false, false)
			if shell and shell.has_method("go_to_launcher"):
				shell.call("go_to_launcher")
			else:
				change_scene_to_file("res://launcher/launcher.tscn")
			await _wait(5)
			var leaked := SimWorld.live_spaces
			print("TOUR round %d  %-24s spaces while running %3d  after exit %d  fps %3d  %5d ms" % [r + 1, d["id"], spaces, leaked, fps, Time.get_ticks_msec() - t0])
			if leaked != 0:
				printerr("TOUR: ", d["id"], " leaked ", leaked, " spaces")
				failures += 1
	print("TOUR finished: %d failures, lifecycle %s" % [failures, SimWorld.lifecycle_counts()])
	quit(1 if failures > 0 else 0)
