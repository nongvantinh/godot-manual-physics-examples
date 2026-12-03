## SceneKit: builds the common 3D stage (environment, light, grid, camera) so
## every demo looks consistent without duplicating boilerplate.
class_name SceneKit
extends RefCounted


static func add_environment(parent: Node, sun_angle: Vector3 = Vector3(-55, -35, 0)) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Palette.BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.55, 0.6, 0.7)
	env.ambient_light_energy = 0.55
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.glow_enabled = true
	env.glow_intensity = 0.35
	env.fog_enabled = true
	env.fog_light_color = Palette.BG
	env.fog_density = 0.008
	var we := WorldEnvironment.new()
	we.environment = env
	parent.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = sun_angle
	sun.light_energy = 1.15
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 80.0
	parent.add_child(sun)


## A subtle reference grid on the XZ plane at height y.
static func add_grid(parent: Node, half_extent: int = 20, y: float = 0.002, step: float = 1.0) -> MeshInstance3D:
	var im := ImmediateMesh.new()
	var mi := MeshInstance3D.new()
	mi.mesh = im
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.28, 0.31, 0.38, 0.55)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mi.material_override = mat
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for i in range(-half_extent, half_extent + 1):
		var c := i * step
		im.surface_add_vertex(Vector3(c, y, -half_extent * step))
		im.surface_add_vertex(Vector3(c, y, half_extent * step))
		im.surface_add_vertex(Vector3(-half_extent * step, y, c))
		im.surface_add_vertex(Vector3(half_extent * step, y, c))
	im.surface_end()
	parent.add_child(mi)
	return mi


static func add_orbit_camera(parent: Node, target: Vector3, distance: float, yaw_deg: float = 30.0, pitch_deg: float = -28.0) -> OrbitCamera:
	var cam := OrbitCamera.new()
	cam.target = target
	cam.distance = distance
	cam.yaw = deg_to_rad(yaw_deg)
	cam.pitch = deg_to_rad(pitch_deg)
	parent.add_child(cam)
	return cam


static func material(color: Color, ghost: bool = false, emission: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.62
	if ghost:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.albedo_color.a = color.a if color.a < 1.0 else 0.35
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.no_depth_test = false
	if emission > 0.0:
		m.emission_enabled = true
		m.emission = color
		m.emission_energy_multiplier = emission
	return m


static func unshaded(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	m.vertex_color_use_as_albedo = true
	if color.a < 1.0:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m


static func label3d(parent: Node, text: String, pos: Vector3, color: Color = Palette.TEXT, size: int = 48) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.position = pos
	l.modulate = color
	l.font_size = size
	l.pixel_size = 0.006
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.outline_size = 8
	l.outline_modulate = Color(0, 0, 0, 0.8)
	parent.add_child(l)
	return l
