## FightBot: a scripted, seeded input stream. Input(seed, tick) is a pure
## function of its arguments, so a "remote" bot produces exactly the same inputs
## on every run and on both sides of the simulated network.
class_name FightBot
extends RefCounted

const SEGMENT := 20


static func _mix(a: int, b: int) -> int:
	var x: int = (a * 73856093) ^ (b * 19349663)
	x = (x ^ (x >> 13)) * 1274126177
	x = x ^ (x >> 16)
	return x & 0x7fffffff


## `toward` is the button bit that walks toward the opponent from this
## fighter's side of the stage (IN_RIGHT for P1, IN_LEFT for P2).
static func input(seed_value: int, tick: int, toward: int) -> int:
	var seg := tick / SEGMENT
	var phase := tick % SEGMENT
	var away: int = FightSim.IN_RIGHT if toward == FightSim.IN_LEFT else FightSim.IN_LEFT
	var r := _mix(seed_value, seg) % 100
	if r < 26:
		return toward
	if r < 36:
		return away
	if r < 42:
		return 0
	if r < 60:
		return FightSim.IN_LIGHT if phase == 3 else (toward if phase < 3 else 0)
	if r < 72:
		return FightSim.IN_HEAVY if phase == 3 else (toward if phase < 3 else 0)
	if r < 82:
		return FightSim.IN_BLOCK
	if r < 88:
		return FightSim.IN_JUMP if phase == 0 else 0     # straight up: fighters never cross over
	return (FightSim.IN_LIGHT | toward) if phase == 2 else toward
