extends SceneTree

# ====================================================
# Erzeugt Server/item_templates.json: was der Spiel-Server über Gegenstände und Sammelpunkte wissen
# muss, aus der elements.data des Clients (wie quest_templates.gd: die Quests kommen ebenfalls aus
# den Client-Daten, damit IDs und Werte zusammenpassen).
# Aufruf in einem Projekt mit dem Plugin unter res://addons/PWE-Manager:
#   godot --headless --path <Projekt> -s res://addons/PWE-Manager/tools/server_data/item_templates.gd
#         [-- --client=res://Stock-PWE-Client]
# items: jede Vorlage mit pile_num_max (Gegenstände aller Listen), Standardwerte weggelassen:
#   pile (Stapelgröße, 1 wenn weggelassen), Ausrüstung (EQUIPMENT_ESSENCE) dazu:
#   mask (equip_mask: Bit = Platz EQUIP_INDEX_*, 0 Waffe, 1 Handgelenk, 3 Körper, 5 Beine, 7 Füße ...),
#   lv (require_level), race (mask_race: Bit = Rasse), prof (character_combo_id: Bit = Klasse, 0 = alle),
#   gender (require_gender 0 männlich, 1 weiblich, 2 beide), hp, mp, dmg [min, max] (min_dmg,
#   min_dmg + dmg_val), def (defence), hit (attack = Treffer), range (attack_range)
# Quest-Würfel (TASKDICE_ESSENCE, z.B. EXP-Cocktail 9056 -> Quest 4218): dice [[Quest, Wahrscheinlichkeit]]
#   (task_lists), use_time (time_intonate s) - Benutzen per Rechtsklick (inventory.gd use); at [Welt, center_x / y / z,
#   half_len_x / y / z] (id_instance ungleich 0): nur dort benutzbar, z.B. der Samen 43953 in s31, die Giftige Bombe 14548 in s9
# Fertigkeits-Gegenstände (SKILLMATTER_ESSENCE mit cast_skill): cast [Fertigkeit, Stufe] (id_skill / level_skill), keep
#   (permenent: wird nicht verbraucht), lv (require_level), cool (cool_time ms) - Benutzen wirkt die Fertigkeit
#   (inventory.gd use -> skill_cast.gd cast_item), z.B. 44134 "Blut des Werwolfgottes" -> 4572 (Effekt 2886)
# task: Quest-Gegenstand (TASKMATTER_ESSENCE) - liegt im Original im Task-Paket (IVTRTYPE_TASKPACK, 20 Plätze), nicht in der Tasche
# tome: Fertigkeitsbuch (SKILLTOME_ESSENCE) {lv (require_level), race (race_mask: Bit = Rasse), prof (prof_mask: Bit = Klasse),
#   learn [[Fertigkeit, Stufe], ...] (learn_skill: je Rasse eine Variante, z.B. "Ermorden Lv7" 176 / 298 / 4233 Stufe 7;
#   require_skill = dieselbe Fertigkeit eine Stufe tiefer)}
# scroll: EXP-Schriftrolle (EXP_TO_ITEM_ESSENCE, ohne "N/A"-Testrollen) [Gegenstand, Anzahl, EXP] (gain_item_id /
#   gain_item_num / exp): mit so viel EXP gefüllt wird sie zum Gegenstand - fast immer einem Fertigkeitsbuch der Klasse
#   (das Entsiegeln der Fertigkeiten über Stufe max_learn bzw. ohne Lehrer; skills.gd tome_skills)
# med: Trank (MEDICINE_ESSENCE, item_manager.cpp MakeItem) {t (type: 0 / 1 / 2 sofort HP / MP / beides aus einem Vorrat,
#   3 / 4 / 5 HP / MP / beides über Zeit), lv (require_level), hp / mp (je 4 Werte: Vorrat bzw. die vier Gaben der Zeit-Tränke),
#   hp_max / mp_max (höchstens je Schluck aus dem Vorrat), cd (cool_time_world ms), mask (cool_type_mask: Bits der
#   gemeinsamen Abklingzeiten), area (use_area_mask, Bit 0 = normale Welt)}, z.B. 4534 "Einfacher Lebenstrank" t 3 hp [225 x 4]
# proc (proc_type, wenn nicht 0): Bits wie CECIvtrItem PROC_*, z.B. 0x400 = nicht zerstörbar (inventory.gd destroy)
# mines: Sammelpunkte (MINE_ESSENCE): t [min, max] s (time_min / time_max), dist (max_distance),
#   task_in (Quest nötig), task_out (Quest, an die das Sammeln geht: CheckMining gibt den gesuchten
#   Gegenstand), mat [[ID, Wahrscheinlichkeit]] (materials), perm (permenent: bleibt stehen), multi
#   (is_multiple: mehrere zugleich), desc (progress_desc), lv [min, max] (Stufe, wenn vorhanden),
#   tools [[Werkzeug, verbraucht 0/1, Wahrscheinlichkeit]] (need_tool / tools: ein Werkzeug der Liste muss in der Tasche sein,
#   wie CECHostPackSet::FindMineTool; z.B. Lagerfeuer 14554 braucht die Ungezündete Fackel 15030, die Kanone 14553 die
#   Leuchtende Fackel 14556, beide werden verbraucht)
# ====================================================

const PLUGIN = "res://addons/PWE-Manager/"
const Elements = preload("../../Data/angelica_elements.gd")
const Files = preload("../../Data/angelica_files.gd")
const OUT = PLUGIN + "Server/item_templates.json"
const EQUIP_FIELDS = {"mask": "equip_mask", "lv": "require_level", "race": "mask_race", "prof": "character_combo_id",
	"hp": "hp", "mp": "mp", "def": "defence", "hit": "attack"}


func _initialize() -> void:
	var args = {}
	for a in OS.get_cmdline_user_args():
		var eq = a.find("=")
		if a.begins_with("--") and eq > 0:
			args[a.substr(2, eq - 2)] = a.substr(eq + 1)
	var files = Files.new(str(args.get("client", "res://Stock-PWE-Client")))
	var path: String = Elements.locate(files, "Deu")
	var el = Elements.new()
	var err = el.open(path, files) if path != "" else "elements.data nicht gefunden"
	if err != "":
		print("FEHLER: ", err)
		quit(1)
		return
	var t0 = Time.get_ticks_msec()
	var items = {}
	var mines = {}
	var skipped = []
	for l in el.lists:
		if l["space"] != "essence":
			continue
		var fields: Array = el._fields(l["type"])
		var names = fields.map(func(f): return f[0])
		var is_mine = l["type"] == "MINE_ESSENCE"
		if not is_mine and not "pile_num_max" in names:
			continue
		if not l["layout"] in [Elements.FULL, Elements.SHIFTED]:
			skipped.append("%s (%s)" % [l["type"], l["layout"]])
			continue
		for i in l["count"]:
			var r = el.record(l["index"], i)
			var id = int(r["id"])
			if is_mine:
				mines[id] = _mine(r)
			elif not items.has(id):
				items[id] = _item(r, l["type"] == "EQUIPMENT_ESSENCE")
				if l["type"] == "TASKMATTER_ESSENCE":
					items[id]["task"] = true # Quest-Gegenstand: Quest-Tasche (Task-Paket, CECIvtrTaskItem; GUI-Fahrplan G6)
				if l["type"] == "TASKDICE_ESSENCE":
					_dice(items[id], r)
				elif l["type"] == "SKILLMATTER_ESSENCE":
					_skill_matter(items[id], r)
				elif l["type"] == "SKILLTOME_ESSENCE":
					_tome(items[id], r)
				elif l["type"] == "MEDICINE_ESSENCE":
					items[id]["med"] = {"t": int(r.get("type", 0)), "lv": int(r.get("require_level", 0)),
						"hp": r.get("hp", []).map(func(x): return int(x)), "mp": r.get("mp", []).map(func(x): return int(x)),
						"hp_max": int(r.get("hp_max", 0)), "mp_max": int(r.get("mp_max", 0)), "cd": int(r.get("cool_time_world", 0)),
						"mask": int(r.get("cool_type_mask", 0)), "area": int(r.get("use_area_mask", 0))}
				elif l["type"] == "EXP_TO_ITEM_ESSENCE" and int(r.get("gain_item_id", 0)) != 0 \
						and not str(r.get("name", "")).begins_with("N/A"):
					items[id]["scroll"] = [int(r["gain_item_id"]), maxi(1, int(r.get("gain_item_num", 1))), int(r.get("exp", 0))]
	var lines = ["{", "\"source\": %s," % JSON.stringify("%s 0x%x" % [path.get_file(), el.version]),
		"\"note\": \"tools/server_data/item_templates.gd, Felder siehe dort\","]
	for part in [["items", items], ["mines", mines]]:
		var d: Dictionary = part[1]
		var keys = d.keys()
		keys.sort()
		lines.append("\"%s\": {" % part[0])
		for i in keys.size():
			lines.append("%s: %s%s" % [JSON.stringify(str(keys[i])), JSON.stringify(d[keys[i]], "", false), "," if i < keys.size() - 1 else ""])
		lines.append("}," if part[0] == "items" else "}")
	lines.append("}")
	var f = FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string("\n".join(lines) + "\n")
	f.close()
	var equip = items.values().filter(func(x): return x.has("mask")).size()
	print("%d Gegenstände (%d Ausrüstung), %d Sammelpunkte in %.1f s -> %s" % [items.size(), equip, mines.size(),
		(Time.get_ticks_msec() - t0) / 1000.0, OUT])
	if not skipped.is_empty():
		print("nicht lesbar: ", ", ".join(skipped))
	quit(0)

# Quest-Würfel (TASKDICE_ESSENCE, z.B. EXP-Cocktails): Benutzen (Rechtsklick) vergibt eine Quest der Liste
# task_lists nach Wahrscheinlichkeit; time_intonate s Benutzungszeit, progress_desc Text der Leiste
static func _dice(o: Dictionary, r: Dictionary) -> void:
	var list = []
	for e in r.get("task_lists", []):
		if int(e.get("id", 0)) != 0 and float(e.get("probability", 0.0)) > 0.0:
			list.append([int(e["id"]), snappedf(float(e["probability"]), 0.0001)])
	if list.is_empty():
		return
	o["dice"] = list
	if int(r.get("time_intonate", 0)) > 0:
		o["use_time"] = int(r["time_intonate"])
	if int(r.get("id_instance", 0)) != 0: # nur in dieser Welt und Box (item_taskdice::OnUse, CECHostPlayer::UseItemInPack)
		o["at"] = [int(r["id_instance"]), int(r["center_x"]), int(r["center_y"]), int(r["center_z"]), int(r["half_len_x"]),
			int(r["half_len_y"]), int(r["half_len_z"])]

# Fertigkeits-Gegenstände (SKILLMATTER_ESSENCE mit cast_skill, z.B. 44134 "Blut des Werwolfgottes" -> 4572): Benutzen
# wirkt die Fertigkeit id_skill auf Stufe level_skill; permenent = bleibt in der Tasche, sonst ein Stück weg
static func _skill_matter(o: Dictionary, r: Dictionary) -> void:
	if int(r.get("id_skill", 0)) == 0 or int(r.get("cast_skill", 0)) == 0:
		return
	o["cast"] = [int(r["id_skill"]), maxi(1, int(r.get("level_skill", 1)))]
	if int(r.get("permenent", 0)) != 0:
		o["keep"] = true
	if int(r.get("require_level", 0)) > 1:
		o["lv"] = int(r["require_level"])
	if int(r.get("cool_time", 0)) > 0:
		o["cool"] = int(r["cool_time"])

# Fertigkeitsbuch (SKILLTOME_ESSENCE): lernt die Fertigkeiten learn_skill (eine je Rasse) auf ihrer Stufe
static func _tome(o: Dictionary, r: Dictionary) -> void:
	var learn = []
	for e in r.get("learn_skill", []):
		var sk = [int(e.get("skill_id", 0)), int(e.get("skill_level", 0))]
		if sk[0] != 0 and sk[1] > 0 and not sk in learn:
			learn.append(sk)
	if not learn.is_empty():
		o["tome"] = {"lv": int(r.get("require_level", 0)), "race": int(r.get("race_mask", 0)), "prof": int(r.get("prof_mask", 0)),
			"learn": learn}

func _item(r: Dictionary, equip: bool) -> Dictionary:
	var o = {}
	var pile = int(r.get("pile_num_max", 1))
	if pile > 1:
		o["pile"] = pile
	if int(r.get("proc_type", 0)) != 0:
		o["proc"] = int(r["proc_type"])
	if not equip:
		return o
	for k in EQUIP_FIELDS:
		var v = int(r.get(EQUIP_FIELDS[k], 0))
		if v != 0:
			o[k] = v
	o["mask"] = int(r.get("equip_mask", 0))
	var g = int(r.get("require_gender", 2))
	if g != 2:
		o["gender"] = g
	var lo = int(r.get("min_dmg", 0))
	var span = int(r.get("dmg_val", 0))
	if lo != 0 or span != 0:
		o["dmg"] = [lo, lo + span]
	var rng = float(r.get("attack_range", 0.0))
	if rng > 0.0:
		o["range"] = snappedf(rng, 0.01)
	return o

func _mine(r: Dictionary) -> Dictionary:
	var o = {"t": [int(r.get("time_min", 0)), int(r.get("time_max", 0))], "dist": snappedf(float(r.get("max_distance", 0.0)), 0.01)}
	for k in [["task_in", "task_in"], ["task_out", "task_out"]]:
		if int(r.get(k[1], 0)) != 0:
			o[k[0]] = int(r[k[1]])
	var mat = []
	for m in r.get("materials", []):
		if int(m.get("id", 0)) != 0 and float(m.get("probability", 0.0)) > 0.0:
			mat.append([int(m["id"]), snappedf(float(m["probability"]), 0.0001)])
	if not mat.is_empty():
		o["mat"] = mat
	if int(r.get("need_tool", 0)) != 0:
		var tools = []
		for t in r.get("tools", []):
			if int(t.get("tid", 0)) != 0:
				tools.append([int(t["tid"]), 1 if int(t.get("is_eliminate", 0)) != 0 else 0, snappedf(float(t.get("eliminate_probability", 0.0)), 0.0001)])
		if not tools.is_empty():
			o["tools"] = tools
	if int(r.get("permenent", 0)) != 0:
		o["perm"] = true
	if int(r.get("is_multiple", 0)) != 0:
		o["multi"] = true
	var lmin = int(r.get("level_min", r.get("min_level_required", 0)))
	var lmax = int(r.get("level_max", r.get("max_level_required", 0)))
	if lmin != 0 or lmax != 0:
		o["lv"] = [lmin, lmax]
	return o
