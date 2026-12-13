extends RefCounted

# ====================================================
# Renderer des Clients (Bug-Fahrplan B28): "vulkan" = Forward+ über Vulkan (Vorgabe des Projekts), "opengl" = Kompatibilität
# über OpenGL 3. Godot wählt den Renderer beim Start; ein Wechsel startet das Programm neu mit
# --rendering-method / --rendering-driver (dieselben übrigen Argumente, ohne die Debug-Verbindung zum Editor).
#   switch_at_start(Einstellungen)  main.gd (Rolle Client): steht in den Einstellungen ein anderer Renderer als der laufende,
#                                   neu starten -> true (dann beendet sich dieses Programm). Nicht ohne Fenster, nicht wenn
#                                   die Kommandozeile den Renderer schon nennt bzw. ein anderer als die Projektvorgabe läuft
#                                   (Tests, eigene Wahl, Ausweichen) und nur einmal (--renderer-switched), falls der
#                                   gewünschte Renderer nicht startet.
# Die Argumente kommen aus /proc/self/cmdline: Godot nimmt seine eigenen Optionen (--path, --rendering-method, --headless ...)
# nicht in OS.get_cmdline_args auf (ohne /proc: get_cmdline_args und --path des Projekts).
#   relaunch(Renderer)              Einstellungsfenster "Jetzt neu starten"
#   remember(Renderer)              Wahl für die nächsten Starts festhalten (Performance-Fahrplan 3, L2): "opengl" schreibt
#                                   user://renderer_override.cfg (project.godot application/config/project_settings_override),
#                                   Godot startet dann gleich mit OpenGL, ohne Vulkan-Versuch und ohne Neustart; "vulkan"
#                                   löscht die Datei. main.gd bei jedem Start (Einstellung renderer), das Einstellungsfenster
#                                   beim Speichern, vulkan_guard.gd beim Ausweichen.
#   apply_vsync(an)                 V-Sync (Einstellung vsync): main.gd beim Start, das Kästchen im Einstellungsfenster sofort
# ====================================================

const MODES = {"vulkan": ["forward_plus", "vulkan"], "opengl": ["gl_compatibility", "opengl3"]}
const SWITCHED = "--renderer-switched"
# Argumente, die nicht in den neuen Start gehören (mit ihrem Wert): Renderer und die Verbindung zum Editor (Lauf aus dem Editor)
const DROP_WITH_VALUE = ["--rendering-method", "--rendering-driver", "--remote-debug", "--editor-pid", "--breakpoints"]
const OVERRIDE = "user://renderer_override.cfg" # muss zu application/config/project_settings_override in project.godot passen


# V-Sync an: höchstens so viele Bilder je Sekunde wie der Bildschirm zeigt (60-Hz-Bildschirm: 60 FPS, ein Bild knapp über
# 16,7 ms: 30 FPS); aus: so viele wie möglich. Ohne Fenster nichts.
static func apply_vsync(on: bool) -> void:
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if on else DisplayServer.VSYNC_DISABLED)

static func vsync_on() -> bool:
	return DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED

# Renderer für die nächsten Starts festhalten (siehe oben); schreibt nur bei einer Änderung
static func remember(target: String) -> void:
	if target == "opengl":
		var cfg = ConfigFile.new()
		if cfg.load(OVERRIDE) == OK and cfg.get_value("rendering", "renderer/rendering_method", "") == MODES["opengl"][0]:
			return
		cfg = ConfigFile.new()
		cfg.set_value("rendering", "renderer/rendering_method", MODES["opengl"][0])
		cfg.save(OVERRIDE)
	elif FileAccess.file_exists(OVERRIDE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(OVERRIDE))

static func remembered() -> String:
	var cfg = ConfigFile.new()
	if cfg.load(OVERRIDE) == OK and cfg.get_value("rendering", "renderer/rendering_method", "") == MODES["opengl"][0]:
		return "opengl"
	return "vulkan"

static func current() -> String:
	return "opengl" if RenderingServer.get_current_rendering_method() == "gl_compatibility" else "vulkan"

static func explicit(args: PackedStringArray) -> bool:
	for a in args:
		if a == "--rendering-method" or a == "--rendering-driver" or a.begins_with("--rendering-method=") or a.begins_with("--rendering-driver="):
			return true
	return false

# Argumente für den Neustart mit dem Renderer target (engine: OS.get_cmdline_args(), user: OS.get_cmdline_user_args())
static func restart_args(target: String, engine: PackedStringArray, user: PackedStringArray) -> PackedStringArray:
	var out = PackedStringArray()
	var skip = false
	for a in engine:
		if skip:
			skip = false
			continue
		if a in DROP_WITH_VALUE:
			skip = true
			continue
		if DROP_WITH_VALUE.any(func(d): return a.begins_with(d + "=")):
			continue
		out.append(a)
	var m: Array = MODES.get(target, MODES["vulkan"])
	out.append_array(["--rendering-method", m[0], "--rendering-driver", m[1], "--"])
	for a in user:
		if a != SWITCHED:
			out.append(a)
	out.append(SWITCHED)
	return out

static func relaunch(target: String) -> int:
	var a = process_args()
	var engine: PackedStringArray = a[0]
	# ohne /proc fehlt --path (Godot wechselt nur ins Projektverzeichnis): im Entwicklungslauf ausdrücklich mitgeben,
	# das exportierte Programm findet seine .pck selbst
	if not OS.has_feature("template") and not "--path" in engine:
		engine = PackedStringArray(["--path", ProjectSettings.globalize_path("res://")]) + engine
	return OS.create_process(OS.get_executable_path(), restart_args(target, engine, a[1]))

static func switch_at_start(wanted: String) -> bool:
	if RenderingServer.get_current_rendering_method() != str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "")):
		return false # Kommandozeile, override.cfg oder Ausweichen haben schon gewählt
	var a = process_args()
	if not should_switch(wanted, current(), DisplayServer.get_name(), a[0], a[1]):
		return false
	return relaunch(wanted) > 0

# [Argumente vor "--", danach] des laufenden Programms (ohne den Programmpfad)
static func process_args() -> Array:
	var f = FileAccess.open("/proc/self/cmdline", FileAccess.READ)
	if f == null:
		return [OS.get_cmdline_args(), OS.get_cmdline_user_args()]
	var parts = PackedStringArray()
	var cur = PackedByteArray()
	for b in f.get_buffer(1 << 16): # durch Null-Bytes getrennt
		if b == 0:
			parts.append(cur.get_string_from_utf8())
			cur = PackedByteArray()
		else:
			cur.append(b)
	if not cur.is_empty():
		parts.append(cur.get_string_from_utf8())
	if parts.size() > 0:
		parts.remove_at(0)
	var cut = parts.find("--")
	if cut < 0:
		return [parts, PackedStringArray()]
	return [parts.slice(0, cut), parts.slice(cut + 1)]

# Entscheidung ohne Nebenwirkung (Tests): gewünscht, laufend, Name des DisplayServers, Argumente
static func should_switch(wanted: String, running: String, display: String, engine: PackedStringArray, user: PackedStringArray) -> bool:
	if display == "headless" or explicit(engine) or SWITCHED in user:
		return false
	return MODES.has(wanted) and wanted != running
