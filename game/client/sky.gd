extends RefCounted

# ====================================================
# Himmel wie das Original (Himmel-Fahrplan H1 - H4, Wunsch des Spielers 02.12.): A3DSkySphere (Kappe + zwei Rundum-Hälften)
# und CECSunMoon (Sonne, Abendglühen, Mond), dazu Mondphase und Sterne. Ein Godot-Himmel (Sky mit sky.gdshader) statt Netzen:
# der Shader rechnet für jede Blickrichtung aus, welche Stelle der Original-Kuppel sie trifft.
# - Bilder je Box-Bereich (angelica_world.gd fog_areas sky / sky_n unter textures\sky): Kappe, Rundum vorn, Rundum hinten,
#   für Tag und Nacht. Es gilt der Bereich am Ort der Figur (fog.gd area, wie CECScene::AdjustEnvironment); ein Wechsel
#   blendet über die Übergangszeit des neuen Bereichs (dwTransTime) über, sobald seine Bilder geladen sind (im Hintergrund,
#   WorkerThreadPool; das Original lädt ebenso nach). Tag -> Nacht nach dem Tag-Nacht-Faktor (NIGHT_FROM - NIGHT_TO).
# - Eigene Himmel (OVERRIDES): Schlafender Dschungel s4 - der Sumpf-Himmel 沼泽天空 der Spieldaten (im Original ungenutzt)
#   statt des türkisen Mexiko-Himmels, nachts dunkel grünlich, dazu Nebel in den Farben des Sumpfs (fog_override). Gegenden,
#   deren Daten nachts dieselben Bilder nennen (s9, s10, Instanzen), bekommen nachts dieselben Bilder dunkelblau (SYNTH_TINT).
# - Wolken: die Kappe zieht wie ANIM_PROP (cap_tile-fach wiederholt, CAP_SPEED Wiederholungen je s in U und V).
# - Sonne und Mond (CECSunMoon::Render): Sonne sun.bmp, Größe 1 + 2 * Tag-Nacht-Faktor, Farbe = Sonne des Tages, zur Nacht
#   hin orange; Abendglühen sunshine.bmp nur in der Dämmerung (Stärke nach dem Faktor, abends 0,8). Mond moon111.tga (das
#   echte Mondbild; moon.tga der Daten ist rot) in 0,5 + halber Mondlichtfarbe, mit Phase (day_night.gd moon_phase: echter
#   Mondkalender oder von Hand, Server-Einstellung mondphase). Bahnen = Lichtbahnen (day_night.gd sky_bodies).
#   Sichtbar wie das Original nach den Flags des Standard-Bereichs (Sonne 0x08, Mond 0x10), auf den Hauptwelten
#   (Server/maps.json Typ "Welt") immer.
# - Sterne nachts (nicht im Original), wo der Himmel dunkel ist.
# ====================================================

const SHADER = preload("sky.gdshader")
const Files = preload("res://addons/PWE-Manager/Data/angelica_files.gd")
const MAPS_JSON = "res://addons/PWE-Manager/Server/maps.json"
const SKY_DIR = "textures/sky/"
const NATURE_DIR = "textures/nature/"
const SPRITE_FILES = ["moon111.tga", "sun.bmp", "sunshine.bmp"] # Atlas: Mond 512 links, Sonne / Glühen rechts
const CAP_SPEED = 0.018 # Wiederholungen der Kappe je s (ANIM_PROP fCapSpeedU / V)
const CAP_TILE = 8.0 # ANIM_PROP fCapTile (CECScene ruft TransSky ohne eigene Werte)
const NIGHT_FROM = 0.3 # Tag-Nacht-Faktor: Himmel beginnt zur Nacht zu wechseln
const NIGHT_TO = 0.9
const MIN_FADE = 1.0 # s: Überblendung zwischen Bereichen mindestens
const SYNTH_TINT = Color(0.2, 0.24, 0.38) # Nacht aus den Tagesbildern
const DEFAULT_SKY = ["希腊天空\\希腊正常白天顶.bmp", "希腊天空\\希腊正常白天侧1.bmp", "希腊天空\\希腊正常白天侧2.bmp"]
const DEFAULT_SKY_N = ["希腊天空\\希腊夜顶.bmp", "希腊天空\\希腊夜晚侧.bmp", "希腊天空\\希腊夜晚侧.bmp"]
const SWAMP = ["沼泽天空\\skybloomtes.bmp", "沼泽天空\\01.bmp", "沼泽天空\\02.bmp"]
# Map -> Ersatz für die Standard-Bereiche: sky / sky_n, tint / tint_n, fog / fog_n (Nebelfarbe Tag / Nacht), cap_speed,
# stars (Anteil der Sterne)
const OVERRIDES = {
	"s4": {"sky": SWAMP, "sky_n": SWAMP, "tint": Color(0.92, 0.97, 0.9), "tint_n": Color(0.2, 0.26, 0.22),
		"fog": Color(0.44, 0.5, 0.4), "fog_n": Color(0.14, 0.18, 0.15), "cap_speed": 0.008, "stars": 0.4},
}
const STAR_FROM = 0.55 # Tag-Nacht-Faktor, ab dem Sterne erscheinen

var sky: Sky
var material: ShaderMaterial
var map_name = ""
var outdoor = false # Hauptwelt: Sonne und Mond immer
var has_sun = false
var has_moon = false
var _imp = null # ecm_importer.gd: Spieldaten (find_game_file, files.get_bytes; nur im Hauptthread)
var _tex = {} # Name -> Texture2D (null = nicht lesbar)
var _tasks = {} # Name -> [Task-ID, {img}]
var _cur: Array = [] # [Tag-Satz, Nacht-Satz]; Satz = {"names": [3], "tint": Color}
var _prev: Array = []
var _want_key = ""
var _area_mix = 1.0
var _fade = 1.0
var _cap_uv = Vector2.ZERO
var _cap_speed = CAP_SPEED
var _time = 0.0
var _params = {} # zuletzt gesetzt
var override = {}
var synth_night = true # Nacht aus den Tagesbildern abdunkeln (nicht in Mondlicht-Gebieten: deren Bilder sind schon Nacht)
var _blank: Texture2D # fehlendes Bild: durchsichtig (dort bleibt der Hintergrund)
var flare_state = {} # Sonne und Mond für den Linsenreflex (lens_flare.gd), je update


# env: Umgebung der Map; areas: Bereiche der Map (angelica_world.gd fog_areas; der Ersatz der Map ändert ihren Nebel, also
# vor fog.gd setup); imp: ecm_importer.gd zum Lesen der Spieldaten; synth: Nacht ohne eigene Bilder abdunkeln
func setup(env: Environment, areas: Array, p_map: String, imp, synth: bool = true) -> void:
	map_name = p_map
	_imp = imp
	synth_night = synth
	var blank = Image.create_empty(1, 1, false, Image.FORMAT_RGBA8)
	blank.fill(Color(0, 0, 0, 0))
	_blank = ImageTexture.create_from_image(blank)
	override = OVERRIDES.get(map_name, {})
	outdoor = _is_world(map_name)
	for a in areas:
		if a["default"]:
			has_sun = has_sun or (int(a["flags"]) & 0x08) != 0
			has_moon = has_moon or (int(a["flags"]) & 0x10) != 0
		if not override.is_empty() and a["default"]:
			_apply_fog_override(a)
	material = ShaderMaterial.new()
	material.shader = SHADER
	sky = Sky.new()
	sky.sky_material = material
	sky.radiance_size = Sky.RADIANCE_SIZE_32 # Licht kommt nicht vom Himmel (Umgebung: Farbe)
	sky.process_mode = Sky.PROCESS_MODE_QUALITY
	_set_atlas()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	env.fog_sky_affect = 0.0

func _apply_fog_override(a: Dictionary) -> void:
	if override.has("fog") and a["day"].size() >= 3:
		a["day"] = [a["day"][0], a["day"][1], override["fog"]]
	if override.has("fog_n") and a["night"].size() >= 3:
		a["night"] = [a["night"][0], a["night"][1], override["fog_n"]]

static func _is_world(m: String) -> bool:
	if not FileAccess.file_exists(MAPS_JSON):
		return false
	var d = JSON.parse_string(FileAccess.get_file_as_string(MAPS_JSON))
	var list = d.get("maps", {}).get(m, []) if d is Dictionary else []
	return list is Array and not list.is_empty() and str(list[0].get("type", "")) == "Welt"

# Sätze [Tag, Nacht] eines Bereichs (mit Ersatz der Map und abgedunkelter Nacht ohne eigene Bilder)
func sets_for(area: Dictionary) -> Array:
	var day: Array = area.get("sky", [])
	var night: Array = area.get("sky_n", [])
	var tint = Color.WHITE
	var tint_n = Color.WHITE
	if not override.is_empty() and area.get("default", false):
		day = override.get("sky", day)
		night = override.get("sky_n", night)
		tint = override.get("tint", tint)
		tint_n = override.get("tint_n", tint_n)
	elif synth_night and day.size() == 3 and night == day:
		tint_n = SYNTH_TINT
	if day.size() != 3 or str(day[0]) == "":
		day = DEFAULT_SKY
	if night.size() != 3 or str(night[0]) == "":
		night = DEFAULT_SKY_N
	return [{"names": day, "tint": tint}, {"names": night, "tint": tint_n}]

static func _key(sets: Array) -> String:
	return str(sets.map(func(s): return [s["names"], s["tint"]]))

# Bilder eines Bereichs sofort laden (beim Betreten der Map hinter dem Ladebildschirm)
func preload_area(area: Dictionary) -> void:
	for s in sets_for(area):
		for n in s["names"]:
			if not _tex.has(n):
				_tex[n] = _texture(_decode(_read(n), n))

# Jedes Bild. area: Bereich am Ort (fog.gd area); dn: Tag-Nacht-Faktor; b: day_night.gd sky_bodies; sun_day / sun_night:
# Sonnenfarbe der Gegend am Tag / in der Nacht (Gamma); phase: Mondphase 0 .. 1; fog: Nebelfarbe (Hintergrund)
func update(delta: float, area: Dictionary, dn: float, b: Dictionary, sun_day: Color, sun_night: Color, phase: float,
		fog_color: Color) -> void:
	if material == null:
		return
	_time += delta
	_poll_tasks()
	if not area.is_empty():
		_want(sets_for(area), int(area.get("trans_ms", 0)))
	if _area_mix < 1.0:
		_area_mix = minf(1.0, _area_mix + delta / _fade)
	_cap_speed = float(override.get("cap_speed", CAP_SPEED))
	_cap_uv = Vector2(fposmod(_cap_uv.x + _cap_speed * delta, 1.0), fposmod(_cap_uv.y + _cap_speed * delta, 1.0))
	var night = smoothstep(NIGHT_FROM, NIGHT_TO, dn)
	_param("night_mix", night)
	_param("area_mix", _area_mix)
	_param("cap_uv", _cap_uv)
	_param("cap_tile", CAP_TILE)
	_param("horizon_color", Vector3(fog_color.r, fog_color.g, fog_color.b))
	# Sonne: Tagesfarbe, zur Nacht orange (CECScene: DirLtColor * df + (1, 0,5, 0) * nf); Glühen nur in der Dämmerung
	var show_sun = (has_sun or outdoor) and bool(b.get("sun_up", false))
	var sc = (sun_day * (1.0 - dn) + Color(1.0, 0.5, 0.0) * dn).clamp()
	_param("sun_dir", b.get("sun", Vector3.UP))
	_param("sun_color", Vector4(sc.r, sc.g, sc.b, 1.0 if show_sun else 0.0))
	_param("sun_scale", 1.0 + dn * 2.0)
	var shine = shine_strength(dn, bool(b.get("evening", false)))
	_param("shine_color", Vector4(sc.r, sc.g, sc.b, shine if show_sun else 0.0))
	# Mond: 0,5 + halbe Mondlichtfarbe (CECSunMoon: 0x808080 | Farbe >> 1)
	var show_moon = (has_moon or outdoor) and bool(b.get("moon_up", false))
	var mc = Color(0.5 + sun_night.r * 0.5, 0.5 + sun_night.g * 0.5, 0.5 + sun_night.b * 0.5).clamp()
	_param("moon_dir", b.get("moon", Vector3.UP))
	_param("moon_color", Vector4(mc.r, mc.g, mc.b, 1.0 if show_moon else 0.0))
	_param("moon_phase", phase)
	_param("stars", smoothstep(STAR_FROM, 1.0, dn) * float(override.get("stars", 1.0)) if (has_moon or outdoor) else 0.0)
	flare_state = {"show_sun": show_sun, "sun_dir": b.get("sun", Vector3.UP), "sun_color": sc, "sun_scale": 1.0 + dn * 2.0,
		"show_moon": show_moon, "moon_dir": b.get("moon", Vector3.UP), "moon_color": mc}
	_param("star_time", fmod(_time, 1000.0))

# Abendglühen nach dem Tag-Nacht-Faktor wie CECSunMoon::Render (vSunShine), abends gedämpft
static func shine_strength(dn: float, evening: bool) -> float:
	var s = 0.0
	if dn <= 0.0 or dn >= 1.0 or dn < 0.3:
		s = 0.0
	elif dn < 0.6:
		s = (dn - 0.3) / 0.3
	elif dn < 0.8:
		s = 1.0
	else:
		s = (1.0 - dn) / 0.2
	return s * (0.8 if evening else 1.0)

# Gewünschte Sätze: sind ihre Bilder da, überblenden (die bisherigen werden C / D); sonst laden
func _want(sets: Array, trans_ms: int) -> void:
	var k = _key(sets)
	if k == _want_key:
		return
	var ready = true
	for s in sets:
		for n in s["names"]:
			if not _tex.has(n):
				ready = false
				_request(n)
	if not ready:
		return
	_want_key = k
	if _cur.is_empty():
		_cur = sets
		_area_mix = 1.0
	else:
		_prev = _cur
		_cur = sets
		_area_mix = 0.0
		_fade = maxf(MIN_FADE, trans_ms / 1000.0)
	_bind("a", _cur[0])
	_bind("b", _cur[1])
	if not _prev.is_empty():
		_bind("c", _prev[0])
		_bind("d", _prev[1])
	_trim()

func _bind(slot: String, s: Dictionary) -> void:
	var n: Array = s["names"]
	for i in 3:
		var t = _tex.get(n[i])
		material.set_shader_parameter(["cap_", "front_", "back_"][i] + slot, t if t != null else _blank)
	var t: Color = s["tint"]
	material.set_shader_parameter("tint_" + slot, Vector3(t.r, t.g, t.b))

# Nur die Bilder der aktuellen und vorigen Sätze behalten (Speicher)
func _trim() -> void:
	var keep = {}
	for s in _cur + _prev:
		for n in s["names"]:
			keep[n] = true
	for n in _tex.keys():
		if not keep.has(n):
			_tex.erase(n)

func _param(key: String, v) -> void:
	if _params.get(key) == v:
		return
	_params[key] = v
	material.set_shader_parameter(key, v)

# Datei lesen (Hauptthread: das Dateisystem der Spieldaten ist nicht für Threads gebaut), dekodieren im Hintergrund
func _request(name: String) -> void:
	if _tasks.has(name):
		return
	var b = _read(name)
	var box = {}
	var id = WorkerThreadPool.add_task(func(): box["img"] = _decode(b, name), false, "Himmel")
	_tasks[name] = [id, box]

func _poll_tasks() -> void:
	for name in _tasks.keys():
		var t: Array = _tasks[name]
		if not WorkerThreadPool.is_task_completed(t[0]):
			continue
		WorkerThreadPool.wait_for_task_completion(t[0])
		_tasks.erase(name)
		_tex[name] = _texture(t[1].get("img"))

func _read(name: String) -> PackedByteArray:
	var p: String = _imp.find_game_file(SKY_DIR + name.replace("\\", "/"))
	return _imp.files.get_bytes(p) if p != "" else PackedByteArray()

static func _decode(b: PackedByteArray, name: String) -> Image:
	var img = Files.image_from_bytes(b, name.get_extension())
	if img == null:
		return null
	if img.is_compressed():
		if img.has_mipmaps():
			return img
		img.decompress()
	if not img.has_mipmaps():
		img.generate_mipmaps()
	return img

static func _texture(img: Image) -> Texture2D:
	return ImageTexture.create_from_image(img) if img != null else null

# Sonne, Abendglühen und Mond in einen Atlas (ein Sampler): 1024 x 512
func _set_atlas() -> void:
	var atlas = Image.create_empty(1024, 512, false, Image.FORMAT_RGBA8)
	atlas.fill(Color(0, 0, 0, 0))
	var at = [Rect2i(0, 0, 512, 512), Rect2i(512, 0, 256, 256), Rect2i(512, 256, 256, 128)]
	for i in SPRITE_FILES.size():
		var p: String = _imp.find_game_file(NATURE_DIR + SPRITE_FILES[i])
		var img = Files.image_from_bytes(_imp.files.get_bytes(p), SPRITE_FILES[i].get_extension()) if p != "" else null
		if img == null:
			continue
		if img.is_compressed():
			img.decompress()
		img.convert(Image.FORMAT_RGBA8)
		var r: Rect2i = at[i]
		if img.get_size() != r.size:
			img.resize(r.size.x, r.size.y, Image.INTERPOLATE_BILINEAR)
		atlas.blit_rect(img, Rect2i(Vector2i.ZERO, r.size), r.position)
	atlas.generate_mipmaps()
	material.set_shader_parameter("sprites", ImageTexture.create_from_image(atlas))

# Test: geladene Bilder, aktuelle Sätze
func state() -> Dictionary:
	return {"cur": _cur.map(func(s): return s["names"]), "prev": _prev.map(func(s): return s["names"]), "area_mix": _area_mix,
		"loading": _tasks.size(), "textures": _tex.size(), "params": _params}
