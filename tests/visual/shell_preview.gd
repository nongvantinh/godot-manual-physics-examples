## Visual fixture: a minimal demo built only from shared infrastructure. Used to
## check the DemoShell / WorldView / LineGraph look and as the smallest possible
## example of the demo pattern.
extends Node3D

var world: SimWorld
var view: WorldView
var shell: DemoShell
var graph := LineGraph.new()

func _ready() -> void:
	SceneKit.add_environment(self)
	SceneKit.add_grid(self)
	SceneKit.add_orbit_camera(self, Vector3(0, 2, 0), 16)
	shell = DemoShell.create(self, "Shell Preview", "Fixture: shared UI and a manually stepped world.", "Help text.")
	shell.reset_requested.connect(_reset)
	shell.add_section("Simulation")
	shell.add_slider("Bodies", 1, 30, 1, 10, func(_v): pass, "%d")
	shell.add_toggle("Pause", false, func(_v): pass)
	shell.add_button("Do something", func(): shell.log_event("pressed"))
	graph.title = "Top body height"
	shell.add_right(graph)
	_reset()

func _reset() -> void:
	if world:
		world.free_world()
	world = SimWorld.new("preview")
	Scenarios.ground(world, 12)
	Scenarios.box_stack(world, 8)
	Scenarios.rain(world, 10, 3)
	world.commit()
	if view:
		view.queue_free()
	view = WorldView.create(world, self)
	graph.clear_series()

func _physics_process(_d: float) -> void:
	world.step()
	view.sync()
	graph.push("y", Vector2(world.tick * SimWorld.DT, world.get_pos(8).y), Palette.ACCENT)
	shell.metric_section("World")
	shell.metric("Tick", world.tick)
	shell.metric("Step cost", RollingStat.fmt_usec(world.last_step_usec))
	shell.metric("State hash", world.state_hash(), Palette.PREDICTED)
	shell.set_status("Tick %d: stepped manually with space_step_safe" % world.tick)

func _exit_tree() -> void:
	if world:
		world.free_world()
