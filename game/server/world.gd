extends RefCounted

# ====================================================
# Spielwelt des Servers: Figuren in ihren Maps, Bewegung prüfen, Sichtbereich, Position speichern.
# Eine Figur kommt mit world_ready in die Welt (nach char_enter) und geht mit world_leave, Abmelden
# oder Trennung; dabei und alle SAVE_SECONDS werden Position, Leben und Mana gespeichert (Stufe, EXP,
# Quests und Inventar sofort bei jeder Änderung).
# Bewegung (MOVE vom Client): angenommen, wenn der Weg seit der letzten angenommenen Position zur
# Zeit passt (waagrecht höchstens (RUN_SPEED + Tempo der Statuseffekte) * SPEED_TOLERANCE + SLACK, senkrecht MAX_FALL_SPEED)
# und die Position in der Map liegt (|x|, |z| <= MAP_LIMIT); sonst Meldung pos_correct mit der
# letzten guten Position. Bodenhöhe prüft der Server noch nicht (dazu fehlen ihm Terrain-Daten).
# Sichtbereich wie das Gitter des Spiels grob: andere Figuren derselben Map im Umkreis
# Proto.VIEW_RANGE; kommen sie hinein / gehen sie hinaus -> player_enter / player_leave
# (zuverlässig), sonst bis 10 / s STATE mit ihren Positionen (unzuverlässig, geordnet): nur Figuren,
# die sich seit dem letzten Senden an diesen Spieler bewegt / gedreht / den Zustand gewechselt haben,
# unveränderte spätestens nach STATE_REFRESH ms (falls ein Paket verloren ging); Zahlen auf 32 Bit
# gerundet (var_to_bytes braucht dann 4 statt 8 Byte).
# NPCs und Monster je Map: npcs.gd (npc_maps, vom Server beim Start geladen). Sie laufen nur auf
# Maps mit Spielern; jeder Spieler bekommt npc_enter / npc_leave für seinen Umkreis (in Paketen
# zu NPC_BATCH) und npc_move, wenn eine sichtbare Figur losläuft. Den Umkreis rechnet der Server je
# Spieler nur jeden VIEW_TICKS. Takt ganz neu (versetzt) oder sobald er VIEW_MOVE m gelaufen ist;
# Tode und Gänge sichtbarer NPCs gehen jeden Takt hinaus.
# Ziel (target): nur Figuren, die der Spieler gerade sieht (NPCs / Monster mit can_selected,
# Spieler im Umkreis, die eigene Figur); Antwort mit Name / Stufe / Leben / Mana.
# "Sagen" (say): an alle Figuren derselben Map im Umkreis Proto.SAY_RANGE, auch an den Sender;
# Steuerzeichen entfernt, Wörter der Wortliste (badwords, setzt der Server) durch * ersetzt,
# höchstens Proto.CHAT_BURST Nachrichten in Proto.CHAT_WINDOW s.
# Quests: quests.gd (setzt der Server); Zustand je Figur beim Betreten geladen, Warten / Zeitlimits
# jeden Takt; npc_info() liefert Vorlage und Ort eines NPCs für Annehmen / Abschließen.
# Teleportstein (transmit, Bug-Fahrplan B31b): Teleport-Dienst des NPCs (Vorlage services.transmit, Daten npcs.gd
# transmit_service), Ziel aus seiner Liste; höchstens TRANSMIT_RANGE m vom NPC, Stufe >= Mindeststufe des Ziels, Gebühr
# des Ziels (zuerst Seelenmünzen, Rest Goldmünzen), nicht tot; Handel gibt es noch nicht (Bedingung "nur im
# Karawanenhandel" -> nie). Ziel in derselben Welt (Welt-Nummer der Map, maps.json tag) -> Figur dorthin (pos_correct wie
# das Stadtportal); in einer anderen Welt (B31c Weltwechsel), deren Map der Server geladen hat: Map, Welt und Ort umsetzen,
# leave (speichert; die anderen sehen player_leave) - der Server lädt die Figur neu (char_enter-Daten), der Client lädt die
# Map und meldet world_ready; Welt ohne geladene Map -> TRANSMIT_WORLD.
# Inventar, Ausrüstung, Sammeln: inventory.gd (setzt der Server); beim Betreten geladen (Werte mit
# Ausrüstung), Sammeln jeden Takt geprüft und abgebrochen, wenn die Figur sich bewegt; player_enter
# enthält die Ausrüstung (equip [[Platz, ID]]), Änderungen gehen als player_equip an alle, die die
# Figur sehen.
# Kampf: combat.gd (setzt der Server) jeden Takt nach den NPCs; eine tote Figur (dead) kann sich nicht
# bewegen (pos_correct), player_enter enthält dead.
# Statuseffekte: buffs.gd; kommt eine Figur / ein Monster mit Effekten in Sicht, folgt auf player_enter /
# npc_enter eine Meldung buffs (GFX am Modell). Gewurzelt / betäubt (Siegel root) darf die Figur nur die Richtung
# ändern: ein MOVE an einen anderen Ort -> pos_correct. Ein angehaltenes Monster (Ziel null) meldet npc_move mit
# to = Ort (der Client bleibt dort stehen).
# ====================================================

const Proto = preload("../common/protocol.gd")
const Buffs = preload("buffs.gd")
const ROOT_SLACK = 0.05 # m: so viel darf sich eine gewurzelte Figur noch bewegen (Rundung, Fallen)
const SPEED_TOLERANCE = 1.6
const SLACK = 1.5
const MAX_FALL_SPEED = 40.0
const MIN_DT = 0.05 # Sekunden: kürzere Abstände zählen wie dieser
const MAP_LIMIT = 4096.0
const SAVE_SECONDS = 60.0
const NPC_BATCH = 48 # Einträge je npc_enter
const STATE_REFRESH = 1000 # ms
const VIEW_TICKS = 5
const TRANSMIT_RANGE = 10.0 # m, MAX_SERVICE_DISTANCE des gs (wie Quests am NPC)
const TRADE_ONLY = 1 # trade_type: Ziel nur während des Karawanenhandels
const VIEW_MOVE = 3.0 # m

var db
var net
var log_line: Callable
var players = {} # Peer -> {id, name, race, gender, class, level, hp, max_hp, mp, max_mp, appearance, map, world,
#                  pos, dir, state, t, seen, state_sent, npc_seen, view_pos, view_slot, saved, target, chat}
var npc_maps = {} # Map -> npcs.gd
var npc_ids = {"next": Proto.NPC_ID_BASE} # gemeinsamer Zähler aller Maps
var badwords: Array = [] # klein, Leerzeichen am Rand = nur an Wortgrenzen (characters.gd)
var quests = null # quests.gd
var inventory = null # inventory.gd
var combat = null # combat.gd
var skills = null # skills.gd
var casting = null # skill_cast.gd
var buffs = null # buffs.gd
var templates = {} # Startvorlagen (characters.gd): Startfertigkeiten
var _last_tick = 0
var _tick_n = 0


func _init(p_db, p_net, p_log: Callable) -> void:
	db = p_db
	net = p_net
	log_line = p_log

func has(peer: int) -> bool:
	return players.has(peer)

# Figur (Zeile aus characters.enter) in die Welt
func enter(peer: int, info: Dictionary) -> void:
	leave(peer)
	var c: Dictionary = info["char"]
	var pos: Array = info["pos"]
	players[peer] = {"id": c["id"], "name": c["name"], "race": c["race"], "gender": c["gender"], "class": c["class"],
		"level": int(c.get("level", 1)), "hp": int(info.get("hp", 1)), "max_hp": int(info.get("max_hp", info.get("hp", 1))),
		"mp": int(info.get("mp", 0)), "max_mp": int(info.get("max_mp", info.get("mp", 0))),
		"exp": int(info.get("exp", 0)), "money": int(info.get("money", 0)), "bind_money": int(info.get("bind_money", 0)),
		"appearance": c["appearance"], "map": info["map"], "world": info["world"],
		"pos": Vector3(pos[0], pos[1], pos[2]), "dir": float(info["dir"]), "state": Proto.MOVE_STAND,
		"t": Time.get_ticks_msec(), "seen": {}, "state_sent": {}, "npc_seen": {}, "view_pos": Vector3(INF, 0, 0),
		"view_slot": randi() % VIEW_TICKS, "saved": Time.get_ticks_msec(), "target": 0, "chat": [],
		"quests": {"active": {}, "done": {}}, "dead": int(info.get("hp", 1)) <= 0}
	if quests != null:
		quests.load_player(players[peer])
	if inventory != null:
		inventory.load_player(players[peer])
		inventory.apply_stats(players[peer])
	if skills != null:
		skills.load_player(players[peer], templates.get("%d_%d_%d" % [c["race"], c["class"], c["gender"]], {}))
	log_line.call("Welt: %s betritt %s bei %s - %d in der Welt" % [c["name"], info["map"], _fmt(players[peer]["pos"]), players.size()])

func leave(peer: int) -> void:
	var p = players.get(peer)
	if p == null:
		return
	if inventory != null:
		inventory.cancel_gather(peer, p, npc_maps.get(p["map"]), false)
		inventory.cancel_use(peer, p, false)
	save(peer) # auch die Effekte mit offline_save (buffs.store), bevor forget sie verwirft
	if buffs != null:
		buffs.forget(p)
	players.erase(peer)
	for other in players:
		if players[other]["seen"].has(p["id"]):
			players[other]["seen"].erase(p["id"])
			net.push(other, "player_leave", {"id": p["id"]})
	log_line.call("Welt: %s verlässt %s bei %s - %d in der Welt" % [p["name"], p["map"], _fmt(p["pos"]), players.size()])

func move(peer: int, pos: Vector3, dir: float, state: int) -> void:
	var p = players.get(peer)
	if p == null:
		return
	var now = Time.get_ticks_msec()
	if p.get("dead", false):
		if pos.distance_to(p["pos"]) > 0.05:
			net.push(peer, "pos_correct", {"pos": [p["pos"].x, p["pos"].y, p["pos"].z], "dir": p["dir"]})
		p["t"] = now
		return
	var dt = maxf(MIN_DT, (now - p["t"]) / 1000.0)
	var d: Vector3 = pos - p["pos"]
	var flat = Vector2(d.x, d.z).length()
	if now < int(p.get("dash_until", 0)): # Ansturm (skill_cast.gd): der Server kennt den Ort schon, nur die Richtung zählt
		p["dir"] = wrapf(dir, -PI, PI)
		return
	if flat > ROOT_SLACK and Buffs.sealed(p, "root"):
		net.push(peer, "pos_correct", {"pos": [p["pos"].x, p["pos"].y, p["pos"].z], "dir": wrapf(dir, -PI, PI)})
		p["dir"] = wrapf(dir, -PI, PI)
		p["t"] = now
		return
	var ok = flat <= (Proto.RUN_SPEED + maxf(0.0, float(p.get("speed_add", 0.0)))) * SPEED_TOLERANCE * dt + SLACK and absf(d.y) <= MAX_FALL_SPEED * dt + SLACK \
		and absf(pos.x) <= MAP_LIMIT and absf(pos.z) <= MAP_LIMIT and state >= Proto.MOVE_STAND and state <= Proto.MOVE_FLOAT
	if not ok:
		net.push(peer, "pos_correct", {"pos": [p["pos"].x, p["pos"].y, p["pos"].z], "dir": p["dir"]})
		p["t"] = now
		return
	p["pos"] = pos
	p["dir"] = wrapf(dir, -PI, PI)
	p["state"] = state
	p["t"] = now
	var g: Dictionary = p.get("gather", {})
	if not g.is_empty() and pos.distance_to(g["pos"]) > inventory.GATHER_MOVE:
		inventory.cancel_gather(peer, p, npc_maps.get(p["map"]), true)
	var u: Dictionary = p.get("use", {})
	if not u.is_empty() and pos.distance_to(u["at"]) > inventory.GATHER_MOVE:
		inventory.cancel_use(peer, p, true)
	if casting != null and p.has("cast"):
		casting.moved(peer, p)

# 10 / s: NPCs bewegen, Sichtbereich nachführen und Positionen der Sichtbaren schicken; Speichern fällig?
func tick() -> void:
	var now = Time.get_ticks_msec()
	var dt = clampf((now - _last_tick) / 1000.0, 0.0, 1.0) if _last_tick > 0 else 1.0 / Proto.MOVE_RATE
	_last_tick = now
	_tick_n += 1
	var near = {} # Map -> Positionen der Spieler
	for peer in players:
		var p = players[peer]
		if not near.has(p["map"]):
			near[p["map"]] = []
		near[p["map"]].append(p["pos"])
	for map_name in npc_maps:
		npc_maps[map_name].tick(now / 1000.0, dt, near.get(map_name, []))
	if casting != null:
		casting.tick()
	if buffs != null:
		buffs.tick()
	if combat != null:
		combat.tick(now / 1000.0, dt)
	for peer in players:
		_npc_view(peer, players[peer])
	for map_name in npc_maps:
		npc_maps[map_name].moves.clear()
		npc_maps[map_name].died.clear()
		npc_maps[map_name].death_info.clear()
	for peer in players:
		var p = players[peer]
		var visible = {}
		var entries = []
		var sent: Dictionary = p["state_sent"]
		for other_peer in players:
			if other_peer == peer:
				continue
			var o = players[other_peer]
			if o["map"] != p["map"] or o["pos"].distance_to(p["pos"]) > Proto.VIEW_RANGE:
				continue
			visible[o["id"]] = true
			if not p["seen"].has(o["id"]):
				net.push(peer, "player_enter", {"id": o["id"], "name": o["name"], "race": o["race"], "gender": o["gender"],
					"class": o["class"], "level": o["level"], "appearance": o["appearance"],
					"pos": [o["pos"].x, o["pos"].y, o["pos"].z], "dir": o["dir"],
					"equip": inventory.equip_list(o.get("equip", {})) if inventory != null else [], "dead": o.get("dead", false)})
				_push_buffs(peer, o)
			var last = sent.get(o["id"])
			if last == null or last[0] != o["pos"] or last[1] != o["dir"] or last[2] != o["state"] or now - last[3] >= STATE_REFRESH:
				var f = PackedFloat32Array([o["pos"].x, o["pos"].y, o["pos"].z, o["dir"]])
				entries.append([o["id"], f[0], f[1], f[2], f[3], o["state"]])
				sent[o["id"]] = [o["pos"], o["dir"], o["state"], now]
		for id in p["seen"]:
			if not visible.has(id):
				net.push(peer, "player_leave", {"id": id})
				sent.erase(id)
				if p["target"] == id:
					p["target"] = 0
		p["seen"] = visible
		if not entries.is_empty():
			net.send_state(peer, entries)
		if now - p["saved"] > SAVE_SECONDS * 1000.0:
			save(peer)
		if quests != null:
			quests.tick(peer, p)
		if inventory != null:
			inventory.tick(peer, p, npc_maps.get(p["map"]))

# Anzahl der NPCs / Monster im Umkreis einer Figur (world_ready: der Client wartet auf sie)
func npcs_in_view(peer: int) -> int:
	var p = players.get(peer)
	var nm = npc_maps.get(p["map"]) if p != null else null
	return nm.visible(p["pos"], Proto.VIEW_RANGE).size() if nm != null else 0

# NPCs im Umkreis: neue -> npc_enter, verschwundene -> npc_leave, losgelaufene -> npc_move
func _npc_view(peer: int, p: Dictionary) -> void:
	var nm = npc_maps.get(p["map"])
	if nm == null:
		return
	var seen: Dictionary = p["npc_seen"]
	if (_tick_n + p["view_slot"]) % VIEW_TICKS != 0 and p["pos"].distance_to(p["view_pos"]) <= VIEW_MOVE:
		_npc_changes(peer, nm, seen)
		return
	p["view_pos"] = p["pos"]
	var now_seen = {}
	var enter = []
	for id in nm.visible(p["pos"], Proto.VIEW_RANGE):
		now_seen[id] = true
		if not seen.has(id):
			enter.append(nm.entry(id))
	var gone = []
	var dead = []
	for id in seen:
		if not now_seen.has(id):
			(dead if id in nm.died else gone).append(id)
	for id in nm.moves:
		if seen.has(id) and now_seen.has(id):
			var o = nm.objects[id]
			net.push(peer, "npc_move", _npc_move(o, nm))
	if not gone.is_empty():
		net.push(peer, "npc_leave", {"ids": gone, "die": false})
	if not dead.is_empty():
		net.push(peer, "npc_leave", _death_msg(dead, nm))
	for i in range(0, enter.size(), NPC_BATCH):
		net.push(peer, "npc_enter", {"list": enter.slice(i, i + NPC_BATCH)})
	for e in enter:
		_push_buffs(peer, nm.objects[e[0]])
	p["npc_seen"] = now_seen

# Meldung npc_move; ohne Ziel (angehalten, z.B. gewurzelt) ist das Ziel der eigene Ort
static func _npc_move(o: Dictionary, nm) -> Dictionary:
	var pos = [o["pos"].x, o["pos"].y, o["pos"].z]
	var to = nm.move_of(o).slice(0, 3)
	return {"id": o["id"], "pos": pos, "to": to if to.size() == 3 else pos, "speed": maxf(1.0, float(o["speed"])) if to.is_empty() else o["speed"]}

# Figur / Monster mit Statuseffekten kommt in Sicht: buffs wie bei einer Änderung (GFX am Modell, Ziel-Fenster)
func _push_buffs(peer: int, o: Dictionary) -> void:
	if buffs != null and not o.get("buffs", []).is_empty():
		net.push(peer, "buffs", {"id": o["id"], "list": buffs.list_of(o), "look": buffs.look_of(o)})

# Zwischen zwei ganzen Sicht-Rechnungen: nur Tode und Gänge der gesehenen NPCs
func _npc_changes(peer: int, nm, seen: Dictionary) -> void:
	var dead = []
	for id in nm.died:
		if seen.has(id):
			seen.erase(id)
			dead.append(id)
	for id in nm.moves:
		if seen.has(id) and nm.objects.has(id):
			var o = nm.objects[id]
			net.push(peer, "npc_move", _npc_move(o, nm))
	if not dead.is_empty():
		net.push(peer, "npc_leave", _death_msg(dead, nm))

# Meldung npc_leave für gestorbene: dazu je ID Rückstoß und Seelen-Kugeln des Todes (combat.gd, Video-Fahrplan V5), falls es sie gab
static func _death_msg(dead: Array, nm) -> Dictionary:
	var msg = {"ids": dead, "die": true}
	var info = {}
	for id in dead:
		if nm.death_info.has(id):
			info[str(id)] = nm.death_info[id]
	if not info.is_empty():
		msg["info"] = info
	return msg

# ====================================================
# ZIEL UND CHAT -> [Code, Daten]
# ====================================================
func select_target(peer: int, id: int) -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	if id == 0:
		p["target"] = 0
		return [Proto.Code.OK, {"id": 0}]
	var t = target_info(p, id)
	if t.is_empty():
		return [Proto.Code.TARGET_INVALID, {}]
	p["target"] = id
	return [Proto.Code.OK, t]

# Was der Spieler p über die Figur id erfahren darf ({} = nicht sichtbar / nicht wählbar)
func target_info(p: Dictionary, id: int) -> Dictionary:
	if id >= Proto.NPC_ID_BASE:
		var nm = npc_maps.get(p["map"])
		if nm == null or not p["npc_seen"].has(id) or not nm.objects.has(id) or not nm.objects[id]["select"]:
			return {}
		var i: Dictionary = nm.info(id)
		i["kind"] = "mine" if i["mine"] else ("npc" if i["npc"] else "monster")
		i.erase("npc")
		i.erase("mine")
		i["buffs"] = buffs.list_of(nm.objects[id]) if buffs != null else []
		return i
	var o = p if id == p["id"] else null
	if o == null and p["seen"].has(id):
		for other in players:
			if players[other]["id"] == id:
				o = players[other]
				break
	if o == null:
		return {}
	return {"id": id, "kind": "player", "name": o["name"], "race": o["race"], "class": o["class"], "level": o["level"],
		"hp": o["hp"], "max_hp": o["max_hp"], "mp": o["mp"], "max_mp": o["max_mp"], "buffs": buffs.list_of(o) if buffs != null else []}

# Ausrüstung von p geändert: alle, die p sehen, bekommen player_equip
func equip_changed(_peer: int, p: Dictionary) -> void:
	var msg = {"id": p["id"], "equip": inventory.equip_list(p.get("equip", {}))}
	for other in players:
		if players[other]["seen"].has(p["id"]):
			net.push(other, "player_equip", msg)

# NPC / Monster npc_id auf der Map des Spielers: {tid, pos}, {} wenn es ihn nicht gibt
func npc_info(p: Dictionary, npc_id: int) -> Dictionary:
	var nm = npc_maps.get(p["map"])
	var o = nm.objects.get(npc_id) if nm != null else null
	if o == null:
		return {}
	return {"tid": o["tid"], "pos": o["pos"]}

# Dienste eines NPCs nach den Server-Daten (bisher der Teleport-Dienst; 0 = keiner) - mit dem Dienst selbst und seinen Zielen
# (Welt, Ort, Kartenpunkt, Gebühr, Stufe, Ortsart, Unterstadt), damit der Client die Teleportsteine der Welt vor der
# Sturmlegion zeigt (in seinen Daten sind viele auf 0 gesetzt)
func npc_services(peer: int, npc_id: int) -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	var nm = npc_maps.get(p["map"])
	var o = nm.objects.get(npc_id) if nm != null else null
	if o == null or not o.get("npc", false):
		return [Proto.Code.TARGET_INVALID, {}]
	var svc: Dictionary = nm.npc_template(int(o["tid"])).get("services", {})
	var sid = int(svc.get("transmit", 0))
	var out = {"npc": npc_id, "transmit": sid}
	var own: Dictionary = nm.transmit_service(sid) if sid != 0 else {}
	if not own.is_empty():
		out["self"] = _transmit_entry(sid, own)
		var targets = []
		for t in own.get("targets", []):
			var d: Dictionary = nm.transmit_service(int(t))
			if not d.is_empty() and int(d.get("world", 0)) > 0:
				targets.append(_transmit_entry(int(t), d))
		out["targets"] = targets
	return [Proto.Code.OK, out]

func _transmit_entry(id: int, d: Dictionary) -> Dictionary:
	return {"id": id, "name": str(d.get("name", "")), "world": int(d.get("world", 0)), "pos": d.get("pos", [0, 0, 0]),
		"map": map_of_world(int(d.get("world", 0))),
		"screen": d.get("screen", [0, 0]), "fee": int(d.get("fee", 0)), "level": int(d.get("level", 0)), "loc": int(d.get("loc", 0)),
		"uc": int(d.get("uc", 0)), "trade": int(d.get("trade", 0))}

# Teleport-Dienst des NPCs npc_id zum Ziel target (ID eines NPC_TRANSMIT_SERVICE)
func transmit(peer: int, npc_id: int, target: int) -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	if p.get("dead", false):
		return [Proto.Code.YOU_ARE_DEAD, {}]
	var nm = npc_maps.get(p["map"])
	var o = nm.objects.get(npc_id) if nm != null else null
	if o == null:
		return [Proto.Code.TRANSMIT_INVALID, {}]
	var own: Dictionary = nm.transmit_service(int(nm.npc_template(int(o["tid"])).get("services", {}).get("transmit", 0)))
	var dest: Dictionary = nm.transmit_service(target)
	var targets: Array = own.get("targets", []).map(func(t): return int(t)) # JSON: Zahlen kommen als float
	if own.is_empty() or dest.is_empty() or not target in targets or int(dest.get("world", 0)) <= 0:
		return [Proto.Code.TRANSMIT_INVALID, {}]
	if (p["pos"] as Vector3).distance_to(o["pos"]) > TRANSMIT_RANGE:
		return [Proto.Code.TRANSMIT_TOO_FAR, {}]
	if int(p.get("level", 1)) < int(dest.get("level", 0)):
		return [Proto.Code.TRANSMIT_LEVEL, {"need": int(dest["level"])}]
	if int(own.get("trade", 0)) == TRADE_ONLY:
		return [Proto.Code.TRANSMIT_INVALID, {}]
	var fee = int(dest.get("fee", 0))
	var bind = int(p.get("bind_money", 0))
	var gold = int(p.get("money", 0))
	if bind + gold < fee:
		return [Proto.Code.NOT_ENOUGH_MONEY, {"cost": fee}]
	var dest_world = int(dest["world"])
	var change = dest_world != int(nm.tag)
	var dest_map = map_of_world(dest_world) if change else str(p["map"])
	if dest_map == "":
		return [Proto.Code.TRANSMIT_WORLD, {"world": dest_world}]
	var from_bind = mini(bind, fee)
	if fee > 0:
		p["bind_money"] = bind - from_bind
		p["money"] = gold - (fee - from_bind)
		if not db.run("UPDATE characters SET money = ?, bind_money = ? WHERE id = ?", [p["money"], p["bind_money"], p["id"]]):
			log_line.call("FEHLER Datenbank: " + db.last_error)
		if quests != null:
			net.push(peer, "stats", quests.stats_of(p))
	var at: Array = dest["pos"]
	var pos = Vector3(float(at[0]), float(at[1]), float(at[2]))
	if combat != null:
		combat.stop(p)
	var out = {"target": target, "pos": [pos.x, pos.y, pos.z], "fee": fee, "bind": from_bind, "gold": fee - from_bind}
	if change:
		if inventory != null:
			inventory.cancel_gather(peer, p, nm, false)
			inventory.cancel_use(peer, p, false)
		var old_map = str(p["map"])
		p["map"] = dest_map
		p["world"] = dest_world
		p["pos"] = pos
		leave(peer)
		log_line.call("Teleport: %s mit %d von %s nach %s (Welt %d) %s für %d Kupfer" % [p["name"], int(o["tid"]), old_map,
			dest_map, dest_world, _fmt(pos), fee])
		out.merge({"change": true, "map": dest_map, "world": dest_world})
		return [Proto.Code.OK, out]
	p["pos"] = pos
	p["t"] = Time.get_ticks_msec()
	net.push(peer, "pos_correct", {"pos": [pos.x, pos.y, pos.z], "dir": p["dir"]})
	log_line.call("Teleport: %s mit %d nach %s %s für %d Kupfer (%d Seelen-, %d Goldmünzen)" % [p["name"], int(o["tid"]),
		str(dest.get("name", target)), _fmt(pos), fee, from_bind, fee - from_bind])
	return [Proto.Code.OK, out]

# Test (nur mit debug_commands, Performance-Fahrplan P5-A): Figur in die Welt dest_world an pos setzen wie ein Teleport mit
# Weltwechsel (ohne NPC, Gebühr, Stufe); auch dieselbe Welt lädt neu. -> wie transmit mit change (server.gd lädt die Figur neu)
func debug_world(peer: int, dest_world: int, pos: Vector3) -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	var dest_map = map_of_world(dest_world)
	if dest_map == "":
		return [Proto.Code.TRANSMIT_WORLD, {"world": dest_world}]
	if combat != null:
		combat.stop(p)
	if inventory != null:
		inventory.cancel_gather(peer, p, npc_maps.get(p["map"]), false)
		inventory.cancel_use(peer, p, false)
	var old_map = str(p["map"])
	p["map"] = dest_map
	p["world"] = dest_world
	p["pos"] = pos
	leave(peer)
	log_line.call("Test: %s von %s nach %s (Welt %d) %s" % [p["name"], old_map, dest_map, dest_world, _fmt(pos)])
	return [Proto.Code.OK, {"change": true, "map": dest_map, "world": dest_world, "pos": [pos.x, pos.y, pos.z]}]

# Test: in derselben Map versetzen (Schwimmen) -> pos_correct an den Client
func debug_pos(peer: int, pos: Vector3) -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	p["pos"] = pos
	p["t"] = Time.get_ticks_msec()
	net.push(peer, "pos_correct", {"pos": [pos.x, pos.y, pos.z], "dir": p["dir"]})
	log_line.call("Test: %s nach %s" % [p["name"], _fmt(pos)])
	return [Proto.Code.OK, {}]

# Teleport-Netz für die Autoroute über Teleporter (B31d): alle Teleport-Dienste, die NPCs der geladenen Maps anbieten, samt
# ihrer Ziele (services: ID -> Dienst wie npc_services, mit targets), und diese NPCs (stones: Map, Vorlage, Dienst, Ort);
# einmal gebaut (die Spawns ändern sich nicht)
var _graph = {}
func transmit_graph() -> Dictionary:
	if not _graph.is_empty():
		return _graph
	var services = {}
	var stones = []
	for m in npc_maps:
		var nm = npc_maps[m]
		var seen = {}
		for id in nm.objects:
			var o: Dictionary = nm.objects[id]
			if not o.get("npc", false):
				continue
			var sid = int(nm.npc_template(int(o["tid"])).get("services", {}).get("transmit", 0))
			if sid == 0 or seen.has([sid, int(o["tid"])]):
				continue
			seen[[sid, int(o["tid"])]] = true
			var p: Vector3 = o["pos"]
			stones.append({"map": str(m), "tid": int(o["tid"]), "sid": sid, "pos": [p.x, p.y, p.z]})
			for s in [sid] + nm.transmit_service(sid).get("targets", []).map(func(t): return int(t)):
				if not services.has(s):
					var d: Dictionary = nm.transmit_service(s)
					if not d.is_empty():
						var e = _transmit_entry(s, d)
						e["targets"] = d.get("targets", []).map(func(t): return int(t))
						services[s] = e
	_graph = {"services": services, "stones": stones}
	log_line.call("Teleport-Netz: %d Teleporter, %d Dienste" % [stones.size(), services.size()])
	return _graph

# Map der Welt-Nummer (maps.json tag einer geladenen Map, npcs.gd tag), "" wenn der Server sie nicht hat
func map_of_world(tag: int) -> String:
	for m in npc_maps:
		if int(npc_maps[m].tag) == tag:
			return str(m)
	return ""

# Chat: Sagen (Umkreis SAY_RANGE derselben Map), Welt (alle Figuren), PN (eine Figur nach Namen, dazu der Sender mit to);
# Gruppe / Gilde gibt es noch nicht (GUI-Fahrplan G8)
func say(peer: int, channel, text, to = "") -> Array:
	var p = players.get(peer)
	if p == null:
		return [Proto.Code.NOT_IN_WORLD, {}]
	if not channel is int or not channel in [Proto.CHAT_SAY, Proto.CHAT_WORLD, Proto.CHAT_WHISPER] or not text is String \
			or not to is String:
		return [Proto.Code.CHAT_INVALID, {}]
	var target = -1
	if channel == Proto.CHAT_WHISPER:
		for other in players:
			if str(players[other]["name"]).to_lower() == to.strip_edges().to_lower():
				target = other
		if target < 0:
			return [Proto.Code.CHAT_NO_TARGET, {}]
	var clean = ""
	for ch in text:
		var u = ch.unicode_at(0)
		if u >= 32 and u != 127:
			clean += ch
	clean = clean.strip_edges()
	if clean == "" or clean.length() > Proto.CHAT_MAX:
		return [Proto.Code.CHAT_INVALID, {}]
	var now = Time.get_ticks_msec()
	var recent: Array = p["chat"].filter(func(t): return now - t < Proto.CHAT_WINDOW * 1000.0)
	if recent.size() >= Proto.CHAT_BURST:
		p["chat"] = recent
		return [Proto.Code.CHAT_TOO_FAST, {}]
	recent.append(now)
	p["chat"] = recent
	clean = filter_words(clean)
	var msg = {"channel": channel, "id": p["id"], "name": p["name"], "text": clean}
	var heard = 0
	if channel == Proto.CHAT_WHISPER:
		net.push(target, "chat", msg)
		if target != peer:
			var echo = msg.duplicate()
			echo["to"] = players[target]["name"]
			net.push(peer, "chat", echo)
		heard = 1
	for other in (players if channel != Proto.CHAT_WHISPER else {}):
		var o = players[other]
		if channel == Proto.CHAT_WORLD or (o["map"] == p["map"] and o["pos"].distance_to(p["pos"]) <= Proto.SAY_RANGE):
			net.push(other, "chat", msg)
			heard += 1
	log_line.call("Chat %s (%s, %d hören): %s" % [p["name"], p["map"], heard, clean])
	return [Proto.Code.OK, {}]

# Wörter der Wortliste durch * ersetzen (ohne Groß- / Kleinschreibung)
func filter_words(text: String) -> String:
	var lower = " " + text.to_lower() + " "
	var out = " " + text + " "
	for w in badwords:
		var core: String = w.strip_edges()
		if core == "":
			continue
		var at = lower.find(w)
		while at >= 0:
			var start = at + w.find(core)
			out = out.substr(0, start) + "*".repeat(core.length()) + out.substr(start + core.length())
			lower = lower.substr(0, start) + "*".repeat(core.length()) + lower.substr(start + core.length())
			at = lower.find(w, at + 1)
	return out.substr(1, out.length() - 2)

# Nächster Ort eines Quest-Ziels (Z3, Anfrage quest_where): "mon" = lebende Figur der Monster-Vorlage id, "npc" = NPC der
# Vorlage id (seine Lage kennt nur der Server: die task_npc.data des neueren Clients hat z.B. die Werwolf-NPCs schon in s43,
# die Spawn-Daten des Servers in s31), "item" = Sammelpunkt, der für die Quest quest sammelt (task_in / task_out) oder den
# Gegenstand id ergibt. Erst die Map des Spielers, sonst die erste andere (world -1: anderes Gebiet) -> {map, world,
# pos: [x, y, z]} oder {}
func where_target(p: Dictionary, kind: String, id: int, quest: int) -> Dictionary:
	var want = {}
	if kind == "mon" or kind == "npc":
		want[id] = true
	elif inventory != null:
		for mid in inventory.mines:
			var m: Dictionary = inventory.mines[mid]
			if (quest != 0 and (int(m.get("task_out", 0)) == quest or int(m.get("task_in", 0)) == quest)) \
					or m.get("mat", []).any(func(x): return int(x[0]) == id):
				want[int(mid)] = true
	if want.is_empty():
		return {}
	var maps = [p["map"]]
	for m in npc_maps:
		if m != p["map"]:
			maps.append(m)
	for m in maps:
		var nm = npc_maps.get(m)
		if nm == null:
			continue
		var best = null
		var best_d = INF
		for o in nm.objects.values():
			if not want.has(int(o["tid"])) or bool(o.get("mine", false)) != (kind == "item") \
					or (kind == "npc" and not o.get("npc", false)) or int(o.get("hp", 1)) <= 0:
				continue
			var d = (o["pos"] as Vector3).distance_squared_to(p["pos"])
			if d < best_d:
				best_d = d
				best = o
		if best != null:
			var pos: Vector3 = best["pos"]
			return {"map": m, "world": int(p["world"]) if m == p["map"] else -1, "pos": [pos.x, pos.y, pos.z]}
	return {}

func save(peer: int) -> void:
	var p = players.get(peer)
	if p == null:
		return
	p["saved"] = Time.get_ticks_msec()
	if not db.run("UPDATE characters SET map = ?, world = ?, pos_x = ?, pos_y = ?, pos_z = ?, dir = ?, hp = ?, mp = ? WHERE id = ?",
			[p["map"], p["world"], p["pos"].x, p["pos"].y, p["pos"].z, p["dir"], p["hp"], p["mp"], p["id"]]):
		log_line.call("FEHLER Datenbank: " + db.last_error)
	if buffs != null:
		buffs.store(p)

func save_all() -> void:
	for peer in players:
		save(peer)

static func _fmt(v: Vector3) -> String:
	return "(%.1f | %.1f | %.1f)" % [v.x, v.y, v.z]
