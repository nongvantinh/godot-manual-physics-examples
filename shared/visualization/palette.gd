## Palette: one consistent colour language across all eight demos.
## The same meaning always has the same colour:
##   authoritative / committed / live  -> warm amber
##   predicted / speculative / future  -> cyan
##   corrected / confirmed / verified  -> green
##   divergence / error / rollback     -> red
class_name Palette
extends RefCounted

const BG := Color(0.055, 0.063, 0.082)
const PANEL := Color(0.075, 0.086, 0.11, 0.94)
const PANEL_BORDER := Color(0.19, 0.22, 0.29)
const TEXT := Color(0.88, 0.9, 0.94)
const TEXT_DIM := Color(0.58, 0.63, 0.71)
const ACCENT := Color(0.33, 0.72, 0.98)

const AUTHORITATIVE := Color(1.0, 0.66, 0.24)
const PREDICTED := Color(0.25, 0.85, 0.95)
const CORRECTED := Color(0.36, 0.86, 0.48)
const DIVERGENCE := Color(1.0, 0.36, 0.36)
const NEUTRAL := Color(0.72, 0.75, 0.82)
const STATIC := Color(0.30, 0.33, 0.40)
const GROUND := Color(0.16, 0.18, 0.22)
const KINEMATIC := Color(0.62, 0.48, 0.95)

const SERIES := [
	Color(0.33, 0.72, 0.98), Color(1.0, 0.66, 0.24), Color(0.36, 0.86, 0.48),
	Color(0.92, 0.45, 0.82), Color(0.98, 0.86, 0.32), Color(0.62, 0.48, 0.95),
	Color(1.0, 0.36, 0.36), Color(0.45, 0.92, 0.85),
]

static func series(i: int) -> Color:
	return SERIES[i % SERIES.size()]

static func hex(c: Color) -> String:
	return "#" + c.to_html(false)
