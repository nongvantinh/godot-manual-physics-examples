## TimelineView: scrubber slider, snapshot markers, recorded-input density and the
## branch tree, drawn from a TimelineEngine. Pure presentation: it reads the
## engine and emits requests (seek / switch branch); it never changes engine state.
class_name TimelineView
extends Control

signal seek_requested(tick: int)
signal scrub_released
signal branch_clicked(id: int)

const PAD := 10.0
const LABEL_W := 66.0
const TRACK_Y := 26.0
const TRACK_H := 46.0

var engine: TimelineEngine
var ticks_per_second := 60
var _dragging := false
var _hover_tick := -1
var _density: PackedFloat32Array = PackedFloat32Array()
var _density_key := ""
var _track := Rect2()
var _rows: Array[Rect2] = []


func _init() -> void:
	custom_minimum_size = Vector2(400, 150)
	mouse_filter = Control.MOUSE_FILTER_STOP


func _max_tick() -> int:
	var m := 60
	for b in engine.branches:
		m = maxi(m, b.head())
	return m


func _x_of(t: float, max_t: float) -> float:
	return _track.position.x + clampf(t / max_t, 0.0, 1.0) * _track.size.x


func _tick_at(x: float, max_t: float) -> int:
	return int(round(clampf((x - _track.position.x) / _track.size.x, 0.0, 1.0) * max_t))


func _gui_input(event: InputEvent) -> void:
	if engine == null:
		return
	var max_t := float(_max_tick())
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if _track.grow(6.0).has_point(mb.position):
					_dragging = true
					seek_requested.emit(mini(_tick_at(mb.position.x, max_t), engine.head()))
				else:
					for i in _rows.size():
						if _rows[i].has_point(mb.position):
							branch_clicked.emit(i)
			elif _dragging:
				_dragging = false
				scrub_released.emit()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		_hover_tick = _tick_at(mm.position.x, max_t) if _track.grow(6.0).has_point(mm.position) else -1
		if _dragging:
			seek_requested.emit(mini(_tick_at(mm.position.x, max_t), engine.head()))
		queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_EXIT:
		_hover_tick = -1
		queue_redraw()


func _draw() -> void:
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.075, 0.086, 0.11, 0.94))
	draw_rect(Rect2(Vector2.ZERO, size), Palette.PANEL_BORDER, false, 1.0)
	if engine == null:
		return
	var max_t := float(_max_tick())
	_track = Rect2(PAD + LABEL_W, TRACK_Y, size.x - PAD * 2.0 - LABEL_W, TRACK_H)
	var b := engine.branch()
	var cursor := engine.cursor()
	var head := b.head()
	var secs := float(cursor) / ticks_per_second
	draw_string(font, Vector2(PAD, 16), "TIMELINE", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.ACCENT)
	draw_string(font, Vector2(PAD + 74, 16), "tick %d (%.2f s)  ·  recorded end %d  ·  snapshot every %d ticks  ·  %s" % [
		cursor, secs, head, engine.interval, engine.branch_name(engine.cur)],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Palette.TEXT)

	# --- scrubber track
	draw_rect(_track, Color(0.04, 0.05, 0.07))
	var xh := _x_of(head, max_t)
	draw_rect(Rect2(_track.position, Vector2(xh - _track.position.x, _track.size.y)), Color(0.11, 0.13, 0.17))
	var xc := _x_of(cursor, max_t)
	draw_rect(Rect2(_track.position, Vector2(xc - _track.position.x, _track.size.y)), Color(0.20, 0.17, 0.10))
	# recorded-input density (fraction of ticks with a non-zero input), per column
	var cols := maxi(8, int(_track.size.x / 3.0))
	var key := "%d:%d:%d" % [engine.cur, head, cols]
	if key != _density_key:
		_density_key = key
		_density = engine.density(b, cols)
	for i in cols:
		var tx := float(i) / cols * head
		var px := _x_of(tx, max_t)
		var pw := maxf(1.0, _x_of(float(i + 1) / cols * head, max_t) - px - 0.5)
		var hgt := _density[i] * (TRACK_H - 14.0)
		var c := Palette.AUTHORITATIVE
		c.a = 0.75 if tx <= cursor else 0.28
		if hgt > 0.0:
			draw_rect(Rect2(px, _track.end.y - 8.0 - hgt, pw, hgt), c)
	# snapshot markers
	var snaps := engine.lineage_snapshot_ticks()
	var dense: bool = snaps.size() > 0 and _track.size.x / maxf(1.0, snaps.size()) < 3.0
	var sc := Palette.CORRECTED
	if dense:
		draw_rect(Rect2(_track.position.x, _track.end.y - 6.0, xh - _track.position.x, 3.0), Color(sc.r, sc.g, sc.b, 0.55))
	else:
		for st in snaps:
			var sx := _x_of(st, max_t)
			draw_line(Vector2(sx, _track.end.y - 8.0), Vector2(sx, _track.end.y), sc, 1.5)
	# fork points on this lineage
	var bid := engine.cur
	while bid >= 0:
		var bb := engine.branches[bid]
		if bb.parent >= 0:
			var fx := _x_of(bb.fork_tick, max_t)
			draw_line(Vector2(fx, _track.position.y), Vector2(fx, _track.end.y), Palette.DIVERGENCE, 1.5)
		bid = bb.parent
	# end-of-recording cap and cursor
	draw_line(Vector2(xh, _track.position.y), Vector2(xh, _track.end.y), Palette.AUTHORITATIVE, 2.0)
	draw_line(Vector2(xc, _track.position.y - 4.0), Vector2(xc, _track.end.y + 4.0), Color.WHITE, 2.0)
	draw_colored_polygon(PackedVector2Array([Vector2(xc - 5, _track.position.y - 5), Vector2(xc + 5, _track.position.y - 5), Vector2(xc, _track.position.y + 2)]), Color.WHITE)
	draw_rect(_track, Palette.PANEL_BORDER, false, 1.0)
	if _hover_tick >= 0:
		var hx := _x_of(_hover_tick, max_t)
		draw_line(Vector2(hx, _track.position.y), Vector2(hx, _track.end.y), Color(1, 1, 1, 0.25), 1.0)
		var near := engine.find_snapshot(engine.cur, mini(_hover_tick, head))
		var txt := "tick %d" % _hover_tick
		if near != null:
			txt += "  (restore @%d, re-simulate %d)" % [near.tick, maxi(0, mini(_hover_tick, head) - near.tick)]
		draw_string(font, Vector2(clampf(hx + 6.0, _track.position.x, size.x - 220.0), _track.position.y + 12.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.TEXT)
	# time axis labels
	var step := 60 * (1 + int(max_t / 60.0 / 8.0))
	var t := 0
	while t <= int(max_t):
		var lx := _x_of(t, max_t)
		draw_string(font, Vector2(lx - 6.0, _track.end.y + 14.0), "%ds" % (t / 60), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Palette.TEXT_DIM)
		t += step
	draw_string(font, Vector2(PAD, _track.position.y + 14.0), "inputs", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.AUTHORITATIVE)
	draw_string(font, Vector2(PAD, _track.position.y + 28.0), "snapshots", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Palette.CORRECTED)

	# --- branch tree
	var top := _track.end.y + 22.0
	var n := engine.branches.size()
	var rh := minf(17.0, (size.y - top - 4.0) / maxf(1.0, n))
	_rows.clear()
	for i in n:
		var br := engine.branches[i]
		var ry := top + i * rh
		_rows.append(Rect2(PAD, ry, size.x - PAD * 2.0, rh))
		var bx0 := _x_of(br.fork_tick if br.parent >= 0 else 0, max_t)
		var bx1 := _x_of(br.head(), max_t)
		var col := Palette.TEXT_DIM
		if i == engine.cur:
			col = Palette.AUTHORITATIVE
		elif engine.ghost_enabled and i == engine.ghost_branch:
			col = Palette.PREDICTED
		draw_string(font, Vector2(PAD, ry + rh - 5.0), "main" if i == 0 else "branch %d" % i, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)
		var bar := Rect2(bx0, ry + 2.0, maxf(3.0, bx1 - bx0), rh - 5.0)
		if br.parent >= 0:
			var prow := top + br.parent * rh + rh * 0.5
			draw_line(Vector2(bx0, prow), Vector2(bx0, ry + rh * 0.5), Palette.DIVERGENCE, 1.5)
			draw_circle(Vector2(bx0, prow), 3.0, Palette.DIVERGENCE)
		draw_rect(bar, Color(col.r, col.g, col.b, 0.85 if i == engine.cur else 0.5))
		if i == engine.cur:
			draw_rect(bar, Color.WHITE, false, 1.0)
			if cursor >= br.fork_tick and cursor <= br.head():
				var cx := _x_of(cursor, max_t)
				draw_line(Vector2(cx, ry), Vector2(cx, ry + rh), Color.WHITE, 2.0)
		var label := "end %d" % br.head() if br.parent < 0 else "fork @%d  end %d" % [br.fork_tick, br.head()]
		if bar.size.x > 90.0:
			draw_string(font, Vector2(bar.position.x + 4.0, bar.end.y - 2.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.05, 0.05, 0.08) if i == engine.cur else Palette.TEXT)
		else:
			draw_string(font, Vector2(bar.end.x + 4.0, bar.end.y - 2.0), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Palette.TEXT_DIM)
