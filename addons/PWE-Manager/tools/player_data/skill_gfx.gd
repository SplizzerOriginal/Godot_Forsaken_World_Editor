extends SceneTree

# ====================================================
# Liste aller GFX der Spieler-Fertigkeiten (Wunsch des Spielers 07.12.: "alle Skill GFX Effekte bereits in den VRam laden
# ... der Werwolf soll auch die Skill GFX Effekte vom Barden im Vram haben"). Erzeugt
#   Data/skill_gfx.json         für den Client (game/client/fx_store.gd lädt sie einmal beim Spielstart und hält sie bis
#                               zum Beenden): gfx [GfxPath, ...] (relativ zu gfx\, nach Häufigkeit über alle Figuren
#                               absteigend - kommt das Speicher-Budget, fehlen die seltensten), sounds [Pfad, ...]
#   Docs/Skill-GFX-Liste.txt    dieselbe Liste zum Lesen: je Klasse die Fertigkeiten mit ihren GFX (Rasse / Geschlecht,
#                               wenn sie nur dort vorkommen), dazu Zahlen
# Woher die GFX einer Fertigkeit kommen (wie das Spiel sie abspielt):
#   Aktion: skill_templates.json actions (Formel mit player.action: Glaubens-Varianten 神族_ / 魔族_ werden alle genommen;
#     zu Fuß 0 - 9 und beritten 10 - 19), in der .ecm der Rasse / des Geschlechts (angelica_player_data.json ecm) die
#     kombinierte Aktion samt Waffen-Varianten (<Aktion ohne _空手>_<Waffe>): GFX- und Klang-Ereignisse (100 / 101) und die
#     Angriffspunkte (104) mit ihrer .att (Flug-, Boden- und Treffer-GFX)
#   Statuseffekte: states der Fertigkeit -> light der Vorlage (state_templates.json) -> GFX je Rasse / Klasse
#     (Data/angelica_buffs.gd light_gfx, buff_gfx.lua)
# Fertigkeiten: alle der Spielerklassen 1 - 9 (Rasse 0 oder die der Figur) und die allgemeinen (Klasse ab 44: Rasse,
# Quests, Berufe, Begleiter, Glaube ...); ohne Monster-Fertigkeiten (Klasse 43).
# Aufruf in einem Projekt mit dem Plugin unter res://addons/PWE-Manager:
#   godot --headless --path <Projekt> -s res://addons/PWE-Manager/tools/player_data/skill_gfx.gd [-- --client=res://Stock-PWE-Client]
# ====================================================

const PLUGIN = "res://addons/PWE-Manager/"
const Importer = preload("../../ECM/ecm_importer.gd")
const Buffs = preload("../../Data/angelica_buffs.gd")
const Skills = preload("../../Data/angelica_skills.gd")
const OUT = PLUGIN + "Data/skill_gfx.json"
const DOC = PLUGIN + "Docs/Skill-GFX-Liste.txt"
const MONSTER_CLASS = 43
const CLASS_NAMES = {1: "Krieger", 2: "Patriot", 3: "Assassine", 4: "Schütze", 5: "Magier", 6: "Priester", 7: "Vampir", 8: "Barde",
	9: "Seelensammler"} # 9 wie die Bücher der Klasse (SKILLTOME_SUB_TYPE 49771)
const RACE_NAMES = {1: "Mensch", 2: "Elf", 3: "Zwerg", 4: "Steinmensch", 5: "Kindred", 6: "Werwolf"}
const GENDERS = {"m": "männlich", "w": "weiblich"}

var importer
var buffs
var skill_names


func _initialize() -> void:
	var args = {}
	for a in OS.get_cmdline_user_args():
		var eq = a.find("=")
		if a.begins_with("--") and eq > 0:
			args[a.substr(2, eq - 2)] = a.substr(eq + 1)
	var t0 = Time.get_ticks_msec()
	var root = str(args.get("client", "res://Stock-PWE-Client"))
	importer = Importer.new(root)
	importer.runtime = true
	buffs = Buffs.new(importer.files, "Deu")
	var berr = buffs.open()
	skill_names = Skills.new(importer.files, "Deu")
	skill_names.open()
	var player: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(PLUGIN + "ECM/angelica_player_data.json"))
	var sk_data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(PLUGIN + "Server/skill_templates.json"))
	var st_data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(PLUGIN + "Server/state_templates.json"))
	var light_of = {}
	for st in st_data.get("states", []):
		light_of[int(st["id"])] = int(st.get("light", -1))
	# Rasse -> Klassen (Rollen der Fertigkeits-Daten: 人类战士 Rasse 1 Klasse 1 ...)
	var classes_of = {}
	for r in sk_data.get("roles", {}).values():
		var race = int(r["race"])
		var cls = int(r["class"])
		if race >= 1 and cls >= 1 and cls <= 9:
			if not classes_of.has(race):
				classes_of[race] = []
			if not cls in classes_of[race]:
				classes_of[race].append(cls)
	var skills = []
	for s in sk_data.get("skills", []):
		if int(s["class"]) != MONSTER_CLASS and (not s.get("actions", {}).is_empty() or not s.get("states", []).is_empty()):
			skills.append(s)
	var uses = {} # GfxPath -> Anzahl (Figur, Fertigkeit)
	var sounds = {}
	var per_skill = {} # ID -> {GfxPath: [Rolle "Rasse/Geschlecht", ...]}
	var roles_seen = 0
	var missing_ecm = []
	for race_key in player.get("ecm", {}):
		var race = int(race_key)
		for g in player["ecm"][race_key]:
			var rel = str(player["ecm"][race_key][g])
			var path = importer.find_game_file(rel)
			if path == "":
				missing_ecm.append(rel)
				continue
			var ecm: Dictionary = importer.read_ecm(path)
			if ecm.has("error"):
				missing_ecm.append(rel + ": " + str(ecm["error"]))
				continue
			roles_seen += 1
			var names = {}
			for a in ecm.get("actions", []):
				names[str(a["name"])] = true
			var events = Importer.action_events(ecm)
			var points = Importer.attack_points(ecm)
			var role = "%s/%s" % [RACE_NAMES.get(race, str(race)), GENDERS.get(g, g)]
			for s in skills:
				var cls = int(s["class"])
				if cls <= 9 and (not cls in classes_of.get(race, []) or not int(s["race"]) in [0, race]):
					continue
				if cls > 9 and not int(s["race"]) in [0, race]:
					continue
				var found = {}
				for act in _actions_of(s, names):
					for e in events.get(act, []):
						if int(e["type"]) == 101:
							sounds[str(e["files"][0])] = true
						else:
							found[str(e["files"][0])] = true
					for pt in points.get(act, []):
						for gfx in Importer.att_gfx(importer.att_of(str(pt[1]))):
							found[gfx] = true
				var lights = []
				for st in s.get("states", []):
					var l = int(light_of.get(int(st.get("id", 0)), -1))
					if l >= 0 and not l in lights:
						lights.append(l)
				if not lights.is_empty():
					for c in ([cls] if cls <= 9 else classes_of.get(race, [])):
						for gfx in buffs.light_gfx(race, c, lights):
							found[gfx] = true
				for gfx in found:
					var key = str(gfx).strip_edges()
					if key == "" or key == "0":
						continue
					uses[key] = int(uses.get(key, 0)) + 1
					var id = int(s["id"])
					if not per_skill.has(id):
						per_skill[id] = {}
					if not per_skill[id].has(key):
						per_skill[id][key] = []
					per_skill[id][key].append(role)
	# fehlende Dateien aussortieren (die Spieldaten nennen auch GFX, die es nicht gibt)
	var absent = []
	for gfx in uses.keys():
		if importer.find_game_file("gfx/" + gfx) == "":
			absent.append(gfx)
			uses.erase(gfx)
	var list = uses.keys()
	list.sort_custom(func(a, b): return [-int(uses[a]), a] < [-int(uses[b]), b])
	var snd = sounds.keys()
	snd.sort()
	var f = FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(JSON.stringify({"source": root, "note": "tools/player_data/skill_gfx.gd: GFX aller Spieler-Fertigkeiten, häufigste zuerst",
		"gfx": list, "sounds": snd}, "\t") + "\n")
	f.close()
	_write_doc(list, uses, per_skill, sk_data, absent, roles_seen, snd.size())
	print("%d GFX (%d fehlen in den Spieldaten), %d Klänge, %d Fertigkeiten, %d Figuren in %.1f s -> %s, %s%s" % [list.size(), absent.size(),
		snd.size(), per_skill.size(), roles_seen, (Time.get_ticks_msec() - t0) / 1000.0, OUT, DOC,
		"" if missing_ecm.is_empty() else "; Modelle fehlen: " + ", ".join(missing_ecm)])
	if berr != "":
		print("Statuseffekte: ", berr)
	skill_names.close()
	quit(0)

# Namen der Aktionen einer Fertigkeit, die die .ecm kennt: jede Variante der Formel (Glaube), zu Fuß und beritten, dazu die
# Waffen-Varianten einer Aktion ohne Waffe (_空手 -> _<Waffe>, _通用)
static func _actions_of(s: Dictionary, names: Dictionary) -> Array:
	var out = []
	for k in s.get("actions", {}):
		for tok in str(s["actions"][k]).replace("(", "?").replace(")", "?").replace(":", "?").split("?", false):
			var a = tok.strip_edges()
			if a == "" or a.contains("==") or a.begins_with("player.") or a.is_valid_int():
				continue
			var cands = [a]
			if a.ends_with("_空手"):
				var base = a.trim_suffix("_空手")
				for n in names:
					if str(n).begins_with(base + "_"):
						cands.append(str(n))
			for c in cands:
				if names.has(c) and not c in out:
					out.append(c)
	return out

func _write_doc(list: Array, uses: Dictionary, per_skill: Dictionary, sk_data: Dictionary, absent: Array, roles: int, sounds: int) -> void:
	var by_id = {}
	for s in sk_data.get("skills", []):
		by_id[int(s["id"])] = s
	var lines = [
		"Skill-GFX-Liste (erzeugt von tools/player_data/skill_gfx.gd am %s)" % Time.get_date_string_from_system(),
		"",
		"Alle GFX-Effekte der Spieler-Fertigkeiten aller Klassen, Rassen und beider Geschlechter: Aktions-GFX der Figur",
		"(Zaubern, Schlag), Flug- / Boden- / Treffer-GFX der Angriffspunkte (.att) und die GFX der Statuseffekte, die die",
		"Fertigkeiten anlegen. Der Client lädt sie einmal beim Spielstart (Data/skill_gfx.json, häufigste zuerst, bis zur",
		"VRAM-Grenze) und hält sie bis zum Beenden - über jeden Ladebildschirm und Weltwechsel.",
		"",
		"Zahlen: %d GFX-Dateien, %d Klänge, %d Fertigkeiten mit GFX, %d Figurenmodelle (Rasse / Geschlecht)." % [list.size(), sounds,
			per_skill.size(), roles],
		"Fehlen in den Spieldaten (genannt, aber keine Datei): %d%s" % [absent.size(), (" - " + ", ".join(absent.slice(0, 20))) if not absent.is_empty() else ""],
		"",
	]
	var groups = {}
	for id in per_skill:
		var cls = int(by_id.get(id, {}).get("class", 0))
		var key = cls if cls <= 9 else 99
		if not groups.has(key):
			groups[key] = []
		groups[key].append(id)
	var keys = groups.keys()
	keys.sort()
	for key in keys:
		lines.append("=" .repeat(110))
		lines.append(CLASS_NAMES.get(key, "Allgemein (Rasse, Quests, Berufe, Begleiter, Glaube ...)") + " - %d Fertigkeiten" % groups[key].size())
		lines.append("=" .repeat(110))
		var ids: Array = groups[key]
		ids.sort()
		for id in ids:
			var name = skill_names.skill_name(id) if skill_names != null else ""
			lines.append("%d %s" % [id, name if name != "" else str(by_id.get(id, {}).get("name", ""))])
			var g: Dictionary = per_skill[id]
			var files = g.keys()
			files.sort()
			for gfx in files:
				if not uses.has(gfx):
					continue
				var roles_of: Array = g[gfx]
				var all = roles_of.size() >= 2 and _all_roles(roles_of)
				lines.append("    %s%s" % [gfx, "" if all else "   [" + ", ".join(roles_of) + "]"])
		lines.append("")
	var f = FileAccess.open(DOC, FileAccess.WRITE)
	f.store_string("\n".join(lines) + "\n")
	f.close()

# Alle Figuren der Fertigkeit (beide Geschlechter jeder Rasse, die sie hat)? Dann ohne Rollen-Zusatz
static func _all_roles(roles: Array) -> bool:
	var races = {}
	for r in roles:
		var race = str(r).get_slice("/", 0)
		races[race] = int(races.get(race, 0)) + 1
	for k in races:
		if int(races[k]) < 2:
			return false
	return true
