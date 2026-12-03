## BatchWorld: one independent simulation world plus the application-level
## scheduling state around it (rate, pause, accumulator, horizon, reset blob).
## The physics itself is the SimWorld; everything else here is plain bookkeeping.
class_name BatchWorld
extends RefCounted

var id := 0
var group := "main"            ## "main" or "fork"
var kind := "rain"
var bodies_n := 12
var seed_value := 0
var world: SimWorld
var rate := 1.0                ## ticks per scheduler frame: 0, 0.5, 1, 4, 16 ...
var paused := false
var acc := 0.0                 ## fractional-tick accumulator
var horizon := 0               ## absolute tick at which the world is finished (0 = never)
var initial_blob := PackedByteArray()
var start_tick := 0
var start_hash := ""
var action: Dictionary = {}    ## fork action {body, impulse, angle_deg}
var parent_id := -1
var frame_ticks := 0           ## ticks taken in the last scheduler frame
var resets := 0
var probe_start := Vector3.ZERO


func is_finished() -> bool:
	return horizon > 0 and world.tick >= horizon


func state_name() -> String:
	if is_finished():
		return "finished"
	if paused or rate <= 0.0:
		return "paused"
	return "running"


## Debt: whole ticks the scheduler owes this world (budget starvation).
func behind() -> int:
	return int(floor(acc))


## Restores the world to its initial state (and re-applies a fork's action).
## Exact: the blob was saved from this very space after construction.
func reset() -> bool:
	var ok := world.restore_state(initial_blob)
	world.tick = start_tick
	acc = 0.0
	frame_ticks = 0
	resets += 1
	apply_action()
	return ok


func apply_action() -> void:
	if action.has("body"):
		world.wake(action["body"])
		world.apply_impulse(action["body"], action["impulse"])


func probe_displacement() -> float:
	if world.bodies.is_empty():
		return 0.0
	return world.get_pos(BatchRecipes.probe_body(world)).distance_to(probe_start)


func free_world() -> void:
	if world:
		world.free_world()
