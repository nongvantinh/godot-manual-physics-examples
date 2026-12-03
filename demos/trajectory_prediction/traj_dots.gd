## TrajDots: a row of small unshaded spheres (one MultiMesh draw call) used to
## draw a trajectory with one dot per physics tick. Each dot has its own size
## and colour, so tick marks and "this is where the path diverged" are easy.
class_name TrajDots
extends MultiMeshInstance3D

const CAPACITY := 1400


func _init() -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	sphere.radial_segments = 10
	sphere.rings = 5
	mm.mesh = sphere
	mm.instance_count = CAPACITY
	mm.visible_instance_count = 0
	multimesh = mm
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	material_override = mat


## Draw over everything (used for the real path so it stays visible on top of the prediction).
func set_on_top() -> void:
	var m := material_override as StandardMaterial3D
	m.no_depth_test = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA   # drawn after the opaque pass, so it lands on top
	m.render_priority = 2


func clear() -> void:
	multimesh.visible_instance_count = 0


## points / radii / colors must have the same length.
func set_dots(points: Array, radii: Array, colors: Array) -> void:
	var n := mini(points.size(), CAPACITY)
	multimesh.visible_instance_count = n
	for i in n:
		var r: float = radii[i]
		multimesh.set_instance_transform(i, Transform3D(Basis().scaled(Vector3.ONE * r), points[i]))
		multimesh.set_instance_color(i, colors[i])
