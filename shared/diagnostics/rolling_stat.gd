## RollingStat: keeps the last N samples of a measurement and reports the
## instantaneous value, mean, percentiles and maximum. All diagnostics in the
## showcase are real wall-clock measurements (Time.get_ticks_usec). Nothing is
## synthesised.
class_name RollingStat
extends RefCounted

var capacity: int
var samples: PackedFloat64Array = PackedFloat64Array()
var _next: int = 0
var count: int = 0      ## total samples ever pushed
var last: float = 0.0
var total: float = 0.0  ## sum of all samples ever pushed


func _init(p_capacity: int = 240) -> void:
	capacity = p_capacity


func push(v: float) -> void:
	last = v
	count += 1
	total += v
	if samples.size() < capacity:
		samples.append(v)
	else:
		samples[_next] = v
		_next = (_next + 1) % capacity


func mean() -> float:
	if samples.is_empty():
		return 0.0
	var s := 0.0
	for v in samples:
		s += v
	return s / samples.size()


func percentile(p: float) -> float:
	if samples.is_empty():
		return 0.0
	var sorted := samples.duplicate()
	sorted.sort()
	var idx := clampi(int(round(p / 100.0 * (sorted.size() - 1))), 0, sorted.size() - 1)
	return sorted[idx]


func max_value() -> float:
	var m := 0.0
	for v in samples:
		m = maxf(m, v)
	return m


func reset() -> void:
	samples.clear()
	_next = 0
	count = 0
	last = 0.0
	total = 0.0


## "last 412 µs · avg 398 · p95 520" (values are assumed to be microseconds
## unless another unit is given).
func describe(unit: String = "µs", scale: float = 1.0, decimals: int = 0) -> String:
	if count == 0:
		return "N/A"
	var fmt := "%." + str(decimals) + "f"
	return ("last " + fmt + " %s · avg " + fmt + " · p95 " + fmt) % [last * scale, unit, mean() * scale, percentile(95) * scale]


static func fmt_usec(us: float) -> String:
	if us >= 1000.0:
		return "%.2f ms" % (us / 1000.0)
	return "%d µs" % int(us)


static func fmt_bytes(b: float) -> String:
	if b >= 1048576.0:
		return "%.2f MiB" % (b / 1048576.0)
	if b >= 1024.0:
		return "%.1f KiB" % (b / 1024.0)
	return "%d B" % int(b)
