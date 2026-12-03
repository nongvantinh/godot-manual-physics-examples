## OrbitCamera: right-drag to orbit, middle-drag (or Shift+right-drag) to pan,
## wheel to zoom. Left mouse is left free for demo interaction.
class_name OrbitCamera
extends Node3D

var target := Vector3.ZERO
var distance := 18.0
var yaw := 0.5
var pitch := -0.45
var min_distance := 2.0
var max_distance := 120.0
var camera: Camera3D
var _orbiting := false
var _panning := false


func _ready() -> void:
	camera = Camera3D.new()
	camera.fov = 55.0
	camera.far = 600.0
	add_child(camera)
	camera.make_current()
	_apply()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			_orbiting = mb.pressed and not mb.shift_pressed
			_panning = mb.pressed and mb.shift_pressed
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			distance = clampf(distance * 0.9, min_distance, max_distance)
			_apply()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			distance = clampf(distance * 1.1, min_distance, max_distance)
			_apply()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _orbiting:
			yaw -= mm.relative.x * 0.006
			pitch = clampf(pitch - mm.relative.y * 0.006, -1.45, 0.25)
			_apply()
		elif _panning:
			var basis := camera.global_transform.basis
			target += (-basis.x * mm.relative.x + basis.y * mm.relative.y) * distance * 0.0015
			_apply()


func _apply() -> void:
	if camera == null:
		return
	var offset := Vector3(0, 0, distance)
	offset = offset.rotated(Vector3.RIGHT, pitch).rotated(Vector3.UP, yaw)
	camera.global_position = target + offset
	camera.look_at(target, Vector3.UP)


func set_view(p_target: Vector3, p_distance: float, p_yaw_deg: float, p_pitch_deg: float) -> void:
	target = p_target
	distance = p_distance
	yaw = deg_to_rad(p_yaw_deg)
	pitch = deg_to_rad(p_pitch_deg)
	_apply()


## Projects the mouse onto a horizontal plane at height y. Returns null if parallel.
func mouse_on_plane(mouse: Vector2, y: float = 0.0) -> Variant:
	var origin := camera.project_ray_origin(mouse)
	var dir := camera.project_ray_normal(mouse)
	if absf(dir.y) < 1e-5:
		return null
	var t := (y - origin.y) / dir.y
	if t < 0.0:
		return null
	return origin + dir * t
