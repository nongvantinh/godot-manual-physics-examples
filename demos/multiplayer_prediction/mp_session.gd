## MpSession: one server and two clients in a single process, connected by
## LossyChannels, advanced one frame (= one 60 Hz tick) at a time.
##
## Time is a shared simulated clock (frame number). Within frame n:
##   1. each client samples an input for predicted tick n+lead, predicts it and
##      (at the input send rate) sends the newest unacked inputs
##   2. the server receives whatever the up-channels deliver, simulates tick n and
##      (at the snapshot rate) sends a snapshot on each down-channel
##   3. each client receives its snapshot(s) and reconciles
## After frame n: server.tick == n+1 and client.tick == n+1+lead.
##
## The session is scene-free: the demo scene, the tests and the optional UDP
## modes all drive the same MpServer / MpClient / MpGame code.
class_name MpSession
extends RefCounted

const DT_MS := 1000.0 / 60.0

const PRESETS := {
	"LAN": {"latency": 20.0, "jitter": 0.0, "loss": 0.0, "reorder": 0.0},
	"Typical": {"latency": 80.0, "jitter": 15.0, "loss": 0.01, "reorder": 0.0},
	"Bad": {"latency": 180.0, "jitter": 40.0, "loss": 0.08, "reorder": 0.10},
	"Hostile": {"latency": 300.0, "jitter": 80.0, "loss": 0.20, "reorder": 0.20},
}
const PRESET_NAMES := ["LAN", "Typical", "Bad", "Hostile"]

var cfg: Dictionary
var server: MpServer
var clients: Array[MpClient] = []
var up: Array[LossyChannel] = []      ## client -> server (inputs)
var down: Array[LossyChannel] = []    ## server -> client (snapshots)
var frame := 0
var providers: Array[Callable] = [Callable(), Callable()]   ## (tick) -> {move, jump, fire}
var freed := false

# measurements
var snapshot_bytes := RollingStat.new(120)
var snapshot_save_usec := RollingStat.new(120)
var frame_usec := RollingStat.new(240)
var divergence: Dictionary = {}          ## latest StateCompare of client 0 vs the true server at a matching tick
var divergence_err := 0.0                ## max body position error (m) at that tick
var divergence_tick := -1
var bytes_window: Array[int] = []        ## downlink bytes per recent frame (both clients)
var up_bytes_window: Array[int] = []
var snapshots_sent := 0
var shove_count := 0


static func default_config() -> Dictionary:
	return {
		"seed": 1, "latency": 80.0, "jitter": 15.0, "loss": 0.01, "reorder": 0.0, "reorder_extra": 60.0,
		"snapshot_rate": 20, "input_rate": 60, "redundancy": 8, "buffer_ticks": 2, "extra_lead": 0,
		"lead_override": -1, "bot": true, "bot_predicts": true, "bot_seed": 7,
		"reconcile": true, "always_resim": false, "keep_logs": false,
	}


static func preset_config(preset: String, base: Dictionary = {}) -> Dictionary:
	var c := default_config()
	c.merge(PRESETS[preset], true)
	c.merge(base, true)       # explicit overrides win over the preset
	return c


## How many ticks ahead of the server a client must run so that an input sent
## now still arrives before the server simulates its tick. A real client would
## measure RTT and jitter and adapt this continuously; here it is derived from
## the configured link so runs are reproducible.
static func compute_lead(c: Dictionary) -> int:
	if int(c["lead_override"]) >= 0:
		return int(c["lead_override"])
	var interval := maxi(1, roundi(60.0 / float(c["input_rate"])))
	var ms: float = float(c["latency"]) + float(c["jitter"]) + (float(c["reorder_extra"]) if float(c["reorder"]) > 0.0 else 0.0)
	ms += (interval - 1) * DT_MS
	if float(c["loss"]) > 0.0 and int(c["redundancy"]) >= 2:
		ms += interval * DT_MS            # tolerate one lost packet (redundancy delivers it one interval later)
	return maxi(0, int(ceil(ms / DT_MS)) + int(c["buffer_ticks"]) + int(c["extra_lead"]))


func _init(p_cfg: Dictionary = {}) -> void:
	cfg = default_config()
	cfg.merge(p_cfg, true)
	server = MpServer.new()
	server.keep_applied_log = cfg["keep_logs"]
	for p in MpGame.N_PLAYERS:
		var c := MpClient.new(p)
		c.simulate_enabled = true if p == 0 else bool(cfg["bot_predicts"])
		if not c.simulate_enabled:
			c.hist.clear()
		c.keep_full_log = cfg["keep_logs"]
		clients.append(c)
		up.append(LossyChannel.new(int(cfg["seed"]) * 100 + p))
		down.append(LossyChannel.new(int(cfg["seed"]) * 100 + 50 + p))
	apply_config()
	var lead := compute_lead(cfg)
	for c in clients:
		c.preroll(lead)
	providers[0] = func(_t: int) -> Dictionary: return MpGame.idle_input()
	set_bot(bool(cfg["bot"]))


## (Re)applies the network and client settings in `cfg` (safe to call live).
func apply_config() -> void:
	for p in MpGame.N_PLAYERS:
		for ch: LossyChannel in [up[p], down[p]]:
			ch.configure(float(cfg["latency"]), float(cfg["jitter"]), float(cfg["loss"]), float(cfg["reorder"]))
			ch.reorder_extra_ms = float(cfg["reorder_extra"])
		clients[p].redundancy = int(cfg["redundancy"])
		clients[p].reconcile_enabled = bool(cfg["reconcile"])
		clients[p].always_resim = bool(cfg["always_resim"])
		clients[p].hist_stride = snapshot_interval()
	var lead := compute_lead(cfg)
	for c in clients:
		c.lead = lead


func set_bot(enabled: bool) -> void:
	cfg["bot"] = enabled
	var s: int = int(cfg["bot_seed"])
	if enabled:
		providers[1] = func(t: int) -> Dictionary: return MpGame.bot_input(s, t)
	else:
		providers[1] = func(_t: int) -> Dictionary: return MpGame.idle_input()


static func interval_for_rate(hz: Variant) -> int:
	return maxi(1, roundi(60.0 / float(hz)))


func snapshot_interval() -> int:
	return interval_for_rate(cfg["snapshot_rate"])


func input_interval() -> int:
	return interval_for_rate(cfg["input_rate"])


func server_tick() -> int:
	return server.world.tick


## Advances the whole system by one frame / tick.
func step_frame() -> void:
	var t_frame := Time.get_ticks_usec()
	var now_ms := float(frame) * DT_MS
	var up_bytes := 0
	# 1. clients: predict and send
	for c in clients:
		var target := frame + 1 + c.lead
		while c.tick < target:
			var prov: Callable = providers[c.player]
			c.sample_and_predict(prov.call(c.tick))
		if frame % input_interval() == 0:
			var pkt := c.make_packet()
			if not pkt.is_empty():
				var b := MpClient.packet_bytes(pkt)
				up[c.player].send(pkt, now_ms, b)
				up_bytes += b
	# 2. server: receive, simulate, snapshot
	for p in MpGame.N_PLAYERS:
		for pkt: Dictionary in up[p].receive(now_ms):
			server.receive(pkt)
	server.step()
	var down_bytes := 0
	if server.world.tick % snapshot_interval() == 0:
		var snap := server.make_snapshot()
		snapshots_sent += 1
		snapshot_bytes.push(snap.bytes)
		snapshot_save_usec.push(snap.save_usec)
		for p in MpGame.N_PLAYERS:
			down[p].send(snap, now_ms, snap.bytes)
			down_bytes += snap.bytes
	# 3. clients: receive and reconcile (only the newest delivered snapshot is acted on)
	for c in clients:
		var best: MpSnapshot = null
		for s: MpSnapshot in down[c.player].receive(now_ms):
			if best == null or s.tick > best.tick:
				if best != null:
					c.snapshots_received += 1
					c.snapshots_stale += 1
				best = s
			else:
				c.snapshots_received += 1
				c.snapshots_stale += 1
		if best != null:
			c.on_snapshot(best)
	_measure_divergence()
	frame += 1
	_push_window(bytes_window, down_bytes)
	_push_window(up_bytes_window, up_bytes)
	frame_usec.push(Time.get_ticks_usec() - t_frame)


## Advances only the server by one tick (receive + simulate), leaving the clients
## where they are. The tests use it to bring the server to the clients' predicted
## tick so the two worlds can be compared at the same tick.
func advance_server_only() -> void:
	var now_ms := float(frame) * DT_MS
	for p in MpGame.N_PLAYERS:
		for pkt: Dictionary in up[p].receive(now_ms):
			server.receive(pkt)
	server.step()
	frame += 1


static func _push_window(a: Array[int], v: int) -> void:
	a.append(v)
	if a.size() > 60:
		a.pop_front()


func downlink_bytes_per_sec() -> float:
	var s := 0
	for b in bytes_window:
		s += b
	return float(s) * 60.0 / maxf(1.0, bytes_window.size())


func uplink_bytes_per_sec() -> float:
	var s := 0
	for b in up_bytes_window:
		s += b
	return float(s) * 60.0 / maxf(1.0, up_bytes_window.size())


## Compares client 0's prediction history with the true server history at the
## newest tick both have (the server's current tick). This uses information the
## client does not have; it is a diagnostic oracle that only works in-process.
func _measure_divergence() -> void:
	var c := clients[0]
	var t := server.world.tick
	if t % snapshot_interval() != 0:
		return
	var sh: Variant = server.hist.get(t)
	var ch: Variant = c.hist.get(t)
	if sh == null or ch == null:
		return
	divergence = StateCompare.compare_captures(sh, ch["cap"], 1e-4)
	divergence_err = MpGame.max_pos_error(sh, ch["cap"], MpGame.dynamic_ordinals())
	divergence_tick = t


## Largest displacement (m) of any pushable crate from its recipe position, on the server.
func crate_displacement() -> float:
	var ref := MpGame.make_world("ref_initial")
	var m := 0.0
	for j in MpGame.PUSHABLES:
		var i := MpGame.IDX_CRATE0 + j
		m = maxf(m, (server.world.get_pos(i) - ref.get_pos(i)).length())
	ref.free_world()
	return m


func total_reconciliations() -> int:
	var n := 0
	for c in clients:
		n += c.reconciliations
	return n


func dispose() -> void:
	if freed:
		return
	freed = true
	server.dispose()
	for c in clients:
		c.dispose()
