## VbCarView: draws a recognisable car on top of a vehicle's physics results.
## Everything here is visual only: the chassis follows the server body, and each
## wheel is placed at its suspension position (mount point minus the free
## suspension length plus the measured compression) and rotated by the steering
## angle and the accumulated wheel spin. The rays decide the physics, not these meshes.
class_name VbCarView
extends Node3D

var offset := Vector3.ZERO
var ghost := false
var _wheels: Array[Node3D] = []      ## steer pivots
var _spins: Array[Node3D] = []       ## spin nodes (children of the pivots)
var _ghost_alpha := 0.36


func _init(body_color: Color = Palette.AUTHORITATIVE, p_ghost: bool = false) -> void:
	ghost = p_ghost
	var body_mat := _mat(body_color)
	var glass_mat := _mat(Color(0.10, 0.14, 0.2) if not ghost else body_color.darkened(0.3))
	var dark_mat := _mat(Color(0.17, 0.17, 0.19) if not ghost else body_color.darkened(0.45))
	var hub_mat := _mat(Color(0.75, 0.78, 0.82) if not ghost else body_color.lightened(0.3))
	# lower body and cabin (chassis box of the physics body is 1.8 x 0.5 x 4.1 around the origin)
	_box(Vector3(1.74, 0.44, 4.1), Vector3(0.0, -0.12, 0.0), body_mat)
	_box(Vector3(1.55, 0.14, 1.2), Vector3(0.0, 0.22, -1.1), body_mat)           # bonnet
	_box(Vector3(1.5, 0.42, 1.75), Vector3(0.0, 0.38, 0.35), glass_mat)          # cabin glass
	_box(Vector3(1.46, 0.07, 1.6), Vector3(0.0, 0.62, 0.38), body_mat)           # roof
	_box(Vector3(1.9, 0.06, 0.18), Vector3(0.0, 0.08, 2.04), dark_mat)           # rear bumper
	_box(Vector3(1.9, 0.06, 0.18), Vector3(0.0, -0.25, -2.04), dark_mat)         # front splitter
	var light := _mat(Color(1.0, 0.97, 0.8), 2.0)
	var tail := _mat(Color(1.0, 0.15, 0.1), 1.5)
	for sx in [-1.0, 1.0]:
		_box(Vector3(0.3, 0.1, 0.06), Vector3(sx * 0.62, -0.02, -2.07), light)
		_box(Vector3(0.3, 0.1, 0.06), Vector3(sx * 0.62, 0.0, 2.07), tail)
	for i in 4:
		var pivot := Node3D.new()
		add_child(pivot)
		var spin := Node3D.new()
		pivot.add_child(spin)
		var tyre := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = VbVehicle.WHEEL_RADIUS
		cm.bottom_radius = VbVehicle.WHEEL_RADIUS
		cm.height = 0.26
		cm.radial_segments = 24
		tyre.mesh = cm
		tyre.material_override = dark_mat
		tyre.rotation.z = PI * 0.5
		_shadow(tyre)
		spin.add_child(tyre)
		var hub := MeshInstance3D.new()
		var hm := CylinderMesh.new()
		hm.top_radius = 0.2
		hm.bottom_radius = 0.2
		hm.height = 0.28
		hm.radial_segments = 16
		hub.mesh = hm
		hub.material_override = hub_mat
		hub.rotation.z = PI * 0.5
		_shadow(hub)
		spin.add_child(hub)
		# spokes so that the spin is visible
		for a in 3:
			var sp := MeshInstance3D.new()
			var bm := BoxMesh.new()
			bm.size = Vector3(0.30, 0.05, 0.54)
			sp.mesh = bm
			sp.material_override = hub_mat
			sp.rotation.x = a * PI / 3.0
			_shadow(sp)
			spin.add_child(sp)
		_wheels.append(pivot)
		_spins.append(spin)
		pivot.position = _wheel_pos(i, 0.0)


## Wheel centre in chassis space: mount point minus the free travel plus the compression;
## drawn 0.1 m outside the physical mount so the tyres show beside the body.
func _wheel_pos(i: int, comp: float) -> Vector3:
	var m: Vector3 = VbVehicle.MOUNTS[i]
	return Vector3(m.x + signf(m.x) * 0.1, m.y - (VbVehicle.REST_LEN - comp), m.z)


func _mat(c: Color, emission: float = 0.0) -> StandardMaterial3D:
	if ghost:
		c.a = _ghost_alpha
		return SceneKit.material(c, true)
	return SceneKit.material(c, false, emission)


func _shadow(m: GeometryInstance3D) -> void:
	if ghost:
		m.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _box(size: Vector3, pos: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.position = pos
	mi.material_override = mat
	_shadow(mi)
	add_child(mi)


## Copies the chassis transform from the world and poses the wheels from the vehicle's last tick.
func sync(world: SimWorld, veh: VbVehicle) -> void:
	if world == null or world.freed:
		return
	var xf := world.get_xform(veh.body)
	xf.origin += offset
	transform = xf
	var steer := deg_to_rad(veh.steer_deg)
	for i in 4:
		var pivot := _wheels[i]
		pivot.position = _wheel_pos(i, veh.compression[i])
		pivot.rotation = Vector3(0, -steer if i < 2 else 0.0, 0)
		_spins[i].rotation = Vector3(-fposmod(veh.wheel_spin[i], TAU), 0, 0)
