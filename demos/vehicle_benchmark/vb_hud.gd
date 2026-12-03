## VbHud: overlays drawn over the 3D view, between the shell's side panels:
## the results table (top), the manual-run timer card and the speedometer (bottom).
class_name VbHud
extends Control

const LEFT_MARGIN := 316.0
const RIGHT_MARGIN := 366.0
const TOP_MARGIN := 70.0
const BOTTOM_MARGIN := 100.0
const DIAL_MAX := 280.0

var speed_kmh := 0.0
var throttle := 0.0
var brake := 0.0
var steer_deg := 0.0
var top_limit_kmh := 200.0
var accent := Palette.AUTHORITATIVE
var _table_holder: CenterContainer
var _grid: GridContainer
var _card: PanelContainer
var _card_title: Label
var _card_big: Label
var _card_body: RichTextLabel
var _title_font_size := 12


func _init() -> void:
	theme = UiTheme.get_theme()
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_table_holder = CenterContainer.new()
	_table_holder.anchor_right = 1.0
	_table_holder.offset_left = LEFT_MARGIN
	_table_holder.offset_right = -RIGHT_MARGIN
	_table_holder.offset_top = TOP_MARGIN
	_table_holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_table_holder)
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_table_holder.add_child(panel)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2)
	panel.add_child(vb)
	var cap := Label.new()
	cap.text = "OFF-SCREEN BENCHMARK RESULTS  (each cell is one scripted run in its own SimWorld)"
	cap.add_theme_font_size_override("font_size", 11)
	cap.add_theme_color_override("font_color", Palette.ACCENT)
	vb.add_child(cap)
	_grid = GridContainer.new()
	_grid.add_theme_constant_override("h_separation", 14)
	_grid.add_theme_constant_override("v_separation", 1)
	vb.add_child(_grid)

	_card = PanelContainer.new()
	_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card.position = Vector2(LEFT_MARGIN + 6, 262)
	_card.custom_minimum_size = Vector2(250, 0)
	_card.visible = false
	add_child(_card)
	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 0)
	_card.add_child(cv)
	_card_title = Label.new()
	_card_title.add_theme_font_size_override("font_size", 12)
	_card_title.add_theme_color_override("font_color", Palette.ACCENT)
	cv.add_child(_card_title)
	_card_big = Label.new()
	_card_big.add_theme_font_size_override("font_size", 30)
	cv.add_child(_card_big)
	_card_body = RichTextLabel.new()
	_card_body.bbcode_enabled = true
	_card_body.fit_content = true
	_card_body.scroll_active = false
	_card_body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card_body.add_theme_font_size_override("normal_font_size", 12)
	cv.add_child(_card_body)


## rows: Array of Array of {t: String, c: Color}; the first row is the header.
func set_table(columns: int, rows: Array) -> void:
	for c in _grid.get_children():
		_grid.remove_child(c)
		c.queue_free()
	_grid.columns = columns
	for r in rows.size():
		for cell in rows[r]:
			var l := Label.new()
			l.text = cell["t"]
			l.add_theme_font_size_override("font_size", 11 if r == 0 else 12)
			l.add_theme_color_override("font_color", cell.get("c", Palette.TEXT))
			l.custom_minimum_size.x = cell.get("w", 0)
			l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			_grid.add_child(l)


func show_card(title: String, big: String, body_bbcode: String, color: Color = Palette.TEXT) -> void:
	_card.visible = true
	_card_title.text = title
	_card_big.text = big
	_card_big.add_theme_color_override("font_color", color)
	_card_body.text = body_bbcode


func hide_card() -> void:
	_card.visible = false


func set_dials(p_speed_kmh: float, p_throttle: float, p_brake: float, p_steer_deg: float, p_top: float) -> void:
	speed_kmh = p_speed_kmh
	throttle = p_throttle
	brake = p_brake
	steer_deg = p_steer_deg
	top_limit_kmh = p_top
	queue_redraw()


func _draw() -> void:
	var font := get_theme_default_font()
	var cx := LEFT_MARGIN + (size.x - LEFT_MARGIN - RIGHT_MARGIN) * 0.5
	var cy := size.y - BOTTOM_MARGIN - 78.0
	var c := Vector2(cx, cy)
	var r := 74.0
	draw_circle(c, r + 8.0, Color(0.03, 0.035, 0.05, 0.82))
	draw_arc(c, r + 8.0, 0, TAU, 64, Palette.PANEL_BORDER, 1.5, true)
	var a0 := deg_to_rad(135.0)
	var sweep := deg_to_rad(270.0)
	draw_arc(c, r, a0, a0 + sweep, 64, Color(0.2, 0.23, 0.3), 5.0, true)
	var frac := clampf(speed_kmh / DIAL_MAX, 0.0, 1.0)
	draw_arc(c, r, a0, a0 + sweep * frac, 48, accent, 5.0, true)
	# limiter mark
	var la := a0 + sweep * clampf(top_limit_kmh / DIAL_MAX, 0.0, 1.0)
	draw_line(c + Vector2(cos(la), sin(la)) * (r - 9.0), c + Vector2(cos(la), sin(la)) * (r + 6.0), Palette.DIVERGENCE, 2.5)
	for k in range(0, 8):
		var v := k * 40.0
		var a := a0 + sweep * v / DIAL_MAX
		var d := Vector2(cos(a), sin(a))
		draw_line(c + d * (r - 8.0), c + d * (r - 1.0), Palette.TEXT_DIM, 1.5)
		draw_string(font, c + d * (r - 21.0) - Vector2(9, -4), str(int(v)), HORIZONTAL_ALIGNMENT_CENTER, 24, 10, Palette.TEXT_DIM)
	var na := a0 + sweep * frac
	draw_line(c, c + Vector2(cos(na), sin(na)) * (r - 14.0), Palette.TEXT, 2.5, true)
	draw_circle(c, 5.0, Palette.TEXT)
	draw_string(font, c + Vector2(-40, 38), "%d" % int(round(speed_kmh)), HORIZONTAL_ALIGNMENT_CENTER, 80, 26, Palette.TEXT)
	draw_string(font, c + Vector2(-40, 52), "km/h", HORIZONTAL_ALIGNMENT_CENTER, 80, 11, Palette.TEXT_DIM)
	# pedals and steering next to the dial
	var bx := c.x + r + 22.0
	_bar(Vector2(bx, c.y + 40.0), Vector2(14, 70), absf(throttle), Palette.CORRECTED, "THR")
	_bar(Vector2(bx + 22.0, c.y + 40.0), Vector2(14, 70), brake, Palette.DIVERGENCE, "BRK")
	var sx := c.x - r - 120.0
	draw_rect(Rect2(sx, c.y + 14.0, 100, 8), Color(0.2, 0.23, 0.3))
	draw_rect(Rect2(sx + 50.0 + clampf(steer_deg / 40.0, -1.0, 1.0) * 50.0 - 2.0, c.y + 10.0, 5, 16), Palette.ACCENT)
	draw_string(font, Vector2(sx, c.y + 42.0), "STEER %+.0f deg" % steer_deg, HORIZONTAL_ALIGNMENT_LEFT, 120, 11, Palette.TEXT_DIM)


func _bar(pos: Vector2, sz: Vector2, value: float, color: Color, label: String) -> void:
	var font := get_theme_default_font()
	var top := pos - Vector2(0, sz.y)
	draw_rect(Rect2(top, sz), Color(0.2, 0.23, 0.3))
	draw_rect(Rect2(Vector2(top.x, pos.y - sz.y * clampf(value, 0.0, 1.0)), Vector2(sz.x, sz.y * clampf(value, 0.0, 1.0))), color)
	draw_string(font, pos + Vector2(-4, 12), label, HORIZONTAL_ALIGNMENT_LEFT, 30, 10, Palette.TEXT_DIM)
