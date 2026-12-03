## Trail: draws polylines and markers in 3D with an ImmediateMesh.
## Used for trajectories (predicted vs actual), history paths and debug shapes.
class_name Trail
extends MeshInstance3D

var _im := ImmediateMesh.new()
var _lines: Array = []   ## [{points: PackedVector3Array, color: Color}]
var _marks: Array = []   ## [{pos: Vector3, color: Color, size: float}]


func _init() -> void:
	mesh = _im
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = false
	material_override = m


func clear() -> void:
	_lines.clear()
	_marks.clear()


func add_line(points: PackedVector3Array, color: Color) -> void:
	if points.size() >= 2:
		_lines.append({"points": points, "color": color})


## Small 3-axis cross marker.
func add_mark(pos: Vector3, color: Color, size: float = 0.25) -> void:
	_marks.append({"pos": pos, "color": color, "size": size})


func add_box_outline(center: Vector3, half: Vector3, color: Color) -> void:
	var c := [
		Vector3(-1, -1, -1), Vector3(1, -1, -1), Vector3(1, 1, -1), Vector3(-1, 1, -1),
		Vector3(-1, -1, 1), Vector3(1, -1, 1), Vector3(1, 1, 1), Vector3(-1, 1, 1)]
	var edges := [[0, 1], [1, 2], [2, 3], [3, 0], [4, 5], [5, 6], [6, 7], [7, 4], [0, 4], [1, 5], [2, 6], [3, 7]]
	for e in edges:
		add_line(PackedVector3Array([center + c[e[0]] * half, center + c[e[1]] * half]), color)


func commit() -> void:
	_im.clear_surfaces()
	if _lines.is_empty() and _marks.is_empty():
		return
	_im.surface_begin(Mesh.PRIMITIVE_LINES)
	for l in _lines:
		var pts: PackedVector3Array = l["points"]
		for i in pts.size() - 1:
			_im.surface_set_color(l["color"])
			_im.surface_add_vertex(pts[i])
			_im.surface_set_color(l["color"])
			_im.surface_add_vertex(pts[i + 1])
	for m in _marks:
		var p: Vector3 = m["pos"]
		var s: float = m["size"]
		for axis in [Vector3.RIGHT, Vector3.UP, Vector3.BACK]:
			_im.surface_set_color(m["color"])
			_im.surface_add_vertex(p - axis * s)
			_im.surface_set_color(m["color"])
			_im.surface_add_vertex(p + axis * s)
	_im.surface_end()
