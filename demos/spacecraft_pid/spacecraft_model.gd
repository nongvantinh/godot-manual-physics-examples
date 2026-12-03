## SpacecraftModel: everything the controller knows about a ship, precomputed
## once per configuration and shared (read-only) by every world that flies it.
##
## It holds the thruster geometry, the control-allocation matrices and the
## constants of the control law. It deliberately does not know the true mass
## properties of a modified ship: the allocator and the PID scaling use the
## stock ship's centre of mass and inertia (the numbers a shipped controller
## would be designed around). A player who adds ballast or loses a thruster
## therefore changes the real dynamics without telling the controller, which is
## exactly why auto-tuning on the modified ship is useful.
##
## Allocation: weighted least squares   min |W (A u - w)|^2 + reg |u|^2,
##   0 <= u_j <= max_j,
## solved as (min-norm pseudo-inverse -> clamp -> two sweeps of projected
## coordinate descent). Thrusters are one-directional, so a negative request is
## served by the thruster firing the opposite way.
class_name SpacecraftModel
extends RefCounted

const N := 16
const DT := 1.0 / 60.0
const FORCE_W := 0.5            ## row weight of the force rows relative to the torque rows
const LAG_TAU := 0.06           ## thruster spool-up time constant, s
const D_TAU := 0.04             ## derivative filter time constant, s
const I_LIMIT := 1.5            ## attitude integrator clamp, rad*s
const I_SEPARATION := 0.5       ## integrate only while the error is below this angle, rad
const DETUMBLE_KD := 2.0        ## 1/s, rate-damping gain used by "stabilise"
const DETUMBLE_DONE := 0.02     ## rad/s, below this the ship holds its attitude
const POS_KP := 0.5
const POS_KD := 1.4
const POS_KI := 0.02
const POS_ACC_MAX := 1.0        ## m/s^2
const OMEGA_UNSTABLE := 15.0    ## rad/s, instability limit used by the evaluator

var cfg: SpacecraftConfig       ## private copy: configs are immutable once a model exists
var signature := ""
var mass_props: Dictionary      ## TRUE mass properties of this ship
var j_ref := Vector3.ONE        ## stock-ship inertia, scales the PID output
var m_ref := 1.0                ## stock-ship mass, scales the position hold
var com_nominal := Vector3.ZERO
var pos: Array[Vector3] = []    ## thruster positions relative to the body origin
var dir: Array[Vector3] = []
var max_thrust := PackedFloat64Array()
var eff := PackedFloat64Array()
var lag_alpha := 1.0 - exp(-DT / LAG_TAU)
var d_alpha := 1.0 - exp(-DT / D_TAU)
# allocation matrices (flat arrays for GDScript speed)
var _P := PackedFloat64Array()    ## N x 6 pseudo-inverse
var _At := PackedFloat64Array()   ## N x 6 transposed (weighted) allocation matrix
var _G := PackedFloat64Array()    ## N x N Gram matrix
var _diag := PackedFloat64Array()
var _bb := PackedFloat64Array()


func _init(p_cfg: SpacecraftConfig) -> void:
	cfg = p_cfg.duplicate_config()
	signature = cfg.signature()
	mass_props = cfg.mass_properties()
	var ref := SpacecraftConfig.stock().mass_properties()
	j_ref = ref["inertia"]
	m_ref = ref["mass"]
	com_nominal = ref["com"]
	var layout := SpacecraftConfig.thruster_layout()
	max_thrust.resize(N)
	eff.resize(N)
	for j in N:
		pos.append(layout[j]["pos"])
		dir.append(layout[j]["dir"])
		max_thrust[j] = cfg.thruster_max(j)
		eff[j] = cfg.thruster_efficiency(j)
	_build_allocation()
	_bb.resize(N)


func _build_allocation() -> void:
	# A is 6 x N: rows = weighted [Fx Fy Fz tx ty tz]; torque is about the NOMINAL COM.
	# (Plain Arrays while building: packed arrays are value types in GDScript and
	# a cast such as `(a[r] as PackedFloat64Array)[j] = x` would write to a copy.)
	var a: Array = []
	for r in 6:
		var row: Array = []
		row.resize(N)
		row.fill(0.0)
		a.append(row)
	for j in N:
		if max_thrust[j] <= 0.0:
			continue
		var d := dir[j]
		var t := (pos[j] - com_nominal).cross(d)
		var col := [d.x * FORCE_W, d.y * FORCE_W, d.z * FORCE_W, t.x, t.y, t.z]
		for r in 6:
			a[r][j] = col[r]
	# M = A A^T + reg I  (6 x 6), then P = A^T M^-1
	var m: Array = []
	for r in 6:
		var row: Array = []
		row.resize(6)
		for c in 6:
			var s := 0.0
			for j in N:
				s += float(a[r][j]) * float(a[c][j])
			row[c] = s + (1e-4 if r == c else 0.0)
		m.append(row)
	var inv := _invert(m)
	_P.resize(N * 6)
	_At.resize(N * 6)
	for j in N:
		for c in 6:
			var s := 0.0
			for k in 6:
				s += float(a[k][j]) * float(inv[k][c])
			_P[j * 6 + c] = s
			_At[j * 6 + c] = a[c][j]
	_G.resize(N * N)
	_diag.resize(N)
	for j in N:
		for k in N:
			var s := 0.0
			for r in 6:
				s += float(a[r][j]) * float(a[r][k])
			_G[j * N + k] = s
		_diag[j] = _G[j * N + j]


static func _invert(m: Array) -> Array:
	var n := m.size()
	var aug: Array = []
	for i in n:
		var row: Array = []
		row.resize(2 * n)
		row.fill(0.0)
		for j in n:
			row[j] = m[i][j]
		row[n + i] = 1.0
		aug.append(row)
	for c in n:
		var piv := c
		for r in range(c + 1, n):
			if absf(aug[r][c]) > absf(aug[piv][c]):
				piv = r
		var tmp: Array = aug[c]
		aug[c] = aug[piv]
		aug[piv] = tmp
		var pv: float = aug[c][c]
		for j in 2 * n:
			aug[c][j] /= pv
		for r in n:
			if r == c:
				continue
			var f: float = aug[r][c]
			if f != 0.0:
				for j in 2 * n:
					aug[r][j] -= f * float(aug[c][j])
	var out: Array = []
	for i in n:
		var row: Array = []
		row.resize(n)
		for j in n:
			row[j] = aug[i][n + j]
		out.append(row)
	return out


## Thruster allocation. `w` = weighted wrench request [F*FORCE_W (3), torque (3)]
## in the body frame. Writes commanded thrust (N) into `u`.
func allocate(w0: float, w1: float, w2: float, w3: float, w4: float, w5: float, u: PackedFloat64Array) -> void:
	for j in N:
		var o := j * 6
		u[j] = clampf(_P[o] * w0 + _P[o + 1] * w1 + _P[o + 2] * w2 + _P[o + 3] * w3 + _P[o + 4] * w4 + _P[o + 5] * w5, 0.0, max_thrust[j])
		_bb[j] = _At[o] * w0 + _At[o + 1] * w1 + _At[o + 2] * w2 + _At[o + 3] * w3 + _At[o + 4] * w4 + _At[o + 5] * w5
	for sweep in 2:
		for j in N:
			if _diag[j] < 1e-9:
				continue
			var g: float = _bb[j]
			var go := j * N
			for k in N:
				g -= _G[go + k] * u[k]
			u[j] = clampf(u[j] + g / _diag[j], 0.0, max_thrust[j])


## The wrench the allocation actually produced for commanded thrusts `u`
## (unweighted, body frame, about the nominal COM): [Fx,Fy,Fz,tx,ty,tz].
func wrench_of(u: PackedFloat64Array) -> PackedFloat64Array:
	var out := PackedFloat64Array([0, 0, 0, 0, 0, 0])
	for j in N:
		var f := dir[j] * u[j]
		var t := (pos[j] - com_nominal).cross(dir[j]) * u[j]
		out[0] += f.x
		out[1] += f.y
		out[2] += f.z
		out[3] += t.x
		out[4] += t.y
		out[5] += t.z
	return out
