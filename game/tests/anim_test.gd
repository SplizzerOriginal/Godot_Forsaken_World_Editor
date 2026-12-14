extends SceneTree

# ====================================================
# Test der Figuren-Animationen wie im Original (Performance-Fahrplan 4, W7), ohne Server:
#   godot [--headless] --path <Projekt> -s res://game/tests/anim_test.gd
# .ecm-Durchläufe (ecm_importer.gd action_loops): Adler-Berserker 休闲 / 休闲1 einmal, 行走 / 战斗站立 endlos, kein 站立;
#   LoopCount der ganzen Aktion mal LoopMinNum / LoopMaxNum, -1 irgendwo = endlos, alte Form (LoopCount je Grundaktion).
# world_npc.gd mit echten Modellen (zur Laufzeit gebaut, Zeit von Hand weitergeschoben):
#   Adler-Berserker (ohne 站立): steht in der Ruhelage statt 休闲 in Dauerschleife; als Monster in 30 s genau 2 Leerlauf-
#   Bewegungen (alle 15 s), als NPC genau 1 (alle 25 s), dazwischen läuft nichts (letztes Bild gehalten); nach dem Gehen
#   (行走 endlos) zurück in die Ruhelage; Treffer 受伤1 - 3 zufällig (nur vorhandene); Angriff: Monster würfeln
#   普通攻击1 / 2, NPCs nur 1.
#   Adler-Prätorianer (站立 endlos): steht mit 站立 in Schleife. Fern-Mumie (站立 einmal laut .ecm): spielt 站立 einmal, hält.
#   Holzpfahl (nur 动作): als Sammelpunkt 动作, als Monster die Ruhelage (das Original spielt nur 站立).
# Map-Modell (angelica_world_model.gd): 休闲 (einmal) endet und hält, 行走 (endlos) läuft weiter.
# Mit Fenster: Schalter der Animation (anim_view.gd) - vor der Kamera läuft der AnimationPlayer, hinter ihr ruht er;
#   ohne Fenster läuft er immer (kein Schalter).
# Ruhender Takt: ein stehender NPC schaltet _process ab, wacht zur Leerlauf-Bewegung auf (Zeitgeber), schläft danach wieder
#   und wacht bei move_to sofort. Schatten der Figuren (world_screen.gd figure_shadow, nur unter 30 m): aus nimmt allen
#   Netzen das Schatten-Bit, an gibt es zurück.
# Ende: "ANIMATIONS-TEST OK" (Exit 0) oder "ANIMATIONS-TEST FEHLER" (Exit 1).
# ====================================================

const Importer = preload("res://addons/PWE-Manager/ECM/ecm_importer.gd")
const WorldModel = preload("res://addons/PWE-Manager/MAP/angelica_world_model.gd")
const WorldNpc = preload("../client/world_npc.gd")
const AnimView = preload("../client/anim_view.gd")
const ModelLight = preload("res://addons/PWE-Manager/ECM/angelica_model_light.gd")
const DATA = "res://Stock-PWE-Client"
const ADLER = "models/npcs/怪物/精英/雄鹰狂战士/雄鹰狂战士.ecm" # Adler-Berserker: kein 站立, aber "战立"
const PRAETORIANER = "models/npcs/怪物/精英/雄鹰侍卫/雄鹰侍卫.ecm" # 站立 endlos
const MUMIE = "models/npcs/怪物/不死生物/法老木乃伊远程/法老木乃伊远程.ecm" # 站立 / 行走 einmal
const PFAHL = "models/npcs/怪物/可破坏物品/木桩1/木桩1.ecm" # nur 动作
const STEP = 0.05

var checks = 0
var failures = 0
var imp
var scenes = {}


func _initialize() -> void:
	_run.call_deferred()

func _check(text: String, ok: bool) -> void:
	checks += 1
	if not ok:
		failures += 1
	print(("  OK     " if ok else "  FEHLER ") + text)

func _run() -> void:
	imp = Importer.new(DATA)
	_loops_data()
	for p in [ADLER, PRAETORIANER, MUMIE, PFAHL]:
		var r = imp.build_ecm(imp.find_game_file(p))
		if r.has("error"):
			_check("Modell %s gebaut (%s)" % [p.get_file(), r["error"]], false)
			_finish()
			return
		var packed = PackedScene.new()
		packed.pack(r["root"])
		r["root"].free()
		scenes[p] = packed
	_stand_rest()
	_idle_rate(true, 2)
	_idle_rate(false, 1)
	_walk_back()
	_hurt_attack()
	_stands()
	await _map_model()
	await _view()
	await _sleep()
	_shadows()
	_finish()

func _finish() -> void:
	print("ANIMATIONS-TEST %s (%d Prüfungen)" % ["OK" if failures == 0 else "FEHLER", checks])
	quit(0 if failures == 0 else 1)

# ----------------------------------------------------
func _loops_data() -> void:
	var l = imp.action_loops(imp.read_ecm(imp.find_game_file(ADLER)))
	_check("Adler-Berserker: Durchläufe aus der .ecm (休闲 %s, 休闲1 %s, 行走 %s, 战斗站立 %s, 站立 fehlt %s)" % [
		str(l.get("休闲")), str(l.get("休闲1")), str(l.get("行走")), str(l.get("战斗站立")), str(not l.has("站立"))],
		l.get("休闲") == [1, 1] and l.get("休闲1") == [1, 1] and l.get("行走") == [-1, -1] and l.get("战斗站立") == [-1, -1]
		and not l.has("站立"))
	var syn = {"actions": [
		{"name": "a", "loops": 2, "base": ["x"], "base_loops": [[2, 3]]},
		{"name": "b", "loops": -1, "base": ["x", "y"], "base_loops": [[1, 1], [1, 1]]},
		{"name": "c", "loops": 1, "base": ["x"], "base_loops": [[1, -1]]},
		{"name": "d", "loops": 1, "base": [], "base_loops": []}]}
	var s = imp.action_loops(syn)
	_check("Durchläufe: LoopCount 2 x [2, 3] = %s, LoopCount -1 = %s, LoopMaxNum -1 = %s, ohne Grundaktion fehlt %s" % [
		str(s.get("a")), str(s.get("b")), str(s.get("c")), str(not s.has("d"))],
		s.get("a") == [4, 6] and s.get("b") == [-1, -1] and s.get("c") == [-1, -1] and not s.has("d"))

# NPC mit Modell p aufstellen; Zeit läuft nur über _tick
func _npc(p: String, monster: bool, mine: bool = false) -> Node3D:
	var n = WorldNpc.new()
	var info = {"scale": 1.0, "title": "", "mine": mine}
	if monster:
		info["size"] = 1.0
	n.setup([1, 1, 0.0, 0.0, 0.0, 0.0, 1, []], info, scenes[p], "Test", Color.WHITE)
	root.add_child(n)
	n.set_process(false)
	if n.anim != null:
		n.anim.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		n.anim.process_mode = Node.PROCESS_MODE_INHERIT
	return n

func _tick(n: Node3D, dt: float) -> void:
	n._process(dt)
	if n.anim != null:
		n.anim.advance(dt)

func _stand_rest() -> void:
	var n = _npc(ADLER, true)
	_check("Adler-Berserker ohne 站立 steht in der Ruhelage (spielt '%s', früher 休闲 in Schleife)" % n.anim.current_animation,
		n.anim.current_animation == WorldNpc.ACT_REST and n.anim.has_animation(WorldNpc.ACT_REST))
	n.free()

# in 30 s als Monster / NPC: Zahl der Leerlauf-Bewegungen und wie lange überhaupt eine lief
func _idle_rate(monster: bool, want: int) -> void:
	var n = _npc(ADLER, monster)
	var c0 = n._idle_c
	n._idle_c = 0.5 # fest statt gewürfelt: erste Bewegung nach 14,5 s (Monster) bzw. 24,5 s (NPC)
	var starts = 0
	var busy = 0.0
	var was = false
	for i in int(30.0 / STEP):
		_tick(n, STEP)
		var on = str(n.anim.current_animation) in WorldNpc.ACT_IDLES and n.anim.is_playing()
		if on and not was:
			starts += 1
		if on:
			busy += STEP
		was = on
	var longest = maxf(n.anim.get_animation("休闲").length, n.anim.get_animation("休闲1").length)
	var start_max = WorldNpc.IDLE_START_NPC + (WorldNpc.IDLE_START_MONSTER if monster else 0.0)
	_check("%s: %d Leerlauf-Bewegungen in 30 s (erwartet %d, alle %d s), Leerlauf lief %.1f s (höchstens %.1f s), Startwert %.1f s (< %.0f)" % [
		"Monster" if monster else "NPC", starts, want, int(WorldNpc.IDLE_MONSTER if monster else WorldNpc.IDLE_NPC), busy,
		want * longest + STEP, c0, start_max], starts == want and busy <= want * longest + STEP * 2 and c0 >= 0.0 and c0 < start_max)
	n.free()

func _walk_back() -> void:
	var n = _npc(ADLER, true)
	n.move_to(Vector3.ZERO, Vector3(0, 0, 3), 1.0)
	_tick(n, STEP)
	var walking = str(n.anim.current_animation) == "行走" and n.anim.get_animation("行走").loop_mode == Animation.LOOP_LINEAR
	for i in int(3.5 / STEP):
		_tick(n, STEP)
	var sk = n.model.get_node("Skeleton3D") as Skeleton3D
	var off = 0.0
	for b in sk.get_bone_count():
		off = maxf(off, sk.get_bone_pose_rotation(b).angle_to(sk.get_bone_rest(b).basis.get_rotation_quaternion()))
	_check("Gehen (行走 endlos %s), angekommen zurück in der Ruhelage (spielt '%s', größte Abweichung %.3f rad)" % [
		str(walking), n.anim.current_animation, off], walking and n.anim.current_animation == WorldNpc.ACT_REST and off < 0.01)
	n.free()

func _hurt_attack() -> void:
	var n = _npc(ADLER, true)
	var hurt = {}
	for i in 40:
		n._idle_end = 0.0
		n.target = null
		n.play_hurt()
		hurt[str(n.anim.current_animation)] = true
	_check("Treffer 受伤1 - 3 zufällig, nur vorhandene (%s)" % ", ".join(hurt.keys()),
		hurt.has("受伤1") and hurt.has("受伤2") and not hurt.has("受伤3") and hurt.keys().all(func(k): return k in ["受伤1", "受伤2", "战斗站立"]))
	var mon = {}
	for i in 30:
		mon[n.play_attack()] = true
	n.free()
	var npc = _npc(ADLER, false)
	var npc_acts = {}
	for i in 30:
		npc_acts[npc.play_attack()] = true
	npc.free()
	_check("Angriff: Monster würfeln (%s), NPCs nur 普通攻击1 (%s)" % [", ".join(mon.keys()), ", ".join(npc_acts.keys())],
		mon.has("普通攻击1") and mon.has("普通攻击2") and npc_acts.keys() == ["普通攻击1"])

func _stands() -> void:
	var p = _npc(PRAETORIANER, true)
	for i in 40:
		_tick(p, STEP)
	_check("Adler-Prätorianer steht mit 站立 in Schleife (spielt '%s', Schleife %s)" % [p.anim.current_animation,
		str(p.anim.get_animation("站立").loop_mode == Animation.LOOP_LINEAR)],
		p.anim.current_animation == "站立" and p.anim.is_playing() and p.anim.get_animation("站立").loop_mode == Animation.LOOP_LINEAR)
	p.free()
	var w = _npc(MUMIE, true)
	var len = w.anim.get_animation("站立").length
	var first = str(w.anim.current_animation)
	for i in int((len + 0.5) / STEP):
		_tick(w, STEP)
	_check("Fern-Mumie: 站立 einmal laut .ecm ('%s', danach spielt %s)" % [first, str(w.anim.is_playing())],
		first == "站立" and not w.anim.is_playing())
	w.free()
	var mine = _npc(PFAHL, false, true)
	var mon = _npc(PFAHL, true)
	_check("Holzpfahl: als Sammelpunkt 动作 ('%s'), als Monster Ruhelage ('%s')" % [mine.anim.current_animation,
		mon.anim.current_animation], mine.anim.current_animation == "动作" and mon.anim.current_animation == WorldNpc.ACT_REST)
	mine.free()
	mon.free()

func _map_model() -> void:
	Engine.time_scale = 8.0
	var a = WorldModel.new()
	a.Model_Scene = scenes[ADLER]
	a.Action_Name = "休闲"
	var b = WorldModel.new()
	b.Model_Scene = scenes[PRAETORIANER]
	b.Action_Name = "行走"
	root.add_child(a)
	root.add_child(b)
	var end = Time.get_ticks_msec() + 900 # 900 ms x 8 = 7,2 s Spielzeit (休闲 3,3 s)
	while Time.get_ticks_msec() < end:
		await process_frame
	Engine.time_scale = 1.0
	var pa = a.animation_player()
	var pb = b.animation_player()
	_check("Map-Modell: 休闲 (einmal) endet und hält (spielt %s), 行走 (endlos) läuft weiter (%s)" % [
		str(pa != null and pa.is_playing()), str(pb != null and pb.is_playing())],
		pa != null and not pa.is_playing() and pb != null and pb.is_playing())
	a.free()
	b.free()

func _view() -> void:
	var n = WorldNpc.new()
	n.setup([1, 1, 0.0, 0.0, 0.0, 0.0, 1, []], {"scale": 1.0, "title": "", "size": 1.0}, scenes[ADLER], "Test", Color.WHITE)
	root.add_child(n)
	if DisplayServer.get_name() == "headless":
		_check("ohne Fenster: kein Schalter, die Animation läuft (%s)" % str(n.anim.can_process()),
			n._view == null and n.anim.can_process())
		n.free()
		return
	var cam = Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.position = Vector3(0, 1.5, 6)
	cam.look_at(Vector3(0, 1, 0))
	for i in 6:
		await process_frame
	var seen = n.anim.can_process()
	var counted = AnimView.count(self)
	n.position = Vector3(0, 0, 30) # hinter der Kamera
	for i in 6:
		await process_frame
	var hidden = not n.anim.can_process()
	n.position = Vector3.ZERO
	for i in 6:
		await process_frame
	_check("Schalter: vor der Kamera läuft die Animation (%s, gezählt %s), dahinter ruht sie (%s), wieder davor läuft sie (%s)" % [
		str(seen), str(counted), str(hidden), str(n.anim.can_process())], seen and hidden and n.anim.can_process() and counted == [1, 1])
	n.free()
	cam.free()

func _sleep() -> void:
	var n = WorldNpc.new()
	n.setup([1, 1, 0.0, 0.0, 0.0, 0.0, 1, []], {"scale": 1.0, "title": "", "size": 1.0}, scenes[ADLER], "Test", Color.WHITE)
	root.add_child(n)
	n._idle_c = WorldNpc.IDLE_MONSTER - 1.0 # nächste Leerlauf-Bewegung in 1 s
	Engine.time_scale = 8.0
	for i in 4:
		await process_frame
	var slept = not n.is_processing()
	var idle = false
	var end = Time.get_ticks_msec() + 600 # 600 ms x 8 = 4,8 s Spielzeit
	while Time.get_ticks_msec() < end and not idle:
		await process_frame
		idle = str(n.anim.current_animation) in WorldNpc.ACT_IDLES and n.anim.is_playing()
	end = Time.get_ticks_msec() + 1200
	while Time.get_ticks_msec() < end and n.is_processing():
		await process_frame
	var again = not n.is_processing()
	n.move_to(Vector3.ZERO, Vector3(0, 0, 2), 1.0)
	var woke = n.is_processing()
	Engine.time_scale = 1.0
	_check("Ruhender Takt: stehend aus (%s), Leerlauf kommt trotzdem (%s), danach wieder aus (%s), move_to weckt (%s)" % [
		str(slept), str(idle), str(again), str(woke)], slept and idle and again and woke)
	n.free()

func _shadows() -> void:
	var WS = load("res://game/client/world_screen.gd")
	var m = scenes[PRAETORIANER].instantiate()
	ModelLight.cast_shadow(m)
	var geo = m.find_children("*", "GeometryInstance3D", true, false)
	var before = geo.filter(func(g): return g.layers & ModelLight.SHADOW_LAYER).size()
	WS.figure_shadow(m, false)
	var off = geo.filter(func(g): return g.layers & ModelLight.SHADOW_LAYER).size()
	WS.figure_shadow(m, true)
	var on = geo.filter(func(g): return g.layers & ModelLight.SHADOW_LAYER).size()
	_check("Figuren-Schatten: %d Netze werfen, aus %d, wieder an %d (Grenze %.0f m)" % [before, off, on, WS.FIGURE_SHADOW_RANGE],
		before > 0 and off == 0 and on == before and WS.FIGURE_SHADOW_RANGE == 30.0)
	m.free()
