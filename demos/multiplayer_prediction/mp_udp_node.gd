## MpUdpNode: runs the same simulation core (MpGame / MpServer / MpClient) as
## a real dedicated server or client in its own process, over PacketPeerUDP on
## localhost. Headless friendly (no rendering). The configured network preset
## is applied on top of the loopback link by the same LossyChannel used
## in-process, so latency/jitter/loss/reordering are still reproducible.
##
##   godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --server --preset=Bad --seconds=20
##   godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --client --player=0 --scripted --preset=Bad --seconds=20
##   godot --headless --path . res://demos/multiplayer_prediction/main.tscn -- --client --player=1 --preset=Bad --seconds=20
##
## Options: --port=47500 --host=127.0.0.1 --preset=LAN|Typical|Bad|Hostile --seconds=N
##          --seed=N --scripted (client 0 plays the scenario)  --bot-seed=N
## Prints one summary line at the end (SERVER_SUMMARY / CLIENT_SUMMARY).
class_name MpUdpNode
extends Node

var is_server := false
var port := 47500
var host := "127.0.0.1"
var player := 0
var seconds := 20.0
var scripted := false
var cfg: Dictionary
var sock := PacketPeerUDP.new()
var frame := 0

# server side
var server: MpServer
var clients_addr: Dictionary = {}       ## player -> [ip, port]
var in_chan: LossyChannel               ## emulates the uplink latency at the receiver
var out_chan: Array[LossyChannel] = []  ## per player downlink emulation (sender side)
var snapshots_sent := 0
var packets_in := 0

# client side
var client: MpClient
var up_chan: LossyChannel
var offset_est := 0.0
var synced := false
var next_hello := 0
var snaps_seen := 0
var last_arrival_frame := 0


func _ready() -> void:
	var preset := "Typical"
	var seed_value := 1
	var bot_seed := 7
	for a in OS.get_cmdline_user_args():
		if a == "--server":
			is_server = true
		elif a.begins_with("--port="): port = int(a.substr(7))
		elif a.begins_with("--host="): host = a.substr(7)
		elif a.begins_with("--player="): player = int(a.substr(9))
		elif a.begins_with("--seconds="): seconds = float(a.substr(10))
		elif a.begins_with("--preset="): preset = a.substr(9)
		elif a.begins_with("--seed="): seed_value = int(a.substr(7))
		elif a.begins_with("--bot-seed="): bot_seed = int(a.substr(11))
		elif a == "--scripted": scripted = true
	cfg = MpSession.preset_config(preset, {"seed": seed_value, "bot_seed": bot_seed})
	if is_server:
		server = MpServer.new()
		in_chan = LossyChannel.new(seed_value * 100 + 7)
		for p in MpGame.N_PLAYERS:
			var ch := LossyChannel.new(seed_value * 100 + 60 + p)
			ch.configure(cfg["latency"], cfg["jitter"], cfg["loss"], cfg["reorder"])
			out_chan.append(ch)
		in_chan.configure(0.0, 0.0, 0.0, 0.0)    # the client already emulates the uplink
		var err := sock.bind(port, "127.0.0.1")
		print("SERVER listening on 127.0.0.1:%d preset=%s err=%d" % [port, preset, err])
	else:
		up_chan = LossyChannel.new(seed_value * 100 + player)
		up_chan.configure(cfg["latency"], cfg["jitter"], cfg["loss"], cfg["reorder"])
		sock.set_dest_address(host, port)
		print("CLIENT %d -> %s:%d preset=%s" % [player, host, port, preset])


func _physics_process(_dt: float) -> void:
	var now_ms := float(frame) * MpSession.DT_MS
	if is_server:
		_server_frame(now_ms)
	else:
		_client_frame(now_ms)
	frame += 1
	if float(frame) / 60.0 >= seconds:
		_finish()


# ------------------------------------------------------------------ server ---

func _server_frame(now_ms: float) -> void:
	while sock.get_available_packet_count() > 0:
		var bytes := sock.get_packet()
		var ip := sock.get_packet_ip()
		var prt := sock.get_packet_port()
		var msg: Variant = bytes_to_var(bytes)
		if not (msg is Dictionary):
			continue
		var p := int(msg.get("p", -1))
		if p < 0 or p >= MpGame.N_PLAYERS:
			continue
		clients_addr[p] = [ip, prt]
		if msg.get("type", "") == "inputs":
			packets_in += 1
			in_chan.send(msg, now_ms)
	for pkt: Dictionary in in_chan.receive(now_ms):
		server.receive(pkt)
	server.step()
	if server.world.tick % MpSession.interval_for_rate(cfg["snapshot_rate"]) == 0:
		var snap := server.make_snapshot()
		var payload := var_to_bytes({"type": "snap", "tick": snap.tick, "blob": snap.blob, "gs": snap.gs.to_dict()})
		for p in clients_addr:
			out_chan[p].send(payload, now_ms, payload.size())
		snapshots_sent += 1
	for p in clients_addr:
		for payload: PackedByteArray in out_chan[p].receive(now_ms):
			sock.set_dest_address(clients_addr[p][0], clients_addr[p][1])
			sock.put_packet(payload)


# ------------------------------------------------------------------ client ---

func _client_frame(now_ms: float) -> void:
	# receive snapshots
	var newest: MpSnapshot = null
	while sock.get_available_packet_count() > 0:
		var msg: Variant = bytes_to_var(sock.get_packet())
		if msg is Dictionary and msg.get("type", "") == "snap":
			var s := MpSnapshot.new()
			s.tick = msg["tick"]
			s.blob = msg["blob"]
			s.gs = MpGameState.from_dict(msg["gs"])
			snaps_seen += 1
			if newest == null or s.tick > newest.tick:
				newest = s
	var lead := MpSession.compute_lead(cfg)
	var owd_ticks := float(cfg["latency"]) / MpSession.DT_MS
	if newest != null:
		# clock estimate: the snapshot was sent about one one-way delay ago
		var sample := float(newest.tick) + owd_ticks - float(frame)
		offset_est = sample if not synced else lerpf(offset_est, sample, 0.1)
		if client == null:
			client = MpClient.new(player)
			client.simulate_enabled = true
			client.redundancy = cfg["redundancy"]
			client.hist_stride = MpSession.interval_for_rate(cfg["snapshot_rate"])
			var target := int(floor(offset_est + frame)) + 1 + lead
			client.bootstrap(newest, target, lead)
			synced = true
			print("CLIENT %d synced at server tick ~%d, predicting to tick %d (lead %d)" % [player, newest.tick, target, lead])
		else:
			client.on_snapshot(newest)
	if client == null:
		if frame >= next_hello:
			sock.put_packet(var_to_bytes({"type": "hello", "p": player}))
			next_hello = frame + 12
		return
	var target_tick := int(floor(offset_est + float(frame))) + 1 + lead
	while client.tick < target_tick:
		client.sample_and_predict(_input_for(client.tick))
	if frame % MpSession.interval_for_rate(cfg["input_rate"]) == 0:
		var pkt := client.make_packet()
		if not pkt.is_empty():
			var m := {"type": "inputs", "p": player, "inputs": pkt["inputs"]}
			up_chan.send(m, now_ms, MpClient.packet_bytes(pkt))
	for m: Dictionary in up_chan.receive(now_ms):
		sock.put_packet(var_to_bytes(m))
	client.decay_offsets(1.0 / 60.0, 0.12)


func _input_for(tick: int) -> Dictionary:
	if player == 1:
		return MpGame.bot_input(int(cfg["bot_seed"]), tick)
	if scripted:
		return MpGame.scenario_input(tick)
	return MpGame.idle_input()


func _finish() -> void:
	if is_server:
		var blob_hash := StateCompare.hash_bytes(server.world.save_state())
		print("SERVER_SUMMARY tick=%d snapshots_sent=%d packets_in=%d late=%s held=%s dup=%s received_unique=%s blob_hash=%s snapshot_bytes=%d" % [
			server.world.tick, snapshots_sent, packets_in, str(server.late), str(server.held), str(server.duplicates),
			str(server.received_unique), blob_hash, server.make_snapshot().bytes])
		server.dispose()
	else:
		if client != null:
			print("CLIENT_SUMMARY player=%d tick=%d snapshots_applied=%d matched=%d reconciliations=%d resim_total=%d err_players_max=%.4f err_crates_max=%.4f stale=%d pending=%d" % [
				player, client.tick, client.snapshots_applied, client.matched, client.reconciliations, client.resim_total,
				client.err_players_max, client.err_crates_max, client.snapshots_stale, client.pending.size()])
			client.dispose()
		else:
			print("CLIENT_SUMMARY player=%d never synced (no snapshot received)" % player)
	sock.close()
	get_tree().quit()
