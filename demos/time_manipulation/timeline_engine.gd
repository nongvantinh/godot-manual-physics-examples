## TimelineEngine: the APPLICATION-level time machine.
##
## The engine provides exactly two things: a manually stepped space and
## space_save_state / space_restore_state. Everything else here is application
## logic:
##   * committed inputs, one int per tick, per branch
##   * a physics snapshot + game-state copy every `interval` ticks
##   * seek(T) = restore the nearest snapshot <= T, then RE-EXECUTE recorded inputs
##     through the same gameplay function (TimeSim.tick_once). Nothing is played
##     back from stored transforms.
##   * branches: resuming from a past tick with a different input forks a new
##     branch; the old future stays as a branch with its inputs and snapshots.
##   * an optional ghost: a second TimeSim (same recipe) that replays another
##     branch's future, so the live world is never disturbed.
class_name TimelineEngine
extends RefCounted

class Snapshot:
	var tick: int = 0
	var blob: PackedByteArray = PackedByteArray()
	var gs: TimeGameState

class Branch:
	var id: int = 0
	var parent: int = -1
	var fork_tick: int = 0
	var inputs: PackedInt64Array = PackedInt64Array()   ## inputs[t] is applied on tick t -> t+1
	var path: PackedVector3Array = PackedVector3Array() ## player position at each tick (visual only)
	var snaps: Dictionary = {}                           ## tick -> Snapshot (own snapshots only)
	func head() -> int:
		return inputs.size()

var sim: TimeSim
var ghost: TimeSim = null
var branches: Array[Branch] = []
var cur: int = 0
var interval: int = 10
var budget_bytes: int = 16 * 1048576
var ghost_enabled := false
var ghost_branch: int = -1
var ghost_valid := false

var last_seek: Dictionary = {}
var restore_stat := RollingStat.new(240)    ## space_restore_state + game-state copy, µs
var replay_stat := RollingStat.new(240)     ## re-execution time of one seek, µs
var replay_ticks_stat := RollingStat.new(240)
var save_stat := RollingStat.new(240)       ## space_save_state, µs
var live_step_stat := RollingStat.new(240)  ## one tick_once, µs
var fork_log: Array[Dictionary] = []
var evicted_total := 0
var _snap_bytes := 0
var _snap_count := 0


func _init(p_interval: int = 10, p_budget_bytes: int = 16 * 1048576) -> void:
	interval = maxi(1, p_interval)
	budget_bytes = p_budget_bytes
	sim = TimeSim.create("live")
	var b := Branch.new()
	b.id = 0
	b.path.append(sim.player_pos())
	branches.append(b)
	cur = 0
	_take_snapshot(b)


func free_engine() -> void:
	if sim:
		sim.free_sim()
	if ghost:
		ghost.free_sim()
		ghost = null


func branch() -> Branch:
	return branches[cur]


func head() -> int:
	return branches[cur].head()


func cursor() -> int:
	return sim.gs.tick


func branch_name(id: int) -> String:
	return "main" if id == 0 else "branch %d" % id


# ---------------------------------------------------------------- stepping ---

## Live play: `input` was just sampled from the player. If we are at the end of
## the recording it is appended. If we are at a historical tick, the input is
## compared with the recorded one: equal = keep following the recording, different
## = fork a new branch (the old future is kept untouched as its own branch).
func step_live(input: int) -> Dictionary:
	var b := branches[cur]
	var t := cursor()
	var forked := false
	if t < b.head():
		if b.inputs[t] == input:
			_advance(b, input, false)
			return {"forked": false, "following": true}
		b = _fork(t)
		forked = true
	_advance(b, input, true)
	return {"forked": forked, "following": false}


## Replay: apply the RECORDED input at the cursor. Returns false at the end.
func step_replay() -> bool:
	var b := branches[cur]
	var t := cursor()
	if t >= b.head():
		return false
	_advance(b, b.inputs[t], false)
	return true


func _advance(b: Branch, input: int, record: bool) -> void:
	if record:
		b.inputs.append(input)
	var t0 := Time.get_ticks_usec()
	sim.tick_once(input)
	live_step_stat.push(Time.get_ticks_usec() - t0)
	if record:
		b.path.append(sim.player_pos())
	var t := sim.gs.tick
	if t % interval == 0 and not b.snaps.has(t) and not _has_exact(b, t):
		_take_snapshot(b)


func _fork(t: int) -> Branch:
	var old := branches[cur]
	var nb := Branch.new()
	nb.id = branches.size()
	nb.parent = old.id
	nb.fork_tick = t
	nb.inputs = old.inputs.slice(0, t)
	nb.path = old.path.slice(0, t + 1)
	branches.append(nb)
	var prev := cur
	cur = nb.id
	fork_log.append({"tick": t, "from": prev, "to": nb.id})
	# The ghost starts as an exact copy of the live world at the fork tick (the
	# state both branches share) and then follows the OLD branch's inputs.
	ghost_branch = prev
	if ghost_enabled:
		if ghost == null:
			ghost = TimeSim.create("ghost")
		ghost.copy_from(sim)
		ghost_valid = true
	else:
		ghost_valid = false
	return nb


# --------------------------------------------------------------- snapshots ---

func _has_exact(b: Branch, t: int) -> bool:
	var s := find_snapshot(b.id, t)
	return s != null and s.tick == t


func _take_snapshot(b: Branch) -> void:
	var snap := Snapshot.new()
	snap.tick = sim.gs.tick
	var t0 := Time.get_ticks_usec()
	snap.blob = sim.world.save_state()
	save_stat.push(Time.get_ticks_usec() - t0)
	snap.gs = sim.gs.duplicate()
	b.snaps[snap.tick] = snap
	_snap_bytes += snap.blob.size()
	_snap_count += 1
	enforce_budget()


## Nearest snapshot with tick <= T on the lineage of branch `bid` (the branch's
## own snapshots after its fork point, then its ancestors' up to the fork).
func find_snapshot(bid: int, t: int) -> Snapshot:
	var b := branches[bid]
	var tk := t - (t % interval)
	while tk >= b.fork_tick:
		var s: Snapshot = b.snaps.get(tk)
		if s != null:
			return s
		tk -= interval
	if b.parent < 0:
		return null
	return find_snapshot(b.parent, mini(t, b.fork_tick))


func snapshot_bytes() -> int:
	return _snap_bytes


func snapshot_count() -> int:
	return _snap_count


## Recomputes the byte total from the stored blobs (used to validate the counter).
func recount_snapshot_bytes() -> int:
	var n := 0
	for b in branches:
		for s in b.snaps.values():
			n += (s as Snapshot).blob.size()
	return n


func game_state_bytes() -> int:
	var n := 0
	for b in branches:
		for s in b.snaps.values():
			n += (s as Snapshot).gs.byte_estimate()
	return n


func input_bytes() -> int:
	var n := 0
	for b in branches:
		n += b.inputs.size() * 8
	return n


## Drops the oldest snapshots (never tick 0 of the root branch) until the blob
## total fits the budget. Seeking still works, it just re-executes more ticks.
func enforce_budget() -> void:
	while _snap_bytes > budget_bytes and _snap_count > 1:
		var best: Snapshot = null
		var best_branch: Branch = null
		for b in branches:
			for s in b.snaps.values():
				var sn := s as Snapshot
				if b.id == 0 and sn.tick == 0:
					continue
				if best == null or sn.tick < best.tick:
					best = sn
					best_branch = b
		if best == null:
			return
		best_branch.snaps.erase(best.tick)
		_snap_bytes -= best.blob.size()
		_snap_count -= 1
		evicted_total += 1


## All snapshot ticks visible from the current branch (for the timeline view).
func lineage_snapshot_ticks() -> PackedInt32Array:
	var out := PackedInt32Array()
	var bid := cur
	var limit := 1 << 30
	while bid >= 0:
		var b := branches[bid]
		for k in b.snaps.keys():
			if k >= b.fork_tick and k <= limit:
				out.append(k)
		limit = b.fork_tick
		bid = b.parent
	out.sort()
	return out


# ------------------------------------------------------------------- seeking ---

## Moves the live world to tick T on the current branch. Restores the nearest
## snapshot <= T and re-executes recorded inputs. When moving forward from a
## cursor that is already at or after that snapshot, restoring would skip nothing,
## so the world just continues (identical result). `force_restore` always restores.
func seek(t: int, force_restore: bool = false) -> Dictionary:
	var b := branches[cur]
	var target := clampi(t, 0, b.head())
	last_seek = _seek_sim(sim, b, target, true, force_restore)
	if last_seek["restored_from"] >= 0:
		restore_stat.push(last_seek["restore_usec"])
	if last_seek["resim"] > 0:
		replay_stat.push(last_seek["resim_usec"])
		replay_ticks_stat.push(last_seek["resim"])
	return last_seek


func _seek_sim(s: TimeSim, b: Branch, target: int, can_continue: bool, force_restore: bool) -> Dictionary:
	var now := s.gs.tick
	var info := {"from": now, "to": target, "restored_from": -1, "resim": 0, "restore_usec": 0, "resim_usec": 0}
	var snap := find_snapshot(b.id, target)
	var restore_needed := true
	if can_continue and not force_restore and target >= now and (snap == null or snap.tick <= now):
		restore_needed = false
	if restore_needed:
		assert(snap != null, "no snapshot at or before the target tick")
		var t0 := Time.get_ticks_usec()
		var ok := s.restore(snap.blob, snap.gs)
		info["restore_usec"] = Time.get_ticks_usec() - t0
		info["restored_from"] = snap.tick
		assert(ok, "space_restore_state failed")
	var start := s.gs.tick
	var t1 := Time.get_ticks_usec()
	while s.gs.tick < target:
		s.tick_once(b.inputs[s.gs.tick])
	info["resim"] = target - start
	info["resim_usec"] = Time.get_ticks_usec() - t1
	return info


## Switches the live world to another branch at (up to) the same tick.
func switch_branch(id: int) -> Dictionary:
	if id == cur or id < 0 or id >= branches.size():
		return {}
	var prev := cur
	cur = id
	var b := branches[cur]
	var target := mini(cursor(), b.head())
	last_seek = _seek_sim(sim, b, target, false, true)
	restore_stat.push(last_seek["restore_usec"])
	if last_seek["resim"] > 0:
		replay_stat.push(last_seek["resim_usec"])
		replay_ticks_stat.push(last_seek["resim"])
	ghost_branch = prev
	ghost_valid = false
	return last_seek


# ------------------------------------------------------------------- ghost ---

func set_ghost_enabled(v: bool) -> void:
	ghost_enabled = v
	if v and ghost == null:
		ghost = TimeSim.create("ghost")
		ghost_valid = false


func set_ghost_branch(id: int) -> void:
	if id != ghost_branch:
		ghost_branch = id
		ghost_valid = false


## Brings the ghost to min(cursor, end of its branch). Returns true if the ghost
## is displayable (enabled, another branch selected).
func ghost_sync() -> bool:
	if not ghost_enabled or ghost == null or ghost_branch < 0 or ghost_branch == cur:
		return false
	var gb := branches[ghost_branch]
	var target := mini(cursor(), gb.head())
	if ghost_valid and ghost.gs.tick == target:
		return true
	_seek_sim(ghost, gb, target, ghost_valid, false)
	ghost_valid = true
	return true


# ---------------------------------------------------------------- analysis ---

## Fraction of ticks with any recorded input, per bucket (for the density strip).
func density(b: Branch, buckets: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(buckets)
	var n := b.head()
	if n == 0:
		return out
	var counts := PackedInt32Array()
	counts.resize(buckets)
	var totals := PackedInt32Array()
	totals.resize(buckets)
	for t in n:
		var k := mini(buckets - 1, t * buckets / n)
		totals[k] += 1
		if b.inputs[t] != 0:
			counts[k] += 1
	for k in buckets:
		out[k] = float(counts[k]) / maxf(1.0, totals[k])
	return out


func nonzero_inputs(b: Branch) -> int:
	var n := 0
	for v in b.inputs:
		if v != 0:
			n += 1
	return n


## Replays the current branch from tick 0 in a scratch world and compares it with
## the live world at the cursor.
func verify_cursor() -> Dictionary:
	var b := branches[cur]
	var ref := TimeSim.reference_run(b.inputs, cursor(), "verify")
	var rep := StateCompare.compare_worlds(sim.world, ref.world)
	var same_gs := ref.gs.digest() == sim.gs.digest()
	ref.free_sim()
	rep["game_state_equal"] = same_gs
	return rep
