@tool
extends EditorDock

# ====================================================
# Leiste "EXPORT" unten im Editor (Performance-Fahrplan P2f): links der Client, rechts der Server, je ein Knopf für
# Linux, Windows, macOS, iOS und Android. Bisher arbeitet nur "Client Export for Linux" (client_export.gd); der
# Server für Linux folgt (P2g), die übrigen Plattformen sind noch ohne Funktion.
# Darunter: Prozesse (gleichzeitig, 0 = automatisch nach Kernen), Puffer (Speicher, der anderen Programmen bleibt; automatisch
# oder eingestellt; beides gemerkt in den Projekt-Metadaten "export"), "alles neu" (auch schon aktuelle Maps umwandeln),
# "nur Maps" (z.B. s9,s31; leer = alle), Abbrechen, Fortschritt und Protokoll; daneben die erkannten Kerne und der Speicher
# (Performance-Fahrplan P4-C, client_export.gd).
# Spieldaten-Ordner: wie in der Leiste ECM-GFX-MAP. Ergebnis und Protokolle: res://Export/ (vom Editor nicht erfasst).
# ====================================================

const ClientExport = preload("client_export.gd")
const META_SECTION = "export"
const ECM_META = "ecm_gfx_panel" # Spieldaten-Ordner der Leiste ECM-GFX-MAP
const DEFAULT_ROOT = "res://Stock-PWE-Client"
const PLATFORMS = ["Linux", "Windows", "MacOS", "iOS", "Android"]

var _client_buttons = {}
var _server_buttons = {}
var _procs: SpinBox
var _reserve: SpinBox
var _reserve_auto: CheckBox
var _machine: Label
var _force: CheckBox
var _maps: LineEdit
var _cancel_btn: Button
var _open_btn: Button
var _progress: ProgressBar
var _status: Label
var _log: TextEdit
var _export: Node


func _init() -> void:
	title = "EXPORT"
	layout_key = "PWE-Export"
	icon_name = &"Load"
	default_slot = DOCK_SLOT_BOTTOM
	custom_minimum_size = Vector2(0, 200)

	var box = VBoxContainer.new()
	add_child(box)
	var columns = HBoxContainer.new()
	columns.add_theme_constant_override("separation", 24)
	box.add_child(columns)
	_client_buttons = _column(columns, "Client", "Client Export for %s")
	_server_buttons = _column(columns, "Server", "Server Export for %s")
	for p in PLATFORMS:
		var cb: Button = _client_buttons[p]
		var sb: Button = _server_buttons[p]
		cb.disabled = p != "Linux"
		cb.tooltip_text = "Noch ohne Funktion" if p != "Linux" else \
			"Alle Maps und Daten umwandeln (je Schritt ein eigener Prozess, mehrere gleichzeitig), aufräumen, dann als Linux-Programm nach res://Export/Client-Linux exportieren"
		sb.disabled = true
		sb.tooltip_text = "Funktion folgt (Performance-Fahrplan P2g)" if p == "Linux" else "Noch ohne Funktion"
	(_client_buttons["Linux"] as Button).pressed.connect(_start_client_linux)

	var opts = HBoxContainer.new()
	box.add_child(opts)
	var procs_label = Label.new()
	procs_label.text = "Prozesse:"
	opts.add_child(procs_label)
	_procs = SpinBox.new()
	_procs.min_value = 0
	_procs.max_value = max(1, OS.get_processor_count())
	_procs.step = 1
	_procs.tooltip_text = "Wie viele Umwandlungs-Prozesse gleichzeitig laufen; 0 = automatisch (Kerne - 1). Weniger, wenn der Speicher nicht reicht."
	opts.add_child(_procs)
	var reserve_label = Label.new()
	reserve_label.text = "Puffer (GB):"
	opts.add_child(reserve_label)
	_reserve = SpinBox.new()
	_reserve.min_value = 0.5
	_reserve.max_value = 64
	_reserve.step = 0.5
	_reserve.tooltip_text = "Speicher, der anderen Programmen und dem System bleibt; ein Prozess startet nur, wenn danach noch so viel frei ist"
	opts.add_child(_reserve)
	_reserve_auto = CheckBox.new()
	_reserve_auto.text = "auto"
	_reserve_auto.tooltip_text = "Puffer automatisch: 12 % des Arbeitsspeichers, mindestens 3 GB, höchstens 8 GB"
	opts.add_child(_reserve_auto)
	_force = CheckBox.new()
	_force.text = "Alles neu"
	_force.tooltip_text = "Auch Maps umwandeln, die schon mit dem jetzigen Code umgewandelt sind"
	opts.add_child(_force)
	var maps_label = Label.new()
	maps_label.text = "Nur Maps:"
	opts.add_child(maps_label)
	_maps = LineEdit.new()
	_maps.placeholder_text = "alle (oder z.B. s9,s31)"
	_maps.custom_minimum_size.x = 160
	_maps.tooltip_text = "Nur diese Maps umwandeln, durch Komma getrennt; leer = alle Maps der Spieldaten"
	opts.add_child(_maps)
	_cancel_btn = Button.new()
	_cancel_btn.text = "Abbrechen"
	_cancel_btn.disabled = true
	_cancel_btn.tooltip_text = "Laufenden Schritt beenden; fertige Maps bleiben, der nächste Lauf macht weiter"
	_cancel_btn.pressed.connect(_on_cancel)
	opts.add_child(_cancel_btn)
	_open_btn = Button.new()
	_open_btn.text = "Ordner öffnen"
	_open_btn.tooltip_text = "res://Export im Dateimanager öffnen"
	_open_btn.pressed.connect(_on_open)
	opts.add_child(_open_btn)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.x = 140
	_progress.max_value = 1.0
	_progress.step = 0.001
	opts.add_child(_progress)
	_status = Label.new()
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status.clip_text = true
	_status.mouse_filter = Control.MOUSE_FILTER_PASS
	opts.add_child(_status)

	_machine = Label.new()
	_machine.add_theme_color_override("font_color", Color(0.7, 0.7, 0.7))
	box.add_child(_machine)

	_log = TextEdit.new()
	_log.editable = false
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.custom_minimum_size.y = 80
	box.add_child(_log)

	_export = ClientExport.new()
	add_child(_export)
	_export.line.connect(_on_line)
	_export.progress.connect(_on_progress)
	_export.finished.connect(_on_finished)

func _ready() -> void:
	var settings = EditorInterface.get_editor_settings()
	_procs.value = int(settings.get_project_metadata(META_SECTION, "prozesse", 0))
	var reserve = float(settings.get_project_metadata(META_SECTION, "puffer_gb", -1.0))
	_reserve_auto.button_pressed = reserve < 0.0
	_reserve.value = reserve if reserve >= 0.0 else ClientExport.auto_reserve() / ClientExport.GB
	_reserve.editable = reserve >= 0.0
	_maps.text = str(settings.get_project_metadata(META_SECTION, "maps", ""))
	_procs.value_changed.connect(func(v):
		settings.set_project_metadata(META_SECTION, "prozesse", int(v))
		_show_machine())
	_reserve.value_changed.connect(func(v):
		if not _reserve_auto.button_pressed:
			settings.set_project_metadata(META_SECTION, "puffer_gb", v)
		_show_machine())
	_reserve_auto.toggled.connect(func(on):
		_reserve.editable = not on
		if on:
			_reserve.set_value_no_signal(ClientExport.auto_reserve() / ClientExport.GB)
		settings.set_project_metadata(META_SECTION, "puffer_gb", -1.0 if on else _reserve.value)
		_show_machine())
	_maps.text_changed.connect(func(t): settings.set_project_metadata(META_SECTION, "maps", t))
	_show_machine()

# Erkannter Rechner und was daraus wird (P4-C)
func _show_machine() -> void:
	var cpu = ClientExport.cpu_info()
	var procs = int(_procs.value) if _procs.value > 0 else ClientExport.auto_processes(cpu)
	var reserve = -1.0 if _reserve_auto.button_pressed else _reserve.value
	_machine.text = "Rechner: %d Kerne / %d Threads, Speicher %.1f GB (frei %.1f GB) -> bis zu %d Prozesse gleichzeitig%s, Puffer %.1f GB%s" % [
		cpu["cores"], cpu["threads"], ClientExport.total_memory() / ClientExport.GB, ClientExport.available_memory() / ClientExport.GB,
		procs, " (automatisch)" if _procs.value <= 0 else "", ClientExport.reserve_setting(reserve) / ClientExport.GB,
		" (automatisch)" if reserve < 0.0 else ""]

# Plugin aus / Editor zu: laufenden Prozess beenden
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _export != null and _export.running:
		_export.cancel()

func _column(parent: Control, heading: String, fmt: String) -> Dictionary:
	var col = VBoxContainer.new()
	parent.add_child(col)
	var head = Label.new()
	head.text = heading
	col.add_child(head)
	var out = {}
	for p in PLATFORMS:
		var b = Button.new()
		b.text = fmt % p
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		col.add_child(b)
		out[p] = b
	return out

func _start_client_linux() -> void:
	var root = str(EditorInterface.get_editor_settings().get_project_metadata(ECM_META, "root", DEFAULT_ROOT))
	_log.text = ""
	var err = _export.start({
		"root": root,
		"maps": Array(_maps.text.replace(" ", "").split(",", false)),
		"force": _force.button_pressed,
		"processes": int(_procs.value),
		"reserve_gb": -1.0 if _reserve_auto.button_pressed else _reserve.value,
	})
	if err != "":
		_set_status("Nicht gestartet: " + err)
		return
	_set_running(true)

func _on_cancel() -> void:
	_export.cancel()

func _on_open() -> void:
	ClientExport._write_gdignore()
	OS.shell_open(ProjectSettings.globalize_path(ClientExport.OUT_DIR))

func _on_line(text: String) -> void:
	_log.text += text + "\n"
	_log.scroll_vertical = _log.get_line_count()
	print("Export: ", text)

func _on_progress(fraction: float, text: String) -> void:
	_progress.value = fraction
	_set_status(text)

func _on_finished(ok: bool, summary: String) -> void:
	_set_running(false)
	_set_status(("Fertig: " if ok else "Nicht fertig: ") + summary)

func _set_running(on: bool) -> void:
	(_client_buttons["Linux"] as Button).disabled = on
	_cancel_btn.disabled = not on
	_force.disabled = on
	_maps.editable = not on
	_procs.editable = not on
	_reserve.editable = not on and not _reserve_auto.button_pressed
	_reserve_auto.disabled = on
	if not on:
		_show_machine()

func _set_status(text: String) -> void:
	_status.text = text
	_status.tooltip_text = text
