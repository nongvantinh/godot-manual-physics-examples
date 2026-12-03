## DetTimeline: per-tick hash comparison strip for the running DetRun.
## One cell per tick (bucketed when there are more ticks than pixels):
##   green  A and B hashes equal        yellow  differs within the tolerance
##   red    differs beyond tolerance    dark    not compared (yet)
## The second row marks events (snapshot, restore, transfer, inject, isolate).
class_name DetTimeline
extends Control

var run: DetRun
var title := "Per-tick state hash, A vs B"

const COLORS := [Color(0.13, 0.15, 0.2), Color(0.30, 0.78, 0.45), Color(0.96, 0.80, 0.30), Color(0.95, 0.34, 0.34)]
const MARKER_COLORS := {
	"snapshot": Color(0.33, 0.72, 0.98), "restore": Color(0.25, 0.85, 0.95), "transfer": Color(1.0, 0.66, 0.24),
	"inject": Color(1.0, 0.36, 0.36), "isolate": Color(0.92, 0.45, 0.82), "batch": Color(0.62, 0.48, 0.95),
}


func _init() -> void:
	custom_minimum_size = Vector2(330, 88)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _draw() -> void:
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.05, 0.065, 0.9))
	draw_rect(Rect2(Vector2.ZERO, size), Palette.PANEL_BORDER, false, 1.0)
	draw_string(font, Vector2(8, 14), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Palette.TEXT)
	if run == null:
		return
	var plot := Rect2(8, 22, size.x - 16, 26)
	var n := run.cells.size()
	var w := int(plot.size.x)
	for px in w:
		var lo := px * n / w
		var hi := maxi(lo + 1, (px + 1) * n / w)
		var worst := 0
		var any_cmp := false
		for i in range(lo, mini(hi, n)):
			var c := run.cells[i]
			if c > 0:
				any_cmp = true
				worst = maxi(worst, c)
		draw_rect(Rect2(plot.position.x + px, plot.position.y, 1.0, plot.size.y), COLORS[worst if any_cmp else 0])
	# event markers
	for m in run.markers:
		var x := plot.position.x + float(m["tick"]) / maxf(1.0, n - 1) * plot.size.x
		var col: Color = MARKER_COLORS.get(m["kind"], Palette.TEXT)
		if m["kind"] == "batch":
			continue
		draw_line(Vector2(x, plot.position.y - 3), Vector2(x, plot.end.y + 3), col, 2.0)
	# cursor
	if not run.done:
		var cur := run.b.world.tick if run.kind != "lifecycle" else run._cycle
		var cx := plot.position.x + float(cur) / maxf(1.0, n - 1) * plot.size.x
		draw_line(Vector2(cx, plot.position.y - 2), Vector2(cx, plot.end.y + 2), Color.WHITE, 1.0)
	# first divergence
	if not run.first_div.is_empty():
		var dx := plot.position.x + float(run.first_div["tick"]) / maxf(1.0, n - 1) * plot.size.x
		draw_string(font, Vector2(clampf(dx - 36, 4, size.x - 112), plot.end.y + 15), "first divergence: tick %d" % run.first_div["tick"], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.DIVERGENCE)
		draw_polygon(PackedVector2Array([Vector2(dx - 4, plot.end.y + 5), Vector2(dx + 4, plot.end.y + 5), Vector2(dx, plot.end.y)]), PackedColorArray([Palette.DIVERGENCE]))
	else:
		draw_string(font, Vector2(8, plot.end.y + 15), "no divergence so far" if run.compared > 0 else "waiting", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.TEXT_DIM)
	var lx := 8.0
	for entry in [["equal", COLORS[1]], ["within tol.", COLORS[2]], ["differs", COLORS[3]], ["not compared", COLORS[0]]]:
		draw_rect(Rect2(lx, size.y - 17, 8, 8), entry[1])
		draw_string(font, Vector2(lx + 11, size.y - 9), entry[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Palette.TEXT_DIM)
		lx += 20 + font.get_string_size(entry[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
