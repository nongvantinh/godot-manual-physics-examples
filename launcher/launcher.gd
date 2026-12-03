## Showcase launcher: eight demo cards, live engine capability report and a
## validated / partial / unsupported capability legend.
extends Control

const DOCS := {
	"README": "res://README.md",
	"Engine API": "res://docs/engine_api.md",
	"Known limitations": "res://docs/known_limitations.md",
	"Benchmarks": "res://docs/benchmarks.md",
	"Implementation report": "res://docs/implementation_report.md",
}

var _cards: Array[Control] = []


func _ready() -> void:
	theme = UiTheme.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.color = Palette.BG
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 28)
	add_child(margin)
	var outer := HBoxContainer.new()
	outer.add_theme_constant_override("separation", 24)
	margin.add_child(outer)

	# ----- main column: header + cards
	var main := VBoxContainer.new()
	main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.add_theme_constant_override("separation", 14)
	outer.add_child(main)
	var title := Label.new()
	title.text = "Manual Physics Simulation Showcase"
	title.add_theme_font_size_override("font_size", 34)
	main.add_child(title)
	var sub := Label.new()
	sub.text = "Eight interactive examples of manual stepping, state snapshots, independent physics worlds and gameplay replay."
	sub.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sub.add_theme_color_override("font_color", Palette.TEXT_DIM)
	sub.add_theme_font_size_override("font_size", 15)
	main.add_child(sub)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	main.add_child(scroll)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 14)
	scroll.add_child(grid)
	for d in DemoCatalog.DEMOS:
		var card := _make_card(d)
		grid.add_child(card)
		_cards.append(card)

	var foot := Label.new()
	foot.text = "In any demo: Esc returns here · F1 help · R reset · Tab hides panels · right-drag orbits the camera.  Each demo also runs on its own with F6."
	foot.add_theme_color_override("font_color", Palette.TEXT_DIM)
	foot.add_theme_font_size_override("font_size", 12)
	foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	main.add_child(foot)

	# ----- side column: engine + capabilities + docs
	var side := VBoxContainer.new()
	side.custom_minimum_size.x = 360
	side.add_theme_constant_override("separation", 14)
	outer.add_child(side)
	side.add_child(_engine_panel())
	side.add_child(_capability_panel())
	side.add_child(_docs_panel())


func _make_card(d: Dictionary) -> Control:
	var card := PanelContainer.new()
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	card.custom_minimum_size = Vector2(0, 168)
	card.name = "Card_" + d["id"]
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 14)
	card.add_child(h)

	var preview := TextureRect.new()
	preview.custom_minimum_size = Vector2(168, 112)
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	preview.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var pp: String = DemoCatalog.preview_path(d["id"])
	if ResourceLoader.exists(pp):
		preview.texture = load(pp)
	else:
		var g := GradientTexture2D.new()
		var grad := Gradient.new()
		grad.set_color(0, Palette.series(int(d["number"]) - 1).darkened(0.55))
		grad.set_color(1, Palette.BG)
		g.gradient = grad
		g.fill_to = Vector2(1, 1)
		preview.texture = g
	h.add_child(preview)

	var v := VBoxContainer.new()
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	v.add_theme_constant_override("separation", 3)
	h.add_child(v)
	var t := Label.new()
	t.text = "%s  %s" % [d["number"], d["title"]]
	t.add_theme_font_size_override("font_size", 17)
	v.add_child(t)
	var p := Label.new()
	p.text = d["problem"]
	p.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	p.add_theme_font_size_override("font_size", 12)
	p.add_theme_color_override("font_color", Palette.TEXT_DIM)
	v.add_child(p)
	var api := Label.new()
	api.text = d["apis"]
	api.add_theme_font_size_override("font_size", 11)
	api.add_theme_color_override("font_color", Palette.PREDICTED)
	api.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(api)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	v.add_child(row)
	var open := Button.new()
	open.text = "Open demo"
	open.name = "Open"
	open.pressed.connect(open_demo.bind(d["id"]))
	row.add_child(open)
	var docs := Button.new()
	docs.text = "Read guide"
	docs.pressed.connect(_open_doc.bind(DemoCatalog.readme_path(d["id"])))
	row.add_child(docs)
	return card


func open_demo(id: String) -> void:
	get_tree().change_scene_to_file(DemoCatalog.scene_path(id))


func _open_doc(res_path: String) -> void:
	OS.shell_open(ProjectSettings.globalize_path(res_path))


func _panel(title_text: String) -> Array:
	var p := PanelContainer.new()
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	p.add_child(v)
	var l := Label.new()
	l.text = title_text
	l.add_theme_color_override("font_color", Palette.ACCENT)
	l.add_theme_font_size_override("font_size", 12)
	v.add_child(l)
	return [p, v]


func _rich(text: String) -> RichTextLabel:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.fit_content = true
	r.scroll_active = false
	r.add_theme_font_size_override("normal_font_size", 12)
	r.text = text
	return r


func _engine_panel() -> Control:
	var pv := _panel("ENGINE")
	var v: VBoxContainer = pv[1]
	var info := Engine.get_version_info()
	var probe := PhysicsServer3D.space_create()
	var lv := ["NONE", "PARTIAL", "FULL"]
	var m := PhysicsServer3D.space_get_feature(probe, PhysicsServer3D.FEATURE_MANUAL_STEP)
	var s := PhysicsServer3D.space_get_feature(probe, PhysicsServer3D.FEATURE_STATE_SNAPSHOT)
	var c := PhysicsServer3D.space_get_feature(probe, PhysicsServer3D.FEATURE_STATE_CLONE)
	PhysicsServer3D.free_rid(probe)
	var custom := ClassDB.class_has_method("PhysicsServer3D", "space_set_stepping_mode")
	v.add_child(_rich("Godot [b]%d.%d.%s[/b] (%s)\n3D backend: [b]%s[/b]\nCustom manual-physics API: %s\nspace_get_feature → manual step [b]%s[/b] · snapshot [b]%s[/b] · clone [b]%s[/b]\nPhysics thread: %s · %s build" % [
		info.major, info.minor, info.status, str(info.get("hash", "")).substr(0, 9), ProjectSettings.get_setting("physics/3d/physics_engine"),
		"[color=%s]present[/color]" % Palette.hex(Palette.CORRECTED) if custom else "[color=%s]MISSING: use the custom build[/color]" % Palette.hex(Palette.DIVERGENCE),
		lv[m], lv[s], lv[c],
		"separate" if ProjectSettings.get_setting("physics/3d/run_on_separate_thread") else "main",
		"debug" if OS.is_debug_build() else "release"]))
	return pv[0]


func _capability_panel() -> Control:
	var pv := _panel("CAPABILITIES (verified on this build)")
	var v: VBoxContainer = pv[1]
	var ok := Palette.hex(Palette.CORRECTED)
	var part := Palette.hex(Palette.AUTHORITATIVE)
	var no := Palette.hex(Palette.DIVERGENCE)
	v.add_child(_rich(
		"[color=%s]● Validated[/color]  per-space MANUAL stepping; single vs batched steps bit-exact; snapshot → restore → replay bit-exact; exact state transfer between identically built spaces; joints in snapshots; per-space queries; same-binary cross-process reproducibility\n" % ok +
		"[color=%s]● Partial[/color]  space_clone_state (transforms, velocities, sleep only; later steps diverge; non-finite values seen with kinematic bodies); area overlap state and contact counts are not in snapshots; restore into a mismatched space returns false but can partially mutate it; MANUAL spaces never sleep; RigidBody3D nodes sync one step late\n" % part +
		"[color=%s]● Not supported[/color]  stepping from worker threads (main thread only); cross-platform / cross-binary determinism (not claimed); Jolt StateRecorder blobs are tied to the producing build" % no))
	return pv[0]


func _docs_panel() -> Control:
	var pv := _panel("DOCUMENTATION")
	var v: VBoxContainer = pv[1]
	for k in DOCS:
		var b := Button.new()
		b.text = k
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.pressed.connect(_open_doc.bind(DOCS[k]))
		v.add_child(b)
	return pv[0]


func card_count() -> int:
	return _cards.size()
