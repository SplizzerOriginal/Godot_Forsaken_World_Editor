extends RefCounted

# ====================================================
# Tag und Nacht nach der Server-Zeit (Licht-Fahrplan L2), wie CECGame::SetServerTime und CECSunMoon:
# - Der Server schickt beim Betreten der Welt seine Uhr (Unix-Zeit) und seine Zeitzone; hier bleibt der Abstand zur eigenen
#   Uhr. Server-Ortszeit = Unix-Zeit + Zeitzone (GetServerLocalTime).
# - Tageszeit 0 .. 1 (0 = 0:00): Sekunden des Server-Tags / DAY_SECONDS. Das Original rechnet / (4 * 3600) und schneidet
#   den Rest über 1 ab (ein Spieltag = 4 echte Stunden, die Minikarte zeigt aber die echte Uhr); auf Wunsch des Spielers
#   läuft der Tag hier 24 Stunden lang mit der Uhr der Minikarte (Video-Fahrplan, Vermerk 02.12.).
# - Tag-Nacht-Faktor (CECSunMoon::UpdateWithTime): 1 (Nacht) bis 3:00, bis 7:00 linear auf 0, Tag bis 18:00, bis 21:00 linear
#   auf 1 (jeweils Spielzeit). Nacht für Effekte, Klänge, Musik: Faktor > 0,5 (wie bNight im Original).
# - Mondlicht-Gebiete (Wunsch des Spielers): Vampir-Gebiet s11 (Morgental, Kindred), Werwolf-Gebiet s31 (Dunkelmond-Wald;
#   das Original stellt dort fest 4:10 ein, Faktor 0,71) und der Düsterwald (Box-Bereich 2673 in s2) sind immer Nacht, mit
#   hellerem Mondlicht als die Nachtwerte der Daten (moon_light).
# - Sonne und Mond wandern (Licht-Fahrplan L5, sun_direction): wie CECSunMoon steigt die Sonne ab 3:30 auf, steht mittags am
#   höchsten und geht um 21:00 unter, dann zieht der Mond (Spielzeit). Das Original bewegt nur Sonne und Mond am Himmel, das
#   Licht bleibt dort fest; hier folgt das Licht. Mittags steht die Sonne genau in der gebackenen Lichtrichtung der Map (Höhe
#   und Himmelsrichtung), morgens und abends um je SUN_ARC / 2 seitlich davon und tiefer, mindestens MIN_PITCH hoch (flachere
#   Schatten würden über die halbe Map reichen). Der Mond nimmt dieselbe Bahn etwas tiefer (MOON_HEIGHT).
# - Nächte ohne eigene Nachtwerte (Daten der Gegend: Nacht = Tag, z.B. s9, s10) bekommen eine nachgebildete Nacht (fog.gd),
#   Gelände und Gebäude werden nachts dunkler (brightness).
# - Am Himmel (Himmel-Fahrplan H2, sky.gd): Sonne und Mond auf denselben Bahnen wie das Licht, aber bis zum Horizont
#   (sky_bodies, ohne MIN_PITCH). Mondphase (moon_phase) nach dem echten Mondkalender (mittlerer synodischer Monat ab dem
#   Neumond 6.1.2000 18:14 UTC) zur Server-Uhr, oder fest von Hand (Server-Einstellung mondphase, fixed_moon).
# ====================================================

const DAY_SECONDS = 24.0 * 3600.0 # ein Spieltag in echten Sekunden (Original 4 * 3600)
const NIGHT_DAY_START = 3.0 / 24.0
const NIGHT_DAY_END = 7.0 / 24.0
const DAY_NIGHT_START = 18.0 / 24.0
const DAY_NIGHT_END = 21.0 / 24.0
# Map -> Box-Bereiche des Mondlichts (leer = ganze Map)
const MOON = {"s11": [], "s31": [], "s2": [2673]}
# Mondlicht: Umgebung und Mond mindestens so hell (Gamma), Gelände / Gebäude heller (Nacht-Lightmaps sind dunkel)
const MOON_AMBIENT = Color(0.42, 0.43, 0.50)
const MOON_SUN = Color(0.62, 0.70, 0.86)
const MOON_BRIGHTNESS = 1.35
const MOON_FADE = 5.0 # s: Übergang in ein Mondlicht-Gebiet und hinaus (wie dwTransTime der Box-Bereiche)
const DAWN = 3.5 / 24.0 # Sonnenaufgang (EC_SunMoon DAWN_TIME)
const SUN_SET = 21.0 / 24.0 # Sonnenuntergang (SUN_SET)
const SUN_ARC = deg_to_rad(140.0) # Himmelsrichtung von Aufgang bis Untergang
const MIN_PITCH = deg_to_rad(14.0) # tiefster Stand des Lichts
const MOON_HEIGHT = 0.85 # Mondbahn so hoch wie die Sonnenbahn mal diesem Faktor
const NIGHT_DIM = 0.8 # Gelände und Gebäude nachts (Daten mit eigener Nacht)
const NIGHT_DIM_SYNTH = 0.5 # dasselbe in nachgebildeten Nächten (die Lightmap ist dort auch nachts die des Tages)
const SYNODIC_DAYS = 29.530588853 # Tage von Neumond zu Neumond (Mittel)
const NEW_MOON_UNIX = 947182440.0 # Neumond 6.1.2000 18:14 UTC

var offset = 0.0 # s: Server-Uhr - eigene Uhr
var zone = 0 # s: Zeitzone des Servers (Ortszeit = UTC + zone)
var has_time = false
var fixed_time = -1.0 # feste Tageszeit 0 .. 1 (Test), < 0 = nach der Uhr
var fixed_moon = -1.0 # feste Mondphase 0 .. 1 (Server-Einstellung mondphase), < 0 = Mondkalender
var moon = 0.0 # 0 .. 1: Anteil Mondlicht-Gebiet (gleitet über MOON_FADE)


# Uhr des Servers (Unix-Zeit in s) und seine Zeitzone (s)
func set_server_time(unix: float, tz: int) -> void:
	offset = unix - Time.get_unix_time_from_system()
	zone = tz
	has_time = true

func server_unix() -> float:
	return Time.get_unix_time_from_system() + offset

# Server-Ortszeit als {year, month, day, hour, minute, second, ...}
func server_local() -> Dictionary:
	return Time.get_datetime_dict_from_unix_time(int(server_unix()) + zone)

# Tageszeit 0 .. 1 (0:00 bis 24:00 Server-Ortszeit)
func time_of_day() -> float:
	if fixed_time >= 0.0:
		return fixed_time
	if not has_time:
		return 0.5 # ohne Server-Zeit Mittag (wie CECWorld beim Laden ohne Zeit)
	var secs = fposmod(server_unix() + zone, 86400.0)
	return fposmod(secs, DAY_SECONDS) / DAY_SECONDS

# Tag-Nacht-Faktor einer Tageszeit (CECSunMoon::UpdateWithTime)
static func factor(t: float) -> float:
	if t < NIGHT_DAY_START:
		return 1.0
	if t < NIGHT_DAY_END:
		return 1.0 - (t - NIGHT_DAY_START) / (NIGHT_DAY_END - NIGHT_DAY_START)
	if t < DAY_NIGHT_START:
		return 0.0
	if t < DAY_NIGHT_END:
		return (t - DAY_NIGHT_START) / (DAY_NIGHT_END - DAY_NIGHT_START)
	return 1.0

# Liegt der Ort in einem Mondlicht-Gebiet? map: Name (s2), area_id: Box-Bereich am Ort (fog.gd area_id)
static func moon_zone(map: String, area_id: int) -> bool:
	if not MOON.has(map):
		return false
	var ids: Array = MOON[map]
	return ids.is_empty() or area_id in ids

# Jedes Bild: Mondlicht-Anteil nachführen -> Tag-Nacht-Faktor (Mondlicht-Gebiet: Nacht)
func update(delta: float, in_moon: bool) -> float:
	var target = 1.0 if in_moon else 0.0
	moon = move_toward(moon, target, delta / MOON_FADE) if delta > 0.0 else target
	return lerpf(factor(time_of_day()), 1.0, moon)

# Licht der Gegend ({ambient, sun} aus fog.gd light) im Mondlicht-Gebiet heller: mindestens MOON_AMBIENT / MOON_SUN
func moon_light(l: Dictionary) -> Dictionary:
	if moon <= 0.0 or l.is_empty():
		return l
	var a: Color = l["ambient"]
	var s: Color = l["sun"]
	var am = Color(maxf(a.r, MOON_AMBIENT.r), maxf(a.g, MOON_AMBIENT.g), maxf(a.b, MOON_AMBIENT.b))
	var sm = Color(maxf(s.r, MOON_SUN.r), maxf(s.g, MOON_SUN.g), maxf(s.b, MOON_SUN.b))
	return {"ambient": a.lerp(am, moon), "sun": s.lerp(sm, moon)}

# Helligkeit von Gelände und Gebäuden (angelica_light.z): nachts dunkler (synth: Gegend ohne eigene Nacht), im
# Mondlicht-Gebiet heller
func brightness(dn: float = 0.0, synth: bool = false) -> float:
	var night = lerpf(1.0, NIGHT_DIM_SYNTH if synth else NIGHT_DIM, clampf(dn, 0.0, 1.0))
	return lerpf(night, MOON_BRIGHTNESS, moon)

# Laufrichtung des Lichts von Sonne bzw. Mond zur Tageszeit; baked = gebackene Richtung der Map (Standard-Box-Bereich).
# Mondlicht-Gebiet: der Mond zieht über den ganzen Tag
func sun_direction(baked: Vector3) -> Vector3:
	var a = _arc(baked)
	var p = _path()
	var pitch = maxf(float(a[0]) * float(p[1]) * sin(PI * float(p[0])), MIN_PITCH)
	return -_toward(pitch, float(a[1]) + (float(p[0]) - 0.5) * SUN_ARC) # wie CECSunMoon::UpdateWithTime

# Höhe und Himmelsrichtung der gebackenen Sonne [pitch0, deg0] (deg wie CECSunMoon::SetLightDir m_vDeg)
static func _arc(baked: Vector3) -> Array:
	var b = baked.normalized() if baked.length() > 0.0001 else Vector3(0.35, -0.8, 0.45).normalized()
	return [asin(clampf(-b.y, -1.0, 1.0)), atan2(-b.z, -b.x)]

# Stelle auf der Bahn des Lichts jetzt: [Anteil 0 .. 1, Höhe der Bahn, Mond?]
func _path() -> Array:
	var t = time_of_day()
	if moon > 0.5:
		return [t, MOON_HEIGHT, true]
	if t >= DAWN and t < SUN_SET:
		return [(t - DAWN) / (SUN_SET - DAWN), 1.0, false]
	return [fposmod(t - SUN_SET, 1.0) / (1.0 - SUN_SET + DAWN), MOON_HEIGHT, true]

# Richtung zum Himmelskörper bei Höhe pitch und Himmelsrichtung deg
static func _toward(pitch: float, deg: float) -> Vector3:
	var c = cos(pitch)
	return Vector3(c * cos(deg), sin(pitch), c * sin(deg))

# Sonne und Mond am Himmel (sky.gd): {sun, sun_up, moon, moon_up, evening} - Richtungen zum Körper, Bahn wie das Licht bis
# zum Horizont; evening: Dämmerung am Abend (Abendglühen gedämpft)
func sky_bodies(baked: Vector3) -> Dictionary:
	var a = _arc(baked)
	var p = _path()
	var dir = _toward(float(a[0]) * float(p[1]) * sin(PI * float(p[0])), float(a[1]) + (float(p[0]) - 0.5) * SUN_ARC)
	var night: bool = p[2]
	return {"sun": dir if not night else Vector3.DOWN, "sun_up": not night, "moon": dir if night else Vector3.DOWN,
		"moon_up": night, "evening": time_of_day() >= 0.5}

# Mondphase 0 .. 1 (0 Neumond, 0,5 Vollmond): fest von Hand oder nach dem Mondkalender zur Server-Uhr
func moon_phase() -> float:
	if fixed_moon >= 0.0:
		return fposmod(fixed_moon, 1.0)
	var unix = server_unix() if has_time else Time.get_unix_time_from_system()
	return fposmod((unix - NEW_MOON_UNIX) / (SYNODIC_DAYS * 86400.0), 1.0)

# Beleuchteter Anteil der Mondscheibe zur Phase
static func moon_lit(phase: float) -> float:
	return (1.0 - cos(TAU * phase)) * 0.5
