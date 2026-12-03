## DetGrid: the results matrix: scenarios (rows) x comparisons (columns).
## Colours: green EXACT, yellow TOLERANCE, red MISMATCH, grey UNSUPPORTED,
## dark = not run yet. A small dot marks cells whose divergence is expected
## (space_clone_state is PARTIAL by design). Click a cell to run it.
class_name DetGrid
extends Control

signal cell_clicked(scenario: String, kind: String)

const SHORT := {
	"falling": "Falling", "stacks": "Stacks", "balls_box": "Balls in box", "friction": "Friction",
	"restitution": "Restitution", "pendulum": "Joints", "sleeping": "Sleeping", "platform": "Platform",
	"character": "Character", "queries": "Queries", "contacts": "Contacts", "areas": "Areas", "lifecycle": "Pool",
}
const COLORS := {
	-1: Color(0.13, 0.15, 0.2),
	StateCompare.Result.EXACT: Color(0.30, 0.78, 0.45),
	StateCompare.Result.TOLERANCE: Color(0.96, 0.80, 0.30),
	StateCompare.Result.MISMATCH: Color(0.95, 0.34, 0.34),
	StateCompare.Result.UNSUPPORTED: Color(0.45, 0.48, 0.55),
}
const LETTER := {-1: "", 0: "E", 1: "T", 2: "M", 3: "U"}

const LABEL_W := 92.0
const CELL_W := 28.0
const CELL_H := 14.0
const HEAD_H := 30.0

var results: Dictionary = {}     ## "scenario|kind" -> {result:int, text:String}
var selected: String = ""         ## "scenario|kind"
var running: String = ""          ## cell currently being computed


func _init() -> void:
	custom_minimum_size = Vector2(LABEL_W + CELL_W * DetRun.KINDS.size() + 4, HEAD_H + CELL_H * DetScenarios.IDS.size() + 32)
	mouse_filter = Control.MOUSE_FILTER_STOP


func set_result(scenario: String, kind: String, result: int, text: String) -> void:
	results["%s|%s" % [scenario, kind]] = {"result": result, "text": text}
	queue_redraw()


func clear_results() -> void:
	results.clear()
	queue_redraw()


func counts() -> Dictionary:
	var c := {0: 0, 1: 0, 2: 0, 3: 0}
	for k in results:
		c[results[k]["result"]] += 1
	return c


func _cell_at(p: Vector2) -> Vector2i:
	var cx := int((p.x - LABEL_W) / CELL_W)
	var cy := int((p.y - HEAD_H) / CELL_H)
	if p.x < LABEL_W or p.y < HEAD_H or cx >= DetRun.KINDS.size() or cy >= DetScenarios.IDS.size():
		return Vector2i(-1, -1)
	return Vector2i(cx, cy)


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb and mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
		var c := _cell_at(mb.position)
		if c.x >= 0:
			cell_clicked.emit(DetScenarios.IDS[c.y], DetRun.KINDS[c.x])


func _get_tooltip(at_position: Vector2) -> String:
	var c := _cell_at(at_position)
	if c.x < 0:
		return ""
	var scn: String = DetScenarios.IDS[c.y]
	var kind: String = DetRun.KINDS[c.x]
	var r: Dictionary = results.get("%s|%s" % [scn, kind], {})
	var head := "%s  x  %s" % [DetScenarios.INFO[scn]["name"], DetRun.KIND_INFO[kind]["name"]]
	if r.is_empty():
		return head + "\nnot run yet (click to run)"
	return head + "\n" + r["text"]


func _draw() -> void:
	var font := get_theme_default_font()
	for i in DetRun.KINDS.size():
		var k: String = DetRun.KINDS[i]
		draw_string(font, Vector2(LABEL_W + i * CELL_W + 1, HEAD_H - 4), DetRun.KIND_INFO[k]["short"], HORIZONTAL_ALIGNMENT_LEFT, CELL_W, 9, Palette.TEXT_DIM)
	for r in DetScenarios.IDS.size():
		var scn: String = DetScenarios.IDS[r]
		var y := HEAD_H + r * CELL_H
		draw_string(font, Vector2(2, y + CELL_H - 4), SHORT[scn], HORIZONTAL_ALIGNMENT_LEFT, LABEL_W - 4, 11, Palette.TEXT)
		for c in DetRun.KINDS.size():
			var kind: String = DetRun.KINDS[c]
			var key := "%s|%s" % [scn, kind]
			var res: int = results[key]["result"] if results.has(key) else -1
			var rect := Rect2(LABEL_W + c * CELL_W + 1, y + 1, CELL_W - 2, CELL_H - 2)
			draw_rect(rect, COLORS[res])
			if LETTER[res] != "":
				draw_string(font, Vector2(rect.position.x + 9, rect.position.y + 11), LETTER[res], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(0.05, 0.06, 0.08))
			if kind == "clone_partial":
				draw_circle(Vector2(rect.end.x - 3, rect.position.y + 3), 1.6, Color(0.05, 0.06, 0.08, 0.8))
			if key == running:
				draw_rect(rect.grow(1), Color.WHITE, false, 1.5)
			elif key == selected:
				draw_rect(rect.grow(1), Palette.ACCENT, false, 1.5)
	var yy := HEAD_H + DetScenarios.IDS.size() * CELL_H + 12
	draw_string(font, Vector2(2, yy + 12), "dot = space_clone_state (PARTIAL by design). Click a cell to run it.", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Palette.TEXT_DIM)
	var cnt := counts()
	var lx := 2.0
	for e in [["E exact", 0], ["T tolerance", 1], ["M mismatch", 2], ["U unsupp.", 3]]:
		draw_rect(Rect2(lx, yy - 8, 8, 8), COLORS[e[1]])
		draw_string(font, Vector2(lx + 11, yy), "%s %d" % [e[0], cnt[e[1]]], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Palette.TEXT_DIM)
		lx += 22 + font.get_string_size("%s %d" % [e[0], cnt[e[1]]], HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
