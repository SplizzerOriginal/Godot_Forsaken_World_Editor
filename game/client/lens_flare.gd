extends Control

# ====================================================
# Linsenreflex der Sonne wie das Original (Video-Fahrplan V8, Video 5 0:30; CECSunMoon::RenderSolarFlare / UpdateLensFlares,
# Einstellung Chk_Sunflare = SunFlare, Standard an):
# - Sicht: sechs Proben um den sichtbaren Himmelskörper (Mitte, oben, halb oben, unten, links, rechts im Abstand 0,2 * halbe
#   Größe), jede frei 0,4 (solarflare_14.txt, gesättigt: ab drei freien Proben voll); außerhalb des Bildes 0. Das Original
#   liest dafür die Tiefe des Bildes, hier Strahlen gegen Gelände und Gebäude (Ebene 1); Gebäude zählen nur bis zu ihrer
#   Sichtweite (dahinter zeichnet die Welt sie nicht, ihre Kollision steht aber für die ganze Kachel). Der Wert gleitet in 200 ms nach
#   (Alpha tick / 200 in einen 1 x 1-Speicher), beim ersten Bild sofort.
# - 15 Flecken aus flares.bmp (4 x 4 Felder) auf der Linie vom Punkt 15 m vor der Kamera zur Sonne (Abstände 860 ... -9 m),
#   halbe Größe als Anteil der Bildhöhe; nur Flecken, deren Mitte im Bild liegt. Farbe = Bild * Sonnenfarbe * 0,8 * Sicht,
#   addiert (SRCALPHA / ONE). Nur bei Sonne über dem Horizont.
# - Mond: moonflare.bmp auf dem Viereck des Mondes (40 x 40 unter seiner Richtung) in halber Mondfarbe * Sicht.
# - Über dem gespiegelten 3D-Bild (mirror_view.gd: X der Bildschirmpunkte gespiegelt), unter der Oberfläche.
# Nicht nachgebaut: das zusätzliche Abendglühen dieser Funktion (sunshine.bmp mit Sicht; sky.gd zeichnet das gewöhnliche).
# ====================================================

const MirrorView = preload("mirror_view.gd")
const Files = preload("res://addons/PWE-Manager/Data/angelica_files.gd")
const NATURE_DIR = "textures/nature/"
const SKY_FAR = 100.0 # wie sky.gdshader
const SUN_UNIT = 10.0 # Sonne 20 x 20 unter ihrer Richtung (mal sun_scale)
const MOON_UNIT = 20.0 # Mond 40 x 40
const CENTER_AHEAD = 15.0 # m vor der Kamera: Ausgangspunkt der Reflex-Linie
# Flecken (UpdateLensFlares): halbe Größe (Anteil der Bildhöhe), Abstand auf der Linie (m), Feld in flares.bmp, Feldgröße
const SIZES = [0.06, 0.45, 0.35, 0.04, 0.09, 0.05, 0.04, 0.015, 0.02, 0.07, 0.12, 0.03, 0.03, 0.15, 0.3]
const DISTS = [860.0, 100.0, 100.0, 40.0, 25.0, 20.0, 10.0, 4.0, -2.5, -4.0, -4.4, -4.5, -6.2, -8.0, -9.0]
const WHITE_RING = Vector2(0.75, 0.25)
const BLUE_DISK = Vector2(0.0, 0.0)
const BLUE_DISK_WEAK = Vector2(0.25, 0.0)
const BROWN_RING = Vector2(0.5, 0.0)
const WHITE_GRADIENT = Vector2(0.75, 0.0)
const GREEN_RING = Vector2(0.25, 0.25)
const RAINBOW_RING = Vector2(0.5, 0.25)
const BLUE_GRADIENT = Vector2(0.0, 0.5)
const WHITE_RED_RING = Vector2(0.25, 0.5)
const WHITE_RED_RING2 = Vector2(0.5, 0.5)
const UVS = [WHITE_RING, WHITE_RED_RING, WHITE_RED_RING2, BLUE_DISK, BLUE_DISK_WEAK, BLUE_DISK, BROWN_RING, WHITE_GRADIENT,
	WHITE_GRADIENT, BROWN_RING, BROWN_RING, BROWN_RING, BLUE_GRADIENT, GREEN_RING, RAINBOW_RING]
const TILES = [0.25, 0.25, 0.5, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25]
# Sichtproben (Bildschirm: y nach unten), Abstand 0,2 * halbe Größe des Körpers; je freie Probe 0,4
const SAMPLES = [Vector2(0.0, 0.0), Vector2(0.0, -1.0), Vector2(0.0, -0.5), Vector2(0.0, 1.0), Vector2(-1.0, 0.0), Vector2(1.0, 0.0)]
const SAMPLE_SPREAD = 0.2
const SAMPLE_WEIGHT = 0.4
const FADE_MS = 200.0
const RAY_MASK = 1 # Gelände und Gebäude
const RAY_MIN = 2000.0 # m: Strahlen mindestens so weit (Kamera-Weite darüber)

const RAY_TRIES = 4 # übersprungene ferne Gebäude-Körper je Strahl höchstens

static var enabled = true # Einstellung sunflare (hud.gd, wirkt sofort)

var building_range = INF # m: so weit zeichnet die Welt Gebäude (world_screen.gd apply_sight)
var is_building: Callable # Körper -> Gebäude-Kollision? (world_screen.gd _building_bodies)

var camera: Camera3D
var flares_tex: Texture2D
var moon_tex: Texture2D
var sight = 0.0 # geglättete Sicht 0 .. 1 (Speicher des Originals)
var target = 0.0 # Sicht dieses Bildes (Test)
var drawn = 0 # Flecken (und Mond) dieses Bildes (Test)
var _first = true
var _body = {} # sichtbarer Himmelskörper: center (Richtung zur Mitte), right, up, half (halbe Größe in Himmelseinheiten)
var _sun_on = false
var _sun_col = Color.WHITE
var _sun_center = Vector3.UP
var _moon_on = false
var _moon_col = Color.WHITE
var _moon_corners: Array = [] # vier Ecken (Richtungen * SKY_FAR) des Mond-Vierecks
var _quads: Array = [] # [Ziel-Rechteck, Quell-Rechteck, Farbe] der Flecken dieses Bildes
var _moon_quad = null # [Bildschirm-Ecken, Farbe]


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var m = CanvasItemMaterial.new()
	m.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	material = m

# Bilder aus den Spieldaten (imp: ecm_importer.gd wie sky.gd); BMP ohne Alpha
func setup(imp) -> void:
	flares_tex = _load(imp, "flares.bmp")
	moon_tex = _load(imp, "moonflare.bmp")

static func _load(imp, name: String) -> Texture2D:
	if imp == null:
		return null
	var p: String = imp.find_game_file(NATURE_DIR + name)
	var img = Files.image_from_bytes(imp.files.get_bytes(p), name.get_extension()) if p != "" else null
	if img == null:
		return null
	if img.is_compressed():
		img.decompress()
	return ImageTexture.create_from_image(img)

# Je Bild (world_screen.gd): s = sky.gd flare_state (Richtungen, Farben, Größe, ob gezeigt)
func update(delta: float, s: Dictionary) -> void:
	var on = enabled and camera != null and is_instance_valid(camera) and flares_tex != null and not s.is_empty()
	_sun_on = on and bool(s.get("show_sun", false))
	_moon_on = on and bool(s.get("show_moon", false)) and moon_tex != null
	if not (_sun_on or _moon_on):
		_first = true
		sight = 0.0
		drawn = 0
		_quads = []
		_moon_quad = null
		visible = false
		return
	visible = true
	var sun_scale = float(s.get("sun_scale", 1.0))
	if _sun_on:
		var sb = _sprite(s["sun_dir"], SUN_UNIT * sun_scale)
		_sun_center = sb["center"]
		_sun_col = s["sun_color"]
		_body = sb
	if _moon_on:
		var mb = _sprite(s["moon_dir"], MOON_UNIT)
		_moon_col = s["moon_color"]
		_moon_corners = []
		for c in [Vector2(-1, 0), Vector2(1, 0), Vector2(1, -2), Vector2(-1, -2)]:
			_moon_corners.append(mb["dir"] * SKY_FAR + mb["right"] * (c.x * MOON_UNIT) + mb["up"] * (c.y * MOON_UNIT))
		if not _sun_on:
			_body = mb
	target = _visibility(_body)
	if _first:
		sight = target
		_first = false
	else:
		sight += (target - sight) * clampf(delta * 1000.0 / FADE_MS, 0.0, 1.0)
	_build()
	queue_redraw()

# Viereck eines Himmelskörpers wie sky.gdshader sprite_xy (oben = Kreuz(s, Kreuz(Y, s)), rechts = Kreuz(oben, s)), hängt
# unter der Richtung: Mitte eine halbe Größe darunter
static func _sprite(dir: Vector3, half: float) -> Dictionary:
	var s = dir.normalized()
	var r0 = Vector3.UP.cross(s)
	if r0.length_squared() < 1e-8:
		r0 = Vector3.RIGHT
	var up = s.cross(r0).normalized()
	var right = up.cross(s)
	var center = s * SKY_FAR - up * half
	return {"dir": s, "right": right, "up": up, "center": center, "half": half}

# Anteil freier Proben (je 0,4, höchstens 1); Proben außerhalb des Bildes zählen nicht
func _visibility(b: Dictionary) -> float:
	if b.is_empty():
		return 0.0
	var origin = camera.global_position
	var rect = get_viewport_rect()
	var space = camera.get_world_3d().direct_space_state if camera.is_inside_tree() else null
	var reach = maxf(RAY_MIN, camera.far)
	var v = SAMPLE_SPREAD * float(b["half"])
	var free = 0
	for d in SAMPLES:
		var p: Vector3 = b["center"] + b["right"] * (d.x * v) - b["up"] * (d.y * v) # Bildschirm-y nach unten = gegen oben
		var world = origin + p
		if camera.is_position_behind(world) or not rect.has_point(camera.unproject_position(world)):
			continue
		if space != null and _blocked(space, origin, p.normalized() * reach):
			continue
		free += 1
	return clampf(free * SAMPLE_WEIGHT, 0.0, 1.0)

# Verdeckt etwas Gezeichnetes den Strahl? Ferne Gebäude-Körper (jenseits building_range) überspringen
func _blocked(space: PhysicsDirectSpaceState3D, origin: Vector3, ray: Vector3) -> bool:
	var skip: Array[RID] = []
	for i in RAY_TRIES:
		var q = PhysicsRayQueryParameters3D.create(origin, origin + ray, RAY_MASK, skip)
		var hit = space.intersect_ray(q)
		if hit.is_empty():
			return false
		if is_building.is_valid() and origin.distance_to(hit["position"]) > building_range and is_building.call(hit["collider"]):
			skip.append(hit["rid"])
			continue
		return true
	return true

# Bildschirmpunkt im gespiegelten Bild; null hinter der Kamera
func _screen(world: Vector3):
	if camera.is_position_behind(world):
		return null
	var p = camera.unproject_position(world)
	if MirrorView.ON:
		p.x = get_viewport_rect().size.x - p.x
	return p

# Flecken und Mond-Schein dieses Bildes (UpdateLensFlares; gezeichnet in _draw)
func _build() -> void:
	_quads = []
	_moon_quad = null
	if sight <= 0.001:
		drawn = 0
		return
	var rect = get_viewport_rect()
	var origin = camera.global_position
	if _sun_on:
		var col = Color(_sun_col.r * 0.8 * sight, _sun_col.g * 0.8 * sight, _sun_col.b * 0.8 * sight, 1.0)
		var center = origin - camera.global_basis.z * CENTER_AHEAD
		var ray = (origin + _sun_center - center).normalized()
		var ts = flares_tex.get_size()
		for i in SIZES.size():
			var sp = _screen(center + ray * DISTS[i])
			if sp == null or not rect.has_point(sp):
				continue
			var half = SIZES[i] * rect.size.y
			_quads.append([Rect2(sp - Vector2(half, half), Vector2(half, half) * 2.0), Rect2(UVS[i] * ts, Vector2(TILES[i], TILES[i]) * ts), col])
	if _moon_on and _moon_corners.size() == 4:
		var pts = PackedVector2Array()
		for c in _moon_corners:
			var sp = _screen(origin + c)
			if sp == null:
				pts = PackedVector2Array()
				break
			pts.append(sp)
		if pts.size() == 4:
			_moon_quad = [pts, Color(_moon_col.r * 0.5 * sight, _moon_col.g * 0.5 * sight, _moon_col.b * 0.5 * sight, 1.0)]
	drawn = _quads.size() + (1 if _moon_quad != null else 0)

func _draw() -> void:
	for q in _quads:
		draw_texture_rect_region(flares_tex, q[0], q[1], q[2])
	if _moon_quad != null:
		draw_colored_polygon(_moon_quad[0], _moon_quad[1], PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]), moon_tex)
