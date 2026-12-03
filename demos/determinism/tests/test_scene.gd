## Scene test: opens main.tscn, runs the showcase scenario, lets it run, closes it.
## The runner's leak check then proves every world was freed.
extends TestCase


func test_scene_runs_and_cleans_up() -> void:
	var scene := await open_scene("res://demos/determinism/main.tscn", 3)
	if scene == null:
		return
	check(scene.has_method("run_showcase_scenario"), "scene implements run_showcase_scenario")
	scene.call("run_showcase_scenario")
	await frames(120)
	check(scene.run != null, "a run exists")
	check(scene.run.compared > 0, "ticks were compared")
	check(SimWorld.live_spaces >= 2, "A and B worlds are alive while the scene runs")
	metric("compared_ticks_in_scene", scene.run.compared)
	await close_scene(scene)
