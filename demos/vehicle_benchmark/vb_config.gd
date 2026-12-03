## VbConfig: the player-customisable vehicle configuration (plain data).
## Everything the benchmark varies lives here; the geometry of the car (wheel
## base, wheel radius, suspension travel) is fixed in VbVehicle.
class_name VbConfig
extends RefCounted

var label := "Balanced"
var mass := 1200.0            ## kg
var com_shift := 0.0          ## m, centre of mass shifted FORWARD (+) or backward (-)
var com_height := -0.10       ## m, centre of mass height relative to the chassis origin (lower = more negative)
var power_kw := 110.0         ## peak engine power
var top_speed_kmh := 200.0    ## electronic limiter
var brake_force := 13000.0    ## N, total brake force at full pedal (60 % front / 40 % rear)
var spring_k := 35000.0       ## N/m per wheel
var damper_c := 3500.0        ## N*s/m per wheel
var tyre_mu := 1.10           ## peak tyre friction coefficient
var max_steer_deg := 32.0     ## steering lock at standstill
var steer_speed_deg := 120.0  ## steering rate, degrees per second

## Names, ranges and step sizes of the user-adjustable fields (drives the sliders).
const FIELDS := [
	{"key": "mass", "name": "Mass (kg)", "min": 800.0, "max": 2400.0, "step": 10.0, "fmt": "%.0f"},
	{"key": "com_shift", "name": "COM forward shift (m)", "min": -0.6, "max": 0.6, "step": 0.02, "fmt": "%+.2f"},
	{"key": "com_height", "name": "COM height (m)", "min": -0.3, "max": 0.5, "step": 0.02, "fmt": "%+.2f"},
	{"key": "power_kw", "name": "Engine power (kW)", "min": 40.0, "max": 400.0, "step": 5.0, "fmt": "%.0f"},
	{"key": "top_speed_kmh", "name": "Top speed limiter (km/h)", "min": 120.0, "max": 320.0, "step": 5.0, "fmt": "%.0f"},
	{"key": "brake_force", "name": "Brake strength (N)", "min": 3000.0, "max": 30000.0, "step": 500.0, "fmt": "%.0f"},
	{"key": "spring_k", "name": "Spring stiffness (N/m)", "min": 15000.0, "max": 90000.0, "step": 1000.0, "fmt": "%.0f"},
	{"key": "damper_c", "name": "Damper (N s/m)", "min": 1000.0, "max": 9000.0, "step": 100.0, "fmt": "%.0f"},
	{"key": "tyre_mu", "name": "Tyre friction", "min": 0.5, "max": 1.8, "step": 0.02, "fmt": "%.2f"},
	{"key": "max_steer_deg", "name": "Max steering angle (deg)", "min": 10.0, "max": 45.0, "step": 1.0, "fmt": "%.0f"},
	{"key": "steer_speed_deg", "name": "Steering speed (deg/s)", "min": 30.0, "max": 300.0, "step": 5.0, "fmt": "%.0f"},
]


## Named presets. 0 = A (economy), 1 = B (balanced), 2 = C (sport), 3 = "Yours" start value.
static func preset(i: int) -> VbConfig:
	var c := VbConfig.new()
	match i:
		0:
			c.label = "A Economy"
			c.mass = 1100.0
			c.power_kw = 70.0
			c.top_speed_kmh = 180.0
			c.brake_force = 9500.0
			c.spring_k = 28000.0
			c.damper_c = 3000.0
			c.tyre_mu = 0.95
			c.max_steer_deg = 34.0
			c.steer_speed_deg = 100.0
		1:
			c.label = "B Balanced"
		2:
			c.label = "C Sport"
			c.mass = 1100.0
			c.com_shift = 0.08
			c.com_height = -0.20
			c.power_kw = 190.0
			c.brake_force = 17500.0
			c.spring_k = 55000.0
			c.damper_c = 4800.0
			c.tyre_mu = 1.30
			c.max_steer_deg = 28.0
			c.steer_speed_deg = 160.0
		_:
			c.label = "Yours"
			c.mass = 1300.0
			c.power_kw = 130.0
			c.brake_force = 12000.0
			c.tyre_mu = 1.15
	return c


func duplicate() -> VbConfig:
	var c := VbConfig.new()
	c.copy_from(self)
	return c


func copy_from(o: VbConfig) -> void:
	label = o.label
	for f in FIELDS:
		set(f["key"], o.get(f["key"]))


func to_dict() -> Dictionary:
	var d := {"label": label}
	for f in FIELDS:
		d[f["key"]] = get(f["key"])
	return d


static func from_dict(d: Dictionary) -> VbConfig:
	var c := VbConfig.new()
	c.label = d.get("label", "config")
	for f in FIELDS:
		if d.has(f["key"]):
			c.set(f["key"], d[f["key"]])
	return c


func summary() -> String:
	return "%.0f kg, %.0f kW, brake %.0f N, k %.0f c %.0f, mu %.2f" % [mass, power_kw, brake_force, spring_k, damper_c, tyre_mu]
