## WorldView: renders the bodies of a SimWorld with MeshInstance3D nodes.
##
## Rendering is completely decoupled from simulation: the view only READS body
## transforms from PhysicsServer3D after the demo has stepped. Several views can
## show the same world, and one scene can show several worlds side by side
## (`offset`) or overlaid (`ghost` = translucent, e.g. predicted vs authoritative).
class_name WorldView
extends Node3D

var world: SimWorld
var ghost := false
var color_override: Variant = null   ## Color or null
var alpha := 0.35
var offset := Vector3.ZERO
var hide_static := false
var hidden_tags: Array[String] = []
var _instances: Array = []           ## per body: Node3D (root with child meshes) or null
static var _mesh_cache: Dictionary = {}


static func create(p_world: SimWorld, parent: Node, opts: Dictionary = {}) -> WorldView:
	var v := WorldView.new()
	v.world = p_world
	v.ghost = opts.get("ghost", false)
	v.color_override = opts.get("color", null)
	v.alpha = opts.get("alpha", 0.35)
	v.offset = opts.get("offset", Vector3.ZERO)
	v.hide_static = opts.get("hide_static", false)
	for t in opts.get("hidden_tags", []):
		v.hidden_tags.append(t)
	v.name = "View_" + p_world.label
	parent.add_child(v)
	v.rebuild()
	return v


func rebuild() -> void:
	for n in _instances:
		if n:
			n.queue_free()
	_instances.clear()
	if world == null or world.freed:
		return
	for i in world.bodies.size():
		var info: Dictionary = world.body_info[i]
		var is_static: bool = info["mode"] == PhysicsServer3D.BODY_MODE_STATIC
		if (hide_static and is_static) or hidden_tags.has(info["tag"]):
			_instances.append(null)
			continue
		var root := Node3D.new()
		var color: Color = color_override if color_override != null else info["color"]
		if ghost:
			color.a = alpha
		var mat := SceneKit.material(color, ghost)
		for s in info["shapes"]:
			var mi := MeshInstance3D.new()
			mi.mesh = _mesh_for(s["kind"], s["size"])
			mi.transform = s["xform"]
			mi.material_override = mat
			if ghost:
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(mi)
		add_child(root)
		_instances.append(root)
	sync()


static func _mesh_for(kind: String, size: Vector3) -> Mesh:
	var key := "%s_%s" % [kind, size]
	if _mesh_cache.has(key):
		return _mesh_cache[key]
	var m: Mesh
	match kind:
		"box":
			var b := BoxMesh.new()
			b.size = size
			m = b
		"sphere":
			var s := SphereMesh.new()
			s.radius = size.x
			s.height = size.x * 2.0
			s.radial_segments = 24
			s.rings = 12
			m = s
		"capsule":
			var c := CapsuleMesh.new()
			c.radius = size.x
			c.height = size.y
			m = c
		"cylinder":
			var cy := CylinderMesh.new()
			cy.top_radius = size.x
			cy.bottom_radius = size.x
			cy.height = size.y
			m = cy
		_:
			m = SphereMesh.new()
	_mesh_cache[key] = m
	return m


## Copies body transforms from the physics server to the meshes.
func sync() -> void:
	if world == null or world.freed:
		return
	if _instances.size() != world.bodies.size():
		rebuild()
		return
	for i in _instances.size():
		var n: Node3D = _instances[i]
		if n:
			var xf := world.get_xform(i)
			xf.origin += offset
			n.transform = xf


## Returns the visual node for a body ordinal (to recolour/highlight it).
func node_for(i: int) -> Node3D:
	return _instances[i] if i < _instances.size() else null


func set_body_color(i: int, color: Color) -> void:
	var n := node_for(i)
	if n == null:
		return
	if ghost:
		color.a = alpha
	var mat := SceneKit.material(color, ghost)
	for c in n.get_children():
		(c as MeshInstance3D).material_override = mat


func set_body_visible(i: int, v: bool) -> void:
	var n := node_for(i)
	if n:
		n.visible = v
