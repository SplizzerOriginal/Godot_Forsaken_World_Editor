extends SceneTree

# ====================================================
# Erzeugt Server/npc_templates.json: Werte der Monster- und NPC-Vorlagen, die die Spawns in
# Server/data/*/npcgen.data nennen (dazu die Quell-Monster der NPCs und die Monster aus genMob-Fertigkeiten), aus der elements.data des
# Spielservers (FW_496 server-fw/gamed/config/elements.data, Version 0x10000253; Felder wie
# exptypes.h, angelica_elements.gd). Der Godot-Server braucht so keine Spieldaten.
# Aufruf in einem Projekt mit dem Plugin unter res://addons/PWE-Manager:
#   godot --headless --path <Projekt> -s res://addons/PWE-Manager/tools/server_data/npc_templates.gd
#         -- --elements=<.../config/elements.data>
# Monster (MONSTER_ESSENCE): Name (englisch, für das Log), Stufen und ihre Wahrscheinlichkeiten,
# Größe, Modell-Maßstab, Geh- / Renntempo, Umherlaufen (patroll_mode), Respawn-Zeit,
# Kampfwerte mit Zuwachs je Stufe (für Schritt 9), Beute-Tabellen, Seelen-Kugeln (soul: soul_drop je Art
# [Wahrscheinlichkeit, Mittel, Streuung]; 0 grün = XP-Energie, 1 gelb = Seelenmünzen).
# NPC (NPC_ESSENCE): Name, Quell-Monster (Stufe, Größe, Tempo kommen von dort, wie der gs),
# Respawn-Zeit, Dienste (id_*_service ungleich 0).
# Teleport (NPC_TRANSMIT_SERVICE, Bug-Fahrplan B31b): die Dienste der NPCs (services.transmit) und alle ihre Ziele - Welt,
# Ort, Gebühr (Kupfer), Mindeststufe, Ziele (IDs ungleich 0), Handelsbedingung (trade_type: 0 nicht im Karawanenhandel,
# 1 nur darin, 2 immer), Punkt auf der Weltkarte (screen: Pixel von worldmaps\worldmap_t.dds, 960 x 960), Ortsart (loc:
# npc_transmit_location), Unterstadt (uc: is_undercity); wie der gs zählen nur Ziele mit einer Welt (id_world > 0).
# Die Server-Daten kennen die Teleportsteine der Welt vor der Sturmlegion (die Client-Daten haben viele davon auf 0 gesetzt).
# Mindeststufe (Bug-Fahrplan B31e): die Server-Daten haben fast überall 10 (Startgebiete 1); Wunsch des Spielers: grob nach
# den Monstern der Gebiete. Je Gebiet der Weltkarte (data\domain.dat der Client-Daten, Punkt screen + 32 im Umriss): für
# jeden Dienst mit Punkt dort die Stufen der Monster im Umkreis LEVEL_RADIUS m (Spawns der Welt aus Server/data, keine
# Bosse, erst ab Stufe 2 - darunter Tiere und Stadtvolk), davon das Quantil LEVEL_QUANTILE; der Median der Dienste des
# Gebiets, auf 10 abgerundet = level (Server-Wert in level_data, Gebiet in region). Dienste ohne Punkt (Instanz-Eingänge,
# Zielpunkte in den Städten): das Gebiet des nächsten Dienstes derselben Welt mit Punkt. Unverändert bleiben Startgebiete
# (Stufe 1 in den Daten) und Ziele nur im Karawanenhandel (trade 1). Ergibt z.B. Kalaires-Ebene 10, Meer der
# Vergänglichkeit 20, Schlafender Dschungel und Triumphsteppe 60. Client-Daten: -- --client=<Ordner> (Standard
# res://Stock-PWE-Client).
# ====================================================

const PLUGIN = "res://addons/PWE-Manager/"
const Elements = preload("../../Data/angelica_elements.gd")
const Files = preload("../../Data/angelica_files.gd")
const Domain = preload("../../Data/angelica_domain.gd")
const NpcGen = preload("../../Server/npcgen.gd")
const LEVEL_RADIUS = 300.0
const LEVEL_QUANTILE = 0.1
const LEVEL_MIN_MONSTER = 2
const OUT = PLUGIN + "Server/npc_templates.json"
const MONSTER_FIELDS = {
	"faction": "faction", "enemy_faction": "enemy_faction", "monster_faction": "monster_faction",
	"size": "size", "scale": "scale_model", "show_level": "show_level", "boss": "is_boss", "fly": "is_fly_state",
	"select": "can_selected", "tab": "can_select_by_tab", "sight": "sight_range", "attack_range": "attack_range",
	"aggressive": "aggressive_mode", "aggro_range": "aggro_range", "aggro_time": "aggro_time",
	"patrol": "patroll_mode", "stand_mode": "stand_mode", "walk": "walk_speed", "run": "run_speed",
	"return_home": "return_to_ori_place_after_battle", "refresh": "time_refresh_default",
	"corpse": "dead_body_exist_time", "killed_exp": "killed_exp", "strategy": "common_strategy",
	"hp": "hp", "mp": "mp", "min_dmg": "min_dmg", "max_dmg": "max_dmg", "defense": "defense", "attack": "attack",
	"armor": "armor", "crit_rate": "crit_rate", "crit_damage": "crit_damage", "anti_crit_rate": "anti_crit_rate",
	"anti_crit_damage": "anti_crit_damage", "exp": "mainprof_exp", "money": "money_average", "money_var": "money_var",
	"hp_regen": "hp_gen2", "drop_times": "drop_times", "drop": "id_drop_table",
}
const LVLUP_FIELDS = ["hp", "mp", "min_dmg", "max_dmg", "defense", "attack", "armor", "crit_rate", "crit_damage",
	"anti_crit_rate", "anti_crit_damage"]
const NPC_FIELDS = {"refresh": "refresh_time", "attack_rule": "attack_rule", "select": "can_selected",
	"collision": "collision_in_server"}


func _initialize() -> void:
	var args = {}
	for a in OS.get_cmdline_user_args():
		var eq = a.find("=")
		if a.begins_with("--") and eq > 0:
			args[a.substr(2, eq - 2)] = a.substr(eq + 1)
	var path = str(args.get("elements", ""))
	if path == "":
		print("Aufruf: ... -- --elements=<config/elements.data>")
		quit(1)
		return
	var el = Elements.new()
	var err = el.open(path)
	if err != "":
		print("FEHLER: ", err)
		quit(1)
		return
	for t in ["MONSTER_ESSENCE", "NPC_ESSENCE", "NPC_TRANSMIT_SERVICE"]:
		var li = el.list_of(t)
		if li < 0 or not el.lists[li]["layout"] in [Elements.FULL, Elements.SHIFTED]:
			print("FEHLER: %s in Version 0x%x nicht lesbar" % [t, el.version])
			quit(1)
			return
	var ids = _spawn_ids()
	var monsters = {}
	var npcs = {}
	var missing = []
	var src_ids = {}
	for id in ids:
		var r = el.get_record(id)
		match r.get("_type", ""):
			"MONSTER_ESSENCE":
				monsters[str(id)] = _monster(r)
			"NPC_ESSENCE":
				npcs[str(id)] = _npc(r)
				src_ids[int(r["id_src_monster"])] = true
			_:
				missing.append(id)
	for id in src_ids:
		if id != 0 and not monsters.has(str(id)):
			var r = el.get_record(id)
			if r.get("_type", "") == "MONSTER_ESSENCE":
				monsters[str(id)] = _monster(r)
			else:
				missing.append(id)
	var transmit = {}
	for k in npcs:
		var sid = int(npcs[k]["services"].get("transmit", 0))
		if sid == 0 or transmit.has(str(sid)):
			continue
		var r = el.get_record(sid)
		if r.get("_type", "") != "NPC_TRANSMIT_SERVICE":
			missing.append(sid)
			continue
		transmit[str(sid)] = _transmit(r)
		for t in transmit[str(sid)]["targets"]:
			if not transmit.has(str(t)):
				var q = el.get_record(int(t))
				if q.get("_type", "") == "NPC_TRANSMIT_SERVICE":
					transmit[str(t)] = _transmit(q)
	# Ziele ohne Welt fallen weg (wie template_loader des gs)
	for k in transmit:
		transmit[k]["targets"] = transmit[k]["targets"].filter(func(t): return transmit.has(str(t)) and int(transmit[str(t)]["world"]) > 0)
	_region_levels(transmit, monsters, str(args.get("client", "res://Stock-PWE-Client")))
	# eine Vorlage je Zeile
	var lines = ["{", "\"source\": %s," % JSON.stringify("%s 0x%x" % [path.get_file(), el.version]),
		"\"note\": \"tools/server_data/npc_templates.gd, Felder siehe dort\","]
	var parts = [["monsters", monsters], ["npcs", npcs], ["transmit", transmit]]
	for pi in parts.size():
		var d: Dictionary = parts[pi][1]
		var keys = d.keys()
		keys.sort_custom(func(a, b): return int(a) < int(b))
		lines.append("\"%s\": {" % parts[pi][0])
		for i in keys.size():
			lines.append("%s: %s%s" % [JSON.stringify(keys[i]), JSON.stringify(d[keys[i]], "", false), "," if i < keys.size() - 1 else ""])
		lines.append("}," if pi < parts.size() - 1 else "}")
	lines.append("}")
	var f = FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string("\n".join(lines) + "\n")
	f.close()
	print("%d Vorlagen in den Spawns: %d Monster, %d NPCs, %d Teleport-Dienste, %d unbekannt %s -> %s" % [ids.size(),
		monsters.size(), npcs.size(), transmit.size(), missing.size(), missing.slice(0, 20), OUT])
	quit(0)

# Vorlagen-IDs aller Spawn-Gebiete in Server/data/*/npcgen.data, dazu die Monster, die Fertigkeiten erzeugen (genMob: mob.id
# in skill_templates.json, z.B. der Setzling 43954 aus 4575 "Segen der Erde (Säen)")
func _spawn_ids() -> Array:
	var ids = {}
	var sk = JSON.parse_string(FileAccess.get_file_as_string(PLUGIN + "Server/skill_templates.json")) \
		if FileAccess.file_exists(PLUGIN + "Server/skill_templates.json") else null
	if sk is Dictionary:
		for s in sk.get("skills", []):
			if s.has("mob"):
				ids[int(s["mob"]["id"])] = true
	var data_dir = PLUGIN + "Server/data"
	for folder in DirAccess.get_directories_at(data_dir):
		var p = data_dir.path_join(folder).path_join("npcgen.data")
		if not FileAccess.file_exists(p):
			continue
		var d = NpcGen.new().read(p)
		if d.has("error"):
			print("%s: %s" % [p, d["error"]])
			continue
		for a in d["areas"]:
			for g in a["gens"]:
				ids[int(g["id"])] = true
	var out = ids.keys()
	out.sort()
	return out

func _monster(r: Dictionary) -> Dictionary:
	var m = {"name": str(r["name"]), "level": r["level"], "level_p": r["level_probability"]}
	for k in MONSTER_FIELDS:
		m[k] = r[MONSTER_FIELDS[k]]
	var up = {}
	for k in LVLUP_FIELDS:
		up[k] = r["lvlup_" + k]
	up["exp"] = r["lvlup_mainprof_exp"]
	up["money"] = r["lvlup_money_average"]
	m["lvlup"] = up
	# Seelen-Kugeln (Video-Fahrplan V5, gnpc_imp::DispatchEnergy): soul_drop je Art [Wahrscheinlichkeit, Mittel, Streuung]
	m["soul"] = (r["soul_drop"] as Array).map(func(s): return [snappedf(float(s["prop"]), 0.0001), int(s["average"]), int(s["var"])])
	return m

func _npc(r: Dictionary) -> Dictionary:
	var n = {"name": str(r["name"]), "monster": int(r["id_src_monster"])}
	for k in NPC_FIELDS:
		n[k] = r[NPC_FIELDS[k]]
	var services = {}
	for k in r:
		if str(k).begins_with("id_") and str(k).ends_with("_service") and r[k] is int and r[k] != 0:
			services[str(k).trim_prefix("id_").trim_suffix("_service")] = r[k]
	n["services"] = services
	return n

func _transmit(r: Dictionary) -> Dictionary:
	var targets = []
	for t in r["targets"]:
		if int(t) > 0:
			targets.append(int(t))
	return {"name": str(r["name"]), "world": int(r["id_world"]), "pos": [snappedf(r["x"], 0.001), snappedf(r["y"], 0.001),
		snappedf(r["z"], 0.001)], "fee": int(r["fee"]), "level": int(r["required_level"]), "trade": int(r["trade_type"]),
		"screen": [int(r["screen_x"]), int(r["screen_y"])], "loc": int(r["npc_transmit_location"]), "uc": int(r["is_undercity"]),
		"targets": targets}

# Mindeststufe je Gebiet der Weltkarte aus den Monstern (siehe Kopf); schreibt level / level_data / region in transmit
func _region_levels(transmit: Dictionary, monsters: Dictionary, client_root: String) -> void:
	var domains = Domain.load_for(Files.new(client_root), "Deu")
	if domains.is_empty():
		print("WARNUNG: data\\domain.dat in %s fehlt - Stufen bleiben wie in den Server-Daten" % client_root)
		return
	var maps = JSON.parse_string(FileAccess.get_file_as_string(PLUGIN + "Server/maps.json"))
	var folder_of = {} # Welt-Nummer (gs.conf tag) -> Ordner in Server/data
	if maps is Dictionary:
		for m in maps.get("maps", {}):
			for e in maps["maps"][m]:
				if str(e.get("type", "")) == "Welt" and int(e.get("tag", 0)) > 0 and not folder_of.has(int(e["tag"])):
					folder_of[int(e["tag"])] = str(e["folder"])
	var spawns = {} # Ordner -> [[Vector2 (x, z), Stufe]]
	var quantile = {} # Dienst -> Stufe der Monster ringsum
	var region = {} # Dienst -> Gebiets-ID
	for k in transmit:
		var s: Dictionary = transmit[k]
		s["level_data"] = int(s["level"])
		var w = int(s["world"])
		if w <= 0 or not folder_of.has(w):
			continue
		var sc: Array = s["screen"]
		if int(sc[0]) != 0 or int(sc[1]) != 0:
			var d = Domain.at(domains, Vector2(int(sc[0]), int(sc[1])) + Vector2.ONE * Domain.FRAME_OFFSET)
			if not d.is_empty():
				region[k] = int(d["id"])
		var f: String = folder_of[w]
		if not spawns.has(f):
			spawns[f] = _monster_spawns(PLUGIN + "Server/data/" + f + "/npcgen.data", monsters)
		var at = Vector2(float(s["pos"][0]), float(s["pos"][2]))
		var lv = []
		for e in spawns[f]:
			if (e[0] as Vector2).distance_to(at) <= LEVEL_RADIUS:
				lv.append(e[1])
		if not lv.is_empty():
			lv.sort()
			quantile[k] = int(lv[int(lv.size() * LEVEL_QUANTILE)])
	# Dienste ohne Punkt auf der Weltkarte: Gebiet des nächsten Dienstes derselben Welt mit Gebiet
	for k in transmit:
		if region.has(k) or int(transmit[k]["world"]) <= 0:
			continue
		var p = _v3(transmit[k]["pos"])
		var best = INF
		for q in region:
			if int(transmit[q]["world"]) == int(transmit[k]["world"]) and _v3(transmit[q]["pos"]).distance_to(p) < best:
				best = _v3(transmit[q]["pos"]).distance_to(p)
				region[k] = region[q]
	var values = {} # Gebiet -> [Stufe der Monster je Dienst]
	for k in quantile:
		var s: Dictionary = transmit[k]
		if region.has(k) and int(s["level_data"]) > 1 and int(s["trade"]) != 1: # ohne Startgebiete / Karawanen-Ziele
			if not values.has(region[k]):
				values[region[k]] = []
			values[region[k]].append(int(quantile[k]))
	var level_of = {} # Gebiet -> Stufe (Median der Dienste; das Minimum zog z.B. die Regenbogeninsel mit Stufe 5 herunter)
	for r in values:
		var v: Array = values[r]
		v.sort()
		level_of[r] = v[(v.size() - 1) / 2]
	var names = {}
	for d in domains:
		names[int(d["id"])] = str(d["name"])
	var lines = []
	for r in level_of:
		lines.append("%s %d" % [names.get(r, str(r)), maxi(1, int(level_of[r]) / 10 * 10)])
	lines.sort()
	print("Mindeststufe je Gebiet: ", ", ".join(lines))
	if OS.get_cmdline_user_args().has("--verbose"):
		for k in quantile:
			print("  %s %s Welt %d Gebiet %s Monster %d" % [k, transmit[k]["name"], int(transmit[k]["world"]), names.get(region.get(k, -1), "-"), int(quantile[k])])
	for k in transmit:
		var s: Dictionary = transmit[k]
		if not region.has(k):
			continue
		s["region"] = region[k]
		if int(s["level_data"]) <= 1 or int(s["trade"]) == 1 or not level_of.has(region[k]):
			continue
		s["level"] = maxi(1, int(level_of[region[k]]) / 10 * 10)

# Monster-Spawns einer Welt: [[Vector2 (x, z), Stufe]] (keine Bosse, Stufe ab LEVEL_MIN_MONSTER, je Eintrag einmal)
func _monster_spawns(path: String, monsters: Dictionary) -> Array:
	var out = []
	var d = NpcGen.new().read(path)
	for a in d.get("areas", []):
		if int(a["npc_type"]) == 1: # NPCs
			continue
		var at = Vector2(a["pos"].x, a["pos"].z)
		for g in a["gens"]:
			var m = monsters.get(str(int(g["id"])), {})
			if m.is_empty() or int(m.get("boss", 0)) != 0:
				continue
			var lv = _main_level(m)
			if lv >= LEVEL_MIN_MONSTER:
				out.append([at, lv])
	return out

# Stufe mit der größten Wahrscheinlichkeit (level / level_p der Vorlage)
static func _main_level(m: Dictionary) -> int:
	var l = m.get("level", 0)
	if not l is Array:
		return int(l)
	var p: Array = m.get("level_p", [])
	var best = 0
	var best_p = -1.0
	for i in l.size():
		var pi = float(p[i]) if i < p.size() else 0.0
		if int(l[i]) > 0 and pi > best_p:
			best_p = pi
			best = int(l[i])
	return best

static func _v3(a: Array) -> Vector3:
	return Vector3(float(a[0]), float(a[1]), float(a[2]))
