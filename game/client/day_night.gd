extends RefCounted

# ====================================================
# Tag und Nacht nach der Server-Zeit (Licht-Fahrplan L2), wie CECGame::SetServerTime und CECSunMoon:
# - Der Server schickt beim Betreten der Welt seine Uhr (Unix-Zeit) und seine Zeitzone; hier bleibt der Abstand zur eigenen
#   Uhr. Server-Ortszeit = Unix-Zeit + Zeitzone (GetServerLocalTime).
# - Tageszeit 0 .. 1 (0 = 0:00): Sekunden des Server-Tags / (4 * 3600), Rest über 1 - ein Spieltag dauert 4 echte Stunden.
# - Tag-Nacht-Faktor (CECSunMoon::UpdateWithTime): 1 (Nacht) bis 3:00, bis 7:00 linear auf 0, Tag bis 18:00, bis 21:00 linear
#   auf 1 (jeweils Spielzeit). Nacht für Effekte, Klänge, Musik: Faktor > 0,5 (wie bNight im Original).
# - Mondlicht-Gebiete (Wunsch des Spielers): Vampir-Gebiet s11 (Morgental, Kindred), Werwolf-Gebiet s31 (Dunkelmond-Wald;
#   das Original stellt dort fest 4:10 ein, Faktor 0,71) und der Düsterwald (Box-Bereich 2673 in s2) sind immer Nacht, mit
#   hellerem Mondlicht als die Nachtwerte der Daten (moon_light).
# ====================================================

const DAY_SECONDS = 4.0 * 3600.0 # ein Spieltag in echten Sekunden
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

var offset = 0.0 # s: Server-Uhr - eigene Uhr
var zone = 0 # s: Zeitzone des Servers (Ortszeit = UTC + zone)
var has_time = false
var fixed_time = -1.0 # feste Tageszeit 0 .. 1 (Test), < 0 = nach der Uhr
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

# Tageszeit 0 .. 1 im 4-Stunden-Tag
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

# Helligkeit von Gelände und Gebäuden (angelica_light.z)
func brightness() -> float:
	return lerpf(1.0, MOON_BRIGHTNESS, moon)
