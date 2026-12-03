extends Control

# ====================================================
# Schwebende Zahlen und Kopfbalken wie das Original (Video-Fahrplan V6), gezeichnet als Bildschirm-Bilder über dem 3D-Bild
# (eigene Ebene MirrorView.OVERLAY_LAYER, unter der Oberfläche):
# - Zahlen wie CECBubbleDecalList::BubbleText / CECIconDecal: je Ziffer ein Feld der Bilder surfaces\InGame\*.tga (11 Felder
#   nebeneinander: 0 - 9 und das Minus, CECImageRes LoadImageMultiItem 1 x 11), Wörter als eigenes Bild davor
#   ("KritTreffer" expose_*, "Verfehlt" miss_*, "Immun" immune_*, "EXP" exp_skyblue). Sprache = Bilder der Sprache.
# - Farbe nach ObjectUtil::GetBubbleDamagResIdx: 0 rot (Schaden an der eigenen Figur), 1 weiß (eigener Normalangriff),
#   2 gelb (eigene Fertigkeit), 3 orange (Gruppe / Begleiter). Gezeigt wird nur, woran die eigene Figur beteiligt ist
#   (IsBubbleDamageShow; Monster mit show_damage_info / show_injured_info 0 nie).
# - Ablauf wie CECBubbleDecal::Tick (Zeiten als Anteil der Lebenszeit): Schaden / Krit / Heilung / Verfehlt / Immun springen
#   auf (Größe 0,3 -> Spitze bis 14 % -> 0,8 ab 25 %; Spitze 1,5, Krit 3,0, sonst 0,8), fliegen die ersten 12,5 % mit 8 m/s
#   (nahe der Kamera langsamer: Abstand / 8, mindestens 0,05) schräg nach oben zur Seite und blenden ab 60 % aus, 1,6 s lang.
#   EXP steigt 1,3 s mit 1,2 m/s über dem Kopf (17 - 100 %), blendet ab 33 % aus. Lage und Richtung wie CECPlayer::BubbleText
#   / CECNPC::BubbleText (Schaden nach links, Heilung / Verfehlt / Immun nach rechts, Bildschirm-Seiten).
# - Kopfbalken wie CECNPC::RenderBars: roter Lebensbalken (headhp.tga, 111 x 4 in HeadBack.tga) unter dem Namen des gewählten
#   Monsters / der gewählten Figur (cMonsterHP / cElsePlayerHP = HEAD_INFO_SHOW_HINT, nur ausgewählt).
# Das 3D-Bild ist gespiegelt (mirror_view.gd): "links" im Bild ist +X der Kamera.
# ====================================================

const MirrorView = preload("mirror_view.gd")

enum {DAMAGE, CRIT, EXP, HEAL, MISS, IMMUNE}
const COLORS = ["red", "white", "yellow", "orange"]
const DIGITS = "InGame\\damage_%s.tga"
const CRIT_DIGITS = "InGame\\exposepoint_%s.tga"
const CRIT_WORD = "InGame\\expose_%s.tga"
const MISS_WORD = "InGame\\miss_%s.tga"
const IMMUNE_WORD = "InGame\\immune_%s.tga"
const EXP_WORD = "InGame\\exp_skyblue.tga"
const EXP_DIGITS = "InGame\\exppoint_skyblue.tga"
const HEAL_DIGITS = "InGame\\cure_green.tga"
const BAR_BACK = "InGame\\HeadBack.tga"
const BAR_HP = "InGame\\headhp.tga"
const CELLS = 11
const MINUS = 10
const BAR_WIDTH = 111 # HEAD_BAR_WIDTH
const BAR_EDGE = 2 # HEAD_BAR_WIDTH_EDGE / HEAD_BAR_HEIGHT_EDGE
const BAR_HEIGHT = 4 # GetHeadBarHeight HEIGHT_SMALL
const MAX_BUBBLES = 80
# je Art: Lebenszeit ms, Sprung [Anfang, Spitze, Ende] (leer = keiner), Tempo, Bewegung [von, bis], Ausblenden ab
const KINDS = {
	DAMAGE: {"life": 1600, "jump": [0.3, 1.5, 0.8], "speed": 8.0, "move": [0.0, 0.125], "alpha": 0.6},
	CRIT: {"life": 1600, "jump": [0.3, 3.0, 0.8], "speed": 8.0, "move": [0.0, 0.125], "alpha": 0.6},
	HEAL: {"life": 1600, "jump": [0.3, 0.8, 0.8], "speed": 8.0, "move": [0.0, 0.125], "alpha": 0.6},
	MISS: {"life": 1600, "jump": [0.3, 0.8, 0.8], "speed": 8.0, "move": [0.0, 0.125], "alpha": 0.6},
	IMMUNE: {"life": 1600, "jump": [0.3, 0.8, 0.8], "speed": 8.0, "move": [0.0, 0.125], "alpha": 0.6},
	EXP: {"life": 1300, "jump": [], "speed": 1.2, "move": [0.17, 1.0], "alpha": 0.33},
}
const SCALE_T = [0.0, 0.14, 0.15, 0.25] # SetScaleTimeNode der springenden Zahlen

var aui # aui_manager.gd (texture)
var camera: Camera3D
var bar = {} # Kopfbalken: {pos: Vector3, frac: 0 .. 1}, leer = keiner
var made = 0 # Zahlen gezeigt (Tests)
var made_kinds = {} # je Art gezeigt (Tests: Schadenszahlen ohne EXP)
var last: Dictionary = {} # zuletzt erzeugte (Tests): {kind, parts, idx}
var _tex = {} # Datei -> Texture2D oder null
var _bubbles: Array = []
var _was_drawn = false


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

# Eine Zahl / ein Wort an einer Figur: at = Füße, half = halbe Höhe; num = Zahl (Schaden, Heilung, EXP); idx = Farbe (COLORS);
# host = an der eigenen Figur (andere Richtung, Schaden mit Minus)
func bubble(kind: int, at: Vector3, half: float, num: int, idx: int, host: bool) -> bool:
	if camera == null or not is_instance_valid(camera) or not KINDS.has(kind):
		return false
	var col = COLORS[clampi(idx, 0, COLORS.size() - 1)]
	var parts = []
	match kind:
		DAMAGE:
			parts = _digits(DIGITS % col, num, host)
		CRIT:
			parts = [[CRIT_WORD % col, -1]] + _digits(CRIT_DIGITS % col, num, host)
		HEAL:
			parts = _digits(HEAL_DIGITS, num, false)
		MISS:
			parts = [[MISS_WORD % col, -1]]
		IMMUNE:
			parts = [[IMMUNE_WORD % col, -1]]
		EXP:
			parts = [[EXP_WORD, -1]] + _digits(EXP_DIGITS, num, false)
	for p in parts:
		if _texture(p[0]) == null:
			return false # Bilder fehlen (Daten ohne surfaces): nichts
	var b = camera.global_basis
	var left: Vector3 = b.x if MirrorView.ON else -b.x # Bildschirm-links (das Bild ist gespiegelt)
	var up: Vector3 = b.y
	var pos = at + Vector3(0, half, 0)
	var dir = up
	var side = -left if kind in [HEAL, MISS, IMMUNE] else left
	if kind == EXP:
		pos.y += 2.1 * half
	elif host:
		var r = randf_range(-0.4, 0.2)
		dir = ((1.0 - absf(r)) * side + r * up).normalized()
		pos.y += randf_range(-0.2, 0.7) * half
		pos += randf_range(0.4, 0.6) * side if kind == CRIT else randf_range(0.2, 0.4) * side
	else:
		var r = randf_range(0.15, 0.65)
		dir = r * side + (1.0 - r) * up
		if kind != CRIT:
			dir = dir.normalized() # CECNPC / CECPlayer::BubbleText: beim Krit ohne Normalize
		pos.y += randf_range(-0.2, 0.5) * half
		pos += randf_range(0.4, 0.6) * side if kind == CRIT else randf_range(0.2, 0.4) * side
	var k: Dictionary = KINDS[kind]
	if _bubbles.size() >= MAX_BUBBLES:
		_bubbles.pop_front()
	_bubbles.append({"pos": pos, "vel": dir * float(k["speed"]), "t": 0.0, "k": k, "parts": parts})
	made += 1
	made_kinds[kind] = int(made_kinds.get(kind, 0)) + 1
	last = {"kind": kind, "parts": parts.map(func(p): return [str(p[0]).get_file(), p[1]]), "idx": idx}
	queue_redraw()
	return true

static func _digits(file: String, num: int, minus: bool) -> Array:
	var out = []
	if num < 0:
		minus = true
		num = -num
	if minus:
		out.append([file, MINUS])
	for c in str(num):
		out.append([file, int(c)])
	return out

func clear() -> void:
	_bubbles.clear()
	bar = {}
	queue_redraw()

func active() -> int:
	return _bubbles.size()

func _texture(file: String) -> Texture2D:
	if not _tex.has(file):
		_tex[file] = aui.texture(file) if aui != null else null
	return _tex[file]

func _process(delta: float) -> void:
	if _bubbles.is_empty() and bar.is_empty():
		if _was_drawn:
			_was_drawn = false
			queue_redraw()
		return
	var cam = camera.global_position if camera != null and is_instance_valid(camera) else Vector3.ZERO
	for bb in _bubbles.duplicate():
		var k: Dictionary = bb["k"]
		var life = float(k["life"]) / 1000.0
		var t: float = bb["t"]
		if t >= life:
			_bubbles.erase(bb)
			continue
		var mv: Array = k["move"]
		if t >= life * mv[0] and t < life * mv[1]:
			var ratio = clampf((bb["pos"] as Vector3).distance_to(cam) / 8.0, 0.05, 1.0)
			bb["pos"] += ratio * (bb["vel"] as Vector3) * delta
		bb["t"] = t + delta
	_was_drawn = true
	queue_redraw()

# Zustand einer Zahl zur Zeit t: [Größe, Alpha] (CECBubbleDecal::Tick)
static func state(k: Dictionary, t: float) -> Array:
	var life = float(k["life"]) / 1000.0
	var a = 1.0
	var at = life * float(k["alpha"])
	if t >= life:
		a = 0.0
	elif t >= at:
		a = (life - t) / (life - at)
	var s = 1.0
	var j: Array = k["jump"]
	if not j.is_empty():
		var c = SCALE_T.map(func(x): return x * life)
		if t < c[0]:
			s = j[0]
		elif t < c[1]:
			s = j[0] + (t - c[0]) / (c[1] - c[0]) * (j[1] - j[0])
		elif t < c[2]:
			s = j[1]
		elif t < c[3]:
			s = j[2] + (c[3] - t) / (c[3] - c[2]) * (j[1] - j[2])
		else:
			s = j[2]
	return [s, a]

# Bildschirmpunkt eines Weltpunkts im gespiegelten Bild; null hinter der Kamera
func _screen(p: Vector3):
	if camera == null or not is_instance_valid(camera) or camera.is_position_behind(p):
		return null
	var s = camera.unproject_position(p)
	if MirrorView.ON:
		s.x = get_viewport_rect().size.x - s.x
	return s

func _draw() -> void:
	if not bar.is_empty():
		_draw_bar()
	for bb in _bubbles:
		var sa = state(bb["k"], bb["t"])
		if sa[1] <= 0.0:
			continue
		var at = _screen(bb["pos"])
		if at == null:
			continue
		var sizes = []
		var w = 0.0
		var h = 0.0
		for p in bb["parts"]:
			var tex = _texture(p[0])
			var cell = Vector2(tex.get_width() / float(CELLS), tex.get_height()) if p[1] >= 0 else Vector2(tex.get_size())
			sizes.append(cell)
			w += cell.x
			h = maxf(h, cell.y)
		var s: float = sa[0]
		var x = at.x - w * s * 0.5
		var y = at.y - h * s * 0.5
		var mod = Color(1, 1, 1, sa[1])
		for i in bb["parts"].size():
			var p = bb["parts"][i]
			var tex = _texture(p[0])
			var cell: Vector2 = sizes[i]
			var src = Rect2(cell.x * p[1], 0, cell.x, cell.y) if p[1] >= 0 else Rect2(Vector2.ZERO, cell)
			draw_texture_rect_region(tex, Rect2(x, y, cell.x * s, cell.y * s), src, mod)
			x += cell.x * s

func _draw_bar() -> void:
	var at = _screen(bar["pos"])
	var back = _texture(BAR_BACK)
	var hp = _texture(BAR_HP)
	if at == null or back == null or hp == null:
		return
	var x = roundf(at.x - BAR_WIDTH / 2.0)
	var y = roundf(at.y - BAR_HEIGHT / 2.0)
	draw_texture_rect(back, Rect2(x - BAR_EDGE, y - BAR_EDGE, BAR_WIDTH + BAR_EDGE * 2, BAR_HEIGHT + BAR_EDGE * 2), false)
	var frac = clampf(float(bar["frac"]), 0.0, 1.0)
	var n = ceilf(BAR_WIDTH * frac)
	if n > 0:
		draw_texture_rect_region(hp, Rect2(x, y, n, BAR_HEIGHT), Rect2(0, 0, hp.get_width() * frac, hp.get_height()))
