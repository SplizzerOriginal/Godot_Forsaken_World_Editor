extends RefCounted

# ====================================================
# Nebel wie das Original (Performance-Fahrplan P5-B; CECScene::UpdateEnvironment und Render):
# - Bereich am Ort der Figur aus den Box-Bereichen der Map (angelica_world.gd fog_areas): unter den Bereichen, die den Punkt
#   enthalten, der mit der höchsten Priorität, sonst der Standardbereich.
# - Linearer Tiefennebel von Start bis Ende (Tag / Nacht; unter Wasser eigene Werte). Start mal min(Sichtfaktor, 1), Ende mal
#   Sichtfaktor (CECSceneBlock m_fFogTimes, 0,5 - 1,0 je Sichtstufe). Hintergrund = Nebelfarbe (SetClearColor).
# - Wechselt der Bereich oder Tag / Nacht, gleiten die Werte über die Übergangszeit des neuen Bereichs (dwTransTime);
#   Luft / Wasser wechselt sofort.
# ====================================================

var areas: Array = []
var fog_times = 0.8 # Sichtfaktor der Sichtstufe
var fog_cap = 0.0 # m: Nebelende höchstens hier (Kachel-Radius der Sichtstufe, world_screen.gd apply_sight); 0 = ohne
const GFX_PARSER = "res://addons/PWE-Manager/GFX/gfx_parser.gd"
var area_key = "" # Bereich + Tag / Nacht + Wasser, dessen Werte das Ziel sind
var _cur: Array = [] # [Start, Ende, Farbe] wie angewendet
var _from: Array = []
var _to: Array = []
var _t = 1.0
var _dur = 0.0
var _under = false
var _applied = [] # zuletzt angewendet [Start, Ende, Farbe] (nach Sichtfaktor)


func setup(p_areas: Array) -> void:
	areas = p_areas
	area_key = ""
	_cur = []

# Bereich am Punkt pos (Koordinaten der Map) -> Eintrag aus areas oder {}
func area_at(pos: Vector3) -> Dictionary:
	var def = {}
	var best = {}
	for a in areas:
		var x: Transform3D = a["xform"]
		var d = pos - x.origin
		var e: Vector3 = a["ext"]
		if absf(d.dot(x.basis.x)) > e.x or absf(d.dot(x.basis.y)) > e.y or absf(d.dot(x.basis.z)) > e.z:
			continue
		if a["default"]:
			if def.is_empty():
				def = a
		elif best.is_empty() or int(a["priority"]) > int(best["priority"]):
			best = a
	return best if not best.is_empty() else def

# Nebel unter Wasser des Bereichs am Ort pos: [Start, Ende, Farbe] oder [] (Wasser-Shader: der Grund durch das Wasser, B11)
func underwater_at(pos: Vector3, night: bool) -> Array:
	var a = area_at(pos)
	return a.get("uw_night" if night else "uw", []) if not a.is_empty() else []

# Jedes Bild: Ziel nach dem Ort pos bestimmen, Werte nachführen, auf env anwenden. -> false ohne Bereich (dann bleibt alles)
func update(env: Environment, delta: float, pos: Vector3, night: bool, underwater: bool = false) -> bool:
	if env == null or areas.is_empty():
		return false
	var a = area_at(pos)
	if a.is_empty():
		return false
	var key = ("uw_night" if night else "uw") if underwater else ("night" if night else "day")
	var target: Array = a[key]
	var k = "%d|%s" % [int(a["id"]), key]
	if _cur.is_empty() or underwater != _under:
		_cur = target.duplicate()
		_t = 1.0
	elif k != area_key:
		_from = _cur.duplicate()
		_to = target
		_t = 0.0
		_dur = maxf(0.0, float(a["trans_ms"]) / 1000.0)
	area_key = k
	_under = underwater
	if _t < 1.0:
		_t = 1.0 if _dur <= 0.0 else minf(1.0, _t + delta / _dur)
		_cur = [lerpf(float(_from[0]), float(_to[0]), _t), lerpf(float(_from[1]), float(_to[1]), _t),
			(_from[2] as Color).lerp(_to[2], _t)]
	apply(env)
	return true

# Aktuelle Werte auf env (nur bei Änderung, z.B. auch nach einem neuen Sichtfaktor)
func apply(env: Environment, force: bool = false) -> void:
	if env == null or _cur.is_empty():
		return
	# Beginn und Ende mal Sichtfaktor (bis 1,0 wie das Original; die weiteren Stufen schieben beides nach hinten)
	var start = float(_cur[0]) * fog_times
	var end = float(_cur[1]) * fog_times
	if fog_cap > 0.0 and end > fog_cap:
		start = start * fog_cap / end # Verlauf wie ohne Grenze, nur kürzer
		end = fog_cap
	end = maxf(start + 0.1, end)
	var now = [start, end, _cur[2]]
	if not force and now == _applied:
		return
	_applied = now
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_depth_begin = start
	env.fog_depth_end = end
	env.fog_depth_curve = 1.0 # Godot: smoothstep von Beginn bis Ende, nah am linearen Nebel des Originals (A3DFOG_LINEAR)
	env.fog_density = 1.0 # am Ende ganz Nebel (die Dichte der Daten nimmt linearer Nebel nicht)
	env.fog_light_color = _cur[2]
	env.fog_light_energy = 1.0
	env.fog_sun_scatter = 0.0
	env.fog_aerial_perspective = 0.0
	env.fog_sky_affect = 0.0
	env.background_color = _cur[2]
	# Additive GFX verblassen im Nebel nach Schwarz (gfx_parser.gd fog_black, Performance-Fahrplan P1-e U4)
	if ResourceLoader.exists(GFX_PARSER):
		load(GFX_PARSER).set_fog(start, end, true)

# Aktueller Nebel (Test): [Start, Ende, Farbe] nach Sichtfaktor
func current() -> Array:
	return _applied
