## Child-process helper for test_cross_process_reproducibility: builds the same
## world as the parent test, steps it 300 ticks and prints its state hash.
extends SceneTree


func _initialize() -> void:
	var w := SimWorld.new("xproc")
	Scenarios.ground(w)
	Scenarios.box_stack(w, 10)
	Scenarios.rain(w, 12, 7, 4.0, 14.0)
	w.commit()
	for i in 300:
		w.step()
	print("HASH=", w.state_hash())
	w.free_world()
	quit(0)
