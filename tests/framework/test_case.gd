## TestCase: base class for every automated test in the showcase.
## Each method named test_* is run by tests/run_tests.gd. A method may `await`.
## After every test the runner checks that SimWorld's live RID counters are back
## at their pre-test values; a test that leaks physics resources fails.
##
## Record measured evidence with `metric(name, value)`; it is written to the JSON
## report next to the pass/fail result.
class_name TestCase
extends RefCounted

var tree: SceneTree
var failures: Array[String] = []
var metrics: Dictionary = {}
var notes: Array[String] = []
## Verified engine limitations that are documented, not hidden. Reported
## separately; they do not fail the run.
var known_issues: Array[String] = []
## Set true in a test that intentionally keeps resources alive across tests.
var allow_leaks := false


func check(cond: bool, msg: String) -> bool:
	if not cond:
		failures.append(msg)
	return cond


func check_eq(a: Variant, b: Variant, msg: String) -> bool:
	if a != b:
		failures.append("%s (expected %s, got %s)" % [msg, str(b), str(a)])
		return false
	return true


func check_near(a: float, b: float, tol: float, msg: String) -> bool:
	if absf(a - b) > tol:
		failures.append("%s (expected %s ± %s, got %s)" % [msg, b, tol, a])
		return false
	return true


func check_lt(a: float, b: float, msg: String) -> bool:
	if not (a < b):
		failures.append("%s (%s is not < %s)" % [msg, a, b])
		return false
	return true


func check_gt(a: float, b: float, msg: String) -> bool:
	if not (a > b):
		failures.append("%s (%s is not > %s)" % [msg, a, b])
		return false
	return true


func fail(msg: String) -> void:
	failures.append(msg)


func known_issue(text: String) -> void:
	known_issues.append(text)


func metric(name: String, value: Variant) -> void:
	metrics[name] = value


func note(text: String) -> void:
	notes.append(text)


## Waits n rendered/idle frames (for scene tests).
func frames(n: int = 1) -> void:
	for i in n:
		await tree.process_frame


## Instantiates a scene under the root, waits `wait` frames, and returns it.
func open_scene(path: String, wait: int = 3) -> Node:
	var packed := load(path) as PackedScene
	if packed == null:
		fail("could not load scene " + path)
		return null
	var inst := packed.instantiate()
	var script := inst.get_script() as Script
	if script == null or not script.can_instantiate():
		fail("scene root script failed to load/compile: " + path)
	tree.root.add_child(inst)
	await frames(wait)
	return inst


## Frees a scene opened with open_scene and waits for deferred frees.
func close_scene(inst: Node) -> void:
	if is_instance_valid(inst):
		inst.queue_free()
	await frames(2)
