## MpSnapshot: what the server sends: {tick, physics blob, game state}.
## The physics blob is the engine's opaque space_save_state() of the server
## world. A production game would normally send a compact, versioned state
## instead (the blob is tied to the engine build and contains contact caches).
## Here the transport is in-process, so the blob is a faithful stand-in that
## makes exact reconciliation possible.
class_name MpSnapshot
extends RefCounted

var tick: int = 0
var blob := PackedByteArray()
var gs: MpGameState
var bytes: int = 0          ## blob + serialised game state + 8 byte header
var gs_bytes: int = 0
var save_usec: int = 0


static func take(server_world: SimWorld, game_state: MpGameState) -> MpSnapshot:
	var s := MpSnapshot.new()
	s.tick = server_world.tick
	s.blob = server_world.save_state()
	s.save_usec = server_world.last_save_usec
	s.gs = game_state.duplicate()
	s.gs_bytes = s.gs.to_bytes().size()
	s.bytes = s.blob.size() + s.gs_bytes + 8
	return s
