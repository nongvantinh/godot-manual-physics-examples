## Child-process helper for test_cross_process_hash_of_every_scenario_matches:
## runs every laboratory scenario for 150 ticks and prints the final observation hash.
extends SceneTree


func _initialize() -> void:
	for scn in DetScenarios.IDS:
		var s := DetSim.create(scn, "child")
		var last: DetObs
		for i in 150:
			last = s.step_single()
		print("DET %s=%s" % [scn, last.hash])
		s.free_sim()
	quit(0)
