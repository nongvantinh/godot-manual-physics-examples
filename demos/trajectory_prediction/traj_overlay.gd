## TrajOverlay: plain-language HUD drawn over the 3D view, between the shell's
## side panels: the live-world proof badge, the prediction-vs-reality verdict,
## the colour legend and a four-step "how the prediction is made" strip.
class_name TrajOverlay
extends Control

var proof_ok := true
var proof_title := "LIVE WORLD UNCHANGED"
var proof_sub := ""
var verdict_title := ""
var verdict_sub := ""
var verdict_color: Color = Palette.CORRECTED
var stage := 3                  ## 0 copy, 1 fire, 2 fast-forward, 3 draw / done
var progress := 1.0             ## progress of the fast-forward stage (0..1)
var steps_text := ""
var event_lines: Array = []     ## predicted contacts (strings)

const STAGES := [
	["1  COPY", "save the live world, restore it into a second world"],
	["2  FIRE", "apply the shot in the copy"],
	["3  FAST-FORWARD", "step the copy with the real physics engine"],
	["4  DRAW", "show where it went, what it hit, where it ends"],
]


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _process(_d: float) -> void:
	queue_redraw()


func _area() -> Rect2:
	return Rect2(316, 76, size.x - 316 - 366, size.y - 76 - 94)


func _draw() -> void:
	var font := get_theme_default_font()
	var a := _area()

	# --- proof badge -------------------------------------------------------
	var bw := 520.0
	var badge := Rect2(a.end.x - bw, a.position.y + 6, bw, 50)
	var pc: Color = Palette.CORRECTED if proof_ok else Palette.DIVERGENCE
	_panel(badge, Color(pc.r * 0.18, pc.g * 0.18, pc.b * 0.18, 0.92), pc)
	var mark := "✓" if proof_ok else "✗"
	draw_string(font, badge.position + Vector2(14, 25), "%s  %s" % [proof_title, mark], HORIZONTAL_ALIGNMENT_LEFT, bw - 20, 20, pc)
	draw_string(font, badge.position + Vector2(14, 43), proof_sub, HORIZONTAL_ALIGNMENT_LEFT, bw - 20, 12, Palette.TEXT_DIM)

	# --- verdict banner (prediction vs reality) ----------------------------
	if verdict_title != "":
		var vb := Rect2(a.end.x - bw, badge.end.y + 6, bw, 50)
		_panel(vb, Color(verdict_color.r * 0.16, verdict_color.g * 0.16, verdict_color.b * 0.16, 0.92), verdict_color)
		draw_string(font, vb.position + Vector2(14, 24), verdict_title, HORIZONTAL_ALIGNMENT_LEFT, bw - 20, 17, verdict_color)
		draw_string(font, vb.position + Vector2(14, 42), verdict_sub, HORIZONTAL_ALIGNMENT_LEFT, bw - 20, 12, Palette.TEXT_DIM)

	# --- legend -------------------------------------------------------------
	var ly := a.position.y + 6
	var lx := a.position.x + 4
	_legend_row(font, Vector2(lx, ly), Palette.PREDICTED, "PREDICTION", "a copy of the world, run ahead")
	_legend_row(font, Vector2(lx, ly + 22), Palette.AUTHORITATIVE, "REALITY", "the live world, after you fire")
	_legend_row(font, Vector2(lx, ly + 44), Palette.DIVERGENCE, "DIVERGENCE", "reality left the prediction")

	# --- predicted contact list (real engine contact data) ------------------
	if not event_lines.is_empty():
		var ey := ly + 74
		var ew := 380.0
		var eh := 24.0 + 17.0 * event_lines.size()
		_panel(Rect2(lx, ey, ew, eh), Color(0.04, 0.06, 0.08, 0.82), Palette.PANEL_BORDER)
		draw_string(font, Vector2(lx + 10, ey + 17), "PREDICTED CONTACTS (engine contact data)", HORIZONTAL_ALIGNMENT_LEFT, ew - 16, 11, Palette.PREDICTED)
		for i in event_lines.size():
			draw_string(font, Vector2(lx + 10, ey + 36 + 17 * i), event_lines[i], HORIZONTAL_ALIGNMENT_LEFT, ew - 16, 12, Palette.TEXT)

	# --- pipeline -----------------------------------------------------------
	var py := a.end.y - 62
	var w := (a.size.x - 24.0) / 4.0
	for i in 4:
		var r := Rect2(a.position.x + 4 + i * (w + 6), py, w, 46)
		var active := i == stage
		var done := i < stage
		var col := Palette.PREDICTED if (active or done) else Palette.PANEL_BORDER
		_panel(r, Color(0.05, 0.1, 0.13, 0.9) if active else Color(0.06, 0.07, 0.09, 0.8), col)
		draw_string(font, r.position + Vector2(8, 18), STAGES[i][0], HORIZONTAL_ALIGNMENT_LEFT, w - 12, 13, Palette.PREDICTED if (active or done) else Palette.TEXT_DIM)
		draw_string(font, r.position + Vector2(8, 35), STAGES[i][1], HORIZONTAL_ALIGNMENT_LEFT, w - 12, 10, Palette.TEXT_DIM)
		if i == 2 and active:
			var bar := Rect2(r.position.x + 4, r.end.y - 5, (w - 8) * clampf(progress, 0.0, 1.0), 3)
			draw_rect(bar, Palette.PREDICTED)
	draw_string(font, Vector2(a.position.x + 6, py + 62), steps_text, HORIZONTAL_ALIGNMENT_LEFT, a.size.x - 24, 11, Palette.TEXT_DIM)


func _panel(r: Rect2, fill: Color, border: Color) -> void:
	var sb := StyleBoxFlat.new()
	sb.bg_color = fill
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	draw_style_box(sb, r)


func _legend_row(font: Font, p: Vector2, c: Color, head: String, text: String) -> void:
	draw_circle(p + Vector2(7, 8), 5.0, c)
	var hw := font.get_string_size(head, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
	draw_string(font, p + Vector2(18, 13), head, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, c, TextServer.JUSTIFICATION_NONE)
	draw_string(font, p + Vector2(24 + hw, 13), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Palette.TEXT_DIM)
