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
# Das Licht (light()) setzt world_screen.gd auf Sonne, Umgebung und die Figuren-Shader.
# ====================================================

const GFX_PARSER = "res://addons/PWE-Manager/GFX/gfx_parser.gd"
const FOG_KEYS = ["day", "night", "uw", "uw_night"]
const LIGHT_KEYS = ["ambient", "sun", "ambient_n", "sun_n"]

var areas: Array = []
var fog_times = 0.8 # Sichtfaktor der Sichtstufe
var fog_cap = 0.0 # m: Nebelende höchstens hier (Kachel-Radius der Sichtstufe, world_screen.gd apply_sight); 0 = ohne
var area_key = "" # Bereich, dessen Werte das Ziel sind
var area_id = -1 # ID dieses Bereichs (Mondlicht-Gebiete, world_screen.gd)
var _cur = {} # Spur -> Wert ([Start, Ende, Farbe] bzw. Farbe)
var _from = {}
var _to = {}
var _t = 1.0
var _dur = 0.0
var _under = false
var _dn = 0.0
var _mix: Array = [] # [Start, Ende, Farbe] nach dem Tag-Nacht-Faktor
var _applied = [] # zuletzt angewendet [Start, Ende, Farbe] (nach Sichtfaktor)


func setup(p_areas: Array) -> void:
	areas = p_areas
	area_key = ""
	area_id = -1
	_cur = {}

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

# Nebel unter Wasser des Bereichs am Ort pos nach dem Tag-Nacht-Faktor: [Start, Ende, Farbe] oder [] (Wasser-Shader: der
# Grund durch das Wasser, B11)
func underwater_at(pos: Vector3, dn: float) -> Array:
	var a = area_at(pos)
	if a.is_empty():
		return []
	return _blend(a["uw"], a["uw_night"], dn)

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
	if _t < 1.0:
		_t = 1.0 if _dur <= 0.0 else minf(1.0, _t + delta / _dur)
		for key in _to:
			_cur[key] = _lerp(_from[key], _to[key], _t)
	_under = underwater
	_dn = clampf(dn, 0.0, 1.0)
	_mix = _blend(_cur["uw"], _cur["uw_night"], _dn) if underwater else _blend(_cur["day"], _cur["night"], _dn)
	apply(env)
	return true

# Licht der Gegend nach dem Tag-Nacht-Faktor: {ambient, sun} (Gamma-Farben) oder {} vor dem ersten update
func light() -> Dictionary:
	if _cur.is_empty() or not _cur.has("ambient"):
		return {}
	return {"ambient": (_cur["ambient"] as Color).lerp(_cur["ambient_n"], _dn), "sun": (_cur["sun"] as Color).lerp(_cur["sun_n"], _dn)}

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
	var start = float(_mix[0]) * fog_times
	var end = float(_mix[1]) * fog_times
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
