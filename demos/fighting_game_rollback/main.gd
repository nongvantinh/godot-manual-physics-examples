## Rollback fighting game: scene, input and UI handling.
## All rules live in FightSim / RollbackSession / FightMatch (no scene tree needed);
## this script samples keys once per tick, steps the match from _physics_process
## (the engine never steps the fight worlds) and draws what the match reports.
extends Node3D

const HELP := """[b]What you are looking at[/b]
A real 1v1 fighting game. Both fighters, the stage and a crate are rigid bodies in a 3D Jolt space locked to a side-view plane (linear Z and all angular axes locked, orthographic camera). Hits are [i]intersect_shape[/i] queries of the hitbox against the opponent's hurtbox in the same space.

[b]Rollback[/b]
P1 (you) is local. P2 is [i]remote[/i]: its inputs reach you only after the network delay. Until then your machine [color=#40d9f2]predicts[/color] P2 = its last confirmed input. When a late input differs, the game restores the snapshot of that tick (physics blob AND game state) and re-simulates up to now.

[b]Colours[/b]
[color=#ff5c5c]red box[/color] hitbox · [color=#5cdb7a]green[/color] / [color=#54b8fa]blue[/color] outline P1 / P2 hurtbox · [color=#ffa83d]amber ghost[/color] the oracle (true state, no delay) · [color=#40d9f2]cyan ghost[/color] where a fighter was before a rollback · [color=#40d9f2]cyan number[/color] speculative hit, [color=#5cdb7a]green[/color] confirmed, [color=#ff5c5c]red[/color] rolled back.

[b]Keys[/b]
P1: A/D move · W jump · J light · K heavy · S block (hold)
P2 (second keyboard player): arrows move/jump, Down block, comma light, period heavy
Esc launcher · F1 help · R reset · Tab hide panels

[b]Try[/b]
Set the delay to 10+ frames with the bot as P2 and fight. Press [i]Scenario A / B[/i] to watch one late input turn a hit into a miss and a miss into a hit."""

const WINDOW := FightHud.WINDOW
const GHOST_FRAMES := 110
const BANNER_FRAMES := 200
const CASE_TICKS := 170          ## showcase: ticks per scripted case (the first ~70 are the action)

# ---------------------------------------------------------------- config ---
var delay_frames := 6
var jitter_ms := 8.0
var p2_mode := 1                 ## 0 second keyboard player, 1 scripted bot
var bot_seed := 3
var p1_autoplay := false
var slow_div := 1
var show_hitboxes := true
var show_oracle := true
var show_strip := true
var link_seed := 1

# ----------------------------------------------------------------- state ---
var match_: FightMatch
var view: WorldView
var oracle_view: WorldView
var shell: DemoShell
var hud: FightHud
var cam: Camera3D
var outlines := Trail.new()
var divergence := Trail.new()
var arms: Array[MeshInstance3D] = []
var visors: Array[MeshInstance3D] = []
var fills: Array[MeshInstance3D] = []
var labels: Array[Label3D] = []
var base_colors: Array[Color] = []
var flash := [0, 0]
var _flash_applied := [-1, -1]
var lag_hp := [100.0, 100.0]
var fx: Dictionary = {}                 ## event id -> {label, spark, age, status, dying}
var ghosts: Array[Dictionary] = []      ## pre-rollback ghosts {nodes, age}
var div_lines: Array[Dictionary] = []   ## {a, b, age}
var shake := 0.0
var rng := RandomNumberGenerator.new()
var audio: AudioStreamPlayer
var audio_pb: AudioStreamGeneratorPlayback
var event_text: RichTextLabel
var rollback_banner := ""
var banner_age := 9999
var seen_serial := 0
var over_ticks := 0
var slow_counter := 0
var freeze_frames := 0                  ## presentation pause in scripted cases (no simulation runs)
var freeze_note := ""
var delay_slider: HSlider
var jitter_slider: HSlider

# scenario
var scenario_active := false
var scenario_idx := 0
var scenario_tick := 0
var scenario: Dictionary = {}

# cumulative statistics (a scripted case restarts the match; these carry on)
var tot := {"rollbacks": 0, "max_depth": 0, "resim_ticks": 0, "spawn": 0, "confirm": 0, "rolled": 0, "revive": 0, "confirmed_removed": 0, "dup_spawn": 0}
var ui_resim := RollingStat.new(240)
var spawn_count: Dictionary = {}        ## id -> number of effect spawns across the whole run (must stay 1)


func _ready() -> void:
	rng.seed = 1234
	SceneKit.add_environment(self, Vector3(-38, -22, 0))
	_build_stage()
	_build_camera()
	outlines.name = "Outlines"
	add_child(outlines)
	divergence.name = "Divergence"
	add_child(divergence)
	_build_audio()
	shell = DemoShell.create(self, "Fighting Game Rollback",
		"GGPO-style rollback on exact space snapshots: late remote input -> restore tick -> re-simulate -> hits are confirmed or rolled back.", HELP)
	shell.reset_requested.connect(_reset)
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	hud = FightHud.new()
	layer.add_child(hud)
	_build_panels()
	_new_match({}, delay_frames, jitter_ms, false)


func _exit_tree() -> void:
	if match_:
		match_.free_worlds()
		match_ = null


# ------------------------------------------------------------------ stage ---

func _build_stage() -> void:
	var back := Node3D.new()
	back.position = Vector3(0, 4.0, -1.7)
	back.rotation_degrees.x = 90
	add_child(back)
	SceneKit.add_grid(back, 16, 0.0, 1.0)
	var wall := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(40, 22)
	wall.mesh = q
	wall.position = Vector3(0, 4.0, -1.8)
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.085, 0.1, 0.14)
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	wall.material_override = m
	wall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(wall)


func _build_camera() -> void:
	cam = Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.size = 10.0
	cam.near = 0.1
	cam.far = 80.0
	add_child(cam)
	cam.make_current()
	_place_camera(Vector2.ZERO)


func _place_camera(offset: Vector2) -> void:
	var target := Vector3(0.28, 2.0, 0.0)
	var pitch := deg_to_rad(9.0)
	cam.position = target + Vector3(offset.x, offset.y, 0) + Vector3(0, 30.0 * sin(pitch), 30.0 * cos(pitch))
	cam.look_at(target + Vector3(offset.x, offset.y, 0), Vector3.UP)


func _build_audio() -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = 22050.0
	gen.buffer_length = 0.4
	audio = AudioStreamPlayer.new()
	audio.stream = gen
	audio.volume_db = -14.0
	add_child(audio)
	audio.play()
	audio_pb = audio.get_stream_playback() as AudioStreamGeneratorPlayback


## Short decaying tone. An audio blip cannot be un-played, so it is only
## fired from the ledger's one-time "spawn" and is not repeated on revive.
func _blip(freq: float, dur: float, gain: float = 0.5) -> void:
	if audio_pb == null:
		return
	var rate := 22050.0
	var n := mini(int(rate * dur), audio_pb.get_frames_available())
	if n <= 0:
		return
	var buf := PackedVector2Array()
	buf.resize(n)
	for i in n:
		var t := float(i) / rate
		var env := exp(-t * 14.0)
		var s := sin(TAU * freq * t) * env * gain + sin(TAU * freq * 1.51 * t) * env * gain * 0.3
		buf[i] = Vector2(s, s)
	audio_pb.push_buffer(buf)


# ------------------------------------------------------------------ panels ---

func _build_panels() -> void:
	shell.add_section("Remote player (P2)")
	shell.add_option("P2 is", ["Scripted bot (seeded)", "Second keyboard player"], 0, func(i): p2_mode = 1 - i)
	delay_slider = shell.add_slider("Input delay (frames)", 0, 15, 1, delay_frames, func(v):
		delay_frames = int(v)
		_apply_link(), "%d")
	jitter_slider = shell.add_slider("Jitter (ms, +/-)", 0, 50, 1, jitter_ms, func(v):
		jitter_ms = v
		_apply_link(), "%d")
	shell.add_slider("Bot seed", 1, 99, 1, bot_seed, func(v): bot_seed = int(v), "%d")
	shell.add_section("Local player (P1)")
	shell.add_toggle("Auto-play P1 (bot)", false, func(v): p1_autoplay = v)
	shell.add_section("View")
	shell.add_toggle("Hitboxes / hurtboxes", true, func(v): show_hitboxes = v)
	shell.add_toggle("Oracle ghost (true state)", true, func(v):
		show_oracle = v
		if oracle_view:
			oracle_view.visible = v)
	shell.add_toggle("Rollback timeline", true, func(v):
		show_strip = v
		hud.strip_visible = v)
	shell.add_option("Time scale", ["1x", "1/2x", "1/4x"], 0, func(i): slow_div = [1, 2, 4][i])
	shell.add_section("Scripted late-input cases")
	shell.add_button("Scenario A: hit -> miss", func(): _start_scenario(0, false), "P2 really stepped back; the speculative hit is rolled back.")
	shell.add_button("Scenario B: miss -> hit", func(): _start_scenario(1, false), "P2 really stepped in; the hit appears only after correction.")
	shell.add_button("Showcase loop (A, B, A ...)", func(): _start_scenario(0, true))
	shell.add_button("Back to free play", _reset)
	shell.log_label.add_theme_font_size_override("normal_font_size", 11)
	shell.log_label.add_theme_constant_override("line_separation", -3)

	shell.metric_section("Rollback")
	shell.metric_section("Network")
	shell.metric_section("Events")
	shell.metric_section("Oracle")
	event_text = shell.add_note("", true)
	event_text.bbcode_enabled = true
	shell.add_section("Event log (newest first)", true)
	shell.right_box.move_child(event_text, shell.right_box.get_child_count() - 1)


func _apply_link() -> void:
	if match_:
		match_.link.configure(delay_frames, jitter_ms)


# ------------------------------------------------------------------- match ---

func _new_match(opts: Dictionary, delay: int, jitter: float, keep_stats: bool) -> void:
	if match_:
		if keep_stats:
			_carry_stats()
		match_.free_worlds()
	if not keep_stats:
		_clear_stats()
		shell._log_lines.clear()
		shell.log_label.text = ""
	_clear_fx()
	if view:
		view.queue_free()
		oracle_view.queue_free()
	for n in arms + visors + labels + fills:
		n.queue_free()
	arms.clear()
	visors.clear()
	fills.clear()
	labels.clear()
	link_seed += 1
	match_ = FightMatch.new(opts, delay, jitter, link_seed)
	view = WorldView.create(match_.session.fw.world, self)
	oracle_view = WorldView.create(match_.oracle.world, self,
		{"ghost": true, "color": Palette.AUTHORITATIVE, "alpha": 0.26, "hide_static": true})
	oracle_view.visible = show_oracle
	base_colors.clear()
	for i in 2:
		base_colors.append(match_.session.fw.world.body_info[FightSim.B_P1 + i]["color"])
		var arm := MeshInstance3D.new()
		arm.mesh = BoxMesh.new()
		arm.material_override = SceneKit.material(base_colors[i].lightened(0.25))
		arm.visible = false
		add_child(arm)
		arms.append(arm)
		var visor := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(0.3, 0.15, 0.2)
		visor.mesh = bm
		visor.material_override = SceneKit.material(Color(0.95, 0.97, 1.0), false, 0.6)
		add_child(visor)
		visors.append(visor)
		var fill := MeshInstance3D.new()
		var fm := BoxMesh.new()
		fm.size = Vector3(1, 1, 0.05)
		fill.mesh = fm
		fill.material_override = SceneKit.material(Color(Palette.DIVERGENCE, 0.3), true)
		fill.visible = false
		add_child(fill)
		fills.append(fill)
		var l := SceneKit.label3d(self, "", Vector3.ZERO, Palette.TEXT, 34)
		l.pixel_size = 0.0055
		labels.append(l)
	_flash_applied = [-1, -1]
	flash = [0, 0]
	lag_hp = [100.0, 100.0]
	seen_serial = 0
	over_ticks = 0
	banner_age = 9999
	rollback_banner = ""


func _carry_stats() -> void:
	var s := match_.session
	var l := match_.ledger
	tot["rollbacks"] += s.rollback_count
	tot["max_depth"] = maxi(tot["max_depth"], s.max_depth)
	tot["resim_ticks"] += s.total_resim_ticks
	tot["spawn"] += l.spawn_total
	tot["confirm"] += l.confirm_total
	tot["rolled"] += l.rollback_total
	tot["revive"] += l.revive_total
	tot["confirmed_removed"] += l.confirmed_removed


func _clear_stats() -> void:
	for k in tot:
		tot[k] = 0
	ui_resim.reset()
	spawn_count.clear()


func _clear_fx() -> void:
	for id in fx:
		_free_fx(fx[id])
	fx.clear()
	for g in ghosts:
		for n in g["nodes"]:
			n.queue_free()
	ghosts.clear()
	div_lines.clear()


func _free_fx(r: Dictionary) -> void:
	if is_instance_valid(r["label"]):
		r["label"].queue_free()
	if r["spark"] and is_instance_valid(r["spark"]):
		r["spark"].queue_free()


func _reset() -> void:
	scenario_active = false
	freeze_frames = 0
	freeze_note = ""
	scenario = {}
	_new_match({}, delay_frames, jitter_ms, false)
	_apply_link()


func _start_scenario(idx: int, loop: bool, fresh: bool = true) -> void:
	scenario_active = true
	freeze_frames = 0
	freeze_note = ""
	scenario_idx = idx
	scenario_tick = 0
	scenario = FightScenarios.all_cases()[idx]
	scenario["loop"] = loop
	delay_frames = scenario["delay"]
	jitter_ms = 0.0
	if delay_slider:
		delay_slider.set_value_no_signal(delay_frames)
		jitter_slider.set_value_no_signal(0)
	_new_match(scenario["opts"], scenario["delay"], 0.0, not fresh)


## Puts the demo into its most explanatory state for screenshots: the scripted
## late-input cases, looping.
func run_showcase_scenario() -> void:
	_start_scenario(0, true)


func debug_info() -> Dictionary:
	var s := match_.session
	return {
		"tick": s.st.tick, "rollbacks": tot["rollbacks"] + s.rollback_count,
		"confirmed_removed": tot["confirmed_removed"] + match_.ledger.confirmed_removed,
		"spawns": tot["spawn"] + match_.ledger.spawn_total, "max_spawns_per_id": spawn_count.values().max() if not spawn_count.is_empty() else 0,
	}


# ------------------------------------------------------------------- input ---

func _keys(l: Key, r: Key, j: Key, light: Key, heavy: Key, blk: Key) -> int:
	var b := 0
	if Input.is_physical_key_pressed(l):
		b |= FightSim.IN_LEFT
	if Input.is_physical_key_pressed(r):
		b |= FightSim.IN_RIGHT
	if Input.is_physical_key_pressed(j):
		b |= FightSim.IN_JUMP
	if Input.is_physical_key_pressed(light):
		b |= FightSim.IN_LIGHT
	if Input.is_physical_key_pressed(heavy):
		b |= FightSim.IN_HEAVY
	if Input.is_physical_key_pressed(blk):
		b |= FightSim.IN_BLOCK
	return b


func _physics_process(_d: float) -> void:
	if match_ == null:
		return
	if freeze_frames > 0:
		freeze_frames -= 1
		if freeze_frames == 0:
			freeze_note = ""
		return
	slow_counter += 1
	if slow_counter % slow_div != 0:
		return
	var t := match_.session.st.tick
	var p1: int
	var p2: int
	if scenario_active:
		p1 = FightScenarios.input_at(scenario["p1"], t)
		p2 = FightScenarios.input_at(scenario["p2"], t)
	else:
		if p1_autoplay:
			p1 = FightBot.input(5, t, FightSim.IN_RIGHT)
		else:
			p1 = _keys(KEY_A, KEY_D, KEY_W, KEY_J, KEY_K, KEY_S)
		if p2_mode == 1:
			p2 = FightBot.input(bot_seed, t, FightSim.IN_LEFT)
		else:
			p2 = _keys(KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_COMMA, KEY_PERIOD, KEY_DOWN)
	var changes := match_.step(p1, p2)
	_handle_changes(changes)
	_check_rollback()
	if scenario_active:
		_scenario_freeze_points()
		scenario_tick += 1
		if scenario_tick >= CASE_TICKS:
			if scenario.get("loop", false):
				_start_scenario((scenario_idx + 1) % FightScenarios.all_cases().size(), true, false)
			else:
				scenario_tick = CASE_TICKS    # hold the final state for reading
	elif match_.session.st.over:
		over_ticks += 1
		if over_ticks > 240:
			_new_match({}, delay_frames, jitter_ms, true)
			_apply_link()


## Teaching pauses: hold the frame at the two moments worth reading. Nothing is
## simulated while paused, so this changes only what the viewer sees.
func _scenario_freeze_points() -> void:
	if scenario_idx == 0 and not scenario.get("froze", false) and match_.ledger.count(EffectLedger.Status.SPECULATIVE) > 0:
		scenario["froze"] = true
		freeze_frames = 110
		freeze_note = "PAUSED: the hit on screen is SPECULATIVE. P2's real input (step back) is still on the wire."
	elif scenario_idx == 1 and not scenario.get("froze", false) and match_.session.rollback_count > 0:
		scenario["froze"] = true
		freeze_frames = 110
		freeze_note = "PAUSED: the late input arrived, tick 22 was re-simulated and the hit now connects."


func _check_rollback() -> void:
	var s := match_.session
	if s.serial == seen_serial:
		return
	seen_serial = s.serial
	var lr := s.last_rollback
	ui_resim.push(lr["usec"])
	rollback_banner = "ROLLBACK  ·  restored tick %d  ·  re-simulated %d frames in %s  ·  P2 predicted '%s' but pressed '%s'" % [
		lr["from"], lr["depth"], RollingStat.fmt_usec(lr["usec"]), FightSim.buttons_name(lr["predicted"]), FightSim.buttons_name(lr["actual"])]
	banner_age = 0
	shell.log_event("[color=%s]rollback[/color] t%d  depth %d  predicted '%s' -> actual '%s'" % [
		Palette.hex(Palette.DIVERGENCE), lr["from"], lr["depth"], FightSim.buttons_name(lr["predicted"]), FightSim.buttons_name(lr["actual"])])
	# ghosts of where things were before the correction
	var w := s.fw.world
	var pre: Array = lr["pre"]
	var now_pos: Array[Vector3] = [w.get_pos(FightSim.B_P1), w.get_pos(FightSim.B_P2), w.get_pos(FightSim.B_CRATE)]
	var nodes: Array[MeshInstance3D] = []
	for i in 3:
		var d: float = (pre[i] as Vector3).distance_to(now_pos[i])
		if d < 0.03:
			continue
		var mi := MeshInstance3D.new()
		if i < 2:
			var cm := CapsuleMesh.new()
			cm.radius = FightSim.FIGHTER_R
			cm.height = FightSim.FIGHTER_H
			mi.mesh = cm
		else:
			var bm := BoxMesh.new()
			bm.size = Vector3.ONE * FightSim.CRATE_SIZE
			mi.mesh = bm
		var mat := SceneKit.material(Color(Palette.PREDICTED, 0.5), true)
		mi.material_override = mat
		mi.position = pre[i]
		add_child(mi)
		nodes.append(mi)
		div_lines.append({"a": pre[i], "b": now_pos[i], "age": 0})
	if not nodes.is_empty():
		ghosts.append({"nodes": nodes, "age": 0})


func _handle_changes(changes: Array[Dictionary]) -> void:
	for c in changes:
		var id: String = c["id"]
		var e: Dictionary = c["event"]
		match c["type"]:
			"spawn":
				spawn_count[id] = int(spawn_count.get(id, 0)) + 1
				_spawn_fx(id, e, c["status"])
			"confirm":
				_set_fx_status(id, EffectLedger.Status.CONFIRMED)
				shell.log_event("[color=%s]confirmed[/color] %s" % [Palette.hex(Palette.CORRECTED), id])
			"rollback":
				_set_fx_status(id, EffectLedger.Status.ROLLED_BACK)
				shell.log_event("[color=%s]rolled back[/color] %s  (effect cancelled)" % [Palette.hex(Palette.DIVERGENCE), id])
			"revive":
				_set_fx_status(id, c["status"])
				shell.log_event("[color=%s]restored[/color] %s" % [Palette.hex(Palette.PREDICTED), id])
			"amend":
				_amend_fx(id, e)
				shell.log_event("[color=%s]amended[/color] %s  -> %d damage%s" % [Palette.hex(Palette.AUTHORITATIVE), id, e["damage"], " (blocked)" if e["blocked"] else ""])


# ----------------------------------------------------------------- effects ---

func _status_color(status: int) -> Color:
	match status:
		EffectLedger.Status.SPECULATIVE:
			return Palette.PREDICTED
		EffectLedger.Status.CONFIRMED:
			return Palette.CORRECTED
	return Palette.DIVERGENCE


func _damage_text(e: Dictionary, status: int) -> String:
	var s := "-%d%s" % [e["damage"], " block" if e["blocked"] else ""]
	if status == EffectLedger.Status.SPECULATIVE:
		s += " ?"
	elif status == EffectLedger.Status.ROLLED_BACK:
		s += " rolled back"
	return s


func _spawn_fx(id: String, e: Dictionary, status: int) -> void:
	var p: Vector3 = e["pos"]
	var label := SceneKit.label3d(self, _damage_text(e, status), p + Vector3(0, 1.9, 0.8), _status_color(status), 56)
	label.pixel_size = 0.0065
	var spark := CPUParticles3D.new()
	spark.position = p + Vector3(0, 0.1, 0.6)
	spark.one_shot = true
	spark.amount = 22 if e["move"] == "heavy" else 14
	spark.lifetime = 0.45
	spark.explosiveness = 1.0
	spark.direction = Vector3(0, 1, 0)
	spark.spread = 180.0
	spark.initial_velocity_min = 2.5
	spark.initial_velocity_max = 6.5 if e["move"] == "heavy" else 4.5
	spark.gravity = Vector3(0, -9, 0)
	spark.scale_amount_min = 0.5
	spark.scale_amount_max = 1.0
	var qm := QuadMesh.new()
	qm.size = Vector2(0.09, 0.09)
	var sm := SceneKit.unshaded(Color(0.6, 0.85, 1.0) if e["blocked"] else Color(1.0, 0.85, 0.45))
	sm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	qm.material = sm
	spark.mesh = qm
	add_child(spark)
	spark.emitting = true
	fx[id] = {"label": label, "spark": spark, "age": 0.0, "status": status, "dying": false}
	var v := 1 if e["move"] == "heavy" else 0
	shake = maxf(shake, [0.07, 0.17][v] * (0.4 if e["blocked"] else 1.0))
	if e["victim"] == "p1":
		flash[0] = 6
	else:
		flash[1] = 6
	var heavy: bool = e["move"] == "heavy"
	_blip((150.0 if heavy else 220.0) * (2.2 if e["blocked"] else 1.0), 0.14 if heavy else 0.09, 0.55)
	shell.log_event("[color=%s]%s[/color] %s  %s -> %s  -%d%s" % [Palette.hex(_status_color(status)), EffectLedger.STATUS_NAMES[status].to_lower(), id, e["attacker"], e["victim"], e["damage"], " blocked" if e["blocked"] else ""])


func _set_fx_status(id: String, status: int) -> void:
	if not fx.has(id):
		return
	var r: Dictionary = fx[id]
	r["status"] = status
	r["dying"] = status == EffectLedger.Status.ROLLED_BACK
	if r["dying"]:
		r["age"] = 0.0
		if r["spark"] and is_instance_valid(r["spark"]):
			r["spark"].queue_free()
			r["spark"] = null
	else:
		r["age"] = minf(r["age"], 0.3)
	var rec: Dictionary = match_.ledger.records[id]
	var lab: Label3D = r["label"]
	lab.text = _damage_text(rec["event"], status)
	lab.modulate = _status_color(status)


func _amend_fx(id: String, e: Dictionary) -> void:
	if fx.has(id):
		var lab: Label3D = fx[id]["label"]
		lab.text = _damage_text(e, fx[id]["status"])


func _update_fx(delta: float) -> void:
	var dead: Array[String] = []
	for id in fx:
		var r: Dictionary = fx[id]
		r["age"] += delta
		var lab: Label3D = r["label"]
		var age: float = r["age"]
		if r["dying"]:
			lab.position.y -= delta * 0.6
			var a := clampf(1.0 - age / 1.1, 0.0, 1.0)
			lab.modulate.a = a
			lab.outline_modulate.a = a * 0.8
			if age > 1.1:
				dead.append(id)
		else:
			if age < 1.2:
				lab.position.y += delta * 0.55
			if r["status"] == EffectLedger.Status.CONFIRMED:
				var a := clampf(1.0 - (age - 1.0) / 0.7, 0.0, 1.0)
				lab.modulate.a = a
				lab.outline_modulate.a = a * 0.8
				if age > 1.7:
					dead.append(id)
	for id in dead:
		_free_fx(fx[id])
		fx.erase(id)
	# pre-rollback ghosts and divergence lines
	for g in ghosts:
		g["age"] += 1
		var a := clampf(1.0 - float(g["age"]) / GHOST_FRAMES, 0.0, 1.0)
		for n in g["nodes"]:
			var mat := (n as MeshInstance3D).material_override as StandardMaterial3D
			mat.albedo_color.a = 0.5 * a
	for i in range(ghosts.size() - 1, -1, -1):
		if ghosts[i]["age"] > GHOST_FRAMES:
			for n in ghosts[i]["nodes"]:
				n.queue_free()
			ghosts.remove_at(i)
	for l in div_lines:
		l["age"] += 1
	div_lines = div_lines.filter(func(l): return l["age"] < GHOST_FRAMES)
	shake *= 0.86
	if shake < 0.003:
		shake = 0.0
	_place_camera(Vector2(rng.randf_range(-1, 1), rng.randf_range(-1, 1)) * shake)


# ------------------------------------------------------------------ drawing ---

func _rect(center: Vector3, half: Vector3, color: Color, thick: bool = true) -> void:
	var offs := [Vector2.ZERO]
	if thick:
		offs = [Vector2.ZERO, Vector2(0.014, 0), Vector2(-0.014, 0), Vector2(0, 0.014), Vector2(0, -0.014)]
	for o in offs:
		var c := center + Vector3(o.x, o.y, 0.62)
		outlines.add_line(PackedVector3Array([
			c + Vector3(-half.x, -half.y, 0), c + Vector3(half.x, -half.y, 0),
			c + Vector3(half.x, half.y, 0), c + Vector3(-half.x, half.y, 0), c + Vector3(-half.x, -half.y, 0)]), color)


func _process(delta: float) -> void:
	if match_ == null:
		return
	var s := match_.session
	var st := s.st
	var w := s.fw.world
	view.sync()
	oracle_view.sync()
	# The oracle ghost is only shown where the live (predicted) world differs from the truth.
	for b in [FightSim.B_P1, FightSim.B_P2, FightSim.B_CRATE]:
		oracle_view.set_body_visible(b, w.get_pos(b).distance_to(match_.oracle.world.get_pos(b)) > 0.01)
	_update_fx(delta)
	outlines.clear()
	divergence.clear()
	var pos: Array[Vector3] = [w.get_pos(FightSim.B_P1), w.get_pos(FightSim.B_P2)]
	for i in 2:
		_draw_fighter(i, pos[i], st)
	if show_hitboxes:
		_draw_boxes(st, pos)
	else:
		for f in fills:
			f.visible = false
	for l in div_lines:
		var a := clampf(1.0 - float(l["age"]) / GHOST_FRAMES, 0.0, 1.0)
		divergence.add_line(PackedVector3Array([l["a"] + Vector3(0, 0, 0.5), l["b"] + Vector3(0, 0, 0.5)]), Color(Palette.DIVERGENCE, a))
		divergence.add_mark(l["a"] + Vector3(0, 0, 0.5), Color(Palette.PREDICTED, a), 0.18)
	outlines.commit()
	divergence.commit()
	_update_hud(st)
	_update_metrics()
	_update_event_log()
	_update_status()


func _draw_fighter(i: int, p: Vector3, st: FightState) -> void:
	var f: int = st.facing[i]
	visors[i].position = p + Vector3(f * 0.2, 0.5, 0.3)
	# arm = visual of the attack; extends over startup, holds while active, retracts in recovery
	var arm := arms[i]
	if st.mode[i] == FightSim.MODE_ATTACK:
		var m: Dictionary = FightSim.MOVES[st.move[i]]
		var su: int = m["startup"]
		var ac: int = m["active"]
		var rc: int = m["recovery"]
		var fr: int = st.frame[i]
		var ext := 1.0
		if fr < su:
			ext = float(fr + 1) / su
		elif fr >= su + ac:
			ext = 1.0 - float(fr - su - ac + 1) / rc
		var off: Vector2 = m["off"]
		var reach: float = off.x + (m["box"] as Vector3).x * 0.5 - 0.1
		var len := maxf(0.05, reach * clampf(ext, 0.0, 1.0))
		var thick := 0.26 if st.move[i] == "heavy" else 0.18
		(arm.mesh as BoxMesh).size = Vector3(len, thick, thick)
		arm.position = p + Vector3(f * (0.2 + len * 0.5), off.y, 0.1)
		arm.visible = true
	else:
		arm.visible = false
	# hit flash / KO tint
	var want := 0
	if st.mode[i] == FightSim.MODE_KO:
		want = 2
	elif flash[i] > 0:
		want = 1
		flash[i] -= 1
	if want != _flash_applied[i]:
		_flash_applied[i] = want
		var col := base_colors[i]
		if want == 1:
			col = Color(1, 1, 1)
		elif want == 2:
			col = base_colors[i].darkened(0.6)
		view.set_body_color(FightSim.B_P1 + i, col)
	# status label
	var txt := "P%d" % (i + 1)
	var mode_name: String = FightSim.MODE_NAMES[st.mode[i]]
	if st.mode[i] == FightSim.MODE_ATTACK:
		mode_name = st.move[i]
		var m2: Dictionary = FightSim.MOVES[st.move[i]]
		var fr2: int = st.frame[i]
		var su2: int = m2["startup"]
		var ac2: int = m2["active"]
		mode_name += " · " + ("startup" if fr2 < su2 else ("ACTIVE" if fr2 < su2 + ac2 else "recovery"))
	elif st.blocking[i] and st.mode[i] == FightSim.MODE_FREE:
		mode_name = "blocking"
	txt += " · " + mode_name
	labels[i].text = txt
	labels[i].position = p + Vector3(0, 1.45, 0.5)
	var lc := Palette.TEXT
	if i == 1:
		lc = Palette.PREDICTED if match_.session.is_p2_input_predicted() else Palette.CORRECTED
	labels[i].modulate = lc


func _draw_boxes(st: FightState, pos: Array[Vector3]) -> void:
	for i in 2:
		var hb := FightSim.hurtbox(pos[i])
		_rect(hb[0], hb[1], Palette.CORRECTED if i == 0 else Palette.ACCENT)
		fills[i].visible = false
		if st.mode[i] == FightSim.MODE_ATTACK:
			var box := FightSim.hitbox(st, i, pos[i])
			var active := FightSim.hitbox_active(st, i)
			var c := Palette.DIVERGENCE if active else Color(Palette.DIVERGENCE, 0.4)
			_rect(box[0], box[1], c, active)
			if active:
				fills[i].visible = true
				fills[i].position = (box[0] as Vector3) + Vector3(0, 0, 0.6)
				fills[i].scale = (box[1] as Vector3) * 2.0 * Vector3(1, 1, 0)  + Vector3(0, 0, 1)
	var cp := match_.session.fw.world.get_pos(FightSim.B_CRATE)
	_rect(cp, Vector3.ONE * FightSim.CRATE_SIZE * 0.5, Color(Palette.NEUTRAL, 0.35), false)


func _update_hud(st: FightState) -> void:
	var s := match_.session
	for i in 2:
		var hpv: float = st.health[i]
		if lag_hp[i] > hpv:
			lag_hp[i] = maxf(hpv, lag_hp[i] - 0.5)
		else:
			lag_hp[i] = hpv
	var predicted := s.is_p2_input_predicted()
	var remote := "second keyboard" if p2_mode == 0 else "bot seed %d" % bot_seed
	if scenario_active:
		remote = "scripted"
	var banner := ""
	var banner_col := Palette.TEXT
	if st.over:
		match st.winner:
			0:
				banner = "P1 WINS"
			1:
				banner = "P2 WINS"
			_:
				banner = "DRAW"
		banner_col = Palette.AUTHORITATIVE
		if st.health[0] <= 0 or st.health[1] <= 0:
			banner = "K.O.   " + banner
	var infos: Array = []
	var last := st.tick - 1
	var first := last - WINDOW + 1
	for t in range(first, last + 1):
		var inf := s.tick_info(t)
		infos.append({"c": inf["confirmed"], "r": inf["resim"]})
	var marks: Array = []
	var ids := match_.ledger.order
	for k in range(maxi(0, ids.size() - 40), ids.size()):
		var rec: Dictionary = match_.ledger.records[ids[k]]
		marks.append({"tick": rec["event"]["tick"], "color": _status_color(rec["status"]), "rolled": rec["status"] == EffectLedger.Status.ROLLED_BACK})
	var rbs: Array = []
	for rb in s.rollbacks:
		if rb["at"] >= first:
			rbs.append(rb)
	var banner_alpha := clampf(1.0 - float(banner_age) / BANNER_FRAMES, 0.0, 1.0)
	banner_age += 1
	hud.strip_visible = show_strip
	hud.data = {
		"names": ["P1  ·  you (local)", "P2  ·  remote (%s)" % remote],
		"health": st.health, "confirmed_health": s.confirmed_health(), "health_lag": lag_hp,
		"sub": ["A/D move · W jump · J light · K heavy · S block",
			"input: PREDICTED (last confirmed, %d frames behind)" % s.lag_ticks() if predicted else "input: confirmed (no pending prediction)"],
		"sub_color": [Palette.TEXT_DIM, Palette.PREDICTED if predicted else Palette.CORRECTED],
		"timer_text": "%02d" % int(ceil(float(st.timer) / FightSim.TICK_RATE)),
		"banner": banner, "banner_color": banner_col,
		"rollback_banner": rollback_banner if banner_alpha > 0.0 else "", "rollback_alpha": minf(1.0, banner_alpha * 2.0),
		"freeze_note": freeze_note,
		"scenario_title": ("SCENARIO %s" % scenario["name"]) if scenario_active else "",
		"tick": last, "conf_through": s.conf_through, "strip": infos, "event_marks": marks, "rollbacks": rbs,
		"strip_stats": "rollbacks %d · max depth %d frames · re-sim avg %s" % [
			tot["rollbacks"] + s.rollback_count, maxi(tot["max_depth"], s.max_depth), RollingStat.fmt_usec(ui_resim.mean())],
	}
	hud.queue_redraw()


func _update_metrics() -> void:
	var s := match_.session
	var l := match_.ledger
	shell.metric_section("Rollback")
	shell.metric("Rollbacks", tot["rollbacks"] + s.rollback_count, Palette.DIVERGENCE if s.rollback_count > 0 else Palette.TEXT)
	shell.metric("Last depth", "%d frames" % (s.last_rollback.get("depth", 0)))
	shell.metric("Max depth", "%d frames" % maxi(tot["max_depth"], s.max_depth))
	shell.metric("Re-simulated ticks", tot["resim_ticks"] + s.total_resim_ticks)
	shell.metric("Re-sim cost", ui_resim.describe("µs") if ui_resim.count > 0 else "N/A")
	shell.metric("Snapshot / tick", "%s · %s" % [RollingStat.fmt_usec(s.save_usec.mean()), RollingStat.fmt_bytes(s.fw.world.last_blob_size)])
	shell.metric("Forward tick cost", "avg %s · p95 %s" % [RollingStat.fmt_usec(s.tick_usec.mean()), RollingStat.fmt_usec(s.tick_usec.percentile(95))])
	shell.metric_section("Network")
	shell.metric("Tick", s.st.tick)
	shell.metric("Delay + jitter", "%d frames ± %d ms" % [match_.link.delay_frames, int(match_.link.jitter_ms)])
	shell.metric("In flight", match_.link.channel.in_flight())
	shell.metric("Unconfirmed ticks", s.lag_ticks(), Palette.PREDICTED if s.is_p2_input_predicted() else Palette.CORRECTED)
	shell.metric("Mispredicted inputs", s.mispredicted_inputs)
	shell.metric_section("Events")
	shell.metric("Speculative now", l.count(EffectLedger.Status.SPECULATIVE), Palette.PREDICTED)
	shell.metric("Confirmed", l.count(EffectLedger.Status.CONFIRMED), Palette.CORRECTED)
	shell.metric("Rolled back", tot["rolled"] + l.rollback_total, Palette.DIVERGENCE)
	shell.metric("Effects spawned", tot["spawn"] + l.spawn_total)
	var dup := 0
	for id in spawn_count:
		dup += int(spawn_count[id]) - 1
	shell.metric("Duplicate spawns", dup, Palette.CORRECTED if dup == 0 else Palette.DIVERGENCE)
	shell.metric("Confirmed removed", tot["confirmed_removed"] + l.confirmed_removed, Palette.CORRECTED)
	shell.metric_section("Oracle")
	var err := match_.p2_error()
	shell.metric("P2 error vs oracle", "%.3f m" % err, Palette.CORRECTED if err == 0.0 else Palette.DIVERGENCE)
	shell.metric("Live physics hash", s.fw.world.state_hash())
	shell.metric("Oracle physics hash", match_.oracle.world.state_hash(), Palette.AUTHORITATIVE)


func _update_event_log() -> void:
	var l := match_.ledger
	var lines: Array[String] = []
	var ids := l.order
	for k in range(ids.size() - 1, maxi(-1, ids.size() - 11), -1):
		var rec: Dictionary = l.records[ids[k]]
		var e: Dictionary = rec["event"]
		var col := Palette.hex(_status_color(rec["status"]))
		var text := "t%d  %s %s -> %s  -%d%s" % [e["tick"], e["attacker"], e["move"], e["victim"], e["damage"], " (block)" if e["blocked"] else ""]
		var tag: String = EffectLedger.STATUS_NAMES[rec["status"]]
		if rec["status"] == EffectLedger.Status.ROLLED_BACK:
			text = "[s]%s[/s]" % text
		lines.append("[color=%s]%s[/color]  [color=%s]%s[/color]" % [Palette.hex(Palette.TEXT_DIM), text, col, tag])
	event_text.text = "\n".join(lines) if not lines.is_empty() else "[color=%s]no hits yet[/color]" % Palette.hex(Palette.TEXT_DIM)


func _update_status() -> void:
	var s := match_.session
	if scenario_active:
		shell.set_status("[b]%s[/b]   tick %d%s\n%s" % [scenario["name"], s.st.tick, "   [color=%s](presentation pause: nothing is simulated)[/color]" % Palette.hex(Palette.TEXT_DIM) if freeze_frames > 0 else "", scenario["caption"]])
		return
	var pred := "P2 input is [color=%s]PREDICTED[/color] (%d frames unconfirmed)" % [Palette.hex(Palette.PREDICTED), s.lag_ticks()] if s.is_p2_input_predicted() else "P2 input [color=%s]confirmed[/color]" % Palette.hex(Palette.CORRECTED)
	shell.set_status("[b]Free play[/b]  tick %d  ·  %s\nHits are intersect_shape queries in the rolled-back world. Late input that differs from the prediction restores tick T (physics + game state) and re-simulates. Try delay 10+ frames." % [s.st.tick, pred])
