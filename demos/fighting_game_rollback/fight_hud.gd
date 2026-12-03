## FightHud: the big readable 2D overlay drawn between the shell's side
## panels: health bars, round timer, banners and the rollback timeline strip.
## It only draws the dictionary main.gd hands it (`data`); it owns no state.
class_name FightHud
extends Control

const WINDOW := 120                 ## ticks shown in the timeline strip
const LEFT_MARGIN := 316.0
const RIGHT_MARGIN := 366.0
const TOP := 76.0
const BOTTOM := 96.0

var data: Dictionary = {}
var strip_visible := true
var _font: Font


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


func _ready() -> void:
	_font = ThemeDB.fallback_font


func _text(pos: Vector2, s: String, size: int, color: Color, align := HORIZONTAL_ALIGNMENT_LEFT, width := -1.0) -> void:
	draw_string(_font, pos + Vector2(1, 1), s, align, width, size, Color(0, 0, 0, 0.7))
	draw_string(_font, pos, s, align, width, size, color)


func _draw() -> void:
	if data.is_empty():
		return
	var x0 := LEFT_MARGIN
	var x1 := size.x - RIGHT_MARGIN
	_draw_bars(x0, x1)
	_draw_banner(x0, x1)
	if strip_visible:
		_draw_strip(x0, x1)


# ------------------------------------------------------------ health bars ---

func _draw_bars(x0: float, x1: float) -> void:
	var mid := (x0 + x1) * 0.5
	var timer_w := 110.0
	var bar_w := (x1 - x0 - timer_w - 24.0) * 0.5
	var y := TOP + 24.0
	var names: Array = data["names"]
	var hp: Array = data["health"]
	var conf_hp: Array = data["confirmed_health"]
	var lag: Array = data["health_lag"]
	for i in 2:
		var bx: float = x0 if i == 0 else x1 - bar_w
		var r := Rect2(bx, y, bar_w, 26)
		draw_rect(Rect2(r.position - Vector2(2, 2), r.size + Vector2(4, 4)), Color(0, 0, 0, 0.75))
		draw_rect(r, Color(0.14, 0.16, 0.2))
		var f_lag: float = clampf(float(lag[i]) / FightSim.MAX_HEALTH, 0.0, 1.0)
		var f_conf: float = clampf(float(conf_hp[i]) / FightSim.MAX_HEALTH, 0.0, 1.0)
		var f_now: float = clampf(float(hp[i]) / FightSim.MAX_HEALTH, 0.0, 1.0)
		_bar_segment(r, i, 0.0, f_lag, Color(1.0, 0.9, 0.5, 0.85))          # recent-damage trail
		var col := Palette.CORRECTED if f_conf > 0.5 else (Palette.AUTHORITATIVE if f_conf > 0.25 else Palette.DIVERGENCE)
		_bar_segment(r, i, 0.0, minf(f_conf, f_now), col)
		if f_now < f_conf:                                                   # damage not yet confirmed
			_bar_segment(r, i, f_now, f_conf, Palette.PREDICTED.darkened(0.25))
		elif f_now > f_conf:
			_bar_segment(r, i, f_conf, f_now, Palette.PREDICTED)
		var label := "%d" % hp[i]
		if f_now != f_conf:
			label += "  (confirmed %d)" % conf_hp[i]
		_text(Vector2(r.position.x + 8, r.position.y + 19), label, 15, Color.WHITE)
		var align := HORIZONTAL_ALIGNMENT_LEFT if i == 0 else HORIZONTAL_ALIGNMENT_RIGHT
		var tx: float = r.position.x if i == 0 else r.end.x
		_text(Vector2(tx - (0.0 if i == 0 else bar_w), y - 6.0), str(names[i]), 15, Palette.TEXT, align, bar_w if i == 1 else -1.0)
		var sub: String = data["sub"][i]
		var sub_col: Color = data["sub_color"][i]
		_text(Vector2(tx - (0.0 if i == 0 else bar_w), y + 46.0), sub, 12, sub_col, align, bar_w if i == 1 else -1.0)
	# timer
	var tr := Rect2(mid - timer_w * 0.5, y - 4, timer_w, 34)
	draw_rect(tr, Color(0.05, 0.06, 0.08, 0.85))
	draw_rect(tr, Palette.PANEL_BORDER, false, 1.5)
	_text(Vector2(tr.position.x, tr.position.y + 26), str(data["timer_text"]), 26, Palette.TEXT, HORIZONTAL_ALIGNMENT_CENTER, tr.size.x)


func _bar_segment(r: Rect2, i: int, f0: float, f1: float, color: Color) -> void:
	if f1 <= f0:
		return
	var w := r.size.x
	var seg: Rect2
	if i == 0:
		seg = Rect2(r.position.x + w * f0, r.position.y, w * (f1 - f0), r.size.y)
	else:
		seg = Rect2(r.end.x - w * f1, r.position.y, w * (f1 - f0), r.size.y)
	draw_rect(seg, color)


func _draw_banner(x0: float, x1: float) -> void:
	var mid := (x0 + x1) * 0.5
	var big: String = data.get("banner", "")
	if big != "":
		_text(Vector2(x0, TOP + 150.0), big, 54, data.get("banner_color", Palette.TEXT), HORIZONTAL_ALIGNMENT_CENTER, x1 - x0)
	var fz: String = data.get("freeze_note", "")
	if fz != "":
		var wf := x1 - x0
		draw_rect(Rect2(x0 + 30, TOP + 128.0, wf - 60, 28), Color(0.03, 0.12, 0.16, 0.8))
		_text(Vector2(x0 + 30, TOP + 148.0), fz, 15, Palette.PREDICTED, HORIZONTAL_ALIGNMENT_CENTER, wf - 60)
	var rb: String = data.get("rollback_banner", "")
	if rb != "":
		var a: float = data.get("rollback_alpha", 1.0)
		var c: Color = Palette.DIVERGENCE
		c.a = a
		var w := x1 - x0
		draw_rect(Rect2(x0 + 40, TOP + 188.0, w - 80, 30), Color(0.25, 0.04, 0.05, 0.6 * a))
		_text(Vector2(x0 + 40, TOP + 209.0), rb, 16, c, HORIZONTAL_ALIGNMENT_CENTER, w - 80)
	var cap: String = data.get("scenario_title", "")
	if cap != "":
		_text(Vector2(x0, TOP + 106.0), cap, 17, Palette.ACCENT, HORIZONTAL_ALIGNMENT_CENTER, x1 - x0)
	if mid < 0.0:
		return


# --------------------------------------------------------- rollback strip ---

func _draw_strip(x0: float, x1: float) -> void:
	var now: int = data["tick"]
	var h := 104.0
	var y0 := size.y - BOTTOM - h
	var w := x1 - x0
	draw_rect(Rect2(x0 - 6, y0 - 4, w + 12, h + 4), Color(0.04, 0.05, 0.07, 0.82))
	draw_rect(Rect2(x0 - 6, y0 - 4, w + 12, h + 4), Palette.PANEL_BORDER, false, 1.0)
	_text(Vector2(x0, y0 + 12), "ROLLBACK TIMELINE  ·  last %d ticks" % WINDOW, 12, Palette.ACCENT)
	var stats: String = data["strip_stats"]
	_text(Vector2(x0, y0 + 12), stats, 12, Palette.TEXT_DIM, HORIZONTAL_ALIGNMENT_RIGHT, w)
	var cw := w / WINDOW
	var first := now - WINDOW + 1
	var ry := y0 + 28.0
	var infos: Array = data["strip"]            # per tick in window: {c, r}
	for i in WINDOW:
		var t := first + i
		if t < 0 or i >= infos.size():
			continue
		var inf: Dictionary = infos[i]
		var cx := x0 + i * cw
		var col := Palette.CORRECTED.darkened(0.45) if inf["c"] else Palette.PREDICTED.darkened(0.1)
		draw_rect(Rect2(cx, ry, cw - 1.0, 24.0), col)
		if inf["r"] > 0:
			var rc := Palette.DIVERGENCE
			rc = rc.darkened(0.0 if inf["r"] > 1 else 0.15)
			draw_rect(Rect2(cx, ry + 26.0, cw - 1.0, 12.0), rc)
	# rollback brackets: from the restored tick to the tick at which it happened
	for rb in data["rollbacks"]:
		var fi: int = int(rb["from"]) - first
		var ai: int = int(rb["at"]) - first
		if ai < 0:
			continue
		var xa := x0 + clampf(fi, 0, WINDOW) * cw
		var xb := x0 + clampf(ai, 0, WINDOW) * cw
		draw_line(Vector2(xa, ry - 4), Vector2(xb, ry - 4), Palette.DIVERGENCE, 2.0)
		draw_line(Vector2(xa, ry - 8), Vector2(xa, ry + 40), Palette.DIVERGENCE, 1.5)
		draw_line(Vector2(xb, ry - 4), Vector2(xb - 4, ry - 9), Palette.DIVERGENCE, 2.0)
		draw_line(Vector2(xb, ry - 4), Vector2(xb - 4, ry + 1), Palette.DIVERGENCE, 2.0)
	# event markers
	var ey := ry + 52.0
	for e in data["event_marks"]:
		var ei: int = int(e["tick"]) - first
		if ei < 0 or ei >= WINDOW:
			continue
		var c := Vector2(x0 + (ei + 0.5) * cw, ey)
		var ec: Color = e["color"]
		draw_colored_polygon(PackedVector2Array([c + Vector2(0, -6), c + Vector2(6, 0), c + Vector2(0, 6), c + Vector2(-6, 0)]), ec)
		if e["rolled"]:
			draw_line(c + Vector2(-5, -5), c + Vector2(5, 5), Color.BLACK, 2.0)
			draw_line(c + Vector2(-5, 5), c + Vector2(5, -5), Color.BLACK, 2.0)
	# frontier + now
	var fx := x0 + clampf(float(data["conf_through"] - first + 1), 0.0, WINDOW) * cw
	draw_line(Vector2(fx, ry - 2), Vector2(fx, ry + 40), Color.WHITE, 2.0)
	var nx := x0 + WINDOW * cw
	draw_line(Vector2(nx, ry - 2), Vector2(nx, ry + 40), Palette.AUTHORITATIVE, 2.0)
	# legend
	var ly := y0 + h - 10.0
	var lx := x0
	for item in [
		[Palette.CORRECTED.darkened(0.45), "confirmed"],
		[Palette.PREDICTED.darkened(0.1), "speculative (P2 predicted)"],
		[Palette.DIVERGENCE, "re-simulated"],
		[Palette.PREDICTED, "spec. hit"],
		[Palette.CORRECTED, "confirmed hit"],
		[Palette.DIVERGENCE, "rolled-back hit (x)"],
		[Color.WHITE, "confirmed frontier"],
		[Palette.AUTHORITATIVE, "now"],
	]:
		draw_rect(Rect2(lx, ly - 9, 10, 10), item[0])
		_text(Vector2(lx + 14, ly), item[1], 11, Palette.TEXT_DIM)
		lx += 24.0 + float(String(item[1]).length()) * 5.5
