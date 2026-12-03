## LineGraph: a small, dependency-free multi-series line chart Control.
##   var g := LineGraph.new(); g.title = "Speed (m/s) vs time (s)"
##   g.set_series("Config A", points_packed_vector2, Palette.series(0))
## Axes auto-scale to the data unless fixed with set_y_range / set_x_range.
class_name LineGraph
extends Control

var title := ""
var x_label := ""
var y_label := ""
var series: Dictionary = {}          ## name -> {points: PackedVector2Array, color: Color, width: float}
var markers: Array = []              ## [{x: float, color: Color, label: String}] vertical lines
var h_lines: Array = []              ## [{y: float, color: Color, label: String}]
var fixed_y: Variant = null          ## Vector2(min, max) or null
var fixed_x: Variant = null
var max_points := 2000


func _init() -> void:
	custom_minimum_size = Vector2(300, 170)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func set_series(name: String, points: PackedVector2Array, color: Color, width: float = 2.0) -> void:
	series[name] = {"points": points, "color": color, "width": width}
	queue_redraw()


func push(name: String, p: Vector2, color: Color = Palette.ACCENT) -> void:
	if not series.has(name):
		series[name] = {"points": PackedVector2Array(), "color": color, "width": 2.0}
	var pts: PackedVector2Array = series[name]["points"]
	pts.append(p)
	if pts.size() > max_points:
		pts = pts.slice(pts.size() - max_points)
	series[name]["points"] = pts
	queue_redraw()


func clear_series() -> void:
	series.clear()
	markers.clear()
	h_lines.clear()
	queue_redraw()


func set_y_range(lo: float, hi: float) -> void:
	fixed_y = Vector2(lo, hi)

func set_x_range(lo: float, hi: float) -> void:
	fixed_x = Vector2(lo, hi)


func _bounds() -> Rect2:
	var minx := INF
	var maxx := -INF
	var miny := INF
	var maxy := -INF
	for s in series.values():
		for p in s["points"]:
			minx = minf(minx, p.x)
			maxx = maxf(maxx, p.x)
			miny = minf(miny, p.y)
			maxy = maxf(maxy, p.y)
	for h in h_lines:
		miny = minf(miny, h["y"])
		maxy = maxf(maxy, h["y"])
	if minx == INF:
		minx = 0.0
		maxx = 1.0
		miny = 0.0
		maxy = 1.0
	if fixed_x != null:
		minx = fixed_x.x
		maxx = fixed_x.y
	if fixed_y != null:
		miny = fixed_y.x
		maxy = fixed_y.y
	if is_equal_approx(maxx, minx):
		maxx = minx + 1.0
	if is_equal_approx(maxy, miny):
		maxy = miny + 1.0
	var pad := (maxy - miny) * 0.06
	if fixed_y == null:
		miny -= pad
		maxy += pad
	return Rect2(minx, miny, maxx - minx, maxy - miny)


func _draw() -> void:
	var font := get_theme_default_font()
	var fs := 11
	var r := Rect2(Vector2.ZERO, size)
	draw_rect(r, Color(0.04, 0.05, 0.065, 0.9))
	draw_rect(r, Palette.PANEL_BORDER, false, 1.0)
	var top := 18.0 if title != "" else 6.0
	var plot := Rect2(44, top, size.x - 52, size.y - top - 30)
	if title != "":
		draw_string(font, Vector2(8, 13), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Palette.TEXT)
	var b := _bounds()
	# grid + y labels
	for i in 5:
		var fy := float(i) / 4.0
		var y := plot.position.y + plot.size.y * (1.0 - fy)
		draw_line(Vector2(plot.position.x, y), Vector2(plot.end.x, y), Color(1, 1, 1, 0.06))
		var v := b.position.y + b.size.y * fy
		draw_string(font, Vector2(2, y + 4), _fmt(v), HORIZONTAL_ALIGNMENT_LEFT, 40, fs, Palette.TEXT_DIM)
	for i in 5:
		var fx := float(i) / 4.0
		var x := plot.position.x + plot.size.x * fx
		var v := b.position.x + b.size.x * fx
		draw_string(font, Vector2(x - 14, plot.end.y + 13), _fmt(v), HORIZONTAL_ALIGNMENT_LEFT, 40, fs, Palette.TEXT_DIM)
	if x_label != "":
		draw_string(font, Vector2(plot.end.x - 120, size.y - 3), x_label, HORIZONTAL_ALIGNMENT_RIGHT, 120, fs, Palette.TEXT_DIM)
	var to_px := func(p: Vector2) -> Vector2:
		return Vector2(
			plot.position.x + (p.x - b.position.x) / b.size.x * plot.size.x,
			plot.position.y + (1.0 - (p.y - b.position.y) / b.size.y) * plot.size.y)
	for h in h_lines:
		var y: float = to_px.call(Vector2(b.position.x, h["y"])).y
		draw_dashed_line(Vector2(plot.position.x, y), Vector2(plot.end.x, y), h["color"], 1.0, 4.0)
		if h.get("label", "") != "":
			draw_string(font, Vector2(plot.end.x - 90, y - 3), h["label"], HORIZONTAL_ALIGNMENT_RIGHT, 88, fs, h["color"])
	for m in markers:
		var x: float = to_px.call(Vector2(m["x"], 0)).x
		if x >= plot.position.x and x <= plot.end.x:
			draw_line(Vector2(x, plot.position.y), Vector2(x, plot.end.y), m["color"], 1.0)
	# series
	var legend_x := plot.position.x + 4
	for name in series:
		var s: Dictionary = series[name]
		var pts: PackedVector2Array = s["points"]
		if pts.size() >= 2:
			var px := PackedVector2Array()
			px.resize(pts.size())
			for i in pts.size():
				var q: Vector2 = to_px.call(pts[i])
				q.x = clampf(q.x, plot.position.x, plot.end.x)
				q.y = clampf(q.y, plot.position.y, plot.end.y)
				px[i] = q
			draw_polyline(px, s["color"], s["width"], true)
		elif pts.size() == 1:
			draw_circle(to_px.call(pts[0]), 3.0, s["color"])
		draw_rect(Rect2(legend_x, plot.position.y + 3, 8, 8), s["color"])
		draw_string(font, Vector2(legend_x + 11, plot.position.y + 11), name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Palette.TEXT)
		legend_x += 18 + font.get_string_size(name, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	if y_label != "":
		draw_string(font, Vector2(plot.position.x + 4, plot.end.y - 4), y_label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Palette.TEXT_DIM)


static func _fmt(v: float) -> String:
	var a := absf(v)
	if a >= 1000.0:
		return "%.0f" % v
	if a >= 10.0:
		return "%.1f" % v
	if a >= 0.1:
		return "%.2f" % v
	if a == 0.0:
		return "0"
	return StateCompare.sci(v, 1)
