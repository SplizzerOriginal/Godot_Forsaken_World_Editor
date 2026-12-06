extends RefCounted

# ====================================================
# Nebel und Licht der Gegend wie das Original (Performance-Fahrplan P5-B, Licht-Fahrplan L2; CECScene::AdjustEnvironment):
# - Bereich am Ort der Figur aus den Box-Bereichen der Map (angelica_world.gd fog_areas): unter den Bereichen, die den Punkt
#   enthalten, der mit der höchsten Priorität, sonst der Standardbereich.
# - Je Wert eine Tag- und eine Nacht-Spur (Nebel Start / Ende / Farbe, unter Wasser ebenso; Umgebungslicht, Sonnenfarbe mal
#   fSunPower). Wechselt der Bereich, gleiten alle Spuren über die Übergangszeit des neuen Bereichs (dwTransTime) zu seinen
#   Werten; angezeigt wird die Mischung nach dem Tag-Nacht-Faktor (0 Tag .. 1 Nacht) - so läuft der Wechsel von Tag und
#   Nacht stetig, ohne neuen Übergang. Luft / Wasser wechselt sofort.
# - Linearer Tiefennebel von Start bis Ende. Start mal min(Sichtfaktor, 1), Ende mal Sichtfaktor (CECSceneBlock m_fFogTimes,
#   0,5 - 1,0 je Sichtstufe). Hintergrund = Nebelfarbe (SetClearColor).
# - Kamera unter dem Wasserspiegel (Schwimmen, update underwater): fester Nebel UW_CAMERA wie das Original (CECScnBoxArea::Load
#   überschreibt die Unterwasser-Werte der Datei ab .ecbsd-Version 6), ohne Sichtfaktor.
# Das Licht (light()) setzt world_screen.gd auf Sonne, Umgebung und die Figuren-Shader.
# Nachgebildete Nacht (Licht-Fahrplan L5): Gegenden, deren Daten nachts dieselben Werte wie am Tag haben (z.B. s9, s10 - das
# Original zeigt dort immer Tag), bekommen mit synth_night eigene Nachtwerte: Umgebung und Nebel dunkler und bläulich, die
# Sonne wird zum Mond (SYNTH_*). Mondlicht-Gebiete (day_night.gd) nicht - ihre Tageswerte sind schon Nacht.
# ====================================================

const GFX_PARSER = "res://addons/PWE-Manager/GFX/gfx_parser.gd"
const FOG_KEYS = ["day", "night", "uw", "uw_night"]
# Nebel unter Wasser: CECScnBoxArea::Load nimmt ab .ecbsd-Version 6 nicht die Werte der Datei, sondern fest 1 - 50 m (nachts
# 1 - 40 m) in RGB(24, 62, 54) - für die Kamera unter dem Wasserspiegel (Schwimmen, ohne Sichtfaktor) und für den Grund, den
# man von oben durch das Wasser sieht (underwater_at, Wasser-Shader)
const UW_CAMERA = [1.0, 50.0, Color8(24, 62, 54)]
const UW_CAMERA_NIGHT = [1.0, 40.0, Color8(24, 62, 54)]
const LIGHT_KEYS = ["ambient", "sun", "ambient_n", "sun_n"]
const SYNTH_AMBIENT = Color(0.55, 0.6, 0.78) # Umgebung nachts = Tag mal diesem Faktor
const SYNTH_MOON = Color(0.42, 0.5, 0.72) # Mondlicht
const SYNTH_FOG = Color(0.3, 0.34, 0.48) # Nebelfarbe nachts = Tag mal diesem Faktor
const SAME = 0.004 # gleiche Farbe (Daten Tag = Nacht)

var areas: Array = []
var fog_times = 0.8 # Sichtfaktor der Sichtstufe
var fog_cap = 0.0 # m: Nebelende höchstens hier (Kachel-Radius der Sichtstufe, world_screen.gd apply_sight); 0 = ohne
var area_key = "" # Bereich, dessen Werte das Ziel sind
var area_id = -1 # ID dieses Bereichs (Mondlicht-Gebiete, world_screen.gd)
var area = {} # dieser Bereich (Himmel-Bilder für sky.gd)
var _cur = {} # Spur -> Wert ([Start, Ende, Farbe] bzw. Farbe)
var _from = {}
var _to = {}
var _t = 1.0
var _dur = 0.0
var _under = false
var _dn = 0.0
var _mix: Array = [] # [Start, Ende, Farbe] nach dem Tag-Nacht-Faktor
var _applied = [] # zuletzt angewendet [Start, Ende, Farbe] (nach Sichtfaktor)
var synthetic = false # Bereich am Ort mit nachgebildeter Nacht


# synth_night: Gegenden ohne eigene Nachtwerte bekommen eine nachgebildete Nacht
func setup(p_areas: Array, synth_night: bool = false) -> void:
	areas = p_areas
	area_key = ""
	area_id = -1
	area = {}
	_cur = {}
	for a in areas:
		a["synthetic"] = synth_night and _no_night(a)
		if a["synthetic"]:
			_synthesize(a)

# Daten der Gegend: Nacht = Tag (Licht und Nebel)?
static func _no_night(a: Dictionary) -> bool:
	var l: Dictionary = a.get("light", {})
	if l.is_empty():
		return false
	return _same(l["ambient"], l["ambient_n"]) and _same(l["sun"], l["sun_n"]) and _same(a["day"][2], a["night"][2])

static func _same(x: Color, y: Color) -> bool:
	return absf(x.r - y.r) < SAME and absf(x.g - y.g) < SAME and absf(x.b - y.b) < SAME

static func _synthesize(a: Dictionary) -> void:
	var l: Dictionary = a["light"]
	var amb: Color = l["ambient"]
	l["ambient_n"] = Color(amb.r * SYNTH_AMBIENT.r, amb.g * SYNTH_AMBIENT.g, amb.b * SYNTH_AMBIENT.b)
	l["sun_n"] = SYNTH_MOON
	var d: Array = a["day"]
	var c: Color = d[2]
	a["night"] = [float(d[0]), float(d[1]), Color(c.r * SYNTH_FOG.r, c.g * SYNTH_FOG.g, c.b * SYNTH_FOG.b)]
	var u: Array = a["uw"]
	if u.size() >= 3:
		var uc: Color = u[2]
		a["uw_night"] = [float(u[0]), float(u[1]), Color(uc.r * SYNTH_FOG.r, uc.g * SYNTH_FOG.g, uc.b * SYNTH_FOG.b)]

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

# Nebel unter Wasser am Ort pos nach dem Tag-Nacht-Faktor: [Start, Ende, Farbe] oder [] ohne Bereich (Wasser-Shader: der Grund
# durch das Wasser, B11). Fest wie das Original (UW_CAMERA), nicht die Werte der Datei (uw / uw_night der Bereiche)
func underwater_at(pos: Vector3, dn: float) -> Array:
	if area_at(pos).is_empty():
		return []
	return _blend(UW_CAMERA, UW_CAMERA_NIGHT, dn)

# Jedes Bild: Ziel nach dem Ort pos bestimmen, Spuren nachführen, nach dem Tag-Nacht-Faktor dn mischen und auf env anwenden.
# -> false ohne Bereich (dann bleibt alles)
func update(env: Environment, delta: float, pos: Vector3, dn: float, underwater: bool = false) -> bool:
	if env == null or areas.is_empty():
		return false
	var a = area_at(pos)
	if a.is_empty():
		return false
	var k = str(int(a["id"]))
	var target = _targets(a)
	if _cur.is_empty():
		_cur = target
		_t = 1.0
	elif k != area_key:
		_from = _cur.duplicate(true)
		_to = target
		_t = 0.0
		_dur = maxf(0.0, float(a["trans_ms"]) / 1000.0)
	area_key = k
	area_id = int(a["id"])
	area = a
	synthetic = bool(a.get("synthetic", false))
	if _t < 1.0:
		_t = 1.0 if _dur <= 0.0 else minf(1.0, _t + delta / _dur)
		for key in _to:
			_cur[key] = _lerp(_from[key], _to[key], _t)
	_under = underwater
	_dn = clampf(dn, 0.0, 1.0)
	_mix = _blend(UW_CAMERA, UW_CAMERA_NIGHT, _dn) if underwater else _blend(_cur["day"], _cur["night"], _dn)
	apply(env)
	return true

# Licht der Gegend nach dem Tag-Nacht-Faktor: {ambient, sun} (Gamma-Farben, ohne Mondlicht-Aufhellung - so auch gebacken,
# angelica_sun) oder {} vor dem ersten update
func light() -> Dictionary:
	if _cur.is_empty() or not _cur.has("ambient"):
		return {}
	return {"ambient": (_cur["ambient"] as Color).lerp(_cur["ambient_n"], _dn), "sun": (_cur["sun"] as Color).lerp(_cur["sun_n"], _dn)}

# Sonnenfarbe der Gegend am Tag bzw. in der Nacht (für Sonne und Mond am Himmel, sky.gd), ohne Tag-Nacht-Mischung
func sun_colors() -> Array:
	if _cur.is_empty() or not _cur.has("sun"):
		return [Color(1.0, 0.95, 0.85), Color(0.6, 0.7, 0.85)]
	return [_cur["sun"], _cur["sun_n"]]

func _targets(a: Dictionary) -> Dictionary:
	var out = {}
	for key in FOG_KEYS:
		out[key] = a[key]
	var l: Dictionary = a.get("light", {})
	if not l.is_empty():
		for key in LIGHT_KEYS:
			out[key] = l[key]
	return out

static func _lerp(from, to, t: float):
	if from is Color:
		return (from as Color).lerp(to, t)
	return [lerpf(float(from[0]), float(to[0]), t), lerpf(float(from[1]), float(to[1]), t), (from[2] as Color).lerp(to[2], t)]

static func _blend(day: Array, night: Array, dn: float) -> Array:
	if day.size() < 3 or night.size() < 3:
		return day
	return _lerp(day, night, dn)

# Aktuelle Werte auf env (nur bei Änderung, z.B. auch nach einem neuen Sichtfaktor)
func apply(env: Environment, force: bool = false) -> void:
	if env == null or _mix.is_empty():
		return
	# Beginn und Ende mal Sichtfaktor (bis 1,0 wie das Original; die weiteren Stufen schieben beides nach hinten)
	var times = 1.0 if _under else fog_times # unter Wasser fest (UW_CAMERA)
	var start = float(_mix[0]) * times
	var end = float(_mix[1]) * times
	if fog_cap > 0.0 and end > fog_cap:
		start = start * fog_cap / end # Verlauf wie ohne Grenze, nur kürzer
		end = fog_cap
	end = maxf(start + 0.1, end)
	var now = [start, end, _mix[2]]
	if not force and now == _applied:
		return
	_applied = now
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_depth_begin = start
	env.fog_depth_end = end
	env.fog_depth_curve = 1.0 # Godot: smoothstep von Beginn bis Ende, nah am linearen Nebel des Originals (A3DFOG_LINEAR)
	env.fog_density = 1.0 # am Ende ganz Nebel (die Dichte der Daten nimmt linearer Nebel nicht)
	env.fog_light_color = _mix[2]
	env.fog_light_energy = 1.0
	env.fog_sun_scatter = 0.0
	env.fog_aerial_perspective = 0.0
	env.fog_sky_affect = 0.0
	env.background_color = _mix[2]
	# Additive GFX verblassen im Nebel nach Schwarz (gfx_parser.gd fog_black, Performance-Fahrplan P1-e U4)
	if ResourceLoader.exists(GFX_PARSER):
		load(GFX_PARSER).set_fog(start, end, true)

# Aktueller Nebel (Test): [Start, Ende, Farbe] nach Sichtfaktor
func current() -> Array:
	return _applied
