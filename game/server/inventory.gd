extends RefCounted

# ====================================================
# Inventar, Ausrüstung und Sammeln auf dem Server (Fahrplan Schritt 10b), vereinfacht nach dem gs
# (item_list, player_imp::EquipItem, gmatter_mine_imp). Daten: Plugin Server/item_templates.json
# (tools/server_data/item_templates.gd aus der elements.data des Clients).
# Zustand je Figur (players[...]): bag {Platz: [ID, Anzahl]} (Tabelle inventory, Ort 0, Plätze
# 0 .. bag_size - 1), equip {Platz: ID} (Ort 1, Platz = EQUIP_INDEX_* = Bit in equip_mask), task {Platz: [ID, Anzahl]} (Ort 2,
# TASK_SIZE Plätze): Quest-Gegenstände (task in der Vorlage, TASKMATTER_ESSENCE) liegen wie im Original im Task-Paket -
# count_of / can_add / add / remove wählen das Paket nach dem Gegenstand; ältere Spielstände mit Quest-Gegenständen in der
# Tasche werden beim Laden umgeräumt.
#   add       stapelt bis pile (Stapelgröße der Vorlage), dann freie Plätze von vorn
#   equip     Gegenstand aus der Tasche an seinen Platz (erstes Bit seiner equip_mask, bei mehreren
#             Bits der erste freie); Bedingungen wie CECIvtrEquip: Stufe, Rasse (Bit), Klasse (Bit,
#             0 = alle), Geschlecht; was dort lag, kommt an den frei gewordenen Taschenplatz
#   unequip   zurück in die Tasche (an den genannten freien Platz bzw. den ersten freien)
#   move      zwei Taschenplätze tauschen (gleiche Vorlage mit Platz im Stapel: zusammenlegen)
# Werte (apply_stats): Höchst-HP / -MP = Klasse und Stufe (stats.gd) + hp / mp der Ausrüstung;
# Kampfwerte attr (stats.gd attributes) mit Angriff, Verteidigung, Treffer der Ausrüstung.
# Sammeln (gather): Sammelpunkt (npcs.gd, Vorlage in mines) in Sicht, höchstens dist + GATHER_SLACK m
# entfernt, Quest task_in läuft (falls verlangt), nicht schon beim Sammeln; Dauer t[0] - t[1] s. Verlangt der Punkt ein
# Werkzeug (tools, need_tool), muss eins der Liste in der Tasche sein (das erste gefundene, wie CECHostPackSet::FindMineTool;
# sonst GATHER_NEED_TOOL); bei Erfolg wird es mit seiner Wahrscheinlichkeit verbraucht (z.B. Ungezündete Fackel 15030 am
# Lagerfeuer 14554 -> Leuchtende Fackel 14556, die an der Zentaurenkanone 14553 verbraucht wird).
# Fertig (tick): noch in der Nähe -> task_out an quests.gd mine() (CheckMining: der gesuchte
# Gegenstand der Quest), sonst ein Material nach Wahrscheinlichkeit; ein Punkt ohne perm verschwindet
# (npcs.gd harvest, Respawn). Bewegt sich die Figur mehr als GATHER_MOVE m, bricht es ab.
# Benutzen (use, Z5): Quest-Würfel (dice, z.B. EXP-Cocktail) in der Tasche; die Quest der Liste (nach
# Wahrscheinlichkeit) muss vergebbar sein (quests.gd can_deliver, z.B. Stufe 20 für den Gelben Cocktail); nach use_time s
# (time_intonate, "Trinken") ein Stück weg und die Quest vergeben und erfüllt (quests.gd dice: EXP); Bewegen bricht ab.
# Würfel mit Ort (at [Welt, Mitte x / y / z, halbe Kantenlänge x / y / z], B22, wie item_taskdice::OnUse): nur in dieser Welt
# (map_tags: Map -> Welt-Nummer aus maps.json) und Box, beim Start und am Ende geprüft, sonst ITEM_NOT_USABLE (der Client
# prüft vorher selbst und nennt die Richtung, wie CECHostPlayer::UseItemInPack) - z.B. der Samen 43953 in s31.
# Fertigkeits-Gegenstände (cast, Bug-Fahrplan B17, z.B. 44134 "Blut des Werwolfgottes"): Stufe lv, dann wirkt die
# Fertigkeit wie ein Einsetzen (skill_cast.gd cast_item, Zauberbalken, skill_end); ohne keep (permenent) nimmt die
# Wirkung ein Stück weg (use_up).
# Tränke (med, MEDICINE_ESSENCE; drink): die Zeit-Tränke (Art 3 / 4 / 5: HP / MP / beides, z.B. Lebens- und Manatränke) wie
# item_step_*_potion::OnUse und base_potion_filter - Stufe lv, normale Welt (area Bit 0), Abklingzeit cd ms für jedes Bit von
# mask (gemeinsam mit anderen Tränken derselben Gruppe, sonst ITEM_COOLDOWN), ein Stück weg, sofort die erste Gabe, dann die
# übrigen drei alle POTION_STEP ms (tick); dabei das Symbol 271 / 272 (持续回血 / 持续回魔). Ein neuer Trank derselben Art
# ersetzt den laufenden, der Tod beendet ihn. Die Vorrats-Tränke (Art 0 - 2: Inhalt je Stück) gehen noch nicht.
# Zerstören (destroy, wie c2s_CmdDestroyItem): der ganze Stapel an pos, wenn dort id liegt und die Vorlage zerstörbar ist
# (proc ohne PROC_NOT_DESTROYABLE 0x400, z.B. die Quest-Fackeln nicht).
# Meldungen: inventory {size, bag: [[Platz, ID, Anzahl]], equip: [[Platz, ID]], task: [[Platz, ID, Anzahl]], task_size}, use_end {pos, id, ok}, gather_end {id, ok,
# items: [[ID, Anzahl]]}; Ausrüstung für andere: player_equip {id, equip} (world.gd).
# ====================================================

const Proto = preload("../common/protocol.gd")
const CustomItems = preload("../common/custom_items.gd")
const PLUGIN_SERVER = "res://addons/PWE-Manager/Server/"
const BAG_SIZE = 24 # Startvorlagen inventory_size
const BAG = 0
const EQUIP = 1
const TASK = 2 # Quest-Tasche (Task-Paket, IL_TASK_INVENTORY; GUI-Fahrplan G6): Quest-Gegenstände (Vorlage mit task)
const TASK_SIZE = 20 # IVTRSIZE_TASKPACK
const EQUIP_SLOTS = 32
const GATHER_SLACK = 1.5 # m zusätzlich zu max_distance (Lauf-Latenz)
const GATHER_MOVE = 0.5 # m: weiter bewegt = abgebrochen (Sammeln und Benutzen)
const PROC_NOT_DESTROYABLE = 0x400 # proc_type-Bit (CECIvtrItem::PROC_NOT_DESTROYABLE)
const POTION_STEP = 3000 # ms zwischen den Gaben eines Zeit-Tranks (base_potion_filter: alle 3 Herzschläge, 4 Gaben)
const POTION_STATES = {3: [271], 4: [272], 5: [271, 272]} # Art -> Symbole (Effekte ohne Wirkung) solange weitere Gaben kommen

var db
var net
var log_line: Callable
var stats # stats.gd
var quests = null # quests.gd (Sammeln für Quests, Gegenstands-Ziele)
var casting = null # skill_cast.gd (Fertigkeits-Gegenstände: cast_item)
var items = {} # ID -> Vorlage
var mines = {} # ID -> Sammelpunkt-Vorlage
var on_equip_changed: Callable # (peer, p): andere Spieler informieren (world.gd)
var stats_push: Callable # (peer, p): HP / MP nach einer Trank-Gabe (combat.gd _push_stats, setzt der Server)
var map_tags = {} # Map -> Welt-Nummer (maps.json tag, setzt der Server; sonst "s<Nummer>")


func _init(p_db, p_net, p_log: Callable, p_stats) -> void:
	db = p_db
	net = p_net
	log_line = p_log
	stats = p_stats

# item_templates.json laden -> "" oder Fehlertext
func load_templates() -> String:
	var path = PLUGIN_SERVER + "item_templates.json"
	var d = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	if not d is Dictionary or not d.has("items"):
		return path + " fehlt oder ist unlesbar"
	for k in d["items"]:
		items[int(k)] = _ints(d["items"][k])
	for k in d.get("mines", {}):
		mines[int(k)] = _ints(d["mines"][k])
	for id in CustomItems.ITEMS: # eigene Gegenstände (Trank der Vollendung)
		items[int(id)] = CustomItems.server_template(int(id))
	return ""

static func _ints(t: Dictionary) -> Dictionary:
	for k in t:
		var v = t[k]
		if v is float and k != "dist" and k != "range":
			t[k] = int(v)
		elif v is Array and k in ["t", "lv", "dmg"]:
			t[k] = v.map(func(x): return int(x))
		elif v is Array and k == "tools":
			t[k] = v.map(func(x): return [int(x[0]), int(x[1]), float(x[2])])
	return t

func item(id: int) -> Dictionary:
	return items.get(id, {})

# Fertigkeitsbücher, zu denen eine EXP-Schriftrolle wird (scroll -> tome; skills.gd tomes) -> [{lv, race, prof, learn}]
func scroll_tomes() -> Array:
	var seen = {}
	var out = []
	for id in items:
		var sc: Array = items[id].get("scroll", [])
		if sc.is_empty() or seen.has(int(sc[0])):
			continue
		seen[int(sc[0])] = true
		var t: Dictionary = items.get(int(sc[0]), {}).get("tome", {})
		if not t.is_empty():
			out.append(t)
	return out

func pile_of(id: int) -> int:
	return maxi(1, int(item(id).get("pile", 1)))


# ====================================================
# ZUSTAND JE FIGUR
# ====================================================
func load_player(p: Dictionary) -> void:
	p["bag"] = {}
	p["equip"] = {}
	p["task"] = {}
	p["bag_size"] = BAG_SIZE
	p["gather"] = {}
	p["use"] = {}
	var rows = db.query("SELECT location, pos, item_id, count FROM inventory WHERE character_id = ? AND location IN (?, ?, ?)",
		[p["id"], BAG, EQUIP, TASK])
	for r in (rows if rows != null else []):
		match int(r["location"]):
			BAG:
				p["bag"][int(r["pos"])] = [int(r["item_id"]), int(r["count"])]
			TASK:
				p["task"][int(r["pos"])] = [int(r["item_id"]), int(r["count"])]
			_:
				p["equip"][int(r["pos"])] = int(r["item_id"])
	# Quest-Gegenstände aus älteren Spielständen in die Quest-Tasche
	var keys = p["bag"].keys()
	keys.sort()
	for pos in keys:
		var e: Array = p["bag"][pos]
		if is_task(e[0]) and can_add(p, [[e[0], e[1]]]):
			p["bag"].erase(pos)
			_delete(p, BAG, pos)
			add(p, e[0], e[1])

# Quest-Gegenstand (Quest-Tasche)?
func is_task(id: int) -> bool:
	return item(id).get("task", false)

# Paket eines Gegenstands: [Schlüssel in p, Plätze, Ort in der Datenbank]
func _pack(p: Dictionary, id: int) -> Array:
	return ["task", TASK_SIZE, TASK] if is_task(id) else ["bag", int(p["bag_size"]), BAG]

func state_of(p: Dictionary) -> Dictionary:
	var bag = []
	var keys = p["bag"].keys()
	keys.sort()
	for pos in keys:
		bag.append([pos, p["bag"][pos][0], p["bag"][pos][1]])
	var task = []
	var tkeys = p.get("task", {}).keys()
	tkeys.sort()
	for pos in tkeys:
		task.append([pos, p["task"][pos][0], p["task"][pos][1]])
	return {"size": p["bag_size"], "bag": bag, "equip": equip_list(p["equip"]), "task": task, "task_size": TASK_SIZE}

static func equip_list(equip: Dictionary) -> Array:
	var out = []
	var keys = equip.keys()
	keys.sort()
	for slot in keys:
		out.append([slot, equip[slot]])
	return out

func push(peer: int, p: Dictionary) -> void:
	net.push(peer, "inventory", state_of(p))

# Ausrüstung einer Figur aus der Datenbank (char_enter, vor dem Betreten): {Platz: ID}
func equip_of(char_id: int) -> Dictionary:
	var out = {}
	var rows = db.query("SELECT pos, item_id FROM inventory WHERE character_id = ? AND location = ?", [char_id, EQUIP])
	for r in (rows if rows != null else []):
		out[int(r["pos"])] = int(r["item_id"])
	return out

func count_of(p: Dictionary, id: int) -> int:
	var pack: Dictionary = p.get(_pack(p, id)[0], {})
	var n = 0
	for pos in pack:
		if pack[pos][0] == id:
			n += pack[pos][1]
	return n

# erster freier Platz der Tasche (key "bag") bzw. der Quest-Tasche ("task"), -1 = voll
func free_slot(p: Dictionary, key: String = "bag") -> int:
	var pack: Dictionary = p.get(key, {})
	for i in (TASK_SIZE if key == "task" else int(p["bag_size"])):
		if not pack.has(i):
			return i
	return -1

# Passen die Gegenstände [[ID, Anzahl]] (mit Stapeln) in Tasche und Quest-Tasche?
func can_add(p: Dictionary, list: Array) -> bool:
	var free = {}
	var room = {} # ID -> Platz in angefangenen Stapeln
	for key in ["bag", "task"]:
		var pack: Dictionary = p.get(key, {})
		var size = TASK_SIZE if key == "task" else int(p["bag_size"])
		free[key] = 0
		for i in size:
			if not pack.has(i):
				free[key] += 1
		for pos in pack:
			var e: Array = pack[pos]
			room[e[0]] = room.get(e[0], 0) + maxi(0, pile_of(e[0]) - e[1])
	for it in list:
		var id = int(it[0])
		var n = int(it[1])
		var key: String = _pack(p, id)[0]
		var fit = mini(n, room.get(id, 0))
		room[id] = room.get(id, 0) - fit
		n -= fit
		var pile = pile_of(id)
		while n > 0:
			if free[key] == 0:
				return false
			free[key] -= 1
			var put = mini(n, pile)
			room[id] = room.get(id, 0) + pile - put
			n -= put
	return true

# In die Tasche (Quest-Gegenstände: Quest-Tasche) legen -> [[Platz, Anzahl]] (leer = kein Platz; vorher can_add prüfen)
func add(p: Dictionary, id: int, count: int) -> Array:
	var out = []
	var where = _pack(p, id)
	var pack: Dictionary = p[where[0]]
	var pile = pile_of(id)
	var left = count
	var keys = pack.keys()
	keys.sort()
	for pos in keys:
		var e: Array = pack[pos]
		if left > 0 and e[0] == id and e[1] < pile:
			var put = mini(left, pile - e[1])
			e[1] += put
			left -= put
			_save(p, where[2], pos, id, e[1])
			out.append([pos, put])
	while left > 0:
		var pos = free_slot(p, where[0])
		if pos < 0:
			break
		var put = mini(left, pile)
		pack[pos] = [id, put]
		left -= put
		_save(p, where[2], pos, id, put)
		out.append([pos, put])
	return out


# Aus der Tasche bzw. Quest-Tasche nehmen (von hinten) -> entfernte Anzahl
func remove(p: Dictionary, id: int, count: int) -> int:
	var where = _pack(p, id)
	var pack: Dictionary = p[where[0]]
	var left = count
	var keys = pack.keys()
	keys.sort()
	keys.reverse()
	for pos in keys:
		var e: Array = pack[pos]
		if left <= 0 or e[0] != id:
			continue
		var take = mini(left, e[1])
		e[1] -= take
		left -= take
		if e[1] <= 0:
			pack.erase(pos)
			_delete(p, where[2], pos)
		else:
			_save(p, where[2], pos, id, e[1])
	return count - left


# ====================================================
# ANFRAGEN -> [Code, Daten]
# ====================================================
func equip(peer: int, p: Dictionary, pos: int) -> Array:
	var e = p["bag"].get(pos)
	if e == null:
		return [Proto.Code.ITEM_INVALID, {}]
	var t = item(e[0])
	var mask = int(t.get("mask", 0))
	if mask == 0:
		return [Proto.Code.ITEM_CANNOT_EQUIP, {}]
	if not can_wear(p, t):
		return [Proto.Code.ITEM_REQUIREMENTS, {}]
	var slot = -1
	for i in EQUIP_SLOTS:
		if mask & (1 << i):
			if slot < 0:
				slot = i
			if not p["equip"].has(i):
				slot = i
				break
	var old = p["equip"].get(slot, 0)
	p["equip"][slot] = e[0]
	_save(p, EQUIP, slot, e[0], 1)
	if old != 0:
		p["bag"][pos] = [old, 1]
		_save(p, BAG, pos, old, 1)
	else:
		p["bag"].erase(pos)
		_delete(p, BAG, pos)
	log_line.call("Ausrüstung: %s legt %d an (Platz %d)%s" % [p["name"], e[0], slot, (", %d zurück in die Tasche" % old) if old != 0 else ""])
	_changed(peer, p)
	return [Proto.Code.OK, {"slot": slot}]

func unequip(peer: int, p: Dictionary, slot: int, to: int = -1) -> Array:
	var id = int(p["equip"].get(slot, 0))
	if id == 0:
		return [Proto.Code.ITEM_INVALID, {}]
	if to < 0 or to >= p["bag_size"] or p["bag"].has(to):
		to = free_slot(p)
	if to < 0:
		return [Proto.Code.BAG_FULL, {}]
	p["equip"].erase(slot)
	_delete(p, EQUIP, slot)
	p["bag"][to] = [id, 1]
	_save(p, BAG, to, id, 1)
	log_line.call("Ausrüstung: %s legt %d ab (Platz %d -> Tasche %d)" % [p["name"], id, slot, to])
	_changed(peer, p)
	return [Proto.Code.OK, {"pos": to}]

func move(peer: int, p: Dictionary, from: int, to: int) -> Array:
	if from == to or from < 0 or to < 0 or from >= p["bag_size"] or to >= p["bag_size"] or not p["bag"].has(from):
		return [Proto.Code.ITEM_INVALID, {}]
	var a: Array = p["bag"][from]
	var b = p["bag"].get(to)
	if b != null and b[0] == a[0] and b[1] < pile_of(a[0]):
		var put = mini(a[1], pile_of(a[0]) - b[1])
		b[1] += put
		a[1] -= put
		_save(p, BAG, to, b[0], b[1])
		if a[1] <= 0:
			p["bag"].erase(from)
			_delete(p, BAG, from)
		else:
			_save(p, BAG, from, a[0], a[1])
	else:
		p["bag"].erase(from)
		_delete(p, BAG, from)
		if b != null:
			p["bag"].erase(to)
			_delete(p, BAG, to)
			p["bag"][from] = b
			_save(p, BAG, from, b[0], b[1])
		p["bag"][to] = a
		_save(p, BAG, to, a[0], a[1])
	push(peer, p)
	return [Proto.Code.OK, {}]

# Bedingungen einer Ausrüstung (CECIvtrEquip: Stufe, Rasse, Klasse, Geschlecht)
func can_wear(p: Dictionary, t: Dictionary) -> bool:
	if int(t.get("lv", 0)) > p["level"]:
		return false
	var race = int(t.get("race", 0))
	if race != 0 and not race & (1 << int(p["race"])):
		return false
	var prof = int(t.get("prof", 0))
	if prof != 0 and not prof & (1 << int(p["class"])):
		return false
	return not t.has("gender") or int(t["gender"]) == int(p["gender"])

func _changed(peer: int, p: Dictionary) -> void:
	apply_stats(p)
	push(peer, p)
	if quests != null:
		quests.save_stats(p)
		net.push(peer, "stats", quests.stats_of(p))
	if on_equip_changed.is_valid():
		on_equip_changed.call(peer, p)


# ====================================================
# WERTE
# ====================================================
# Summe der Ausrüstung: {hp, mp, dmg [min, max], def, hit}
func bonus(equip: Dictionary) -> Dictionary:
	var b = {"hp": 0, "mp": 0, "dmg": [0, 0], "def": 0, "hit": 0}
	for slot in equip:
		var t = item(int(equip[slot]))
		b["hp"] += int(t.get("hp", 0))
		b["mp"] += int(t.get("mp", 0))
		b["def"] += int(t.get("def", 0))
		b["hit"] += int(t.get("hit", 0))
		var d: Array = t.get("dmg", [0, 0])
		b["dmg"][0] += int(d[0])
		b["dmg"][1] += int(d[1])
	return b

# Höchstwerte und Kampfwerte nach Klasse, Stufe und Ausrüstung; HP / MP höchstens bis dahin
func apply_stats(p: Dictionary) -> void:
	var b = bonus(p.get("equip", {}))
	var buff_hp = int(p.get("buff_hp", 0)) # Statuseffekte (buffs.gd)
	var buff_mp = int(p.get("buff_mp", 0))
	p["max_hp"] = stats.max_hp(p["class"], p["level"], p["max_hp"] - int(p.get("bonus_hp", 0)) - buff_hp) + b["hp"] + buff_hp
	p["max_mp"] = stats.max_mp(p["class"], p["level"], p["max_mp"] - int(p.get("bonus_mp", 0)) - buff_mp) + b["mp"] + buff_mp
	p["bonus_hp"] = b["hp"]
	p["bonus_mp"] = b["mp"]
	p["hp"] = mini(int(p["hp"]), p["max_hp"])
	p["mp"] = mini(int(p["mp"]), p["max_mp"])
	p["attr"] = stats.attributes(p["class"], p["level"], b)


# ====================================================
# SAMMELN
# ====================================================
# nm: npcs.gd der Map des Spielers
func gather(peer: int, p: Dictionary, nm, id: int) -> Array:
	if not p["gather"].is_empty():
		return [Proto.Code.GATHER_BUSY, {}]
	var o = nm.objects.get(id) if nm != null and p["npc_seen"].has(id) else null
	var m = mines.get(int(o["tid"]), {}) if o != null and o.get("mine", false) else {}
	if m.is_empty():
		return [Proto.Code.GATHER_INVALID, {}]
	if p["pos"].distance_to(o["pos"]) > float(m.get("dist", 3.0)) + GATHER_SLACK:
		return [Proto.Code.GATHER_TOO_FAR, {}]
	var task_in = int(m.get("task_in", 0))
	if task_in != 0 and (quests == null or not p["quests"]["active"].has(task_in)):
		return [Proto.Code.GATHER_NO_TASK, {}]
	var lv: Array = m.get("lv", [0, 0])
	if (lv[0] != 0 and p["level"] < lv[0]) or (lv[1] != 0 and p["level"] > lv[1]):
		return [Proto.Code.GATHER_INVALID, {}]
	if nm.busy(id) and not m.get("multi", false):
		return [Proto.Code.GATHER_BUSY, {}]
	var tool = tool_for(p, m)
	if m.has("tools") and tool.is_empty():
		return [Proto.Code.GATHER_NEED_TOOL, {}]
	var t: Array = m.get("t", [0, 0])
	var secs = randi_range(int(t[0]), maxi(int(t[0]), int(t[1])))
	p["gather"] = {"id": id, "tid": int(o["tid"]), "end": Time.get_ticks_msec() + secs * 1000, "pos": p["pos"], "tool": tool}
	nm.lock(id, p["id"])
	return [Proto.Code.OK, {"id": id, "time": secs}]

# Werkzeug für den Sammelpunkt m aus der Tasche: erstes der Liste tools, das da ist -> [ID, verbraucht, Wahrscheinlichkeit] oder []
func tool_for(p: Dictionary, m: Dictionary) -> Array:
	for t in m.get("tools", []):
		if count_of(p, int(t[0])) > 0:
			return [int(t[0]), int(t[1]), float(t[2])]
	return []

func cancel_gather(peer: int, p: Dictionary, nm, notify: bool) -> void:
	var g: Dictionary = p.get("gather", {})
	if g.is_empty():
		return
	p["gather"] = {}
	if nm != null:
		nm.unlock(g["id"], p["id"])
	if notify:
		net.push(peer, "gather_end", {"id": g["id"], "ok": false})

# ====================================================
# ZERSTÖREN
# ====================================================
func destroy(peer: int, p: Dictionary, pos: int, id: int) -> Array:
	var e = p["bag"].get(pos)
	if e == null or int(e[0]) != id:
		return [Proto.Code.ITEM_INVALID, {}]
	if int(item(id).get("proc", 0)) & PROC_NOT_DESTROYABLE:
		return [Proto.Code.ITEM_NOT_DESTROYABLE, {}]
	var u: Dictionary = p.get("use", {})
	if not u.is_empty() and int(u["pos"]) == pos:
		cancel_use(peer, p, true)
	var n = int(e[1])
	p["bag"].erase(pos)
	_delete(p, BAG, pos)
	push(peer, p)
	log_line.call("Zerstört: %s %d x %d (Platz %d)" % [p["name"], n, id, pos])
	return [Proto.Code.OK, {"pos": pos}]

# ====================================================
# BENUTZEN (Quest-Würfel)
# ====================================================
func use(peer: int, p: Dictionary, pos: int) -> Array:
	if not p.get("gather", {}).is_empty() or not p.get("use", {}).is_empty():
		return [Proto.Code.GATHER_BUSY, {}]
	var e = p["bag"].get(pos)
	if e == null:
		return [Proto.Code.ITEM_INVALID, {}]
	var t = item(int(e[0]))
	if t.has("med"):
		return drink(peer, p, pos, int(e[0]), t["med"])
	if t.has("effect"): # eigener Gegenstand (custom_items.gd): Wirkung nach use_time s, z.B. Höchststufe
		var code = _effect_ok(p, str(t["effect"]))
		if code != Proto.Code.OK:
			return [code, {}]
		var wait = int(t.get("use_time", 0))
		p["use"] = {"pos": pos, "id": int(e[0]), "effect": str(t["effect"]), "end": Time.get_ticks_msec() + wait * 1000, "at": p["pos"]}
		if wait == 0:
			_use_done(peer, p)
		return [Proto.Code.OK, {"pos": pos, "id": int(e[0]), "time": wait}]
	if t.has("cast"): # Fertigkeits-Gegenstand (B17): die Fertigkeit wirkt wie beim Einsetzen (skill_cast.gd cast_item)
		if casting == null:
			return [Proto.Code.ITEM_NOT_USABLE, {}]
		if int(t.get("lv", 0)) > int(p["level"]):
			return [Proto.Code.SKILL_LEVEL_LOW, {}]
		var c: Array = t["cast"]
		return casting.cast_item(peer, p, int(c[0]), int(c[1]), {"pos": pos, "id": int(e[0]), "keep": t.get("keep", false),
			"cool": int(t.get("cool", 0))})
	if not t.has("dice") or quests == null:
		return [Proto.Code.ITEM_NOT_USABLE, {}]
	if not place_ok(p, t):
		return [Proto.Code.ITEM_NOT_USABLE, {}]
	var quest = _roll(t["dice"])
	var code = quests.can_deliver(p, quest)
	if code != Proto.Code.OK:
		return [code, {}]
	var secs = int(t.get("use_time", 0))
	p["use"] = {"pos": pos, "id": int(e[0]), "quest": quest, "end": Time.get_ticks_msec() + secs * 1000, "at": p["pos"]}
	if secs == 0:
		_use_done(peer, p)
	return [Proto.Code.OK, {"pos": pos, "id": int(e[0]), "time": secs}]

# Trank trinken (Zeit-Tränke, siehe oben) -> [Code, {pos, id, time 0, cool ms}]
func drink(peer: int, p: Dictionary, pos: int, id: int, m: Dictionary) -> Array:
	var kind = int(m.get("t", 0))
	if not POTION_STATES.has(kind) or int(m.get("area", 0)) & 1 == 0:
		return [Proto.Code.ITEM_NOT_USABLE, {}]
	if p.get("dead", false) or int(p.get("hp", 0)) <= 0:
		return [Proto.Code.YOU_ARE_DEAD, {}]
	if int(p.get("level", 1)) < int(m.get("lv", 0)):
		return [Proto.Code.SKILL_LEVEL_LOW, {"need": int(m["lv"])}]
	var now = Time.get_ticks_msec()
	var cool: Dictionary = p.get("potion_cool", {})
	var mask = int(m.get("mask", 0))
	for bit in 8:
		if mask & (1 << bit) and int(cool.get(bit, 0)) > now:
			return [Proto.Code.ITEM_COOLDOWN, {"left": int(cool[bit]) - now}]
	for bit in 8:
		if mask & (1 << bit):
			cool[bit] = now + int(m.get("cd", 0))
	p["potion_cool"] = cool
	use_up(peer, p, pos, id)
	var f = {"hp": m.get("hp", []) if kind != 4 else [], "mp": m.get("mp", []) if kind != 3 else [], "t0": now, "next": 1}
	if not p.has("potions"):
		p["potions"] = {}
	p["potions"][kind] = f
	_potion_gift(peer, p, f, 0)
	var buffs = casting.buffs if casting != null and "buffs" in casting else null
	if buffs != null:
		for st in POTION_STATES[kind]:
			var vals: Array = f["hp"] if st == 271 else f["mp"]
			if vals.size() > 1 and int(vals[1]) > 0:
				buffs.apply(p, str(p.get("map", "")), st, [], POTION_STEP * 3, 100, p)
	log_line.call("Trank: %s trinkt %d (Art %d)" % [p["name"], id, kind])
	return [Proto.Code.OK, {"pos": pos, "id": id, "time": 0, "cool": int(m.get("cd", 0))}]

# Gabe i (0 - 3) eines Zeit-Tranks: HP / MP dazu, höchstens bis zum Höchstwert, dem Spieler melden
func _potion_gift(peer: int, p: Dictionary, f: Dictionary, i: int) -> void:
	var add_hp = int(f["hp"][i]) if i < f["hp"].size() else 0
	var add_mp = int(f["mp"][i]) if i < f["mp"].size() else 0
	if add_hp <= 0 and add_mp <= 0:
		return
	p["hp"] = mini(int(p.get("max_hp", 0)), int(p.get("hp", 0)) + maxi(0, add_hp))
	p["mp"] = mini(int(p.get("max_mp", 0)), int(p.get("mp", 0)) + maxi(0, add_mp))
	if stats_push.is_valid():
		stats_push.call(peer, p)

# Weitere Gaben der laufenden Zeit-Tränke (jeder Takt); tot: alle vorbei
func _potion_tick(peer: int, p: Dictionary) -> void:
	var pots: Dictionary = p["potions"]
	if p.get("dead", false) or int(p.get("hp", 0)) <= 0:
		pots.clear()
		return
	var now = Time.get_ticks_msec()
	for kind in pots.keys():
		var f: Dictionary = pots[kind]
		while int(f["next"]) <= 3 and now >= int(f["t0"]) + int(f["next"]) * POTION_STEP:
			_potion_gift(peer, p, f, int(f["next"]))
			f["next"] = int(f["next"]) + 1
		if int(f["next"]) > 3:
			pots.erase(kind)

# Ort eines Quest-Würfels (at): Welt der Map und Box um die Mitte; ohne at überall
func place_ok(p: Dictionary, t: Dictionary) -> bool:
	var at: Array = t.get("at", [])
	if at.size() < 7:
		return true
	var pos: Vector3 = p["pos"]
	return world_tag(str(p.get("map", ""))) == int(at[0]) and absf(pos.x - float(at[1])) <= float(at[4]) \
		and absf(pos.y - float(at[2])) <= float(at[5]) and absf(pos.z - float(at[3])) <= float(at[6])

func world_tag(map_name: String) -> int:
	if map_tags.has(map_name):
		return int(map_tags[map_name])
	return map_name.substr(1).to_int() if map_name.begins_with("s") and map_name.substr(1).is_valid_int() else -1

# Fertigkeits-Gegenstand gewirkt (skill_cast.gd item_used): ein Stück weg, wenn an pos noch id liegt
func use_up(peer: int, p: Dictionary, pos: int, id: int) -> void:
	var e = p["bag"].get(pos)
	if e == null or int(e[0]) != id:
		return
	e[1] = int(e[1]) - 1
	if int(e[1]) <= 0:
		p["bag"].erase(pos)
		_delete(p, BAG, pos)
	else:
		_save(p, BAG, pos, id, int(e[1]))
	push(peer, p)

func cancel_use(peer: int, p: Dictionary, notify: bool) -> void:
	var u: Dictionary = p.get("use", {})
	if u.is_empty():
		return
	p["use"] = {}
	if notify:
		net.push(peer, "use_end", {"pos": u["pos"], "id": u["id"], "ok": false})

func _roll(list: Array) -> int:
	var r = randf()
	for e in list:
		r -= float(e[1])
		if r <= 0.0:
			return int(e[0])
	return int(list[0][0])

# Wirkung eines eigenen Gegenstands möglich? -> Code
func _effect_ok(p: Dictionary, effect: String) -> int:
	match effect:
		"max_level":
			return Proto.Code.LEVEL_MAX if stats == null or quests == null or int(p["level"]) >= stats.max_level() else Proto.Code.OK
		"quest_skills", "tome_skills":
			if quests == null or quests.skills == null:
				return Proto.Code.ITEM_NOT_USABLE
			return Proto.Code.OK if not quests.skills.missing(p, _skill_list(p, effect)).is_empty() else Proto.Code.SKILLS_KNOWN
	return Proto.Code.ITEM_NOT_USABLE

# Fertigkeiten eines Tranks: Hauptquests (quests.gd main_quest_skills) bzw. Fertigkeitsbücher (skills.gd tome_list)
func _skill_list(p: Dictionary, effect: String) -> Array:
	return quests.main_quest_skills(p) if effect == "quest_skills" else quests.skills.tome_list(p)

func _use_done(peer: int, p: Dictionary) -> void:
	var u: Dictionary = p["use"]
	p["use"] = {}
	var e = p["bag"].get(int(u["pos"]))
	if u.has("effect"):
		_effect_done(peer, p, u, e)
		return
	var ok = e != null and int(e[0]) == int(u["id"]) and place_ok(p, item(int(u["id"]))) \
		and quests.can_deliver(p, int(u["quest"])) == Proto.Code.OK
	if ok:
		e[1] = int(e[1]) - 1
		if int(e[1]) <= 0:
			p["bag"].erase(int(u["pos"]))
			_delete(p, BAG, int(u["pos"]))
		else:
			_save(p, BAG, int(u["pos"]), int(e[0]), int(e[1]))
		push(peer, p)
		quests.dice(peer, p, int(u["quest"]))
	net.push(peer, "use_end", {"pos": u["pos"], "id": u["id"], "ok": ok})
	log_line.call("Benutzen: %s %d -> Quest %d (%s)" % [p["name"], int(u["id"]), int(u["quest"]), "ok" if ok else "abgelehnt"])

# Eigener Gegenstand fertig benutzt: ein Stück weg, Wirkung (max_level: Höchststufe wie ein Aufstieg, quests.gd set_level)
func _effect_done(peer: int, p: Dictionary, u: Dictionary, e) -> void:
	var effect = str(u["effect"])
	var ok = e != null and int(e[0]) == int(u["id"]) and _effect_ok(p, effect) == Proto.Code.OK
	if ok:
		e[1] = int(e[1]) - 1
		if int(e[1]) <= 0:
			p["bag"].erase(int(u["pos"]))
			_delete(p, BAG, int(u["pos"]))
		else:
			_save(p, BAG, int(u["pos"]), int(e[0]), int(e[1]))
		push(peer, p)
		if effect == "max_level":
			quests.set_level(peer, p, stats.max_level())
		elif effect in ["quest_skills", "tome_skills"]:
			quests.skills.learn_all(peer, p, _skill_list(p, effect))
	net.push(peer, "use_end", {"pos": u["pos"], "id": u["id"], "ok": ok})
	log_line.call("Benutzen: %s %d -> %s (%s)" % [p["name"], int(u["id"]), effect, "ok" if ok else "abgelehnt"])

# Jeden Takt: Benutzen bzw. Sammeln fertig?
func tick(peer: int, p: Dictionary, nm) -> void:
	if not p.get("potions", {}).is_empty():
		_potion_tick(peer, p)
	var u: Dictionary = p.get("use", {})
	if not u.is_empty() and Time.get_ticks_msec() >= int(u["end"]):
		_use_done(peer, p)
	var g: Dictionary = p.get("gather", {})
	if g.is_empty() or Time.get_ticks_msec() < int(g["end"]):
		return
	var o = nm.objects.get(g["id"]) if nm != null else null
	var m: Dictionary = mines.get(int(g["tid"]), {})
	var tool: Array = g.get("tool", [])
	if o == null or p["pos"].distance_to(o["pos"]) > float(m.get("dist", 3.0)) + GATHER_SLACK * 2.0 \
			or (not tool.is_empty() and count_of(p, int(tool[0])) <= 0):
		cancel_gather(peer, p, nm, true)
		return
	p["gather"] = {}
	nm.unlock(g["id"], p["id"])
	var used = 0
	if not tool.is_empty() and int(tool[1]) != 0 and randf() < float(tool[2]):
		used = remove(p, int(tool[0]), 1)
	var got = []
	var task_out = int(m.get("task_out", 0))
	if task_out != 0 and quests != null:
		got = quests.mine(peer, p, task_out)
	else:
		var r = randf()
		for mat in m.get("mat", []):
			r -= float(mat[1])
			if r <= 0.0:
				if can_add(p, [[int(mat[0]), 1]]):
					add(p, int(mat[0]), 1)
					got.append([int(mat[0]), 1])
				break
	if not got.is_empty() or used > 0:
		push(peer, p)
	if not m.get("perm", false):
		nm.harvest(g["id"], Time.get_ticks_msec() / 1000.0)
	net.push(peer, "gather_end", {"id": g["id"], "ok": true, "items": got})
	log_line.call("Sammeln: %s an %d -> %s%s" % [p["name"], int(g["tid"]), str(got), (" (Werkzeug %d verbraucht)" % int(tool[0])) if used > 0 else ""])
	if quests != null and not got.is_empty():
		quests.check_items(peer, p)


# ====================================================
# DATENBANK
# ====================================================
func _save(p: Dictionary, loc: int, pos: int, id: int, count: int) -> void:
	if not db.run("INSERT OR REPLACE INTO inventory (character_id, location, pos, item_id, count) VALUES (?, ?, ?, ?, ?)",
			[p["id"], loc, pos, id, count]):
		log_line.call("FEHLER Datenbank: " + db.last_error)

func _delete(p: Dictionary, loc: int, pos: int) -> void:
	if not db.run("DELETE FROM inventory WHERE character_id = ? AND location = ? AND pos = ?", [p["id"], loc, pos]):
		log_line.call("FEHLER Datenbank: " + db.last_error)
