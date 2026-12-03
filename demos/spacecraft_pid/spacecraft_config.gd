## SpacecraftConfig: the player-editable description of the ship.
##
## One config produces one *recipe*: SpacecraftSim.build_ship(world, config) adds
## the same compound body, with the same shapes in the same order and the same
## mass properties, to any SimWorld. Every world in this demo (live ship, test
## template, 24 candidate worlds, previews) is built through that one function.
##
## Ship axes: the nose points to -Z, wings extend along X, "up" is +Y.
## Thruster force directions are the direction of the force ON the ship; the
## visible plume points the other way.
class_name SpacecraftConfig
extends RefCounted

const DT := 1.0 / 60.0
const THRUSTER_COUNT := 16

# ------------------------------------------------------------ editable ------
var total_mass := 600.0        ## kg, includes the ballast
var ballast_mass := 0.0        ## kg, a point-like pod hung under the hull
var ballast_x := 0.0           ## m, local position of the ballast pod
var ballast_z := 0.0
var wing_balance := 0.0        ## -1..1 moves wing-module mass from one wing to the other
var thrust_scale := 1.0        ## multiplies every thruster's max thrust
var failed_thruster := -1      ## index of a dead thruster (-1 = none); KNOWN to the allocator
var side_degradation := 0.0    ## 0..0.6: thrusters on the -X side deliver less than commanded (NOT known to the controller)
var position_hold := false     ## optional PD+I hold of the world position

static var _stock: SpacecraftConfig = null


func duplicate_config() -> SpacecraftConfig:
	var c := SpacecraftConfig.new()
	c.total_mass = total_mass
	c.ballast_mass = ballast_mass
	c.ballast_x = ballast_x
	c.ballast_z = ballast_z
	c.wing_balance = wing_balance
	c.thrust_scale = thrust_scale
	c.failed_thruster = failed_thruster
	c.side_degradation = side_degradation
	c.position_hold = position_hold
	return c


## Short signature used to detect "configuration changed" (results invalidated).
func signature() -> String:
	return "%.3f|%.3f|%.3f|%.3f|%.3f|%.3f|%d|%.3f|%d" % [total_mass, ballast_mass, ballast_x, ballast_z,
		wing_balance, thrust_scale, failed_thruster, side_degradation, 1 if position_hold else 0]


## The stock ship. Its centre of mass and inertia define the constants the
## controller is designed around (see SpacecraftSim.controller_stock()).
static func stock() -> SpacecraftConfig:
	if _stock == null:
		_stock = SpacecraftConfig.new()
	return _stock


# ------------------------------------------------------------ modules -------

## Structural modules in a fixed order (the order of shapes in the body).
## `extent` is the full AABB used for the inertia estimate (uniform density).
## The ballast pod is the LAST module and always exists (mass may be zero).
func modules() -> Array[Dictionary]:
	var cyl_z := Basis(Vector3.RIGHT, PI * 0.5)   # cylinder/capsule axis Y -> Z
	var dry := total_mass - ballast_mass
	var wl := 0.145 * (1.0 + wing_balance)
	var wr := 0.145 * (1.0 - wing_balance)
	var out: Array[Dictionary] = []
	out.append({"name": "hull", "kind": "box", "size": Vector3(1.5, 0.9, 3.4), "xform": Transform3D(Basis(), Vector3(0, 0, 0)),
		"mass": dry * 0.36, "extent": Vector3(1.5, 0.9, 3.4), "color": Color(0.80, 0.82, 0.88)})
	out.append({"name": "cockpit", "kind": "sphere", "size": Vector3(0.5, 0, 0), "xform": Transform3D(Basis(), Vector3(0, 0.55, -0.9)),
		"mass": dry * 0.06, "extent": Vector3(1, 1, 1), "color": Color(0.30, 0.78, 0.95)})
	out.append({"name": "engine", "kind": "cylinder", "size": Vector3(0.7, 1.2, 0), "xform": Transform3D(cyl_z, Vector3(0, 0, 2.2)),
		"mass": dry * 0.24, "extent": Vector3(1.4, 1.4, 1.2), "color": Color(0.46, 0.49, 0.58)})
	out.append({"name": "nose", "kind": "capsule", "size": Vector3(0.38, 1.8, 0), "xform": Transform3D(cyl_z, Vector3(0, 0, -2.3)),
		"mass": dry * 0.05, "extent": Vector3(0.76, 0.76, 1.8), "color": Color(0.92, 0.93, 0.96)})
	out.append({"name": "wing_l", "kind": "box", "size": Vector3(2.4, 0.14, 1.5), "xform": Transform3D(Basis(), Vector3(-1.95, 0, 0.6)),
		"mass": dry * wl, "extent": Vector3(2.4, 0.14, 1.5), "color": Color(0.92, 0.62, 0.24)})
	out.append({"name": "wing_r", "kind": "box", "size": Vector3(2.4, 0.14, 1.5), "xform": Transform3D(Basis(), Vector3(1.95, 0, 0.6)),
		"mass": dry * wr, "extent": Vector3(2.4, 0.14, 1.5), "color": Color(0.92, 0.62, 0.24)})
	out.append({"name": "ballast", "kind": "box", "size": Vector3(0.5, 0.5, 0.5), "xform": Transform3D(Basis(), Vector3(ballast_x, -0.7, ballast_z)),
		"mass": ballast_mass, "extent": Vector3(0.5, 0.5, 0.5), "color": Color(0.95, 0.35, 0.35)})
	return out


## Derived mass properties: {mass, com (local, relative to the body origin),
## inertia (diagonal about the COM, body axes)}. Uniform-density AABB estimate
## of each module plus the parallel-axis term; products of inertia are ignored
## because BODY_PARAM_INERTIA is a diagonal Vector3.
func mass_properties() -> Dictionary:
	var mods := modules()
	var m_tot := 0.0
	var com := Vector3.ZERO
	for m in mods:
		var mm: float = m["mass"]
		m_tot += mm
		com += (m["xform"] as Transform3D).origin * mm
	com /= m_tot
	var inertia := Vector3.ZERO
	for m in mods:
		var mm: float = m["mass"]
		var e: Vector3 = m["extent"]
		var d: Vector3 = (m["xform"] as Transform3D).origin - com
		var own := Vector3(e.y * e.y + e.z * e.z, e.x * e.x + e.z * e.z, e.x * e.x + e.y * e.y) * (mm / 12.0)
		if m["kind"] == "sphere":
			var r: float = (m["size"] as Vector3).x
			own = Vector3.ONE * (0.4 * mm * r * r)
		inertia += own + Vector3(d.y * d.y + d.z * d.z, d.x * d.x + d.z * d.z, d.x * d.x + d.y * d.y) * mm
	return {"mass": m_tot, "com": com, "inertia": inertia}


# ------------------------------------------------------------ thrusters -----

## Static thruster layout: [{pos, dir, base, group}]. pos is relative to the
## body ORIGIN (the geometric centre of the hull).
static func thruster_layout() -> Array[Dictionary]:
	var t: Array[Dictionary] = []
	var rcs_wing := 250.0
	var rcs_y := 700.0
	var rcs_x := 900.0
	# 0..3 wing-tip RCS (roll, +/-Y)
	t.append({"pos": Vector3(2.9, -0.07, 0.6), "dir": Vector3.UP, "base": rcs_wing, "group": "wing"})
	t.append({"pos": Vector3(2.9, 0.07, 0.6), "dir": Vector3.DOWN, "base": rcs_wing, "group": "wing"})
	t.append({"pos": Vector3(-2.9, -0.07, 0.6), "dir": Vector3.UP, "base": rcs_wing, "group": "wing"})
	t.append({"pos": Vector3(-2.9, 0.07, 0.6), "dir": Vector3.DOWN, "base": rcs_wing, "group": "wing"})
	# 4..7 hull RCS along Y, fore and aft (pitch)
	t.append({"pos": Vector3(0, -0.45, -1.5), "dir": Vector3.UP, "base": rcs_y, "group": "hull_y"})
	t.append({"pos": Vector3(0, 0.45, -1.5), "dir": Vector3.DOWN, "base": rcs_y, "group": "hull_y"})
	t.append({"pos": Vector3(0, -0.45, 1.5), "dir": Vector3.UP, "base": rcs_y, "group": "hull_y"})
	t.append({"pos": Vector3(0, 0.45, 1.5), "dir": Vector3.DOWN, "base": rcs_y, "group": "hull_y"})
	# 8..11 hull RCS along X, fore and aft (yaw)
	t.append({"pos": Vector3(-0.75, 0, -1.5), "dir": Vector3.RIGHT, "base": rcs_x, "group": "hull_x"})
	t.append({"pos": Vector3(0.75, 0, -1.5), "dir": Vector3.LEFT, "base": rcs_x, "group": "hull_x"})
	t.append({"pos": Vector3(-0.75, 0, 1.5), "dir": Vector3.RIGHT, "base": rcs_x, "group": "hull_x"})
	t.append({"pos": Vector3(0.75, 0, 1.5), "dir": Vector3.LEFT, "base": rcs_x, "group": "hull_x"})
	# 12,13 main engines (force towards the nose, -Z); 14,15 retro thrusters (+Z)
	t.append({"pos": Vector3(0.55, 0, 2.8), "dir": Vector3.FORWARD, "base": 1500.0, "group": "main"})
	t.append({"pos": Vector3(-0.55, 0, 2.8), "dir": Vector3.FORWARD, "base": 1500.0, "group": "main"})
	t.append({"pos": Vector3(0.6, 0, -1.7), "dir": Vector3.BACK, "base": 600.0, "group": "retro"})
	t.append({"pos": Vector3(-0.6, 0, -1.7), "dir": Vector3.BACK, "base": 600.0, "group": "retro"})
	return t


## Max thrust of thruster j under this config (0 when failed).
func thruster_max(j: int) -> float:
	if j == failed_thruster:
		return 0.0
	return (thruster_layout()[j]["base"] as float) * thrust_scale


## Hidden efficiency of thruster j (what it really delivers per unit commanded).
func thruster_efficiency(j: int) -> float:
	var p: Vector3 = thruster_layout()[j]["pos"]
	return 1.0 - side_degradation if p.x < 0.0 else 1.0
