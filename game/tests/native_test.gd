extends SceneTree

# ====================================================
# Test der nativen Laufzeit (Performance-Fahrplan 3, N1: Rust / gdext, addons/PWE-Manager/Runtime), ohne Server:
#   godot --headless --path <Projekt> -s res://game/tests/native_test.gd
# Die Erweiterung ist geladen (Klasse FwGfxRuntime, Version), Daten kommen an (Summe eines PackedFloat32Array), und dieselbe
# Partikel-Rechnung ergibt in Rust und GDScript dieselbe Prüfsumme - mit Zeitvergleich (Rust muss schneller sein).
# N2 (Durchstich): der Übersetzer nimmt die GFX des Bildvergleichs (native_compare.gd GFX_LIST) an und lehnt eine Partikel-GFX
# mit Grund ab; Zählung über alle Fertigkeits-GFX (Data/skill_gfx.json), wie viele schon ganz nativ gehen; der Abspieler
# (FwGfxPlayer) lädt ein Kompilat und rechnet Ecken auch ohne Fenster.
# E1 (verlustfreies Modell): für alle Fertigkeits-GFX ergibt das Modell (gfx_parser.gd read_model) Zeile für Zeile den Text
# der Datei, und der GDScript-Leser, nach dem die Knoten-GFX gebaut werden (_parse_full_gfx_file_chunked), sieht dieselben
# Elemente, Keypoints, CtrlMethods, Affektoren und Werte.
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
const FIRST_SUFFIX = ["Vec", "TexSpeed", "NoScale", "OrgPt", "GridVector"] # gfx_parser.gd: schon das erste Vorkommen mit _1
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
		_check_model()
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

# E1: Modell verlustfrei und gleich mit dem GDScript-Leser
func _check_model() -> void:
	var list: Array = JSON.parse_string(FileAccess.get_file_as_string(SKILL_GFX))["gfx"]
	var gp = Parser.new()
	var files = 0
	var lines = 0
	var lossy = []
	var differ = []
	var refs = {}
	var t0 = Time.get_ticks_msec()
	for path in list:
		var file = Sources.gfx_file(str(path))
		if file == "":
			continue
		files += 1
		var m = Parser.read_model(file)
		var orig = PackedStringArray()
		for l in Parser._decoder().read_lines(file):
			var t = l.strip_edges()
			if t != "":
				orig.append(t)
		var back = model_lines(m)
		for i in back.size():
			back[i] = back[i].strip_edges()
		lines += orig.size()
		if back != orig and lossy.size() < 3:
			lossy.append(str(path))
		var why = _compare_parser(m, gp._parse_full_gfx_file_chunked(file))
		if why != "" and differ.size() < 3:
			differ.append("%s: %s" % [path, why])
		for kind in m.get("refs", {}):
			refs[kind] = refs.get(kind, 0) + m["refs"][kind].size()
	_check("Modell verlustfrei: %d Fertigkeits-GFX, %d Zeilen zurück wie in der Datei %s" % [files, lines, str(lossy)],
		files > 0 and lossy.is_empty())
	_check("GDScript-Leser sieht dasselbe wie das Modell (%d GFX, %.1f s) %s; Verweise %s" % [files,
		(Time.get_ticks_msec() - t0) / 1000.0, str(differ), str(refs)], files > 0 and differ.is_empty())

# Zeilen eines Modells in der Reihenfolge der Datei
static func model_lines(m: Dictionary) -> PackedStringArray:
	var out = PackedStringArray()
	_lines_into(out, m.get("header", []))
	for e in m.get("elements", []):
		_lines_into(out, e["lines"])
	return out

static func _lines_into(out: PackedStringArray, entries: Array) -> void:
	for x in entries:
		if x.has("block"):
			for item in x["items"]:
				match str(x["block"]):
					"keypoints":
						_lines_into(out, item["lines"])
						for c in item["ctrls"]:
							_lines_into(out, c["lines"])
					"affectors", "ctrls":
						_lines_into(out, item["lines"])
					"ps":
						_lines_into(out, item["lines"])
						for t in item["targets"]:
							_lines_into(out, t["lines"])
					"grid":
						out.append(str(item))
		else:
			out.append(str(x["v"]) if x["k"] == "" else "%s: %s" % [x["k"], x["v"]])

# Schlüssel so benannt wie gfx_parser.gd _parse_single_line (doppelte mit _2, _3 ...)
static func _expect(entries: Array, skip: Array = []) -> Dictionary:
	var d = {}
	var seen = {}
	for x in entries:
		if x.has("block") or x["k"] in skip:
			continue
		var key = str(x["k"]) if x["k"] != "" else "GridVector"
		seen[key] = seen.get(key, 0) + 1
		if seen[key] > 1:
			d[key + "_" + str(seen[key])] = x["v"]
		else:
			d[key + "_1" if key in FIRST_SUFFIX else key] = x["v"]
	return d

static func _plain(d: Dictionary) -> Dictionary:
	var out = {}
	for k in d:
		if not str(k).begins_with("_"):
			out[k] = d[k]
	return out

# "" = gleich, sonst die erste Abweichung
static func _compare_parser(m: Dictionary, parsed: Dictionary) -> String:
	if _plain(parsed["header"]) != _expect(m["header"]):
		return "Kopf"
	var els: Array = m["elements"]
	if els.size() != parsed["elements"].size():
		return "Elemente %d / %d" % [els.size(), parsed["elements"].size()]
	for i in els.size():
		var e: Dictionary = els[i]
		var p: Dictionary = parsed["elements"][i]
		if str(p["_system_id"]) != str(e["id"]):
			return "Element %d: ID" % i
		if _plain(p) != _expect(e["lines"], ["GridAnimationLines"]):
			return "Element %d: Hauptwerte" % i
		var kps = []
		var affs = []
		var loose = []
		for x in e["lines"]:
			if x.has("block"):
				match str(x["block"]):
					"keypoints": kps.append_array(x["items"])
					"affectors": affs.append_array(x["items"])
					"ctrls": loose.append_array(x["items"])
		if kps.size() != p["_keypoints"].size():
			return "Element %d: Keypoints %d / %d" % [i, kps.size(), p["_keypoints"].size()]
		var all_ctrls = []
		for k in kps.size():
			var pk: Dictionary = p["_keypoints"][k]
			if _plain(pk) != _expect(kps[k]["lines"]):
				return "Element %d Keypoint %d: Werte" % [i, k]
			if kps[k]["ctrls"].size() != pk["_ctrl_methods"].size():
				return "Element %d Keypoint %d: CtrlMethods" % [i, k]
			for c in kps[k]["ctrls"].size():
				if pk["_ctrl_methods"][c] != _expect(kps[k]["ctrls"][c]["lines"]):
					return "Element %d Keypoint %d CtrlMethod %d" % [i, k, c]
			all_ctrls.append_array(kps[k]["ctrls"])
		all_ctrls.append_array(loose)
		if all_ctrls.size() != p["_ctrl_methods"].size():
			return "Element %d: alle CtrlMethods %d / %d" % [i, all_ctrls.size(), p["_ctrl_methods"].size()]
		if affs.size() != p["_affectors"].size():
			return "Element %d: Affektoren %d / %d" % [i, affs.size(), p["_affectors"].size()]
		for a in affs.size():
			if p["_affectors"][a] != _expect(affs[a]["lines"]):
				return "Element %d Affektor %d" % [i, a]
	return ""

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
