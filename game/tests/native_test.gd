extends SceneTree

# ====================================================
# Test der nativen Laufzeit (Performance-Fahrplan 3, N1: Rust / gdext, addons/PWE-Manager/Runtime), ohne Server:
#   godot --headless --path <Projekt> -s res://game/tests/native_test.gd
# Die Erweiterung ist geladen (Klasse FwGfxRuntime, Version), Daten kommen an (Summe eines PackedFloat32Array), und dieselbe
# Partikel-Rechnung ergibt in Rust und GDScript dieselbe Prüfsumme - mit Zeitvergleich (Rust muss schneller sein).
# N2 (Durchstich): der Übersetzer nimmt die GFX des Bildvergleichs (native_compare.gd GFX_LIST) an und lehnt eine Partikel-GFX
# mit Grund ab; Zählung über alle Fertigkeits-GFX (Data/skill_gfx.json), wie viele schon ganz nativ gehen; der Abspieler
# (FwGfxPlayer) lädt ein Kompilat und rechnet Ecken auch ohne Fenster.
# Aufrufe über ClassDB: fehlt die Erweiterung, meldet der Test das, statt am Klassennamen zu scheitern.
# Ende: "NATIV-TEST OK" (Exit 0) oder "NATIV-TEST FEHLER" (Exit 1).
# ====================================================

const CLASS = "FwGfxRuntime"
const FwGfx = preload("res://addons/PWE-Manager/Runtime/fw_gfx.gd")
const Sources = preload("res://addons/PWE-Manager/GFX/gfx_sources.gd")
const Parser = preload("res://addons/PWE-Manager/GFX/gfx_parser.gd")
const COMPARE = preload("native_compare.gd")
const SKILL_GFX = "res://addons/PWE-Manager/Data/skill_gfx.json"
const NOT_NATIVE = "人物/击中/战士击中_斩击.gfx" # Partikel: noch nicht nativ
const BENCH_COUNT = 2000
const BENCH_STEPS = 300

var checks = 0
var failures = 0


func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var loaded = ClassDB.class_exists(CLASS)
	var version = str(ClassDB.class_call_static(CLASS, "version")) if loaded else ""
	_check("Erweiterung geladen: Klasse %s %s, Version '%s'" % [CLASS, str(loaded), version], loaded and version.begins_with("fw_gfx "))
	if loaded:
		var values = PackedFloat32Array([1.5, 2.25, -0.75, 100.0])
		var sum = float(ClassDB.class_call_static(CLASS, "sum_f32", values))
		_check("Daten Godot -> Rust: Summe %.2f (erwartet 103.00)" % sum, is_equal_approx(sum, 103.0))
		var t0 = Time.get_ticks_usec()
		var native = float(ClassDB.class_call_static(CLASS, "bench_particles", BENCH_COUNT, BENCH_STEPS))
		var t_native = Time.get_ticks_usec() - t0
		t0 = Time.get_ticks_usec()
		var script = bench_particles(BENCH_COUNT, BENCH_STEPS)
		var t_script = Time.get_ticks_usec() - t0
		_check("Partikel %d x %d Schritte: Rust %.3f ms, GDScript %.1f ms (%.0fx), Prüfsumme %.6f / %.6f" % [BENCH_COUNT, BENCH_STEPS,
			t_native / 1000.0, t_script / 1000.0, float(t_script) / maxf(1.0, t_native), native, script],
			absf(native - script) <= 1e-9 * maxf(1.0, absf(script)) and t_native < t_script)
		_check_compiler()
	Sources.release()
	Parser.release_decoder()
	FwGfx.release()
	print("NATIV-TEST %s (%d Prüfungen)" % ["OK" if failures == 0 else "FEHLER", checks])
	quit(0 if failures == 0 else 1)

# N2: Übersetzer und Abspieler
func _check_compiler() -> void:
	var bad = []
	for path in COMPARE.GFX_LIST:
		var c = FwGfx.compile_path(path)
		if not c["ok"]:
			bad.append("%s %s" % [path, str(c["problems"])])
	_check("Übersetzer: %d GFX des Bildvergleichs nativ übersetzbar %s" % [COMPARE.GFX_LIST.size(), str(bad)], bad.is_empty())
	var n = FwGfx.compile_path(NOT_NATIVE)
	var why = str(n["problems"][0]) if not n["problems"].is_empty() else ""
	_check("Übersetzer lehnt %s ab: '%s'" % [NOT_NATIVE, why], not n["ok"] and why.contains("noch nicht nativ"))

	# alle Fertigkeits-GFX: wie viele schon ganz nativ, häufigste Gründe
	var list: Array = JSON.parse_string(FileAccess.get_file_as_string(SKILL_GFX))["gfx"]
	var ok = 0
	var reasons = {}
	var t_compile = 0
	for path in list:
		var file = Sources.gfx_file(str(path))
		if file == "":
			continue
		var text = "\n".join(Parser._decoder().read_lines(file))
		var t0 = Time.get_ticks_usec()
		var c = FwGfx.compile_text(text)
		t_compile += Time.get_ticks_usec() - t0
		if c["ok"]:
			ok += 1
		else:
			for pr in c["problems"]:
				var k = str(pr).get_slice(": ", 1)
				reasons[k] = reasons.get(k, 0) + 1
	var top = reasons.keys()
	top.sort_custom(func(a, b): return reasons[a] > reasons[b])
	var lines = PackedStringArray()
	for k in top.slice(0, 5):
		lines.append("%s (%d)" % [k, reasons[k]])
	_check("Fertigkeits-GFX: %d von %d ganz nativ, Übersetzen zusammen %.1f ms; häufigste Gründe: %s" % [ok, list.size(),
		t_compile / 1000.0, ", ".join(lines)], ok > 0)

	# Abspieler ohne Fenster: Kompilat laden, Zeit setzen, Ecken
	var c = FwGfx.compile_path(COMPARE.GFX_LIST[COMPARE.BENCH_GFX])
	var p = FwGfx.spawn(c["data"])
	var corners = 0
	var length = 0.0
	var loaded = p != null
	if loaded:
		root.add_child(p)
		p.playing = false
		length = p.length_ms()
		p.time_ms = length * 0.1
		p.update_now()
		for e in p.element_count():
			corners += p.element_corners(e).size()
		p.free()
	_check("Abspieler: geladen %s, Länge %.0f ms, %d Ecken sichtbar bei 10 %%" % [loaded, length, corners],
		loaded and length > 0.0 and corners > 0)

# Dieselbe Rechnung wie FwGfxRuntime.bench_particles (rust/src/lib.rs), in derselben Reihenfolge
static func bench_particles(count: int, steps: int) -> float:
	var dt = 1.0 / 60.0
	var px = PackedFloat64Array()
	var py = PackedFloat64Array()
	var vx = PackedFloat64Array()
	var vy = PackedFloat64Array()
	px.resize(count)
	py.resize(count)
	vx.resize(count)
	vy.resize(count)
	for i in count:
		var f = float(i)
		py[i] = 1.0 + fmod(f, 7.0)
		vx[i] = fmod(f, 5.0) - 2.0
		vy[i] = fmod(f, 3.0) * 2.0
	for _s in steps:
		for i in count:
			vy[i] -= 9.81 * dt
			px[i] += vx[i] * dt
			py[i] += vy[i] * dt
			if py[i] < 0.0:
				py[i] = -py[i] * 0.5
				vy[i] = -vy[i] * 0.5
	var sum = 0.0
	for i in count:
		sum += px[i] + py[i]
	return sum

func _check(what: String, ok: bool) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("NATIV-TEST: ", "ok      " if ok else "FEHLER  ", what)
