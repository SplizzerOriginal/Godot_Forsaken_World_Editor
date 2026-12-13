extends Node

# ====================================================
# Vulkan-Falle abfangen (Performance-Fahrplan 3, L2). Laptop des Spielers (GeForce 820M ohne Vulkan, Intel HD 4400 mit dem
# unvollständigen Mesa-Treiber hasvk): Godot startet Vulkan auf der Intel und baut die Anmeldung auf, das Fenster bleibt
# aber schwarz - die Bildkette scheitert in jedem Bild ("Couldn't create Vulkan swapchain", VkResult -3), dazu ~90 % CPU.
# Godots eigene Ausweiche (rendering_device/fallback_to_opengl3) greift nicht, weil Vulkan selbst startet.
#
# main.gd (Rolle Client) nach Renderer.switch_at_start:
#   wanted(...)             Wächter nötig? Mit Fenster, Vulkan läuft, und der Renderer kommt nicht ausdrücklich von der
#                           Kommandozeile (Tests, Prüfskript) - der eigene Neustart aus dem Einstellungsfenster (SWITCHED) zählt
#                           nicht als ausdrücklich, er wird bewacht.
#   weak_device(Name, Art)  Software-Renderer (llvmpipe, lavapipe, SwiftShader; Geräteart CPU) oder Intel Gen7 (HSW / IVB /
#                           BYT = hasvk, "Vulkan support is incomplete") -> Grund; main.gd weicht dann sofort aus.
#   sonst hängt main.gd diesen Knoten ein: er zählt WATCH_MS lang über einen eigenen Logger (OS.add_logger) die gescheiterten
#   Bildketten; ab FAIL_LIMIT -> ausweichen. Danach meldet er den Logger ab und entfernt sich.
# Ausweichen (fall_back): Einstellung renderer = "opengl" speichern, Renderer.remember("opengl") (die nächsten Starts gehen
# gleich mit OpenGL los), Grund mit Zeit in user://renderer_fallback.txt, Neustart mit OpenGL (Renderer.relaunch, Kennung
# --renderer-switched gegen Schleifen) -> true, dann beendet sich dieses Programm.
# Probe ohne kaputte Grafik: Argument --test_swapchain_fail (nach "--") meldet ab dem ersten Bild gescheiterte Bildketten.
# ====================================================

const Settings = preload("../common/settings.gd")
const Renderer = preload("renderer.gd")

const WATCH_MS = 30000 # nur in der Startphase: später (Fenster verschoben, Bildschirm gewechselt) kein Neustart mitten im Spiel
const FAIL_LIMIT = 20 # Laptop: ~60 gescheiterte Bildketten je Sekunde, sobald gezeichnet wird
const NOTE = "user://renderer_fallback.txt"
const SOFTWARE = ["llvmpipe", "lavapipe", "softpipe", "swiftshader"]
const GEN7 = ["(HSW", "(IVB", "(BYT", "Haswell", "Ivybridge", "Ivy Bridge", "Bay Trail"]

var dry_run = false # Tests: nur merken, nicht ausweichen
var reason = "" # Grund des Ausweichens (auch im Testlauf)
var _logger: SwapchainLogger
var _t0 = 0
var _simulate = false


# Zählt gescheiterte Bildketten. Godot ruft die Logger aus beliebigen Threads auf -> Mutex; hier nichts ausgeben (print /
# push_error landeten wieder hier).
class SwapchainLogger extends Logger:
	var _mutex = Mutex.new()
	var _failures = 0

	func _log_error(function: String, _file: String, _line: int, code: String, rationale: String, _editor_notify: bool,
			_error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if VulkanGuardChecks.is_swapchain_error(function, code, rationale):
			_mutex.lock()
			_failures += 1
			_mutex.unlock()

	func _log_message(_message: String, _error: bool) -> void:
		pass

	func failures() -> int:
		_mutex.lock()
		var n = _failures
		_mutex.unlock()
		return n


# Reine Prüfungen (ohne Zustand, auch für die Tests und den Logger)
class VulkanGuardChecks:
	static func is_swapchain_error(function: String, code: String, rationale: String) -> bool:
		return function == "swap_chain_resize" or (code + " " + rationale).to_lower().contains("vulkan swapchain")


static func is_swapchain_error(function: String, code: String, rationale: String) -> bool:
	return VulkanGuardChecks.is_swapchain_error(function, code, rationale)

static func wanted(display: String, running: String, engine: PackedStringArray, user: PackedStringArray) -> bool:
	if display == "headless" or running != "vulkan":
		return false
	return not Renderer.explicit(engine) or Renderer.SWITCHED in user

# Grund, warum Vulkan auf diesem Gerät nicht taugt, sonst "" (Name: RenderingServer.get_video_adapter_name(), Art:
# RenderingServer.get_video_adapter_type(), RenderingDevice.DeviceType)
static func weak_device(adapter: String, device_type: int) -> String:
	var low = adapter.to_lower()
	if device_type == RenderingDevice.DEVICE_TYPE_CPU or SOFTWARE.any(func(n): return low.contains(n)):
		return "Software-Renderer statt Grafikkarte (%s)" % adapter
	if low.contains("intel") and GEN7.any(func(n): return adapter.contains(n)):
		return "Intel-Grafik der 7. Generation, Vulkan dort nur unvollständig (%s)" % adapter
	return ""

# Auf OpenGL ausweichen (siehe oben); true = Neustart läuft, der Aufrufer beendet das Programm
static func fall_back(why: String) -> bool:
	print("Vulkan-Wächter: %s -> Neustart mit OpenGL" % why)
	var s = Settings.new("client")
	s.set_value("renderer", "opengl")
	s.save()
	Renderer.remember("opengl")
	var f = FileAccess.open(NOTE, FileAccess.WRITE)
	if f != null:
		f.store_line("%s  %s" % [Time.get_datetime_string_from_system(false, true), why])
	return Renderer.relaunch("opengl") > 0


func _ready() -> void:
	_t0 = Time.get_ticks_msec()
	_simulate = "--test_swapchain_fail" in OS.get_cmdline_user_args()
	_logger = SwapchainLogger.new()
	OS.add_logger(_logger)

func _exit_tree() -> void:
	stop()

func stop() -> void:
	if _logger != null:
		OS.remove_logger(_logger)
		_logger = null
	set_process(false)

func failures() -> int:
	return _logger.failures() if _logger != null else 0

# Tests: gescheiterte Bildkette nachstellen (wie Godots Meldung aus swap_chain_resize)
func inject_failure() -> void:
	if _logger != null:
		_logger._log_error("swap_chain_resize", "drivers/vulkan/rendering_device_driver_vulkan.cpp", 3841,
			"Couldn't create Vulkan swapchain (VkResult error -3).", "", false, Logger.ERROR_TYPE_ERROR, [])

func _process(_delta: float) -> void:
	if _simulate:
		inject_failure()
	var n = failures()
	if n >= FAIL_LIMIT:
		reason = "Vulkan liefert kein Bild (%d gescheiterte Bildketten in %.1f s)" % [n, (Time.get_ticks_msec() - _t0) / 1000.0]
		stop()
		if not dry_run and fall_back(reason):
			get_tree().quit()
		elif not dry_run:
			queue_free()
	elif Time.get_ticks_msec() - _t0 > WATCH_MS:
		stop()
		if not dry_run:
			queue_free()
