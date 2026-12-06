extends Node

# ====================================================
# Mauszeiger des Spiels (Bug-Fahrplan B3) wie CECGame::ChangeCursor: die Zeiger aus cursors\ der Spieldaten (EC_Resource.cpp
# l_aCursorFiles, Reihenfolge = RES_CUR_*), animierte .ani mit ihren Schritten und Zeiten (Data/angelica_cursor.gd).
# Welcher Zeiger über der Welt gilt, bestimmt world_screen.gd (CECHostPlayer::EstimateCursor); über der Oberfläche der
# normale. Verstecken / Einfangen bei gedrückter Maustaste über der Welt: local_player.gd. Ohne Fenster (headless) wird nur
# der Zustand geführt.
# ====================================================

const CursorFile = preload("res://addons/PWE-Manager/Data/angelica_cursor.gd")
const FILES = "res://addons/PWE-Manager/Data/angelica_files.gd"

enum {NORMAL, ATTACK, TALK, PICKUP, REPAIR, HAND, DRAG, REC_CUT, REC_REVIEW, DIG_0, DIG_1, DIG_2, DIG_3, DIG_4, DIG_5,
	DESTROY, IDENTIFY, BUY, SELL, SPLIT, FORGOT, REPAIRTOOL, LOCK, MAGIC}
const NAMES = ["normal.ani", "attack.ani", "talk.ani", "pick.ani", "repair.cur", "hand.cur", "drag.ani", "recordcut.cur",
	"recordpreview.cur", "dig0.ani", "dig1.ani", "dig2.ani", "dig3.ani", "dig4.ani", "dig5.ani", "destroy.ani",
	"identify.ani", "buy.ani", "Sell.ani", "split.ani", "forget.cur", "rapair.cur", "Lock.ani", "magic.ani"]
# Godot-Zeigerformen, die den Spielzeiger bekommen (Textfelder und Knöpfe zeigen im Original denselben Zeiger)
const SHAPES = [Input.CURSOR_ARROW, Input.CURSOR_IBEAM, Input.CURSOR_POINTING_HAND]

var kind = -1 # gezeigter Zeiger (RES_CUR_*)
var loaded = 0 # gelesene Zeiger-Dateien
var _cursors = {} # Art -> {textures, hotspots, steps, delays}
var _step = 0
var _t = 0.0
var _window = true


# Zeiger der Spieldaten lesen -> "" oder Fehler
func setup(data_root: String) -> String:
	_window = DisplayServer.get_name() != "headless"
	var files = load(FILES).new(data_root)
	var dir: String = files.resolve("cursors")
	if dir == "":
		return "cursors\\ fehlt in den Spieldaten"
	for i in NAMES.size():
		var p: String = files.resolve(NAMES[i], dir)
		if p == "":
			continue
		var c = CursorFile.read(files.get_bytes(p))
		if c.is_empty():
			continue
		c["textures"] = c["frames"].map(func(img): return ImageTexture.create_from_image(img))
		_cursors[i] = c
		loaded += 1
	set_kind(NORMAL)
	return ""

func has_kind(k: int) -> bool:
	return _cursors.has(k)

# Zeiger wechseln (RES_CUR_*); fehlt er, bleibt der normale
func set_kind(k: int) -> void:
	if not _cursors.has(k):
		k = NORMAL
	if k == kind:
		return
	kind = k
	_step = 0
	_t = 0.0
	_apply()

func _process(delta: float) -> void:
	var c = _cursors.get(kind)
	if c == null or c["steps"].size() <= 1:
		return
	_t += delta
	var d = maxf(0.01, float(c["delays"][_step]))
	if _t < d:
		return
	_t -= d
	_step = (_step + 1) % c["steps"].size()
	_apply()

func _apply() -> void:
	var c = _cursors.get(kind)
	if c == null or not _window:
		return
	var f = int(c["steps"][_step])
	for shape in SHAPES:
		Input.set_custom_mouse_cursor(c["textures"][f], shape, Vector2(c["hotspots"][f]))

# Beim Beenden die Zeiger freigeben (Input hielte die Texturen sonst über das Ende des Grafikservers hinaus)
func _exit_tree() -> void:
	if _window:
		for shape in SHAPES:
			Input.set_custom_mouse_cursor(null, shape)
	_cursors.clear()
	kind = -1

# Bild des gerade gezeigten Schritts (Tests)
func current_image() -> Image:
	var c = _cursors.get(kind)
	return c["frames"][int(c["steps"][_step])] if c != null else null
