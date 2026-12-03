## Headless test runner.
##   godot --headless --path . -s res://tests/run_tests.gd -- [--filter=text] [--json=path] [--list]
## Discovers res://tests/**/test_*.gd and res://demos/*/tests/test_*.gd, runs
## every test_* method, checks physics-resource leaks after each test, prints a
## summary, optionally writes a JSON report, and exits non-zero on any failure.
## Normally invoked through tools/run_tests.sh.
extends SceneTree

var filter := ""
var json_path := ""
var list_only := false
var results: Array = []


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--filter="):
			filter = a.substr(9)
		elif a.begins_with("--json="):
			json_path = a.substr(7)
		elif a == "--list":
			list_only = true
	_run.call_deferred()


func _discover() -> Array[String]:
	var files: Array[String] = []
	_scan("res://tests", files)
	var demos := DirAccess.open("res://demos")
	if demos:
		for d in demos.get_directories():
			_scan("res://demos/%s/tests" % d, files)
	files.sort()
	return files


func _scan(dir_path: String, out: Array[String]) -> void:
	var d := DirAccess.open(dir_path)
	if d == null:
		return
	for f in d.get_files():
		if f.begins_with("test_") and f.ends_with(".gd"):
			out.append(dir_path.path_join(f))
	for sub in d.get_directories():
		if sub != "framework":
			_scan(dir_path.path_join(sub), out)


func _run() -> void:
	var files := _discover()
	var t_start := Time.get_ticks_msec()
	var passed := 0
	var failed := 0
	var known_total := 0
	print("== Godot manual physics showcase test run ==")
	print("engine: %s   backend: %s" % [Engine.get_version_info().string, ProjectSettings.get_setting("physics/3d/physics_engine")])
	for path in files:
		var script := load(path) as GDScript
		if script == null or not script.can_instantiate():
			print("LOAD-FAIL  ", path)
			results.append({"file": path, "test": "<load>", "status": "fail", "ms": 0, "failures": ["script failed to load"]})
			failed += 1
			continue
		var methods: Array[String] = []
		for m in script.get_script_method_list():
			var n: String = m["name"]
			if n.begins_with("test_") and not methods.has(n):
				methods.append(n)
		for m in methods:
			var id := "%s::%s" % [path.get_file().get_basename(), m]
			if filter != "" and not (path + "::" + m).contains(filter):
				continue
			if list_only:
				print(id)
				continue
			var t: TestCase = script.new()
			t.tree = self
			var before := SimWorld.lifecycle_counts()
			var t0 := Time.get_ticks_usec()
			await t.call(m)
			# Let queued frees (scene tests) complete before leak accounting.
			await process_frame
			await process_frame
			var ms := (Time.get_ticks_usec() - t0) / 1000.0
			var after := SimWorld.lifecycle_counts()
			if not t.allow_leaks:
				for k in ["spaces", "bodies", "shapes", "joints", "areas"]:
					if after[k] != before[k]:
						t.failures.append("resource leak: live %s %d -> %d" % [k, before[k], after[k]])
			var ok := t.failures.is_empty()
			if ok:
				passed += 1
			else:
				failed += 1
			print("%s  %-70s %8.1f ms" % ["PASS" if ok else "FAIL", id, ms])
			for f in t.failures:
				print("        - ", f)
			for n in t.notes:
				print("        · ", n)
			for k in t.known_issues:
				print("        KNOWN ENGINE ISSUE: ", k)
				known_total += 1
			if not t.metrics.is_empty():
				print("        metrics: ", JSON.stringify(t.metrics))
			results.append({"file": path, "test": m, "status": "pass" if ok else "fail", "ms": ms, "failures": t.failures, "metrics": t.metrics, "notes": t.notes, "known_issues": t.known_issues})
	if list_only:
		quit(0)
		return
	var total_ms := Time.get_ticks_msec() - t_start
	print("== %d passed, %d failed, %d known engine issues  (%.1f s) ==" % [passed, failed, known_total, total_ms / 1000.0])
	if json_path != "":
		var report := {
			"engine": Engine.get_version_info(),
			"backend": ProjectSettings.get_setting("physics/3d/physics_engine"),
			"os": OS.get_name(), "cpu": OS.get_processor_name(), "cores": OS.get_processor_count(),
			"debug_build": OS.is_debug_build(),
			"timestamp": Time.get_datetime_string_from_system(true),
			"passed": passed, "failed": failed, "known_engine_issues": known_total, "duration_ms": total_ms,
			"results": results,
		}
		DirAccess.make_dir_recursive_absolute(json_path.get_base_dir())
		var f := FileAccess.open(json_path, FileAccess.WRITE)
		if f:
			f.store_string(JSON.stringify(report, "  "))
			f.close()
			print("report written: ", json_path)
		else:
			push_error("cannot write " + json_path)
	quit(1 if failed > 0 else 0)
