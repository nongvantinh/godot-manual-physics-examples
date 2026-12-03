## Multiplayer prediction demo: scene, UI and input handling.
## All simulation lives in MpGame / MpServer / MpClient / MpSession (no scene
## tree needed), which the automated tests drive directly.
##
## What you see (client 1's view of the arena):
##   solid      the corrected, rendered state (prediction + decaying render-only offset)
##   amber      the latest authoritative snapshot as RECEIVED by this client (stale by design)
##   cyan       the raw predicted state, shown only where it differs from the rendered one
##   violet     optional: the true server world right now (not available to a real client)
##   red marks  where the last reconciliation moved a body
## Command line (see README): --server / --client run the same core over UDP.
extends Node3D

const HELP := "[b]What this shows[/b]\nOne authoritative server and two clients run in this process. Each has its own physics space built by the SAME recipe, advanced only by manual stepping. You control the green player (WASD, Space = jump, F = fire); the purple player is a scripted bot client with seeded inputs.\n\n[b]Pipeline[/b]\n1. Your input is applied immediately to your prediction world and sent (with the last N unacked inputs) over a lossy link.\n2. The server applies each input at its tick, steps the authoritative world and sends snapshots {tick, physics blob, game state}.\n3. On a snapshot the client restores the blob into its prediction world, re-executes the unacknowledged inputs through the one gameplay function, and arrives at the predicted present again. The server world is never touched.\n4. The jump between old and new predicted pose is a render-only offset that decays; physics is not smoothed.\n\n[b]Colours[/b]  [color=#ffa83d]amber[/color] authoritative as received   [color=#40d9f2]cyan[/color] raw prediction   [color=#5cdb7a]solid[/color] corrected render   [color=#ff5c5c]red[/color] correction.\n\n[b]Honesty[/b]  The snapshot is the engine's opaque physics blob (not a compact network format) and the transport is in-process. Latency values are one way."

const DT := 1.0 / 60.0

var session: MpSession
var cfg: Dictionary = MpSession.default_config()
var shell: DemoShell
var cam: OrbitCamera
var graph := LineGraph.new()
var trail := Trail.new()
var v_solid: WorldView
var v_pred: WorldView
var v_auth: WorldView
var v_server: WorldView
var lbl_you: Label3D
var lbl_bot: Label3D
var lbl_auth: Label3D
var sliders: Dictionary = {}
var preset_option: OptionButton

var preset_name := "Typical"
var show_auth := true
var show_pred := true
var show_server := false
var smoothing_ms := 120.0
var scenario_active := false
var kb := {"move": Vector2.ZERO, "jump": false, "fire": false}
var events_seen: Dictionary = {}
var last_applied := 0
var last_recon := 0
var ui_sync := false
var cli_mode := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a == "--server" or a == "--client":
			cli_mode = true
	if cli_mode:
		add_child(MpUdpNode.new())
		return
	cfg = MpSession.preset_config(preset_name, {"seed": 1})
	SceneKit.add_environment(self, Vector3(-58, -25, 0))
	SceneKit.add_grid(self, 14)
	cam = SceneKit.add_orbit_camera(self, Vector3(-0.5, 0, 1.0), 26.0, 0.0, -56.0)
	_build_goal_marker()
	trail.name = "CorrectionMarks"
	add_child(trail)
	shell = DemoShell.create(self, "Multiplayer Prediction & Reconciliation",
		"Authoritative server, client prediction, redundant inputs, snapshot reconciliation, all on manually stepped physics spaces.", HELP)
	shell.reset_requested.connect(_reset)
	_build_ui()
	_reset()


func _build_ui() -> void:
	shell.add_section("Network preset (one way)")
	preset_option = shell.add_option("Preset", MpSession.PRESET_NAMES, MpSession.PRESET_NAMES.find(preset_name), func(i: int) -> void:
		_apply_preset(MpSession.PRESET_NAMES[i]))
	_slider("latency", "Latency (ms)", 0, 400, 5, "%d ms")
	_slider("jitter", "Jitter ± (ms)", 0, 120, 5, "%d ms")
	_slider("loss", "Packet loss", 0, 0.3, 0.01, "%.2f")
	_slider("reorder", "Reordering", 0, 0.3, 0.01, "%.2f")
	shell.add_section("Netcode")
	_slider("snapshot_rate", "Snapshot rate (Hz)", 10, 60, 10, "%d Hz")
	_slider("input_rate", "Input send rate (Hz)", 20, 60, 10, "%d Hz")
	_slider("redundancy", "Inputs per packet (redundancy)", 1, 12, 1, "%d")
	_slider("extra_lead", "Extra client lead (ticks)", -12, 10, 1, "%d")
	shell.add_toggle("Reconciliation enabled", true, func(on: bool) -> void:
		cfg["reconcile"] = on
		session.apply_config())
	shell.add_toggle("Re-simulate on every snapshot (stress)", false, func(on: bool) -> void:
		cfg["always_resim"] = on
		session.apply_config())
	shell.add_toggle("Bot client active", true, func(on: bool) -> void: session.set_bot(on))
	shell.add_toggle("Bot client predicts too (CPU)", true, func(on: bool) -> void:
		cfg["bot_predicts"] = on
		_reset())
	shell.add_section("Rendering")
	shell.add_slider("Smoothing time (ms, render only)", 0, 400, 10, smoothing_ms, func(v: float) -> void: smoothing_ms = v, "%d")
	shell.add_toggle("Show authoritative ghost (amber)", true, func(on: bool) -> void: show_auth = on)
	shell.add_toggle("Show raw prediction (cyan)", true, func(on: bool) -> void: show_pred = on)
	shell.add_toggle("Show true server now (violet)", false, func(on: bool) -> void:
		show_server = on
		if v_server:
			v_server.visible = on)
	shell.add_section("Actions")
	shell.add_button("Run showcase scenario (Bad)", run_showcase_scenario, "Player 1 pushes a crate into another crate under the Bad preset")
	shell.add_button("Server shoves a crate (unpredictable)", func() -> void:
		session.server.shove_crate(session.shove_count * 3 + 2, Vector3(4.0, 3.0, 2.5 * (1 if session.shove_count % 2 == 0 else -1)))
		session.shove_count += 1
		shell.log_event("[color=%s]server shoved crate %d: no client can know[/color]" % [Palette.hex(Palette.AUTHORITATIVE), (session.shove_count - 1) * 3 + 2]),
		"An event only the server knows about: every client mispredicts it and reconciles")
	shell.add_note("[b]Keys[/b]  WASD move · Space jump · F fire\nR reset · F1 help · Tab panels · Esc launcher\nRight-drag orbit · wheel zoom")
	graph.title = "Prediction error over time (m)"
	graph.x_label = "time (s)"
	graph.custom_minimum_size = Vector2(330, 190)
	graph.max_points = 900
	shell.add_right(graph)


func _slider(key: String, label: String, lo: float, hi: float, step: float, fmt: String) -> void:
	var cur: float = float(cfg[key])
	sliders[key] = shell.add_slider(label, lo, hi, step, cur, func(v: float) -> void:
		if ui_sync:
			return
		cfg[key] = int(v) if key in ["snapshot_rate", "input_rate", "redundancy", "extra_lead"] else v
		if session:
			session.apply_config(), fmt)


func _apply_preset(name: String) -> void:
	preset_name = name
	var p: Dictionary = MpSession.PRESETS[name]
	ui_sync = true
	for k in p:
		cfg[k] = p[k]
		(sliders[k] as HSlider).value = p[k]
	ui_sync = false
	if session:
		session.apply_config()
	shell.log_event("preset [b]%s[/b]: %d ms ± %d, loss %d%%, reorder %d%%, client lead %d ticks" % [
		name, p["latency"], p["jitter"], p["loss"] * 100, p["reorder"] * 100, MpSession.compute_lead(cfg)])


func _build_goal_marker() -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	var size := MpGame.GOAL_MAX - MpGame.GOAL_MIN
	bm.size = Vector3(size.x, 0.02, size.y)
	mi.mesh = bm
	mi.position = Vector3((MpGame.GOAL_MIN.x + MpGame.GOAL_MAX.x) * 0.5, 0.012, (MpGame.GOAL_MIN.y + MpGame.GOAL_MAX.y) * 0.5)
	var c := Palette.CORRECTED
	c.a = 0.28
	mi.material_override = SceneKit.material(c, true)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	SceneKit.label3d(self, "GOAL", mi.position + Vector3(0, 0.1, 0), Palette.CORRECTED, 36)


# ----------------------------------------------------------------- session ---

func _reset() -> void:
	_free_views()
	if session:
		session.dispose()
	session = MpSession.new(cfg)
	session.providers[0] = func(t: int) -> Dictionary: return _local_input(t)
	events_seen.clear()
	last_applied = 0
	last_recon = 0
	graph.clear_series()
	var c := session.clients[0]
	v_solid = WorldView.create(c.world, self)
	v_pred = WorldView.create(c.world, self, {"ghost": true, "hide_static": true, "color": Palette.PREDICTED, "alpha": 0.42})
	v_auth = WorldView.create(c.confirm, self, {"ghost": true, "hide_static": true, "color": Palette.AUTHORITATIVE, "alpha": 0.38})
	v_server = WorldView.create(session.server.world, self, {"ghost": true, "hide_static": true, "color": Palette.KINEMATIC, "alpha": 0.30})
	v_server.visible = show_server
	lbl_you = SceneKit.label3d(self, "YOU (predicted)", Vector3.ZERO, Palette.CORRECTED, 44)
	lbl_bot = SceneKit.label3d(self, "bot client", Vector3.ZERO, Palette.series(3), 44)
	lbl_auth = SceneKit.label3d(self, "server (as received)", Vector3.ZERO, Palette.AUTHORITATIVE, 40)
	_update_views()


func _free_views() -> void:
	for v in [v_solid, v_pred, v_auth, v_server, lbl_you, lbl_bot, lbl_auth]:
		if is_instance_valid(v):
			v.queue_free()
	v_solid = null
	v_pred = null
	v_auth = null
	v_server = null


func _local_input(tick: int) -> Dictionary:
	var move := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W): move.y -= 1
	if Input.is_physical_key_pressed(KEY_S): move.y += 1
	if Input.is_physical_key_pressed(KEY_A): move.x -= 1
	if Input.is_physical_key_pressed(KEY_D): move.x += 1
	var jump := Input.is_physical_key_pressed(KEY_SPACE)
	var fire := Input.is_physical_key_pressed(KEY_F)
	if scenario_active and move == Vector2.ZERO and not jump and not fire:
		return MpGame.scenario_input(tick)
	if move != Vector2.ZERO or jump or fire:
		scenario_active = false
	return {"move": move, "jump": jump, "fire": fire}


## Deterministic scripted scenario: network preset "Bad"; player 1 walks right
## and pushes crate A into crate B and on towards the goal, fires and jumps.
## The first ~110 ticks run immediately so a screenshot catches the action.
func run_showcase_scenario() -> void:
	scenario_active = true
	cfg["seed"] = 1
	_apply_preset("Bad")
	preset_option.select(MpSession.PRESET_NAMES.find("Bad"))
	_reset()
	for i in 118:
		_frame()
	shell.log_event("scenario: player 1 pushes crate A into crate B under the Bad preset")


func _physics_process(_delta: float) -> void:
	if session == null:
		return
	_frame()


func _frame() -> void:
	session.step_frame()
	for c in session.clients:
		c.decay_offsets(DT, smoothing_ms / 1000.0)
	_update_views()
	_update_ui()


# ------------------------------------------------------------------- views ---

func _update_views() -> void:
	var c := session.clients[0]
	v_solid.sync()
	var smooth := smoothing_ms > 0.0
	if smooth:
		for i in c.offsets:
			var n := v_solid.node_for(i)
			if n:
				n.position += c.offsets[i] as Vector3
	v_pred.sync()
	v_auth.sync()
	v_server.sync()
	v_pred.visible = show_pred
	v_auth.visible = show_auth
	for i in MpGame.dynamic_ordinals():
		var active := true
		var auth_active := true
		var k: int = int(i) - MpGame.IDX_PROJ0
		if k >= 0:
			active = c.gs.proj_active[k] == 1
			auth_active = c.confirm_gs.proj_active[k] == 1
		v_solid.set_body_visible(i, active)
		var off: Vector3 = c.offsets.get(i, Vector3.ZERO) if smooth else Vector3.ZERO
		var shown_pos := c.world.get_pos(i) + off
		# the cyan ghost only where raw prediction differs from the rendered pose
		v_pred.set_body_visible(i, active and c.offsets.has(i) and (off.length() > 0.03 or not smooth))
		# the amber ghost only where the (stale) authoritative state differs from what is rendered
		v_auth.set_body_visible(i, auth_active and (c.confirm.get_pos(i) - shown_pos).length() > 0.04)
		v_server.set_body_visible(i, session.server.gs.proj_active[k] == 1 if k >= 0 else true)
	var p0: Vector3 = c.world.get_pos(MpGame.IDX_P0) + (c.offsets.get(MpGame.IDX_P0, Vector3.ZERO) if smooth else Vector3.ZERO)
	var p1 := c.world.get_pos(MpGame.IDX_P0 + 1)
	lbl_you.position = p0 + Vector3(0, 1.75, 0)
	lbl_bot.position = p1 + Vector3(0, 1.75, 0)
	var pa := c.confirm.get_pos(MpGame.IDX_P0)
	lbl_auth.visible = show_auth and (pa - p0).length() > 0.5
	lbl_auth.position = pa + Vector3(0, 1.75, 0)
	trail.clear()
	for e in c.correction_events:
		var a: float = 1.0 - float(e["age"]) / 0.9
		var col := Palette.DIVERGENCE
		col.a = a
		trail.add_line(PackedVector3Array([e["from"], e["to"]]), col)
		trail.add_mark(e["from"], col, 0.18)
	trail.commit()


# ---------------------------------------------------------------------- UI ---

func _update_ui() -> void:
	var s := session
	var c := s.clients[0]
	var c2 := s.clients[1]
	var t := float(s.frame) * DT
	# graph: detected error at each snapshot, per-frame offset and oracle divergence
	if c.snapshots_applied != last_applied:
		last_applied = c.snapshots_applied
		graph.push("players (detected)", Vector2(t, c.err_players), Palette.PREDICTED)
		graph.push("crates (detected)", Vector2(t, c.err_crates), Palette.AUTHORITATIVE)
	graph.push("render offset", Vector2(t, c.offset_magnitude()), Palette.CORRECTED)
	if s.divergence_tick >= 0:
		graph.push("true divergence", Vector2(t, s.divergence_err), Palette.DIVERGENCE)
	if c.reconciliations != last_recon:
		last_recon = c.reconciliations
		shell.log_event("[color=#ff5c5c]rollback[/color] to tick %d: off by %.2f m, re-sim %d ticks (%s)" % [
			c.last_snap_tick, maxf(c.err_players, c.err_crates), c.resim_last, RollingStat.fmt_usec(c.resim_usec.last)])
	_goal_events(c)
	if s.frame % 3 != 0:
		return
	var lead_ms := c.lead * 1000.0 / 60.0
	shell.metric_section("Ticks")
	shell.metric("Server tick", s.server_tick())
	shell.metric("Predicted tick", "%d (+%d = %d ms)" % [c.tick, c.tick - s.server_tick(), lead_ms])
	shell.metric("Last snapshot", "tick %d (%d old)" % [c.last_snap_tick, c.tick - c.last_snap_tick])
	shell.metric("Unacked inputs", c.pending.size())
	shell.metric_section("Reconciliation")
	shell.metric("Reconciliations", "%d you / %d bot" % [c.reconciliations, c2.reconciliations], Palette.DIVERGENCE if c.reconciliations > 0 else Palette.TEXT)
	shell.metric("Snaps applied/exact", "%d / %d" % [c.snapshots_applied, c.matched])
	shell.metric("Snaps stale", c.snapshots_stale)
	shell.metric("Re-sim ticks last/total", "%d / %d" % [c.resim_last, c.resim_total])
	shell.metric("Re-sim cost", _stat(c.resim_usec))
	shell.metric("Restore (predict)", _stat(c.predict_restore_usec))
	shell.metric("Restore (confirmed)", _stat(c.restore_usec))
	shell.metric_section("Prediction error (m)")
	shell.metric("Players last/max", "%.4f / %.4f" % [c.err_players, c.err_players_max], Palette.PREDICTED)
	shell.metric("Crates last/max", "%.4f / %.4f" % [c.err_crates, c.err_crates_max], Palette.AUTHORITATIVE)
	shell.metric("Correction jump", "%.4f m" % c.correction_last)
	shell.metric("Render offset", "%.4f m" % c.offset_magnitude(), Palette.CORRECTED)
	if not s.divergence.is_empty():
		shell.metric("vs server (oracle)", "tick %d: %s" % [s.divergence_tick, StateCompare.summary(s.divergence)],
			Palette.CORRECTED if s.divergence["result"] == StateCompare.Result.EXACT else Palette.DIVERGENCE)
	shell.metric_section("Snapshots")
	shell.metric("Size last/avg", "%s / %s" % [RollingStat.fmt_bytes(s.snapshot_bytes.last), RollingStat.fmt_bytes(s.snapshot_bytes.mean())])
	shell.metric("Save (server)", _stat(s.snapshot_save_usec))
	shell.metric("Save + restore", RollingStat.fmt_usec(s.snapshot_save_usec.last + c.restore_usec.last))
	shell.metric("Downlink (2 clients)", "%s/s" % RollingStat.fmt_bytes(s.downlink_bytes_per_sec()))
	shell.metric("Uplink (2 clients)", "%s/s" % RollingStat.fmt_bytes(s.uplink_bytes_per_sec()))
	shell.metric_section("Network (your links)")
	var u := s.up[0].stats()
	var d := s.down[0].stats()
	shell.metric("Up sent/drop/reord", "%d / %d / %d" % [u["sent"], u["dropped"], u["reordered"]])
	shell.metric("Up in flight", u["in_flight"])
	shell.metric("Down sent/drop/reord", "%d / %d / %d" % [d["sent"], d["dropped"], d["reordered"]])
	shell.metric("Down in flight", d["in_flight"])
	shell.metric("Server late/held", "%d / %d" % [s.server.late[0], s.server.held[0]], Palette.DIVERGENCE if s.server.late[0] > 0 else Palette.TEXT)
	shell.metric("Redundant copies", s.server.duplicates[0])
	shell.metric_section("Game state")
	shell.metric("Score you/bot", "%d / %d" % [s.server.gs.scores[0], s.server.gs.scores[1]])
	shell.metric("Pool in play/shots", "%d / %d" % [s.server.gs.projectiles_in_play(), s.server.gs.shots[0] + s.server.gs.shots[1]])
	shell.metric("Frame cost", _stat(s.frame_usec))
	var amber := Palette.hex(Palette.AUTHORITATIVE)
	var cyan := Palette.hex(Palette.PREDICTED)
	var green := Palette.hex(Palette.CORRECTED)
	shell.set_status("[b]%s[/b] link · you run [color=%s]%d ticks (%d ms)[/color] ahead of the server and see [color=%s]solid[/color] = corrected prediction. [color=%s]Amber ghost[/color] = latest server snapshot as received (%d ticks old); [color=%s]cyan[/color] = raw prediction where it was corrected; [color=#ff5c5c]red[/color] = correction. Push a crate with WASD, fire with F." % [
		preset_name, green, c.lead, lead_ms, green, amber, c.tick - c.last_snap_tick, cyan])


static func _stat(r: RollingStat) -> String:
	if r.count == 0:
		return "-"
	return "%s (avg %s, p95 %s)" % [RollingStat.fmt_usec(r.last), RollingStat.fmt_usec(r.mean()), RollingStat.fmt_usec(r.percentile(95))]


## Gameplay events are keyed by a stable id and shown once: predicted first,
## confirmed when the server's snapshot agrees, cancelled if rollback removed it.
func _goal_events(c: MpClient) -> void:
	for j in MpGame.PUSHABLES:
		var pred: bool = c.gs.scored[j] >= 0
		var conf: bool = c.confirm_gs.scored[j] >= 0
		var kp := "pred:%d" % j
		var kc := "conf:%d" % j
		if pred and not events_seen.has(kp):
			events_seen[kp] = true
			shell.log_event("[color=%s]predicted goal[/color] (event id goal:%d)" % [Palette.hex(Palette.PREDICTED), j])
		if conf and not events_seen.has(kc):
			events_seen[kc] = true
			shell.log_event("[color=%s]goal:%d confirmed[/color] by server at tick %d" % [Palette.hex(Palette.CORRECTED), j, c.confirm_gs.scored[j]])
		if not pred and not conf and events_seen.has(kp) and not events_seen.has(kc):
			events_seen.erase(kp)
			shell.log_event("[color=%s]goal:%d cancelled by rollback[/color]" % [Palette.hex(Palette.DIVERGENCE), j])


func _exit_tree() -> void:
	if session:
		session.dispose()
		session = null
