## TimeScript: deterministic scripted "players" used by the showcase scenario and
## the tests. A script is only a source of inputs; it never touches the world.
## `variant` 0 and 1 agree for the first 150 ticks and then differ, so a branch
## forked at tick 150 really does change the future.
class_name TimeScript
extends RefCounted

const R := TimeSim.K_RIGHT
const L := TimeSim.K_LEFT
const F := TimeSim.K_FWD
const B := TimeSim.K_BACK
const J := TimeSim.K_JUMP
const E := TimeSim.K_KICK
const S := TimeSim.K_SPAWN
const X := TimeSim.K_DESTROY

## [start_tick, bits, cursor_x_tenths, cursor_z_tenths]
const OPENING := [
	[0, 0], [20, R], [62, R | E], [80, R], [95, R | E], [110, R | F], [125, R | B], [140, R | J],
	[150, 0]]
const VARIANT_A := [
	[150, R | E], [170, R], [200, R | J], [230, F | R], [260, B | R], [290, R], [320, R | F], [350, L], [380, 0]]
const VARIANT_B := [
	[150, L], [175, L | E], [195, B], [215, B | J], [240, L], [265, L | F], [290, F], [320, R | B], [350, L | E], [380, 0]]


static func input(t: int, variant: int = 0) -> int:
	var bits := 0
	for seg in OPENING:
		if t >= seg[0]:
			bits = seg[1]
	if t >= 150:
		bits = 0
		for seg in (VARIANT_A if variant == 0 else VARIANT_B):
			if t >= seg[0]:
				bits = seg[1]
	# Periodically drop a crate at a fixed spot of the arena (cursor part of the record).
	if t > 20 and t % 97 == 0:
		return TimeSim.make_input(bits | TimeSim.K_SPAWN, -60 + (t % 7) * 15, -20)
	return TimeSim.make_input(bits)


## Builds `ticks` of input for a variant.
static func inputs(ticks: int, variant: int = 0) -> PackedInt64Array:
	var a := PackedInt64Array()
	for t in ticks:
		a.append(input(t, variant))
	return a
