extends CanvasLayer

# ====================================================
# Ressourcenmonitor des Clients (Einstellung resmon, Fenster Einstellungen unter "Grafik:"): oben links eine Zeile
#   VRAM  Grafikspeicher, den Godot belegt (Texturen, Puffer: RenderingServer video_mem_used)
#   RAM   Arbeitsspeicher des Prozesses (Linux: VmRSS aus /proc/self/status, sonst Godots statischer Speicher)
#   CPU   Rechenzeit des Prozesses über alle Kerne (Linux: /proc/self/stat, 100 Takte je s), sonst -
#   GPU   Auslastung der Grafikkarte (AMD unter Linux: gpu_busy_percent der DRM-Karte), sonst GPU-Zeit je Bild / Bildzeit
#   FPS   Bilder je Sekunde
# main.gd legt ihn für den Client an; das Einstellungsfenster schaltet ihn mit show_monitor (Vorschau, Übernehmen,
# Verwerfen). Die Dateien unter /proc und /sys melden die Größe 0 - darum zeilenweise lesen (get_as_text liefert "").
# ====================================================

const Settings = preload("res://game/common/settings.gd")
const UPDATE_SEC = 0.5
const CLK_TCK = 100.0 # Takte je Sekunde in /proc/self/stat (Linux-Standard)

static var instance = null

var _panel: PanelContainer
var _label: Label
var _t = 0.0
var _cpu_ticks = -1.0
var _cpu_at = 0
var _gpu_file = "" # /sys/class/drm/cardN/device/gpu_busy_percent oder ""
var _measuring = false


# An / aus (Einstellung resmon); ohne Monitor (Server, Tests ohne Client) nichts
static func show_monitor(on: bool) -> void:
	if instance != null and is_instance_valid(instance):
		instance._set_on(on)

static func shown() -> bool:
	return instance != null and is_instance_valid(instance) and instance.visible

# Letzte Zeile (Test)
static func text() -> String:
	return instance._label.text if instance != null and is_instance_valid(instance) else ""

func _init() -> void:
	layer = 120 # über HUD und Fenstern
	_panel = PanelContainer.new()
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.position = Vector2(8, 6)
	var sb = StyleBoxFlat.new()
	sb.bg_color = Color(0, 0, 0, 0.45)
	sb.set_corner_radius_all(4)
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	_panel.add_theme_stylebox_override("panel", sb)
	_label = Label.new()
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", 14)
	_label.add_theme_color_override("font_color", Color(0.92, 0.95, 1.0))
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 3)
	_panel.add_child(_label)
	add_child(_panel)

func _ready() -> void:
	instance = self
	for c in ["card0", "card1", "card2", "card3"]:
		var p = "/sys/class/drm/%s/device/gpu_busy_percent" % c
		if _read(p) != "":
			_gpu_file = p
			break
	_set_on(bool(Settings.new("client").value("resmon")))

func _exit_tree() -> void:
	if instance == self:
		instance = null

func _set_on(on: bool) -> void:
	visible = on
	set_process(on)
	if on:
		_cpu_ticks = -1.0
		_cpu() # Vergleichswert, die erste Zeile zeigt dann schon die CPU
		_label.text = "…"
		_t = UPDATE_SEC * 0.5
		if _gpu_file == "" and not _measuring:
			# GPU-Zeit je Bild messen (nur ohne gpu_busy_percent)
			RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
			_measuring = true

func _process(delta: float) -> void:
	_t += delta
	if _t < UPDATE_SEC:
		return
	_t = 0.0
	var vram = RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)
	_label.text = "VRAM %s  ·  RAM %s  ·  CPU %s  ·  GPU %s  ·  %d FPS" % [_bytes(vram), _bytes(_rss()), _cpu(), _gpu(),
		int(Engine.get_frames_per_second())]

# Arbeitsspeicher des Prozesses in Bytes
func _rss() -> int:
	for line in _read("/proc/self/status").split("\n"):
		if line.begins_with("VmRSS:"):
			return int(line.substr(6).strip_edges().split(" ")[0]) * 1024
	return OS.get_static_memory_usage()

# Rechenzeit des Prozesses seit dem letzten Aufruf, in % aller Kerne
func _cpu() -> String:
	var stat = _read("/proc/self/stat")
	var close = stat.rfind(")")
	if close < 0:
		return "-"
	var f = stat.substr(close + 2).split(" ")
	if f.size() < 13:
		return "-"
	var ticks = float(f[11]) + float(f[12]) # utime + stime (Felder 14 / 15)
	var now = Time.get_ticks_usec()
	var out = "-"
	if _cpu_ticks >= 0.0 and now > _cpu_at:
		var sec = (now - _cpu_at) / 1000000.0
		out = "%d %%" % roundi((ticks - _cpu_ticks) / CLK_TCK / sec / maxf(1.0, OS.get_processor_count()) * 100.0)
	_cpu_ticks = ticks
	_cpu_at = now
	return out

# Auslastung der Grafikkarte in %
func _gpu() -> String:
	if _gpu_file != "":
		var v = _read(_gpu_file).strip_edges()
		return (v + " %") if v.is_valid_int() else "-"
	var gpu_ms = RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
	var fps = Engine.get_frames_per_second()
	if gpu_ms <= 0.0 or fps <= 0.0:
		return "-"
	return "%d %%" % clampi(roundi(gpu_ms * fps / 10.0), 0, 100) # GPU-Zeit je Bild / Bildzeit

static func _bytes(b: int) -> String:
	if b >= 1024 * 1024 * 1024:
		return ("%.1f GB" % (b / 1073741824.0)).replace(".", ",")
	return "%d MB" % int(b / 1048576.0)

# /proc und /sys melden die Größe 0: zeilenweise lesen
static func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var out = ""
	while out.length() < 8192:
		var line = f.get_line()
		if f.eof_reached() and line == "":
			break
		out += line + "\n"
	return out
