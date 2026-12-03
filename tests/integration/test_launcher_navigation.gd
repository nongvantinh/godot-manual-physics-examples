## Launcher and navigation tests: the launcher lists all eight demos, every demo
## scene starts, runs its showcase scenario, returns to the launcher and frees
## all physics resources on each run.
extends TestCase


func test_catalog_scenes_exist() -> void:
	check_eq(DemoCatalog.DEMOS.size(), 8, "catalog lists eight demos")
	for d in DemoCatalog.DEMOS:
		check(ResourceLoader.exists(DemoCatalog.scene_path(d["id"])), "scene exists: " + d["id"])
		check(FileAccess.file_exists(DemoCatalog.readme_path(d["id"])), "README exists: " + d["id"])


func test_launcher_builds_eight_cards() -> void:
	var l := await open_scene("res://launcher/launcher.tscn", 2)
	if l == null:
		return
	check_eq(l.call("card_count"), 8, "launcher shows eight demo cards")
	await close_scene(l)


func test_every_demo_starts_runs_and_cleans_up() -> void:
	for d in DemoCatalog.DEMOS:
		var before := SimWorld.lifecycle_counts()
		var scene := await open_scene(DemoCatalog.scene_path(d["id"]), 3)
		if scene == null:
			continue
		check(scene is Node3D, d["id"] + ": root is a Node3D demo scene")
		check(scene.has_method("run_showcase_scenario"), d["id"] + ": implements run_showcase_scenario()")
		check(scene.find_child("DemoShell", false, false) != null, d["id"] + ": uses the shared DemoShell")
		if scene.has_method("run_showcase_scenario"):
			scene.call("run_showcase_scenario")
		await frames(60)
		check_gt(SimWorld.live_spaces, before["spaces"], d["id"] + ": demo owns at least one manual physics space while running")
		await close_scene(scene)
		var after := SimWorld.lifecycle_counts()
		check_eq(after["spaces"], before["spaces"], d["id"] + ": all spaces freed on exit")
		check_eq(after["bodies"], before["bodies"], d["id"] + ": all bodies freed on exit")


func test_repeated_transitions_via_change_scene() -> void:
	var base := SimWorld.lifecycle_counts()
	for round in 2:
		for d in DemoCatalog.DEMOS:
			tree.change_scene_to_file("res://launcher/launcher.tscn")
			await frames(3)
			var l := tree.current_scene
			check(l != null and l.has_method("open_demo"), "launcher is current before opening " + d["id"])
			if l and l.has_method("open_demo"):
				l.call("open_demo", d["id"])
			await frames(20)
			check(tree.current_scene != null and tree.current_scene.scene_file_path == DemoCatalog.scene_path(d["id"]), "launcher opened " + d["id"])
	tree.change_scene_to_file("res://launcher/launcher.tscn")
	await frames(4)
	var after := SimWorld.lifecycle_counts()
	check_eq(after["spaces"], base["spaces"], "no spaces leaked after 16 demo/launcher transitions")
	check_eq(after["bodies"], base["bodies"], "no bodies leaked after 16 demo/launcher transitions")
	metric("spaces_created_during_transitions", after["spaces_created_total"] - base["spaces_created_total"])
	tree.unload_current_scene()
	await frames(2)
