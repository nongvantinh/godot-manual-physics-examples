## Scripted scenarios. Each is data: world start positions, the delay, the P1
## inputs (local) and the TRUE P2 inputs (what the remote player really pressed;
## the local machine only learns them `delay` ticks later).
##
## Both cases hinge on one light attack by P1:
##   hit_to_miss : P2 really stepped back, but is predicted standing still, so
##                 the hit first appears SPECULATIVELY and is then rolled back.
##   miss_to_hit : P2 really stepped in, but is predicted standing still, so the
##                 attack first whiffs and the hit appears only after correction.
class_name FightScenarios
extends RefCounted

const DELAY := 6
const LENGTH := 70                    ## ticks simulated by the tests per case
const HOLD_END := 400                 ## the scripted P2 key is held to here, so exactly one input change reaches the local machine late


## Returns {name, opts, delay, ticks, p1: Dictionary tick->buttons, p2: Dictionary tick->buttons,
##          hit_tick, expect_hit_finally}.
static func hit_to_miss() -> Dictionary:
	return {
		"name": "A: hit -> miss", "opts": {"p1x": -1.0, "p2x": 0.8, "cratex": 1.95},
		"delay": DELAY, "ticks": LENGTH,
		"p1": {20: FightSim.IN_LIGHT},
		"p2": _hold(22, HOLD_END, FightSim.IN_RIGHT),
		"hit_tick": 26, "p2_change_tick": 22, "expect_hit_finally": false,
		"caption": "P2 really stepped back (input arrives %d frames late). Prediction said 'stand still', so P1's light attack first HITS (cyan, speculative) and is then ROLLED BACK to a miss." % DELAY,
	}


static func miss_to_hit() -> Dictionary:
	return {
		"name": "B: miss -> hit", "opts": {"p1x": -1.0, "p2x": 0.95, "cratex": 1.95},
		"delay": DELAY, "ticks": LENGTH,
		"p1": {20: FightSim.IN_LIGHT},
		"p2": _hold(22, HOLD_END, FightSim.IN_LEFT),
		"hit_tick": 26, "p2_change_tick": 22, "expect_hit_finally": true,
		"caption": "P2 really stepped in (input arrives %d frames late). Prediction said 'stand still', so P1's light attack first WHIFFS; after the correction the hit CONNECTS and is confirmed." % DELAY,
	}


static func hit_to_block() -> Dictionary:
	return {
		"name": "C: hit -> block", "opts": {"p1x": -1.0, "p2x": 0.8, "cratex": 1.95},
		"delay": DELAY, "ticks": LENGTH,
		"p1": {20: FightSim.IN_LIGHT},
		"p2": _hold(24, HOLD_END, FightSim.IN_BLOCK),
		"hit_tick": 26, "p2_change_tick": 24, "expect_hit_finally": true,
		"caption": "P2 really blocked. The speculative full-damage hit is corrected to a blocked hit (chip damage only).",
	}


static func all_cases() -> Array[Dictionary]:
	return [hit_to_miss(), miss_to_hit()]


static func _hold(from_tick: int, to_tick: int, buttons: int) -> Dictionary:
	var d := {}
	for t in range(from_tick, to_tick):
		d[t] = buttons
	return d


static func input_at(table: Dictionary, tick: int) -> int:
	return int(table.get(tick, 0))
