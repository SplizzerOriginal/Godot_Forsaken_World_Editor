extends RefCounted

# ====================================================
# Ladebildschirm beim Betreten der Welt und beim Weltwechsel (Video-Fahrplan V12), wie CECLoadProgress / CDlgLoading:
#   Dialog   Eintritt ins Spiel (STATE_ENTER_GAME): Win_LoadingGame (LoadingGame.xml, blauer Balken); Weltwechsel
#            (STATE_CHANGE_WORLD / 1): mit Skin 0 ebenso, mit Skin 1 / 2 (nPreviousTheme) Win_LoadingGame1 (1LoadingGame.xml,
#            Kompass mit roten Markern). Dialoge aus der loadingui-Liste der Sprache.
#   Bild     sLoadingProgressWrapper (EC_GameRun.cpp): Gebiete der Ziel-Map am Zielpunkt (precinct.clt), höchste Priorität
#            (kleinster Wert) zuerst, stabil sortiert (CECInstance::GetPrecinctExtraInfo); das erste mit Eintrag in
#            InstanceWorld.lua (Instance[Welt][Gebiet]) gibt loadingImage, sonst MapLoading\<Map>.dds. Darüber dasselbe Bild
#            "_alpha" (farbig; das Grundbild ist eine Skizze), dessen Deckkraft mit dem Fortschritt steigt:
#            255 * Fortschritt * 1,4 (CDlgLoading::SetProgress). Beide als Sprite mit dem Bildbereich 0, 0, 1024, 768
#            (SetBackPic: größere Bilder, z.B. 1280 x 1024, zeigen nur diesen Ausschnitt), auf den Bildschirm gestreckt.
#            Fehlt das Bild, nimmt das Original keinen Ladebildschirm - hier dann login\<1-4>.dds wie beim Anmelden.
#   Tipps    LoadingTips.lua LoadingTips:GetRandomTips(Stufe, erster Eintritt) -> Txt_Tips (Text) / Txt_Tip (Quelle);
#            erster Eintritt = die Figur war vorher nie in der Welt (gilt die ganze Sitzung, wie create_time ==
#            lastlogin_time). Txt_Kingdom_Battle (Sterne des Königreichskriegs) bleibt versteckt.
#   Nicht hier: Img_Gfx (界面\界面切换效果.gfx, GFX in der Oberfläche fehlen allgemein), Farbverlauf der Texte (FadeColor).
# ====================================================

const LUA = "res://addons/PWE-Manager/Data/angelica_lua.gd"
const FILES = "res://addons/PWE-Manager/Data/angelica_files.gd"
const PRECINCT = "res://addons/PWE-Manager/Data/angelica_precinct.gd"
const GAME = "LoadingGame.xml"
const GAME1 = "1LoadingGame.xml"
const LOGIN_IMAGE = "login\\%d.dds"
const MAP_IMAGE = "MapLoading\\%s.dds"
const ALPHA_GAIN = 1.4
const SPRITE = Rect2(0, 0, 1024, 768)

var dlg = null # aui_dialog.gd
var image = "" # Bild der Spieldaten (Grundbild)
var tips: Array = [] # [Text, Quelle]
var alpha = 0.0 # Deckkraft des farbigen Bilds

# Ladebildschirm zeigen. info: Antwort des Servers zum Betreten (world, map, pos, char); changing = Weltwechsel;
# skin = ui_skin; first_session = erster Eintritt dieser Figur
func show_for(aui, data_root: String, language: String, info: Dictionary, changing: bool, skin: int, first_session: bool) -> void:
	dlg = aui.dialog(GAME1 if changing and skin != 0 else GAME)
	if dlg == null:
		dlg = aui.dialog(GAME)
	if dlg == null:
		return
	dlg.fill_screen = true # gestreckt wie CDlgLoading (B8), Img_Center behält seine Größe
	var files = load(FILES).new(data_root)
	var script_dir = _script_dir(files, language)
	var pos = info.get("pos", [0, 0, 0])
	var at = Vector2(float(pos[0]), float(pos[2])) if pos is Array and pos.size() >= 3 else Vector2.ZERO
	image = image_for(files, script_dir, int(info.get("world", -1)), str(info.get("map", "")), at)
	var base = _sprite(aui, image)
	var color = _sprite(aui, alpha_name(image)) if base != null else null
	if base == null:
		image = LOGIN_IMAGE % randi_range(1, 4)
		base = _sprite(aui, image)
	dlg.set_image("Img_Loading1", base)
	dlg.set_image("Img_Loading2", color)
	dlg.show_item("Img_Loading2", color != null)
	var level = int(info.get("char", {}).get("level", 1)) if info.get("char") is Dictionary else 1
	tips = random_tips(files, script_dir, level, first_session)
	if tips.size() >= 2:
		dlg.set_text("Txt_Tips", tips[0])
		dlg.set_text("Txt_Tip", tips[1])
	dlg.show_item("Txt_Kingdom_Battle", false)
	progress(0.0)
	aui.show_dialog(dlg)

func progress(f: float) -> void:
	if dlg == null:
		return
	for bar in ["Prgs_Loading1", "Prgs_loading2"]:
		dlg.set_progress(bar, f * 100.0)
	alpha = clampf(f * ALPHA_GAIN, 0.0, 1.0)
	var img = dlg.item("Img_Loading2")
	if img != null:
		img.modulate.a = alpha

func hide_from(aui) -> void:
	if dlg != null:
		aui.hide_dialog(dlg)

# Bild des Ladebildschirms für den Zielpunkt (x, z) einer Welt; "" ohne InstanceWorld.lua
static func image_for(files, script_dir: String, world_id: int, map_name: String, at: Vector2) -> String:
	if script_dir == "":
		return ""
	var lua = load(LUA).new(files)
	var path = files.resolve("instanceworld.lua", script_dir)
	if path == "" or lua.run_file(path) != "":
		lua.close()
		return ""
	var inst = lua.value("Instance")
	lua.close()
	if not inst is Dictionary:
		return ""
	var w = inst.get(world_id)
	if not w is Dictionary or str(w.get("path", "")).to_lower() != map_name.to_lower():
		w = null # Welt-ID passt nicht zur Map: nach dem Map-Ordner suchen (wie hud.gd)
		for k in inst:
			if k is int and inst[k] is Dictionary and str(inst[k].get("path", "")).to_lower() == map_name.to_lower():
				w = inst[k]
				break
	if not w is Dictionary:
		return ""
	var pr = load(PRECINCT).new()
	if pr.read(files, str(w.get("path", map_name))) == "":
		var ps = pr.precincts.filter(func(p): return p["poly"].size() >= 3 and Geometry2D.is_point_in_polygon(at, p["poly"]))
		for p in _stable_by_priority(ps):
			var e = w.get(int(p["id"]))
			if e is Dictionary:
				var img = str(e.get("loadingImage", ""))
				if img != "":
					return img
				break
	return MAP_IMAGE % str(w.get("path", map_name))

# "maploading\s9.dds" -> "maploading\s9_alpha.dds" (SetBackPic: vor ".dds")
static func alpha_name(file: String) -> String:
	var i = file.find(".dds")
	return file.substr(0, i) + "_alpha.dds" if i >= 0 else ""

# LoadingTips:GetRandomTips(Stufe, erster Eintritt) -> [Text, Quelle] oder []
static func random_tips(files, script_dir: String, level: int, first: bool) -> Array:
	if script_dir == "":
		return []
	var lua = load(LUA).new(files)
	var path = files.resolve("loadingtips.lua", script_dir)
	var out = []
	if path != "" and lua.run_file(path) == "":
		var r = lua.call_function("LoadingTips.GetRandomTips", [lua.value("LoadingTips"), level, first and level > 0])
		if not r.is_empty() and r[0] is Dictionary and r[0].has(1) and r[0].has(2):
			out = [str(r[0][1]), str(r[0][2])]
	lua.close()
	return out

static func _script_dir(files, language: String) -> String:
	for base in [language + "/script", "resources/" + language + "/script"]:
		var p = files.resolve(base)
		if p != "":
			return p
	return ""

# BubbleSort mit CompareCELPrecinctHighPriorityFirst: kleinster Prioritätswert zuerst, Gleiche in der Reihenfolge der Datei
static func _stable_by_priority(ps: Array) -> Array:
	var out = []
	for p in ps: # Einfügen hinter allen mit kleinerem oder gleichem Wert
		var i = out.size()
		while i > 0 and int(out[i - 1]["priority"]) > int(p["priority"]):
			i -= 1
		out.insert(i, p)
	return out

# Bild als Sprite mit dem Bildbereich 0, 0, 1024, 768 (größere Bilder: Ausschnitt oben links); null wenn es fehlt
static func _sprite(aui, file: String) -> Texture2D:
	if file == "":
		return null
	var tex: Texture2D = aui.texture(file)
	if tex == null or tex.get_width() <= 0:
		return null
	if tex.get_width() <= SPRITE.size.x and tex.get_height() <= SPRITE.size.y:
		return tex
	var at = AtlasTexture.new()
	at.atlas = tex
	at.region = Rect2(SPRITE.position, Vector2(minf(SPRITE.size.x, tex.get_width()), minf(SPRITE.size.y, tex.get_height())))
	return at
