## UiTheme: the showcase's single Theme, built in code (no binary .tres to diff).
class_name UiTheme
extends RefCounted

static var _theme: Theme


static func get_theme() -> Theme:
	if _theme:
		return _theme
	var t := Theme.new()
	t.default_font_size = 14
	var panel := _box(Palette.PANEL, Palette.PANEL_BORDER, 8)
	t.set_stylebox("panel", "PanelContainer", panel)
	t.set_stylebox("panel", "Panel", panel)

	var btn := _box(Color(0.13, 0.15, 0.2), Color(0.24, 0.28, 0.36), 6)
	btn.content_margin_left = 10
	btn.content_margin_right = 10
	btn.content_margin_top = 5
	btn.content_margin_bottom = 5
	var btn_h := btn.duplicate() as StyleBoxFlat
	btn_h.bg_color = Color(0.17, 0.2, 0.27)
	btn_h.border_color = Palette.ACCENT
	var btn_p := btn.duplicate() as StyleBoxFlat
	btn_p.bg_color = Color(0.12, 0.3, 0.45)
	btn_p.border_color = Palette.ACCENT
	var btn_d := btn.duplicate() as StyleBoxFlat
	btn_d.bg_color = Color(0.1, 0.11, 0.14)
	for kind in ["Button", "OptionButton", "CheckButton"]:
		t.set_stylebox("normal", kind, btn)
		t.set_stylebox("hover", kind, btn_h)
		t.set_stylebox("pressed", kind, btn_p)
		t.set_stylebox("disabled", kind, btn_d)
		t.set_stylebox("focus", kind, StyleBoxEmpty.new())
		t.set_color("font_color", kind, Palette.TEXT)
		t.set_color("font_hover_color", kind, Color.WHITE)
		t.set_color("font_pressed_color", kind, Color.WHITE)
	t.set_stylebox("normal", "CheckButton", StyleBoxEmpty.new())
	t.set_stylebox("hover", "CheckButton", StyleBoxEmpty.new())
	t.set_stylebox("pressed", "CheckButton", StyleBoxEmpty.new())

	t.set_color("font_color", "Label", Palette.TEXT)
	t.set_color("default_color", "RichTextLabel", Palette.TEXT)

	var slider_bg := _box(Color(0.15, 0.17, 0.22), Color(0, 0, 0, 0), 3)
	slider_bg.content_margin_top = 3
	slider_bg.content_margin_bottom = 3
	var slider_fill := _box(Palette.ACCENT.darkened(0.25), Color(0, 0, 0, 0), 3)
	slider_fill.content_margin_top = 3
	slider_fill.content_margin_bottom = 3
	t.set_stylebox("slider", "HSlider", slider_bg)
	t.set_stylebox("grabber_area", "HSlider", slider_fill)
	t.set_stylebox("grabber_area_highlight", "HSlider", slider_fill)

	var sep := StyleBoxLine.new()
	sep.color = Palette.PANEL_BORDER
	sep.thickness = 1
	t.set_stylebox("separator", "HSeparator", sep)
	t.set_constant("separation", "HSeparator", 8)
	_theme = t
	return t


static func _box(bg: Color, border: Color, radius: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(1)
	s.set_corner_radius_all(radius)
	s.content_margin_left = 12
	s.content_margin_right = 12
	s.content_margin_top = 10
	s.content_margin_bottom = 10
	return s
