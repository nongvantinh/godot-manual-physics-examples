## PidObjective: the single number the optimiser minimises.
##
##   J = W_ITAE * ITAE / (theta0 * 1 s^2)         accuracy, weighted towards late error
##     + W_OS   * overshoot                       overshoot as a fraction of the step (0.10 = 10 %)
##     + W_SSE  * sse / theta0                    steady-state error as a fraction of the step
##     + W_EFF  * effort / EFFORT_REF             control effort  sum_j thrust_j * dt  (N*s)
##     + PEN_NOT_SETTLED  if the error is not inside the 2 % band for the last 0.5 s
##     + PEN_UNSTABLE     if the run diverged (|omega| > 15 rad/s or not finite)
##
## Lower is better. The penalties are far larger than any ordinary trade-off
## between the other terms, so an unstable or non-settling controller can never
## beat a settling one.
class_name PidObjective
extends RefCounted

const W_ITAE := 1.0
const W_OS := 10.0
const W_SSE := 25.0
const W_EFF := 0.25
const EFFORT_REF := 3000.0
const PEN_NOT_SETTLED := 20.0
const PEN_UNSTABLE := 500.0


static func score(m: Dictionary) -> float:
	if not m["finite"]:
		return PEN_UNSTABLE * 2.0
	var th0: float = m["theta0"]
	var j: float = W_ITAE * m["itae"] / th0
	j += W_OS * m["overshoot"]
	j += W_SSE * m["sse"] / th0
	j += W_EFF * m["effort"] / EFFORT_REF
	if not m["stable"]:
		j += PEN_UNSTABLE + 100.0 * m["theta_max"]
	elif not m["settled"]:
		j += PEN_NOT_SETTLED + 30.0 * m["sse"] / th0
	return j


## Terms as {name: value}, for the UI and the README.
static func breakdown(m: Dictionary) -> Dictionary:
	var th0: float = m["theta0"]
	return {
		"ITAE": W_ITAE * m["itae"] / th0,
		"overshoot": W_OS * m["overshoot"],
		"steady-state": W_SSE * m["sse"] / th0,
		"effort": W_EFF * m["effort"] / EFFORT_REF,
		"penalty": (PEN_UNSTABLE if not m["stable"] else (PEN_NOT_SETTLED if not m["settled"] else 0.0)),
	}


static func description() -> String:
	return "J = ITAE/(θ0·1s²) + %.0f·overshoot + %.0f·sse/θ0 + %.2f·effort/%.0f N·s  (+%.0f if it never settles, +%.0f if unstable)" % [
		W_OS, W_SSE, W_EFF, EFFORT_REF, PEN_NOT_SETTLED, PEN_UNSTABLE]
