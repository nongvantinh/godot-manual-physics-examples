## FightWorld: a SimWorld built by the fight recipe plus the per-world shape
## RIDs the hit queries need. Shape RIDs differ between worlds; body ordinals do
## not (they are FightSim.B_*), which is what makes blobs portable between
## structurally identical worlds.
class_name FightWorld
extends RefCounted

var world: SimWorld
var hit_shapes: Dictionary = {}   ## move name -> box shape RID (owned by `world`)


func free_world() -> void:
	if world:
		world.free_world()


func fighter_body(i: int) -> int:
	return FightSim.B_P1 + i
