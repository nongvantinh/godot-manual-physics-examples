## Graphical capture helper (needs a display; do not run with --headless).
##   godot --path . -s res://tools/capture.gd -- --scene=res://demos/x/main.tscn --frames=180 --out=/abs/path.png [--call=method_name]
## Opens the scene as the current scene in a 1600x900 window, waits, optionally
## calls a method on the scene root (to trigger a scripted scenario), waits
## again and saves a PNG of the viewport. Exit code 1 if the scene fails to load.
extends SceneTree

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var scene := ""
	var frames := 180
	var out := "user://capture.png"
	var call_name := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scene="): scene = a.substr(8)
		elif a.begins_with("--frames="): frames = int(a.substr(9))
		elif a.begins_with("--out="): out = a.substr(6)
		elif a.begins_with("--call="): call_name = a.substr(7)
	DisplayServer.window_set_size(Vector2i(1600, 900))
	var packed := load(scene) as PackedScene
	if packed == null:
		printerr("cannot load ", scene)
		quit(1)
		return
	var inst := packed.instantiate()
	root.add_child(inst)
	current_scene = inst
	for i in frames / 2:
		await process_frame
	if call_name != "" and inst.has_method(call_name):
		inst.call(call_name)
	for i in frames - frames / 2:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := root.get_texture().get_image()
	var err := img.save_png(out)
	print("CAPTURED ", out, " err=", err)
	inst.queue_free()
	await process_frame
	await process_frame
	print("LIFECYCLE ", SimWorld.lifecycle_counts())
	quit(0 if err == OK else 1)
