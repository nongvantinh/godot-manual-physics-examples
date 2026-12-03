## VbTrackView: draws the static test pad (ground, lanes, markings, humps, ramp)
## and follows the cones of one world. Visual only.
class_name VbTrackView
extends Node3D

const ASPHALT := Color(0.30, 0.325, 0.38)
const PAINT := Color(0.86, 0.88, 0.92)
const LANE_WIDTH := 10.0
const LANE_SHIFT := 1.75           ## lanes are centred 1.75 m right of the lane x so car and ghost both fit

var world: SimWorld
var lay: Dictionary
var ghost := false
var offset := Vector3.ZERO
var _cones: Array[MeshInstance3D] = []
var _cone_mat: StandardMaterial3D
var _cone_hit_mat: StandardMaterial3D
var _cone_ghost_mat: StandardMaterial3D
var ramp_node: Node3D
var ramp_label: Label3D
var labels_root: Node3D


## static_pad: build ground, lanes, humps and labels (only once, for the live view)
func setup(p_world: SimWorld, p_lay: Dictionary, p_ghost: bool, static_pad: bool, with_ramp: bool) -> void:
	world = p_world
	lay = p_lay
	ghost = p_ghost
	_cone_mat = SceneKit.material(Color(1.0, 0.5, 0.12), false, 0.25)
	_cone_hit_mat = SceneKit.material(Palette.DIVERGENCE, false, 0.5)
	var gc := Palette.PREDICTED
	gc.a = 0.5
	_cone_ghost_mat = SceneKit.material(gc, true)
	if static_pad:
		_build_static(with_ramp)
	var cm := CylinderMesh.new()
	cm.top_radius = 0.035
	cm.bottom_radius = VbTrack.CONE_R
	cm.height = VbTrack.CONE_H
	cm.radial_segments = 14
	for i in (lay["cones"] as Array).size():
		var mi := MeshInstance3D.new()
		mi.mesh = cm
		mi.material_override = _cone_ghost_mat if ghost else _cone_mat
		if ghost:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		_cones.append(mi)
	sync()


func sync() -> void:
	if world == null or world.freed:
		return
	var cones: Array = lay["cones"]
	for i in cones.size():
		var xf := world.get_xform(cones[i])
		xf.origin += offset
		_cones[i].transform = xf
		if not ghost:
			_cones[i].material_override = _cone_hit_mat if VbTrack.cone_is_hit(world, lay, i) else _cone_mat


func set_cones_visible(v: bool) -> void:
	for c in _cones:
		c.visible = v


# ------------------------------------------------------------- static pad ---

func _build_static(with_ramp: bool) -> void:
	var gm := BoxMesh.new()
	gm.size = VbTrack.GROUND_SIZE
	var ground := MeshInstance3D.new()
	ground.mesh = gm
	ground.position = VbTrack.GROUND_CENTER
	ground.material_override = SceneKit.material(Color(0.115, 0.13, 0.165))
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)
	var lane_mat := _flat_mat(ASPHALT)
	var paint_mat := _flat_mat(PAINT)
	var yellow_mat := _flat_mat(Color(0.98, 0.8, 0.25))
	labels_root = Node3D.new()
	add_child(labels_root)
	# lanes
	_lane(VbTrack.LANE_ACCEL_X, 25.0, -1500.0, lane_mat, paint_mat)
	_lane(VbTrack.LANE_BRAKE_X, 25.0, -150.0, lane_mat, paint_mat)
	_lane(VbTrack.SLALOM_X, 25.0, -215.0, lane_mat, paint_mat)
	_lane(VbTrack.BUMP_X, 25.0, -140.0, lane_mat, paint_mat)
	_lane(VbTrack.STAB_X, 25.0, -260.0, lane_mat, paint_mat)
	# start lines
	for lx in [VbTrack.LANE_ACCEL_X, VbTrack.LANE_BRAKE_X, VbTrack.SLALOM_X, VbTrack.BUMP_X, VbTrack.STAB_X]:
		_bar(lx + LANE_SHIFT, 0.0, LANE_WIDTH, 0.5, paint_mat)
	# straight: distance marks every 100 m
	for d in range(100, 700, 100):
		_bar(VbTrack.LANE_ACCEL_X + LANE_SHIFT, -d, LANE_WIDTH, 0.35, paint_mat)
		SceneKit.label3d(labels_root, "%d m" % d, Vector3(VbTrack.LANE_ACCEL_X - 4.5, 1.6, -d), Palette.TEXT_DIM, 40)
	SceneKit.label3d(labels_root, "0-100 km/h  and  top-speed lane", Vector3(VbTrack.LANE_ACCEL_X + LANE_SHIFT, 3.0, 8.0), Palette.TEXT, 44)
	# braking zone: bars every 10 m
	for d in range(10, 80, 10):
		_bar(VbTrack.LANE_BRAKE_X + LANE_SHIFT, -d, LANE_WIDTH, 0.25, yellow_mat if d % 20 == 0 else paint_mat)
	SceneKit.label3d(labels_root, "BRAKING ZONE  (100 km/h start)", Vector3(VbTrack.LANE_BRAKE_X + LANE_SHIFT, 3.0, 8.0), Palette.TEXT, 44)
	# slalom
	SceneKit.label3d(labels_root, "SLALOM  8 cones, 20 m", Vector3(VbTrack.SLALOM_X + LANE_SHIFT, 3.0, 8.0), Palette.TEXT, 44)
	# bump strip
	SceneKit.label3d(labels_root, "BUMP STRIP  4 humps", Vector3(VbTrack.BUMP_X + LANE_SHIFT, 3.0, 8.0), Palette.TEXT, 44)
	var hump_mat := SceneKit.material(Color(0.95, 0.78, 0.2))
	for i in (lay["bumps"] as Array).size():
		var cmesh := CylinderMesh.new()
		cmesh.top_radius = VbTrack.BUMP_R
		cmesh.bottom_radius = VbTrack.BUMP_R
		cmesh.height = VbTrack.BUMP_LEN
		cmesh.radial_segments = 96
		var mi := MeshInstance3D.new()
		mi.mesh = cmesh
		mi.material_override = hump_mat
		mi.transform = Transform3D(Basis(Vector3.BACK, PI * 0.5), Vector3(VbTrack.BUMP_X, VbTrack.BUMP_H - VbTrack.BUMP_R, VbTrack.BUMP_Z0 - i * VbTrack.BUMP_SPACING))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
	# cornering circle
	var ring := PackedVector3Array()
	for k in 129:
		var a := TAU * k / 128.0
		ring.append(VbTrack.CIRCLE_CENTER + Vector3(cos(a), 0.0, sin(a)) * VbTrack.CIRCLE_R)
	_ribbon(ring, 7.0, lane_mat, 0.03)
	var inner := PackedVector3Array()
	var outer := PackedVector3Array()
	for k in 129:
		var a2 := TAU * k / 128.0
		inner.append(VbTrack.CIRCLE_CENTER + Vector3(cos(a2), 0.0, sin(a2)) * (VbTrack.CIRCLE_R - 3.5))
		outer.append(VbTrack.CIRCLE_CENTER + Vector3(cos(a2), 0.0, sin(a2)) * (VbTrack.CIRCLE_R + 3.5))
	_ribbon(inner, 0.25, paint_mat, 0.05)
	_ribbon(outer, 0.25, paint_mat, 0.05)
	SceneKit.label3d(labels_root, "CORNERING CIRCLE  R = 30 m", VbTrack.CIRCLE_CENTER + Vector3(0, 3.0, 0), Palette.TEXT, 44)
	SceneKit.label3d(labels_root, "STEP-STEER LANE  80 km/h", Vector3(VbTrack.STAB_X + LANE_SHIFT, 3.0, 8.0), Palette.TEXT, 44)
	var bas := Basis(Vector3.RIGHT, VbTrack.RAMP_ANGLE)
	var len := 9.0
	var rm := BoxMesh.new()
	rm.size = Vector3(5.0, 0.6, len)
	var mi2 := MeshInstance3D.new()
	mi2.mesh = rm
	mi2.material_override = SceneKit.material(Palette.KINEMATIC)
	mi2.transform = Transform3D(bas, Vector3(VbTrack.RAMP_X, 0.0, VbTrack.RAMP_Z) + bas * Vector3(0.0, -0.3, -len * 0.5))
	add_child(mi2)
	ramp_node = mi2
	ramp_label = SceneKit.label3d(labels_root, "JUMP RAMP", Vector3(VbTrack.RAMP_X, 3.0, VbTrack.RAMP_Z + 8.0), Palette.TEXT, 44)
	set_ramp_visible(with_ramp)


func set_ramp_visible(v: bool) -> void:
	if ramp_node:
		ramp_node.visible = v
		ramp_label.visible = v


func _flat_mat(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = 0.9
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _lane(x: float, z_from: float, z_to: float, lane_mat: Material, paint_mat: Material) -> void:
	var cx := x + LANE_SHIFT
	_ribbon(PackedVector3Array([Vector3(cx, 0, z_from), Vector3(cx, 0, z_to)]), LANE_WIDTH, lane_mat, 0.03)
	for sx in [-1.0, 1.0]:
		var ex: float = cx + sx * (LANE_WIDTH * 0.5 - 0.15)
		_ribbon(PackedVector3Array([Vector3(ex, 0, z_from), Vector3(ex, 0, z_to)]), 0.18, paint_mat, 0.05)


func _bar(cx: float, z: float, width: float, depth: float, mat: Material) -> void:
	_ribbon(PackedVector3Array([Vector3(cx, 0, z + depth * 0.5), Vector3(cx, 0, z - depth * 0.5)]), width, mat, 0.06)


## A flat ribbon of a given width along a polyline, lifted to height y.
func _ribbon(pts: PackedVector3Array, width: float, mat: Material, y: float) -> void:
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP, mat)
	for i in pts.size():
		var a: Vector3 = pts[maxi(i - 1, 0)]
		var b: Vector3 = pts[mini(i + 1, pts.size() - 1)]
		var dir := (b - a)
		dir.y = 0.0
		dir = dir.normalized()
		var side := Vector3(-dir.z, 0.0, dir.x) * width * 0.5
		var p: Vector3 = pts[i]
		im.surface_set_normal(Vector3.UP)
		im.surface_add_vertex(Vector3(p.x - side.x, y, p.z - side.z))
		im.surface_set_normal(Vector3.UP)
		im.surface_add_vertex(Vector3(p.x + side.x, y, p.z + side.z))
	im.surface_end()
	var mi := MeshInstance3D.new()
	mi.mesh = im
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
