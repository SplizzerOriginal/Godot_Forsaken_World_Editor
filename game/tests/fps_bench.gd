extends SceneTree

# ====================================================
# Bildraten-Prüfstand (Performance-Fahrplan 4 A1): der echte Client an einer Stelle, ohne V-Sync, mehrere Blickrichtungen;
# misst, wer im Bild Zeit kostet, und zählt die Knoten und Skripte (alte Technik).
#   godot --rendering-method forward_plus --rendering-driver vulkan --path <Projekt> -s res://game/tests/fps_bench.gd -- [Optionen]
#   (oder --rendering-method gl_compatibility; den Renderer immer auf der Kommandozeile nennen, sonst startet der Client neu)
# Optionen (alle wahlfrei):
#   --welt=1 --ort=x,y,z    Map und Stelle (Vorgabe: Port Kalaires s1, die dichte Stelle aus dem Log des Spielers)
#   --zeit=05:20            Tageszeit des Testservers
#   --figur=magier | neu    magier: Stufe 80, 23 Fertigkeiten, Ausrüstung, Statuseffekt (wie mage1234); neu: frische Figur
#   --sight=6 --shadow=4    Einstellungen des Clients (jede Einstellung aus settings.gd geht so, gilt nur für diesen Lauf)
#   --settings_from=<Datei> Einstellungen als Ausgangspunkt (Vorgabe user://settings.cfg); der Prüfstand arbeitet auf einer
#                           Kopie (BENCH_SETTINGS, Settings.file_override) - die Datei des Spielers bleibt unberührt
#   --settle=15 --frames=400 --blicke=4   Wartezeit nach dem Betreten (s), Bilder je Blick, Blickrichtungen (je 90°)
#   --port=29170 --server=eigen | extern  eigen: startet einen Testserver (debug_commands, eigener Ordner); extern: nutzt
#                           einen laufenden mit debug_commands
#   --out=<Datei>           Ausgabe (Vorgabe user://bildrate_pruefstand.txt), jede Zeile auch als "BILDRATE: ..." im Log
#   --fx_nativ=aus          native Effekte aus (attack_fx.gd)
# Ausgabe je Blick: Bild (FPS, längstes), Hauptthread (frame_split.gd: Physik / Takt / Zeichnen / Rest), Zeichnen CPU / GPU
# des Viewports, Aufrufe, Objekte, Dreiecke, Effekt-Manager; Knoten (node_census.gd): gesamt / im Baum, mit Skript, takten,
# ein- / ausgehängt je Sekunde. Am Ende: beim Betreten eingehängte Knoten, Tabelle der Skript-Dateien (Anzahl, takten,
# Physik), Speicher. Letzte Zeile "BILDRATE OK" (Exit 0) bzw. "BILDRATE FEHLER ..." (Exit 1).
# ====================================================

const Settings = preload("../common/settings.gd")
const Proto = preload("../common/protocol.gd")
const LoginScreen = preload("../client/login_screen.gd")
const TestServer = preload("test_server.gd")
const NodeCensus = preload("../client/node_census.gd")
const FrameSplit = preload("../client/frame_split.gd")
const BENCH_SETTINGS = "user://bildrate_pruefstand/settings.cfg"
const SERVER_DIR = "user://test_server/bildrate"
const PASSWORD = "bildrate-123"
const LOOK = {"face": 0, "mask": 0, "hair": 1, "skin": 0, "hair_color": 0x902E1E}
const PORT_KALAIRES = Vector3(-234.6, 228.1, -28.9)
const TOP_SCRIPTS = 15
const LIMIT = 900.0 # s für alles
const PORT = 29170
# Figur "magier" (mage1234 des Spielers): Fertigkeiten [ID, Stufe], Ausrüstung, Statuseffekt
const SKILLS = [[154, 10], [155, 12], [156, 12], [157, 11], [158, 7], [159, 8], [160, 9], [161, 7], [162, 8], [163, 4], [164, 6],
	[195, 4], [256, 4], [257, 1], [798, 3], [799, 2], [800, 2], [1288, 1], [1421, 5], [1958, 1], [2497, 1], [5235, 1], [5237, 1]]
const ITEMS = [15628, 15629]
const STATE = 1237

var ls
var args = {}
var out_path = "user://bildrate_pruefstand.txt"
var lines: Array = []
var server = null


func _initialize() -> void:
	args = Settings.user_args()
	out_path = str(args.get("out", out_path))
	if not _prepare_settings():
		return
	var game = load("res://game/main.tscn").instantiate()
	root.add_child(game)
	create_timer(LIMIT).timeout.connect(func(): _end("Zeitlimit"))
	_run.call_deferred(game)

# Kopie der Einstellungen für den Prüfstand: ohne V-Sync, ohne ausführlichen Monitor (eigene Zähler); alle Einstellungs-
# Objekte des Clients lesen und schreiben ab jetzt die Kopie
func _prepare_settings() -> bool:
	var src = str(args.get("settings_from", Settings.FILE))
	DirAccess.make_dir_recursive_absolute(BENCH_SETTINGS.get_base_dir())
	var cfg = ConfigFile.new()
	if FileAccess.file_exists(src) and cfg.load(src) != OK:
		_out("FEHLER Einstellungen nicht lesbar: " + src)
		_quit(1)
		return false
	cfg.set_value("client", "vsync", false)
	cfg.set_value("client", "resmon_detail", false)
	cfg.set_value("client", "host", "127.0.0.1")
	cfg.set_value("client", "port", int(args.get("port", str(PORT))))
	cfg.save(BENCH_SETTINGS)
	Settings.file_override = BENCH_SETTINGS
	return true

func _out(s: String) -> void:
	print("BILDRATE: ", s)
	lines.append(s)
	var f = FileAccess.open(out_path, FileAccess.WRITE)
	if f != null:
		f.store_string("\n".join(lines) + "\n")
		f.close()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _until(cond: Callable, seconds: float = 10.0) -> bool:
	var end = Time.get_ticks_msec() + int(seconds * 1000.0)
	while not cond.call() and Time.get_ticks_msec() < end:
		await process_frame
	return cond.call()

func _end(error: String) -> void:
	_out("BILDRATE FEHLER " + error)
	_quit(1)

func _quit(code: int) -> void:
	if server != null:
		await server.stop(self)
		server = null
	Settings.file_override = ""
	quit(code)

func _vec(key: String, def: Vector3) -> Vector3:
	if not args.has(key):
		return def
	var p = str(args[key]).split(",")
	return Vector3(float(p[0]), float(p[1]), float(p[2])) if p.size() == 3 else def

func _run(game: Node) -> void:
	var port = int(args.get("port", str(PORT)))
	if str(args.get("server", "eigen")) != "extern":
		server = TestServer.new(SERVER_DIR, port, ["--debug_commands", "--tageszeit=" + str(args.get("zeit", "05:20"))])
		server.fresh()
		if not await server.start(self):
			_end("Testserver startet nicht")
			return
	var cs = Settings.new("client")
	await _frames(5)
	ls = game.get_node_or_null("Login")
	if ls == null:
		_end("kein Login")
		return
	var acc = "Bild_%05d" % (randi() % 100000)
	await ls.session.register(acc, PASSWORD)
	ls.dlg_login.set_text("DEFAULT_Txt_Account", acc)
	ls.dlg_login.set_text("Txt_PassWord", PASSWORD)
	ls._on_login_command("Btn_Login")
	if not await _until(func(): return ls.state == LoginScreen.State.SELECT_CHAR and ls.chars.dlg_list.visible, 60.0):
		_end("Anmeldung")
		return
	var r = await ls.session.create_char("Bild%04d" % (randi() % 10000), 1, 5, 0, LOOK)
	if r["code"] != Proto.Code.OK:
		_end("Figur: %s" % Proto.text(r["code"]))
		return
	await ls.chars.refresh()
	ls.chars.show_list()
	ls.chars._on_enter_command("Btn_EnterWorld")
	if not await _until(func(): return ls.world != null and ls.world.ready_in_world, 240.0):
		_end("Welt nicht geladen")
		return
	if str(args.get("figur", "magier")) == "magier":
		await ls.session.debug_char(80, 0, 0)
		for sk in SKILLS:
			await ls.session.debug_skill(int(sk[0]), int(sk[1]))
		for it in ITEMS:
			var g = await ls.session.debug_item(it, 1)
			if g["code"] == Proto.Code.OK:
				await ls.session.equip(int(g["data"].get("pos", 0)))
		await ls.session.debug_state(STATE, 0, 3600000)
		await _frames(30)
	# an die Stelle: Weltwechsel wie im Spiel (debug_world -> change_world); Knoten ab hier zählen
	var census = NodeCensus.new()
	census.start(self)
	var w_old = ls.world
	var old_id = w_old.get_instance_id()
	var t = Time.get_ticks_msec()
	r = await ls.session.debug_world(int(args.get("welt", "1")), _vec("ort", PORT_KALAIRES))
	if r["code"] != Proto.Code.OK or not (r["data"].get("enter") is Dictionary):
		_end("debug_world: %s" % str(r))
		return
	w_old.ready_in_world = false
	if w_old.player != null:
		w_old.player.input_enabled = false
	var added0 = census.added
	ls.change_world(r["data"]["enter"])
	if not await _until(func(): return ls.world != null and ls.world.get_instance_id() != old_id and ls.world.ready_in_world, 240.0):
		_end("Weltwechsel")
		return
	var w = ls.world
	var enter_ms = Time.get_ticks_msec() - t
	var enter_added = census.added - added0
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	var fx = w.attack_fx.fx if w.attack_fx != null else null
	_out("System: %s, %s, Renderer %s, %d Kerne" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_video_adapter_api_version(),
		RenderingServer.get_current_rendering_method(), OS.get_processor_count()])
	_out("Welt %s betreten in %d ms (%s Knoten eingehängt), Sicht %d, Schatten %d, native GFX %s, Ressourcenmonitor %s" % [
		str(args.get("welt", "1")), enter_ms, _int(enter_added), w.sight_level, w.shadow_level, "an" if fx != null else "aus",
		"an" if bool(cs.value("resmon")) else "aus"])
	var settle = float(args.get("settle", "15"))
	var a_settle = census.added
	var r_settle = census.removed
	await create_timer(settle).timeout
	_out("Einschwingen %.0f s: %s eingehängt, %s ausgehängt" % [settle, _int(census.added - a_settle), _int(census.removed - r_settle)])
	var vp = root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	var split = FrameSplit.new()
	split.start(self)
	var frames = int(args.get("frames", "400"))
	var views = int(args.get("blicke", "4"))
	var base_yaw = w.player.cam_yaw.rotation.y
	for k in views:
		w.player.cam_yaw.rotation.y = base_yaw + k * TAU / views
		await _frames(60)
		split.take()
		var a0 = census.added
		var r0 = census.removed
		var t0 = Time.get_ticks_usec()
		var upd = 0
		var draws = 0
		var objs = 0
		var prims = 0
		var worst = 0.0
		var last = t0
		for i in frames:
			await process_frame
			var now = Time.get_ticks_usec()
			worst = maxf(worst, (now - last) / 1000.0)
			last = now
			draws += int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
			objs += int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME))
			prims += int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
			if fx != null:
				upd += int(fx.last_update_usec())
		var sec = (Time.get_ticks_usec() - t0) / 1000000.0
		var wall = sec * 1000.0 / frames
		var sp = split.take()
		census.full_pass()
		_out("Blick %d: Bild %.2f ms (%.0f FPS, längstes %.1f) | Hauptthread Physik %.2f / Takt %.2f / Zeichnen %.2f / Rest %.2f ms | Zeichnen CPU %.2f / GPU %.2f ms | Aufrufe %d, Objekte %d, Dreiecke %.2f M | Manager %.3f ms (%d laufend)" % [
			k, wall, 1000.0 / wall, worst, sp["physics"], sp["process"], sp["draw"], sp["rest"],
			RenderingServer.viewport_get_measured_render_time_cpu(vp), RenderingServer.viewport_get_measured_render_time_gpu(vp),
			draws / frames, objs / frames, prims / frames / 1000000.0, upd / 1000.0 / frames, fx.live_count() if fx != null else 0])
		_out("        Knoten %s (im Baum %s), mit Skript %s, takten %s, Physik %s, eingehängt %s/s, ausgehängt %s/s" % [
			_int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), _int(census.in_tree), _int(census.scripted()),
			_int(census.processing), _int(census.physics), _int((census.added - a0) / sec), _int((census.removed - r0) / sec)])
	split.stop()
	census.full_pass()
	_script_table(census, false, "den meisten Takten (Kosten je Bild)")
	_script_table(census, true, "den meisten Knoten (Kosten beim Anlegen, Speicher)")
	census.stop()
	if fx != null:
		_out("Manager: %d Vorlagen, %d Bündel, Platz %d Vierecke, gezeichnet %d Bündel, Netze angelegt %d" % [fx.template_count(),
			fx.batch_count(), fx.pooled_count(), fx.last_draw_count(), fx.meshes_created()])
	_out("Speicher: RSS %s MB, statisch %s MB, Grafik %s MB, Objekte %s, Ressourcen %s, Knoten außerhalb des Baums %s" % [
		_int(_rss_mb()), _int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0),
		_int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0), _int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		_int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)), _int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))])
	_out("BILDRATE OK")
	_quit(0)

# Tabelle der Skript-Dateien: Knoten / takten / Physik, die TOP_SCRIPTS ersten und der Rest; bei Skripten ohne eigene Datei
# ein Knoten als Beispiel
func _script_table(census, by_count: bool, title: String) -> void:
	_out("Skript-Dateien mit %s: Knoten / takten / Physik" % title)
	var rows = census.top(100000, by_count)
	var rest = [0, 0, 0, 0]
	for i in rows.size():
		var row: Array = rows[i]
		if i < TOP_SCRIPTS:
			var where = str(census.samples.get(row[0], "")) if str(row[0]).begins_with("(") or str(row[0]).ends_with(")") else ""
			_out("  %-34s %7s %7s %7s%s" % [row[0], _int(row[1]), _int(row[2]), _int(row[3]), ("   z.B. " + where) if where != "" else ""])
		else:
			rest[0] += 1
			for j in 3:
				rest[j + 1] += int(row[j + 1])
	if rest[0] > 0:
		_out("  %-34s %7s %7s %7s" % ["(%d weitere Dateien)" % rest[0], _int(rest[1]), _int(rest[2]), _int(rest[3])])

static func _rss_mb() -> float:
	var f = FileAccess.open("/proc/self/status", FileAccess.READ)
	if f == null:
		return 0.0
	while not f.eof_reached():
		var l = f.get_line()
		if l.begins_with("VmRSS:"):
			return float(l.trim_prefix("VmRSS:").strip_edges().split(" ")[0]) / 1024.0
	return 0.0

# Ganze Zahl mit Tausender-Punkt
static func _int(v: float) -> String:
	var s = str(int(roundf(v)))
	var neg = s.begins_with("-")
	if neg:
		s = s.substr(1)
	var o = ""
	while s.length() > 3:
		o = "." + s.right(3) + o
		s = s.left(s.length() - 3)
	return ("-" if neg else "") + s + o
