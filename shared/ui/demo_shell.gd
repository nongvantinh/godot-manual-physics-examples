## DemoShell: the consistent interface wrapped around every demo:
##   top bar      title, the demonstrated capability, Help / Reset / Launcher buttons
##   left panel   configuration controls          (add_slider, add_button, ...)
##   right panel  technical diagnostics           (metric, metric_section, add_right)
##   bottom bar   status line + recent event log  (set_status, log_event)
##   help overlay tutorial text (F1)
## Keys: Esc = back to launcher, F1 = help, R = reset, Tab = hide/show panels.
##
## The shell owns no simulation state. Demos create it in _ready():
##   shell = DemoShell.create(self, "Title", "Use case", HELP_BBCODE)
##   shell.reset_requested.connect(_reset)
class_name DemoShell
extends CanvasLayer

signal reset_requested

const LAUNCHER := "res://launcher/launcher.tscn"

var root: Control
var left_box: VBoxContainer
var right_box: VBoxContainer
var status_label: RichTextLabel
var log_label: RichTextLabel
var help_panel: PanelContainer
var help_text: RichTextLabel
var title_label: Label
var use_case_label: Label
var _left_panel: Control
var _right_panel: Control
var _metrics_grid: GridContainer
var _metric_values: Dictionary = {}
var _section_headers: Array[Label] = []
var _current_section := ""
var _log_lines: Array[String] = []
var _toast: Label
var _toast_time := 0.0
var panels_visible := true


static func create(owner: Node, p_title: String, p_use_case: String, p_help: String) -> DemoShell:
	var s := DemoShell.new()
	s.name = "DemoShell"
	s.layer = 10
	owner.add_child(s)
	s._build(p_title, p_use_case, p_help)
	return s


func _build(p_title: String, p_use_case: String, p_help: String) -> void:
	root = Control.new()
	root.theme = UiTheme.get_theme()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# ---- top bar
	var top := PanelContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	top.offset_left = 8
	top.offset_right = -8
	top.offset_top = 8
	top.custom_minimum_size.y = 58
	root.add_child(top)
	var th := HBoxContainer.new()
	th.add_theme_constant_override("separation", 14)
	top.add_child(th)
	var tv := VBoxContainer.new()
	tv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tv.add_theme_constant_override("separation", 0)
	th.add_child(tv)
	title_label = Label.new()
	title_label.text = p_title
	title_label.add_theme_font_size_override("font_size", 21)
	tv.add_child(title_label)
	use_case_label = Label.new()
	use_case_label.text = p_use_case
	use_case_label.add_theme_color_override("font_color", Palette.TEXT_DIM)
	use_case_label.add_theme_font_size_override("font_size", 13)
	use_case_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	use_case_label.clip_text = true
	tv.add_child(use_case_label)
	for spec in [["Help  F1", _toggle_help], ["Reset  R", func(): reset_requested.emit()], ["Launcher  Esc", go_to_launcher]]:
		var b := Button.new()
		b.text = spec[0]
		b.focus_mode = Control.FOCUS_NONE
		b.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		b.pressed.connect(spec[1])
		th.add_child(b)

	# ---- side panels
	_left_panel = _side_panel(true)
	left_box = _left_panel.get_meta("box")
	_right_panel = _side_panel(false)
	right_box = _right_panel.get_meta("box")
	var h := Label.new()
	h.text = "DIAGNOSTICS"
	h.add_theme_color_override("font_color", Palette.ACCENT)
	h.add_theme_font_size_override("font_size", 12)
	right_box.add_child(h)
	_metrics_grid = GridContainer.new()
	_metrics_grid.columns = 2
	_metrics_grid.add_theme_constant_override("h_separation", 10)
	_metrics_grid.add_theme_constant_override("v_separation", 2)
	right_box.add_child(_metrics_grid)
	var lh := Label.new()
	lh.text = "CONFIGURATION"
	lh.add_theme_color_override("font_color", Palette.ACCENT)
	lh.add_theme_font_size_override("font_size", 12)
	left_box.add_child(lh)

	# ---- bottom bar
	var bottom := PanelContainer.new()
	bottom.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	bottom.offset_left = 8
	bottom.offset_right = -8
	bottom.offset_bottom = -8
	bottom.offset_top = -86
	root.add_child(bottom)
	var bh := HBoxContainer.new()
	bh.add_theme_constant_override("separation", 16)
	bottom.add_child(bh)
	status_label = _rich()
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.size_flags_stretch_ratio = 1.4
	bh.add_child(status_label)
	bh.add_child(VSeparator.new())
	log_label = _rich()
	log_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_label.add_theme_font_size_override("normal_font_size", 12)
	bh.add_child(log_label)

	# ---- help overlay
	help_panel = PanelContainer.new()
	help_panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	help_panel.custom_minimum_size = Vector2(760, 520)
	help_panel.position -= help_panel.custom_minimum_size * 0.5
	help_panel.visible = false
	root.add_child(help_panel)
	var hv := VBoxContainer.new()
	help_panel.add_child(hv)
	help_text = _rich()
	help_text.size_flags_vertical = Control.SIZE_EXPAND_FILL
	help_text.scroll_active = true
	help_text.text = "[font_size=20]%s[/font_size]\n[color=%s]%s[/color]\n\n%s\n\n[color=%s]Controls: Esc launcher · F1 help · R reset · Tab hide panels · right-drag orbit · wheel zoom[/color]" % [
		p_title, Palette.hex(Palette.TEXT_DIM), p_use_case, p_help, Palette.hex(Palette.TEXT_DIM)]
	hv.add_child(help_text)
	var close := Button.new()
	close.text = "Close"
	close.focus_mode = Control.FOCUS_NONE
	close.size_flags_horizontal = Control.SIZE_SHRINK_END
	close.pressed.connect(_toggle_help)
	hv.add_child(close)

	_toast = Label.new()
	_toast.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_toast.offset_top = 80
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.add_theme_font_size_override("font_size", 18)
	_toast.add_theme_color_override("font_outline_color", Color.BLACK)
	_toast.add_theme_constant_override("outline_size", 6)
	_toast.visible = false
	root.add_child(_toast)


func _side_panel(left: bool) -> Control:
	var p := PanelContainer.new()
	if left:
		p.set_anchors_preset(Control.PRESET_LEFT_WIDE)
		p.offset_left = 8
		p.offset_right = 8 + 300
	else:
		p.set_anchors_preset(Control.PRESET_RIGHT_WIDE)
		p.offset_left = -8 - 350
		p.offset_right = -8
	p.offset_top = 76
	p.offset_bottom = -94
	root.add_child(p)
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	p.add_child(sc)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 6)
	sc.add_child(box)
	p.set_meta("box", box)
	return p


func _rich() -> RichTextLabel:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.fit_content = false
	r.scroll_active = false
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	r.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return r


# ----------------------------------------------------------- left: config ---

func add_section(text: String, right: bool = false) -> Label:
	var box := right_box if right else left_box
	box.add_child(HSeparator.new())
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", Palette.TEXT)
	box.add_child(l)
	return l


func add_note(text: String, right: bool = false) -> RichTextLabel:
	var r := _rich()
	r.fit_content = true
	r.add_theme_font_size_override("normal_font_size", 12)
	r.add_theme_color_override("default_color", Palette.TEXT_DIM)
	r.text = text
	(right_box if right else left_box).add_child(r)
	return r


func add_slider(label: String, min_v: float, max_v: float, step: float, value: float, on_change: Callable, fmt: String = "%.2f") -> HSlider:
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", 0)
	var head := HBoxContainer.new()
	var l := Label.new()
	l.text = label
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.add_theme_font_size_override("font_size", 12)
	var v := Label.new()
	v.add_theme_font_size_override("font_size", 12)
	v.add_theme_color_override("font_color", Palette.ACCENT)
	head.add_child(l)
	head.add_child(v)
	row.add_child(head)
	var s := HSlider.new()
	s.min_value = min_v
	s.max_value = max_v
	s.step = step
	s.value = value
	s.focus_mode = Control.FOCUS_NONE
	v.text = fmt % value
	s.value_changed.connect(func(x: float) -> void:
		v.text = fmt % x
		on_change.call(x))
	row.add_child(s)
	left_box.add_child(row)
	return s


func add_button(label: String, on_press: Callable, tooltip: String = "", right: bool = false) -> Button:
	var b := Button.new()
	b.text = label
	b.tooltip_text = tooltip
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(on_press)
	(right_box if right else left_box).add_child(b)
	return b


func add_toggle(label: String, value: bool, on_toggle: Callable) -> CheckButton:
	var c := CheckButton.new()
	c.text = label
	c.button_pressed = value
	c.focus_mode = Control.FOCUS_NONE
	c.add_theme_font_size_override("font_size", 12)
	c.toggled.connect(on_toggle)
	left_box.add_child(c)
	return c


func add_option(label: String, items: Array, index: int, on_select: Callable) -> OptionButton:
	var l := Label.new()
	l.text = label
	l.add_theme_font_size_override("font_size", 12)
	left_box.add_child(l)
	var o := OptionButton.new()
	o.focus_mode = Control.FOCUS_NONE
	for it in items:
		o.add_item(str(it))
	o.selected = index
	o.item_selected.connect(on_select)
	left_box.add_child(o)
	return o


func add_left(c: Control) -> Control:
	left_box.add_child(c)
	return c


# ------------------------------------------------------ right: diagnostics ---

func add_right(c: Control) -> Control:
	right_box.add_child(c)
	return c


## Creates a header row inside the metrics grid.
## Creates a header row inside the metrics grid (or selects it if it exists).
## Rows created by metric() afterwards are placed inside this section, even if
## other sections were declared after it.
func metric_section(text: String) -> void:
	var key := "§" + text
	_current_section = key
	if _metric_values.has(key):
		return
	var l := Label.new()
	l.text = text.to_upper()
	l.add_theme_font_size_override("font_size", 11)
	l.add_theme_color_override("font_color", Palette.ACCENT)
	var spacer := Label.new()
	_metrics_grid.add_child(l)
	_metrics_grid.add_child(spacer)
	_metric_values[key] = spacer
	_section_headers.append(l)
	l.set_meta("section_key", key)


## Sets (creating on first use) a diagnostics row: "key   value".
func metric(key: String, value: Variant, color: Color = Palette.TEXT) -> void:
	var v: Label = _metric_values.get(key)
	if v == null:
		var k := Label.new()
		k.text = key
		k.add_theme_font_size_override("font_size", 12)
		k.add_theme_color_override("font_color", Palette.TEXT_DIM)
		v = Label.new()
		v.add_theme_font_size_override("font_size", 12)
		v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		v.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		v.custom_minimum_size.x = 150
		_metrics_grid.add_child(k)
		_metrics_grid.add_child(v)
		_metric_values[key] = v
		_place_in_current_section(k, v)
	v.text = str(value)
	v.add_theme_color_override("font_color", color)


func _place_in_current_section(k: Control, v: Control) -> void:
	if _current_section == "":
		return
	# Insert the new row just before the header of the section that follows the
	# current one, so rows stay grouped under their own heading.
	var found := false
	for h in _section_headers:
		if found:
			var idx := h.get_index()
			_metrics_grid.move_child(k, idx)
			_metrics_grid.move_child(v, idx + 1)
			return
		if h.get_meta("section_key") == _current_section:
			found = true


func metric_value(key: String) -> String:
	var v: Label = _metric_values.get(key)
	return v.text if v else ""


# ------------------------------------------------------------- bottom bar ---

func set_status(bbcode: String) -> void:
	status_label.text = bbcode


func log_event(bbcode: String) -> void:
	_log_lines.append(bbcode)
	while _log_lines.size() > 4:
		_log_lines.pop_front()
	log_label.text = "\n".join(_log_lines)


func toast(text: String, color: Color = Palette.TEXT, seconds: float = 1.6) -> void:
	_toast.text = text
	_toast.add_theme_color_override("font_color", color)
	_toast.visible = true
	_toast_time = seconds


func _process(delta: float) -> void:
	if _toast_time > 0.0:
		_toast_time -= delta
		if _toast_time <= 0.0:
			_toast.visible = false


# ------------------------------------------------------------------ input ---

func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	match k.keycode:
		KEY_ESCAPE:
			if help_panel.visible:
				help_panel.visible = false
			else:
				go_to_launcher()
			get_viewport().set_input_as_handled()
		KEY_F1:
			_toggle_help()
			get_viewport().set_input_as_handled()
		KEY_R:
			if not k.ctrl_pressed:
				reset_requested.emit()
				get_viewport().set_input_as_handled()
		KEY_TAB:
			panels_visible = not panels_visible
			_left_panel.visible = panels_visible
			_right_panel.visible = panels_visible
			get_viewport().set_input_as_handled()


func _toggle_help() -> void:
	help_panel.visible = not help_panel.visible


func go_to_launcher() -> void:
	# Demos free their physics worlds in _exit_tree(), which runs when the
	# current scene is replaced.
	get_tree().change_scene_to_file(LAUNCHER)


## True if the mouse is over one of the shell's panels (demos use this to avoid
## treating panel clicks as world clicks).
func mouse_over_ui() -> bool:
	var m := root.get_viewport().get_mouse_position()
	for c in [_left_panel, _right_panel, help_panel]:
		if c.visible and c.get_global_rect().has_point(m):
			return true
	return m.y < 76 or m.y > root.get_viewport_rect().size.y - 94
