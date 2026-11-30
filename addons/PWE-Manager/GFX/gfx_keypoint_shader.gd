@tool
extends RefCounted

# ====================================================
# GLSL-Generator für den KeyPoint-Zustand eines Elements
# (A3DGFXKeyPointSet::TickAnimation / GetCurKeyPoint, A3DGFXKeyPoint.cpp)
# ====================================================
#  - KeyPoint mit InterpolateMode != 0: Mischung KeyPoint i -> i + 1
#    (Position, Farbe, Scale, Rad_2D; Richtung nur bei Modus 1), CtrlMethods ruhen.
#  - InterpolateMode 0: der Zustand läuft vom vorherigen KeyPoint weiter,
#    die CtrlMethods dieses KeyPoints wirken analytisch über die KeyPoint-Zeit darauf.
#  - Lineare Bewegungen verschieben die Drehzentren mit (ProcData.m_vAxisOff).
#  - GetCurKeyPoint addiert das Scale-Rauschen (CtrlType 109) zum Scale.
# Erzeugt: void kp_state(float span_ms, out vec3 k_pos, out vec4 k_dir, out vec4 k_color, out float k_scale, out float k_rad)
# Erwartet die KeyPoint-Uniforms KP_<k>_<Param> (fehlende werden durch Standardwerte ersetzt).
# Genutzt von create_id_140 (und künftigen KeyPoint-gesteuerten Elementen).
# ====================================================

const CurvePath = preload("gfx_curve_path.gd")
const CTRL_TYPES = ["100", "101", "102", "103", "104", "105", "106", "107", "108", "109", "110", "111"]
const INFINITE_SPAN_SEC = "4294967.295" # TimeSpan -1 = 0xFFFFFFFF ms

# ====================================================
# UNIVERSAL-SHADER (Performance-Fahrplan P1-e)
# ====================================================
# Jeder verschiedene Shader-Text kostet unter Vulkan ~5 MB Treiber-Speicher und ~11 ms (gemessen 30.11.: 400 GFX-Shader
# +2,0 - 2,7 GB, ein gemeinsamer +20 MB). Im Universal-Modus hängt der Text nur noch vom Element-Typ und der Render-Variante
# ab (Blend, Tiefentest, Warp, TileMode): Keypoints und CtrlMethods stehen in einer Datentextur je Element (GFX_Data,
# RGBA32F, gelesen mit texelFetch), die Haupt-Parameter des Typs sind Uniforms ohne Standardwert im Text - Werte, die die
# Datei nicht hat, setzt das Material (die Ersatzwerte, die u() sonst in den Text schrieb).
# Aufbau der Datentextur (DATA_W Texel je Zeile, Index i -> (i % DATA_W, i / DATA_W)):
#   0                     (Keypoints, erster CtrlMethod-Texel, erster Zusatz-Texel, Version)
#   1 + k * KP_TEXELS     Keypoint k: (Position, TimeSpan), Direction, Color, (Scale, Rad_2D, InterpolateMode, 0),
#                         (erste CtrlMethod, Anzahl CtrlMethods, 0, 0) - mindestens ein Keypoint (Standardwerte)
#   ctrl + c * CTRL_TEXELS CtrlMethod c: (Typ, StartTime, EndTime, Vel), (Acc, AlphaOnly / CalcDir, Count, Pfad-Texel),
#                         A, B, 6 Stufenwerte (108 Farben, 111 Scale in .x); Typ 0 = wirkt nicht
#                         A: 100 Dir, 102 - 104 Pos, 105 ColorDelta (RGBA), 106 ScaleChage, 107 BaseColor,
#                            108 / 111 TimeSpan 1 - 4, 110 (Pfadpunkte, 0, 0, 0)
#                         B: 102 / 103 Axis, 107 / 109 (Amplitude, WaveLen, Persistence, OctaveNum),
#                            108 / 111 (TimeSpan 5, Stufen, 0, 0)
#   Pfade                 je Punkt (Position, Ratio), Quaternion
#   Zusatz                Werte des Element-Typs (z.B. die Kurvenpunkte des Blitzes 150), ab gd(0).z
static var universal = true # false: alter Weg (ausgerollter Code je Element) - nur für den Bildvergleich alt / neu
const UNIVERSAL_KEY = "__universal" # in declared: Name -> Ersatzwert (u())
const DATA_W = 64
const DATA_VERSION = 1
const KP_TEXELS = 5
const CTRL_TEXELS = 10
# Werte je Keypoint / CtrlMethod / PS-Konstante - im Universal-Modus keine Haupt-Uniforms
const KP_LEVEL_KEYS = ["TimeSpan", "Scale", "Rad_2D", "Position", "Direction", "Color", "InterpolateMode", "CtrlMethodCount",
	"KEYPOINTCOUNT", "PSConstIndex", "PSConstValue", "PSLoopCount", "PSTargetCount", "PSInterval"]


# Uniform-Gruppen der CtrlMethods (CtrlMethod_<i>_<Param>) + Pfad-Arrays für CtrlType 110
static func declare_ctrl_uniforms(ctrl_methods: Array, declared: Dictionary, uniform_assignments: Dictionary) -> String:
	var c = ""
	for i in range(ctrl_methods.size()):
		var child = ctrl_methods[i]
		var params_dict = get_node_params(child)
		if params_dict.is_empty():
			continue
		var prefix = "CtrlMethod_" + str(i) + "_"
		c += "group_uniforms _" + str(i) + "_Ctrl_Methode_" + str(child.get("CtrlType")) + ";\n"
		for param in params_dict.keys():
			var glsl_type = godot_type_to_glsl(params_dict.get(param))
			if glsl_type != "":
				c += declare(declared, glsl_type, prefix + param)
				uniform_assignments[prefix + param] = child.get(param)

		if str(child.get("CtrlType")) == "110":
			var verts = []
			var pos_data = child.get("Pos_Array")
			if typeof(pos_data) == TYPE_ARRAY or typeof(pos_data) == TYPE_PACKED_VECTOR3_ARRAY:
				for p in pos_data:
					verts.append(p if typeof(p) == TYPE_VECTOR3 else Vector3.ZERO)
			var path = CurvePath.gen_path(verts)
			if not path.is_empty():
				var n = path["points"].size()
				var quats = PackedVector4Array()
				for q in path["quats"]:
					quats.append(Vector4(q.x, q.y, q.z, q.w))
				uniform_assignments[prefix + "Path_Points"] = path["points"]
				uniform_assignments[prefix + "Path_Ratios"] = path["ratios"]
				uniform_assignments[prefix + "Path_Quats"] = quats
				declared[prefix + "Path_Points"] = n
				c += "uniform vec3 " + prefix + "Path_Points[" + str(n) + "];\n"
				c += "uniform float " + prefix + "Path_Ratios[" + str(n) + "];\n"
				c += "uniform vec4 " + prefix + "Path_Quats[" + str(n) + "];\n"
		c += "group_uniforms;\n\n"
	return c


# quat_*, srnd-freie Hilfsfunktionen + Rauschen (nur wenn CtrlType 107 / 109 vorkommt)
static func gen_helper_functions(ctrl_methods: Array, all: bool = false) -> String:
	var c = "// --- QUATERNIONEN (A3DQUATERNION a * b == quat_mul(a, b)) ---\n"
	c += "vec4 quat_mul(vec4 a, vec4 b) {\n"
	c += "\treturn vec4(a.w * b.xyz + b.w * a.xyz + cross(a.xyz, b.xyz), a.w * b.w - dot(a.xyz, b.xyz));\n"
	c += "}\n"
	c += "vec4 quat_axis(vec3 axis, float angle) {\n"
	c += "\tfloat len = length(axis);\n"
	c += "\tif (len < 0.000001) return vec4(0.0, 0.0, 0.0, 1.0);\n"
	c += "\treturn vec4(axis / len * sin(angle * 0.5), cos(angle * 0.5));\n"
	c += "}\n"
	c += "vec3 quat_rot(vec4 q, vec3 v) {\n"
	c += "\treturn v + 2.0 * cross(q.xyz, cross(q.xyz, v) + q.w * v);\n"
	c += "}\n"
	c += "// SLERPQuad\n"
	c += "vec4 quat_slerp(vec4 a, vec4 b, float f) {\n"
	c += "\tfloat d = dot(a, b);\n"
	c += "\tif (d < 0.0) { b = -b; d = -d; }\n"
	c += "\tif (d > 0.9995) return normalize(mix(a, b, f));\n"
	c += "\tfloat th = acos(clamp(d, -1.0, 1.0));\n"
	c += "\treturn (a * sin((1.0 - f) * th) + b * sin(f * th)) / sin(th);\n"
	c += "}\n\n"

	var has_noise = all # Universal-Modus: immer (der Text darf nicht von den CtrlMethods abhängen)
	for child in ctrl_methods:
		if str(child.get("CtrlType")) in ["107", "109"]:
			has_noise = true
	if has_noise:
		c += "// --- NOISE FUNKTIONEN FÜR CTRL 107 & 109 ---\n"
		c += "float hash12(float p) { return fract(sin(p * 12.9898) * 43758.5453); }\n"
		c += "float noise1D(float p) {\n"
		c += "\tfloat i = floor(p); float f = fract(p);\n"
		c += "\treturn mix(hash12(i), hash12(i + 1.0), f * f * (3.0 - 2.0 * f));\n}\n"
		c += "float fbm1D(float x, int octaves, float persistence) {\n"
		c += "\tfloat v = 0.0; float a = 0.5;\n"
		c += "\tfor (int i = 0; i < 8; ++i) {\n"
		c += "\t\tif (i >= octaves) break;\n"
		c += "\t\tv += a * noise1D(x); x *= 2.0; a *= persistence;\n\t}\n"
		c += "\treturn v;\n}\n\n"
	return c


static func gen_kp_state(parsed_data: Dictionary, ctrl_methods: Array, declared: Dictionary) -> String:
	var kps: Array = parsed_data.get("_keypoints", [])
	var c = "// --- A3DGFXKeyPointSet: KeyPoint-Zustand span_ms nach StartTime ---\n"
	c += "void kp_state(float span_ms, out vec3 k_pos, out vec4 k_dir, out vec4 k_color, out float k_scale, out float k_rad) {\n"
	c += "\t// Resume(): m_KPProcess = KeyPoint 0\n"
	c += "\tk_pos = " + kp_u(declared, 0, "Position") + ";\n"
	c += "\tk_dir = " + kp_u(declared, 0, "Direction") + ";\n"
	c += "\tk_color = " + kp_u(declared, 0, "Color") + ";\n"
	c += "\tk_scale = " + kp_u(declared, 0, "Scale") + ";\n"
	c += "\tk_rad = " + kp_u(declared, 0, "Rad_2D") + ";\n"
	c += "\tfloat k_noise = 0.0;\n"
	c += "\tvec3 axis_off = vec3(0.0);\n"
	c += "\tfloat remaining = span_ms;\n"
	c += "\tbool done = false;\n"

	var ctrl_idx = 0
	for k in range(kps.size()):
		var kp_block: Dictionary = kps[k]
		var is_last = (k == kps.size() - 1)
		# Roh aus parsed_data gelesen (0 = keine, 1 = alles, 2 = ohne Richtung)
		var mode = int(str(kp_block.get("InterpolateMode", "0")))
		var ts = kp_u(declared, k, "TimeSpan")
		var ctrl_count = int(kp_block.get("CtrlMethodCount", 0))
		var kp_ctrls = []
		for i in range(ctrl_count):
			if ctrl_idx < ctrl_methods.size():
				kp_ctrls.append(ctrl_idx)
			ctrl_idx += 1

		c += "\t// ---- KeyPoint " + str(k) + " (InterpolateMode " + str(mode) + ") ----\n"
		c += "\tif (!done) {\n"
		c += "\t\tfloat ts = " + ts + ";\n"
		c += "\t\tbool inside = " + ("true" if is_last else "ts < 0.0 || remaining < ts") + ";\n"
		c += "\t\tfloat t_in = inside ? remaining : ts;\n"
		if mode != 0:
			if is_last:
				c += "\t\t// Letzter KeyPoint im Interpolationsmodus: m_KPProcess = m_KPOrg\n"
				for p in [["k_pos", "Position"], ["k_dir", "Direction"], ["k_color", "Color"], ["k_scale", "Scale"], ["k_rad", "Rad_2D"]]:
					c += "\t\t" + p[0] + " = " + kp_u(declared, k, p[1]) + ";\n"
			else:
				c += "\t\t// A3DGFXKeyPointSet::Interpolate\n"
				c += "\t\tfloat f = ts < 0.0 ? 0.0 : clamp(t_in / max(ts, 0.001), 0.0, 1.0);\n"
				c += "\t\tk_color = mix(" + kp_u(declared, k, "Color") + ", " + kp_u(declared, k + 1, "Color") + ", f);\n"
				c += "\t\tk_rad = mix(" + kp_u(declared, k, "Rad_2D") + ", " + kp_u(declared, k + 1, "Rad_2D") + ", f);\n"
				c += "\t\tk_scale = mix(" + kp_u(declared, k, "Scale") + ", " + kp_u(declared, k + 1, "Scale") + ", f);\n"
				c += "\t\tk_pos = mix(" + kp_u(declared, k, "Position") + ", " + kp_u(declared, k + 1, "Position") + ", f);\n"
				if mode == 1:
					c += "\t\tk_dir = quat_slerp(" + kp_u(declared, k, "Direction") + ", " + kp_u(declared, k + 1, "Direction") + ", f);\n"
		elif not kp_ctrls.is_empty():
			c += "\t\t// CtrlMethods über die KeyPoint-Zeit (Sekunden)\n"
			c += "\t\tfloat t = t_in * 0.001;\n"
			c += "\t\tvec3 lin = vec3(0.0);\n"
			c += "\t\tvec3 jump = vec3(0.0);\n"
			c += "\t\tvec3 p_rel = k_pos;\n"
			for i in kp_ctrls:
				c += _gen_ctrl(ctrl_methods[i], i, declared)
			c += "\t\tk_pos = p_rel + lin;\n"
			c += "\t\taxis_off += lin + jump;\n"
		c += "\t\tif (inside) done = true;\n"
		c += "\t\telse remaining -= ts;\n"
		c += "\t}\n"

	c += "\t// GetCurKeyPoint: Scale + m_fScaleNoise\n"
	c += "\tk_scale += k_noise;\n"
	c += "}\n\n"
	return c


# Eine CtrlMethod (Process) analytisch zwischen StartTime und min(t, EndTime)
static func _gen_ctrl(child: Node, i: int, declared: Dictionary) -> String:
	var ct = str(child.get("CtrlType"))
	var p = "CtrlMethod_" + str(i) + "_"
	if not ct in CTRL_TYPES or not declared.has(p + "StartTime"):
		return ""

	var c = "\t\t{\n"
	c += "\t\t\t// CtrlType " + ct + "\n"
	c += "\t\t\tif (t >= " + p + "StartTime && (" + p + "EndTime < 0.0 || " + p + "StartTime <= " + p + "EndTime)) {\n"
	c += "\t\t\t\tfloat a0 = " + p + "StartTime;\n"
	c += "\t\t\t\tfloat a1 = " + p + "EndTime < 0.0 ? t : min(t, " + p + "EndTime);\n"
	if ct in ["100", "101", "102", "103", "104"]:
		c += "\t\t\t\t// CalcDist: v(t) = Vel + Acc * t\n"
		c += "\t\t\t\tfloat dist = " + p + "Vel * (a1 - a0) + 0.5 * " + p + "Acc * (a1 * a1 - a0 * a0);\n"

	match ct:
		"100":
			c += "\t\t\t\tlin += " + p + "Dir * dist;\n"
		"101":
			c += "\t\t\t\tk_rad += dist;\n"
		"102", "103":
			c += "\t\t\t\tif (length(" + p + "Axis) > 0.000001) {\n"
			c += "\t\t\t\t\tvec4 q = quat_axis(" + p + "Axis, dist);\n"
			c += "\t\t\t\t\tvec3 ctr = " + p + "Pos + axis_off + jump;\n"
			c += "\t\t\t\t\tp_rel = quat_rot(q, p_rel - ctr) + ctr;\n"
			if ct == "102":
				c += "\t\t\t\t\tk_dir = normalize(quat_mul(q, k_dir));\n"
			c += "\t\t\t\t}\n"
		"104":
			c += "\t\t\t\tif (" + p + "Vel != 0.0) {\n"
			c += "\t\t\t\t\tvec3 ctr = " + p + "Pos + axis_off + jump;\n"
			c += "\t\t\t\t\tvec3 r = p_rel - ctr;\n"
			c += "\t\t\t\t\tfloat r_len = length(r);\n"
			c += "\t\t\t\t\tif (r_len > 0.000001) p_rel = ctr + r / r_len * max(0.0, r_len + dist);\n"
			c += "\t\t\t\t}\n"
		"105":
			c += "\t\t\t\t// gfx_ctrl_105 legt 'R, G, B, A' als Color(G, B, A, R) ab -> .argb ergibt wieder RGBA\n"
			c += "\t\t\t\tk_color = clamp(k_color + " + p + "ColorDelta.argb * (a1 - a0), 0.0, 1.0);\n"
		"106":
			var key = p + ("ScaleChage" if declared.has(p + "ScaleChage") else "ScaleChange")
			if declared.has(key):
				c += "\t\t\t\tk_scale = clamp(k_scale + " + key + ".x * (a1 - a0), " + key + ".y, " + key + ".z);\n"
		"107":
			c += "\t\t\t\tfloat n = fbm1D(a1 * 1000.0 / max(1.0, " + p + "WaveLen), int(" + p + "OctaveNum), " + p + "Persistence);\n"
			c += "\t\t\t\tk_color = vec4(" + p + "BaseColor.rgb, clamp(" + p + "BaseColor.a + (n * 2.0 - 1.0) * " + p + "Amplitude / 255.0, 0.0, 1.0));\n"
		"108":
			var stage = gen_stage_interp(p, "Color", "vec4", "a1 * 1000.0", "c_out", "\t\t\t\t", declared)
			if stage != "":
				c += stage
				c += "\t\t\t\tif (stage_cnt > 0) {\n"
				if declared.has(p + "AlphaOnly"):
					c += "\t\t\t\t\tif (" + p + "AlphaOnly) k_color.a = c_out.a; else k_color = c_out;\n"
				else:
					c += "\t\t\t\t\tk_color = c_out;\n"
				c += "\t\t\t\t}\n"
		"109":
			c += "\t\t\t\tk_noise = fbm1D(a1 * 1000.0 / max(0.001, " + p + "WaveLen), int(" + p + "OctaveNum), " + p + "Persistence) * " + p + "Amplitude;\n"
		"110":
			if declared.has(p + "Path_Points"):
				var n = int(declared[p + "Path_Points"])
				var last = str(n - 1)
				c += "\t\t\t\t// CurveMove: Position absolut auf den Pfad (Ratio = Zeit / KeyPoint-Dauer)\n"
				c += "\t\t\t\tfloat ratio = a1 / (ts < 0.0 ? " + INFINITE_SPAN_SEC + " : max(ts * 0.001, 0.000001));\n"
				c += "\t\t\t\tint seg = 0;\n"
				c += "\t\t\t\tfor (int j = 0; j < " + last + "; j++) {\n"
				c += "\t\t\t\t\tif (ratio <= " + p + "Path_Ratios[j + 1]) break;\n"
				c += "\t\t\t\t\tseg = j + 1;\n"
				c += "\t\t\t\t}\n"
				c += "\t\t\t\tvec3 new_pos = " + p + "Path_Points[" + last + "];\n"
				c += "\t\t\t\tvec4 new_q = " + p + "Path_Quats[" + last + "];\n"
				c += "\t\t\t\tif (seg < " + last + ") {\n"
				c += "\t\t\t\t\tfloat f = (ratio - " + p + "Path_Ratios[seg]) / max(0.000001, " + p + "Path_Ratios[seg + 1] - " + p + "Path_Ratios[seg]);\n"
				c += "\t\t\t\t\tnew_pos = mix(" + p + "Path_Points[seg], " + p + "Path_Points[seg + 1], f);\n"
				c += "\t\t\t\t\tnew_q = quat_slerp(" + p + "Path_Quats[seg], " + p + "Path_Quats[seg + 1], f);\n"
				c += "\t\t\t\t}\n"
				c += "\t\t\t\tjump += new_pos - (p_rel + lin);\n"
				c += "\t\t\t\tp_rel = new_pos - lin;\n"
				if declared.has(p + "CalcDir"):
					c += "\t\t\t\tif (" + p + "CalcDir) k_dir = new_q;\n"
			else:
				c += "\t\t\t\t// Weniger als 3 Pfadpunkte: GenPath baut keinen Pfad, Process tut nichts\n"
		"111":
			var stage = gen_stage_interp(p, "Scale", "float", "a1 * 1000.0", "s_out", "\t\t\t\t", declared)
			if stage != "":
				c += stage
				c += "\t\t\t\tif (stage_cnt > 0) k_scale = s_out;\n"
	c += "\t\t\t}\n"
	c += "\t\t}\n"
	return c


# Mehrstufige Übergänge (CtrlType 108 Farbe / 111 Scale), Zeit in Millisekunden
static func gen_stage_interp(prefix: String, base: String, glsl_type: String, t_ms_expr: String, out_var: String, indent: String, declared: Dictionary) -> String:
	var vals = []
	for k in range(1, 7):
		var n = prefix + (base if k == 1 else base + "_" + str(k))
		if not declared.has(n): break
		vals.append(n)
	if vals.is_empty():
		return ""
	var times = []
	for k in range(1, vals.size()):
		var n = prefix + ("TimeSpan" if k == 1 else "TimeSpan_" + str(k))
		if not declared.has(n): break
		times.append(n)
	var stages = min(vals.size() - 1, times.size())

	var c = indent + "int stage_cnt = " + ("int(" + prefix + "Count)" if declared.has(prefix + "Count") else "0") + ";\n"
	c += indent + "float t_ms = " + t_ms_expr + ";\n"
	c += indent + glsl_type + " " + out_var + " = " + vals[0] + ";\n"
	c += indent + "float stage_t = 0.0;\n"
	c += indent + "bool stage_done = false;\n"
	for s in range(stages):
		c += indent + "if (!stage_done && stage_cnt >= " + str(s + 1) + ") {\n"
		c += indent + "\tfloat st = max(0.0001, " + times[s] + ");\n"
		c += indent + "\tif (t_ms <= stage_t + st) { " + out_var + " = mix(" + vals[s] + ", " + vals[s + 1] + ", clamp((t_ms - stage_t) / st, 0.0, 1.0)); stage_done = true; }\n"
		c += indent + "\tstage_t += st;\n"
		c += indent + "}\n"
	if stages > 0:
		c += indent + "if (!stage_done) {\n"
		for s in range(stages):
			c += indent + "\tif (stage_cnt == " + str(s + 1) + ") " + out_var + " = " + vals[s + 1] + ";\n"
		c += indent + "\tif (stage_cnt > " + str(stages) + ") " + out_var + " = " + vals[stages] + ";\n"
		c += indent + "}\n"
	return c


# ====================================================
# HELFER
# ====================================================
# KeyPoint-Uniform oder Standardwert (KEY_POINT::Init)
static func kp_u(declared: Dictionary, k: int, param: String) -> String:
	var defaults = {
		"Position": "vec3(0.0)", "Direction": "vec4(0.0, 0.0, 0.0, 1.0)", "Color": "vec4(1.0)",
		"Scale": "1.0", "Rad_2D": "0.0", "TimeSpan": "0.0",
	}
	return u(declared, "KP_" + str(k) + "_" + param, defaults.get(param, "0.0"))

static func u(declared: Dictionary, uniform_name: String, fallback: String) -> String:
	if declared.has(UNIVERSAL_KEY) and declared.has(uniform_name):
		declared[UNIVERSAL_KEY][uniform_name] = fallback # Universal-Modus: Wert, falls die Datei den Parameter nicht hat
	return uniform_name if declared.has(uniform_name) else fallback

static func declare(declared: Dictionary, glsl_type: String, uniform_name: String, hint: String = "") -> String:
	if declared.has(uniform_name):
		return ""
	declared[uniform_name] = true
	return "uniform " + glsl_type + " " + uniform_name + hint + ";\n"

static func get_node_params(child: Node) -> Dictionary:
	if child.get_script() != null:
		var constants = child.get_script().get_script_constant_map()
		# Nur Steuer-Skripte (Dictionary); Element-Skripte haben KNOWN_PARAMS als Array
		for key in ["KNOWN_PARAMS", "PARAMS"]:
			if constants.has(key) and constants[key] is Dictionary: return constants[key]
	return {}

static func godot_type_to_glsl(type: int) -> String:
	match type:
		TYPE_INT: return "int"
		TYPE_FLOAT: return "float"
		TYPE_BOOL: return "bool"
		TYPE_VECTOR3: return "vec3"
		TYPE_VECTOR4: return "vec4"
		TYPE_COLOR: return "vec4"
		_: return ""


# ====================================================
# UNIVERSAL-MODUS: UNIFORMS, DATENTEXTUR, GLSL
# ====================================================
static func universal_on(declared: Dictionary) -> bool:
	return declared.has(UNIVERSAL_KEY)

# Haupt-Parameter des Typs (PARAM_TYPES, nicht die Zeilen der Datei) in fester Reihenfolge, ohne Standardwerte; skip(key) ->
# true lässt einen Parameter aus. Werte: die der Datei (wie bisher parent_node.get), fehlende setzt finish_universal.
static func declare_main_universal(parent_node: Node, parsed_data: Dictionary, param_types: Dictionary, declared: Dictionary,
		uniform_assignments: Dictionary, skip: Callable, renames: Dictionary = {}) -> String:
	declared[UNIVERSAL_KEY] = {}
	var keys = param_types.keys()
	keys.sort()
	var c = ""
	for key in keys:
		if key in KP_LEVEL_KEYS or key.begins_with("_") or skip.call(key):
			continue
		var glsl_type = godot_type_to_glsl(param_types[key])
		if glsl_type == "":
			continue
		var n = renames.get(key, key) # GLSL-Namen dürfen nicht mit einer Ziffer beginnen (3DParticle)
		c += declare(declared, glsl_type, n)
		declared[n] = glsl_type
		if parsed_data.has(key):
			uniform_assignments[n] = parent_node.get(key)
	return c

# Nach dem Erzeugen: Parameter, die die Datei nicht hat, bekommen den Ersatzwert, den der Code für sie nennt (u())
static func finish_universal(parsed_data: Dictionary, declared: Dictionary, uniform_assignments: Dictionary) -> void:
	var fallbacks: Dictionary = declared.get(UNIVERSAL_KEY, {})
	for key in fallbacks:
		if parsed_data.has(key) or uniform_assignments.has(key):
			continue
		var v = _literal(str(fallbacks[key]), str(declared.get(key, "")))
		if v != null:
			uniform_assignments[key] = v

static func _literal(lit: String, glsl_type: String):
	lit = lit.strip_edges()
	if lit.begins_with("vec3(") or lit.begins_with("vec4("):
		# vec3(1.0) / vec4(0.0, 0.0, 0.0, 1.0): ein Wert für alle oder je Komponente
		var parts = lit.substr(5).trim_suffix(")").split(",")
		var f = []
		for x in parts:
			if not x.strip_edges().is_valid_float():
				return null
			f.append(float(x))
		var n = 3 if glsl_type == "vec3" else 4
		if f.size() == 1:
			f.resize(n)
			f.fill(f[0] if f[0] != null else 0.0)
		if f.size() != n:
			return null
		return Vector3(f[0], f[1], f[2]) if n == 3 else Vector4(f[0], f[1], f[2], f[3])
	if "(" in lit:
		return null
	match glsl_type:
		"bool": return lit == "true" or lit == "1"
		"int": return int(float(lit)) if lit.is_valid_float() else null
		"float": return float(lit) if lit.is_valid_float() else null
	return null

# Datentextur eines Elements (Aufbau oben). Werte wie im alten Weg: Keypoint-Werte per parent_node.get("KeyPoint k/..."),
# fehlende Keypoint-Zeilen = Standardwert aus kp_u, CtrlMethods per child.get (nicht gesetzt = 0).
static func pack_data(parent_node: Node, parsed_data: Dictionary, ctrl_methods: Array, param_types: Dictionary, extra: Array = []) -> ImageTexture:
	var kps: Array = parsed_data.get("_keypoints", [])
	var kp_n = kps.size()
	var kp_count = maxi(kp_n, 1)
	var ctrl_base = 1 + kp_count * KP_TEXELS
	# CtrlMethods je Keypoint (CtrlMethodCount, fortlaufend)
	var kp_ctrls = []
	var ctrl_idx = 0
	for k in range(kp_n):
		var lst = []
		for i in range(int(kps[k].get("CtrlMethodCount", 0))):
			if ctrl_idx < ctrl_methods.size():
				lst.append(ctrl_idx)
			ctrl_idx += 1
		kp_ctrls.append(lst)
	var ctrl_total = 0
	for lst in kp_ctrls:
		ctrl_total += lst.size()
	var path_base = ctrl_base + ctrl_total * CTRL_TEXELS
	var texels: Array = [] # je Texel ein Vector4
	texels.resize(path_base)
	texels.fill(Vector4.ZERO)
	var paths: Array = [] # Vector4, ab path_base
	texels[0] = Vector4(kp_n, ctrl_base, 0, DATA_VERSION) # .z: erster Zusatz-Texel (unten)

	var defaults = {"Position": Vector3.ZERO, "Direction": Vector4(0, 0, 0, 1), "Color": Vector4.ONE, "Scale": 1.0,
		"Rad_2D": 0.0, "TimeSpan": 0.0}
	var c_slot = 0
	for k in range(kp_count):
		var kv = {}
		for key in defaults:
			var val = defaults[key]
			if k < kp_n and kps[k].has(key) and godot_type_to_glsl(param_types.get(key, TYPE_STRING)) != "":
				val = _vec(parent_node.get("KeyPoint " + str(k) + "/" + key), key)
			kv[key] = val
		var b = 1 + k * KP_TEXELS
		var pos: Vector3 = kv["Position"]
		texels[b] = Vector4(pos.x, pos.y, pos.z, kv["TimeSpan"])
		texels[b + 1] = kv["Direction"]
		texels[b + 2] = kv["Color"]
		var mode = int(str(kps[k].get("InterpolateMode", "0"))) if k < kp_n else 0
		texels[b + 3] = Vector4(kv["Scale"], kv["Rad_2D"], mode, 0)
		var lst = kp_ctrls[k] if k < kp_n else []
		texels[b + 4] = Vector4(c_slot, lst.size(), 0, 0)
		for i in lst:
			var cb = ctrl_base + c_slot * CTRL_TEXELS
			_pack_ctrl(ctrl_methods[i], texels, cb, paths, path_base)
			c_slot += 1
	texels.append_array(paths)
	texels[0].z = texels.size()
	texels.append_array(extra)
	return texture_from_texels(texels)

# Datentextur aus Texeln (Vector4), DATA_W je Zeile, RGBA32F
static func texture_from_texels(texels: Array) -> ImageTexture:
	var h = maxi(1, ceili(texels.size() / float(DATA_W)))
	var data = PackedFloat32Array()
	data.resize(DATA_W * h * 4)
	for i in texels.size():
		var t: Vector4 = texels[i]
		data[i * 4] = t.x
		data[i * 4 + 1] = t.y
		data[i * 4 + 2] = t.z
		data[i * 4 + 3] = t.w
	var img = Image.create_from_data(DATA_W, h, false, Image.FORMAT_RGBAF, data.to_byte_array())
	return ImageTexture.create_from_image(img)

static func _vec(v, key: String):
	if v == null:
		return Vector4.ZERO if key in ["Direction", "Color"] else (Vector3.ZERO if key == "Position" else 0.0)
	if v is Color:
		return Vector4(v.r, v.g, v.b, v.a)
	if v is Quaternion:
		return Vector4(v.x, v.y, v.z, v.w)
	if key == "Position":
		return v if v is Vector3 else Vector3.ZERO
	if key in ["Direction", "Color"]:
		return v if v is Vector4 else Vector4.ZERO
	return float(v)

static func _num(v) -> float:
	if v == null:
		return 0.0
	if v is bool:
		return 1.0 if v else 0.0
	return float(v)

static func _v4(v) -> Vector4:
	if v is Color:
		return Vector4(v.r, v.g, v.b, v.a)
	if v is Vector3:
		return Vector4(v.x, v.y, v.z, 0.0)
	if v is Vector4:
		return v
	if v is Quaternion:
		return Vector4(v.x, v.y, v.z, v.w)
	return Vector4.ZERO

# Eine CtrlMethod (Aufbau oben), Werte wie declare_ctrl_uniforms / _gen_ctrl des alten Wegs
static func _pack_ctrl(child: Node, texels: Array, cb: int, paths: Array, path_base: int) -> void:
	var ct = str(child.get("CtrlType"))
	var params = get_node_params(child)
	if not ct in CTRL_TYPES or not params.has("StartTime"):
		return # Typ 0: wirkt nicht
	var g = func(n): return child.get(n) if params.has(n) else null
	var type = int(ct)
	var a = Vector4.ZERO
	var b = Vector4.ZERO
	var flag = 0.0
	var count = 0.0
	var path_at = 0.0
	match ct:
		"100":
			a = _v4(g.call("Dir"))
		"102", "103":
			a = _v4(g.call("Pos"))
			b = _v4(g.call("Axis"))
		"104":
			a = _v4(g.call("Pos"))
		"105":
			var cd = _v4(g.call("ColorDelta"))
			a = Vector4(cd.w, cd.x, cd.y, cd.z) # .argb wie im alten Weg (gfx_ctrl_105 legt R, G, B, A als G, B, A, R ab)
		"106":
			var key = "ScaleChage" if params.has("ScaleChage") else "ScaleChange"
			if not params.has(key):
				return
			a = _v4(g.call(key))
		"107":
			a = _v4(g.call("BaseColor"))
			b = Vector4(_num(g.call("Amplitude")), _num(g.call("WaveLen")), _num(g.call("Persistence")), _num(g.call("OctaveNum")))
		"109":
			b = Vector4(_num(g.call("Amplitude")), _num(g.call("WaveLen")), _num(g.call("Persistence")), _num(g.call("OctaveNum")))
		"108", "111":
			var base = "Color" if ct == "108" else "Scale"
			var vals = []
			for k in range(1, 7):
				var n = base if k == 1 else base + "_" + str(k)
				if not params.has(n):
					break
				vals.append(n)
			var times = []
			for k in range(1, vals.size()):
				var n = "TimeSpan" if k == 1 else "TimeSpan_" + str(k)
				if not params.has(n):
					break
				times.append(n)
			if vals.is_empty():
				return
			var stages = mini(vals.size() - 1, times.size())
			var tv = []
			for k in range(5):
				tv.append(_num(g.call(times[k])) if k < times.size() else 0.0)
			a = Vector4(tv[0], tv[1], tv[2], tv[3])
			b = Vector4(tv[4], stages, 0, 0)
			count = _num(g.call("Count")) if params.has("Count") else 0.0
			if ct == "108":
				flag = _num(g.call("AlphaOnly")) if params.has("AlphaOnly") else 0.0
			for k in range(6):
				var v = g.call(vals[k]) if k < vals.size() else null
				texels[cb + 4 + k] = _v4(v) if ct == "108" else Vector4(_num(v), 0, 0, 0)
		"110":
			var verts = []
			var pos_data = g.call("Pos_Array")
			if typeof(pos_data) == TYPE_ARRAY or typeof(pos_data) == TYPE_PACKED_VECTOR3_ARRAY:
				for p in pos_data:
					verts.append(p if typeof(p) == TYPE_VECTOR3 else Vector3.ZERO)
			var path = CurvePath.gen_path(verts)
			if path.is_empty():
				a = Vector4.ZERO # weniger als 3 Pfadpunkte: Process tut nichts (0 Punkte)
			else:
				var n = path["points"].size()
				path_at = path_base + paths.size()
				for j in n:
					var pt: Vector3 = path["points"][j]
					paths.append(Vector4(pt.x, pt.y, pt.z, path["ratios"][j]))
					var q = path["quats"][j]
					paths.append(Vector4(q.x, q.y, q.z, q.w))
				a = Vector4(n, 0, 0, 0)
			flag = _num(g.call("CalcDir")) if params.has("CalcDir") else 0.0
	texels[cb] = Vector4(type, _num(g.call("StartTime")), _num(g.call("EndTime")), _num(g.call("Vel")))
	texels[cb + 1] = Vector4(_num(g.call("Acc")), flag, count, path_at)
	texels[cb + 2] = a
	texels[cb + 3] = b

# GLSL: GFX_Data, gd(i), ctrl_apply, kp_state - Schleifen über die Datentextur, Rechnung wie gen_kp_state / _gen_ctrl
static func gen_universal_kp() -> String:
	var w = str(DATA_W)
	var kt = str(KP_TEXELS)
	var ct = str(CTRL_TEXELS)
	return """// --- Datentextur des Elements (gfx_keypoint_shader.gd pack_data, Performance-Fahrplan P1-e) ---
uniform sampler2D GFX_Data : filter_nearest;
vec4 gd(int i) {
	return texelFetch(GFX_Data, ivec2(i % %W%, i / %W%), 0);
}

// Eine CtrlMethod analytisch zwischen StartTime und min(t, EndTime) (t, ts der Keypoint: s / ms)
void ctrl_apply(int cb, float t, float ts, vec3 axis_off, inout vec3 lin, inout vec3 jump, inout vec3 p_rel,
		inout vec4 k_dir, inout vec4 k_color, inout float k_scale, inout float k_rad, inout float k_noise) {
	vec4 c0 = gd(cb);
	int type = int(c0.x);
	if (type == 0) return;
	if (!(t >= c0.y && (c0.z < 0.0 || c0.y <= c0.z))) return;
	vec4 c1 = gd(cb + 1);
	vec4 A = gd(cb + 2);
	vec4 B = gd(cb + 3);
	float a0 = c0.y;
	float a1 = c0.z < 0.0 ? t : min(t, c0.z);
	// CalcDist: v(t) = Vel + Acc * t
	float dist = c0.w * (a1 - a0) + 0.5 * c1.x * (a1 * a1 - a0 * a0);
	if (type == 100) {
		lin += A.xyz * dist;
	} else if (type == 101) {
		k_rad += dist;
	} else if (type == 102 || type == 103) {
		if (length(B.xyz) > 0.000001) {
			vec4 q = quat_axis(B.xyz, dist);
			vec3 ctr = A.xyz + axis_off + jump;
			p_rel = quat_rot(q, p_rel - ctr) + ctr;
			if (type == 102) k_dir = normalize(quat_mul(q, k_dir));
		}
	} else if (type == 104) {
		if (c0.w != 0.0) {
			vec3 ctr = A.xyz + axis_off + jump;
			vec3 r = p_rel - ctr;
			float r_len = length(r);
			if (r_len > 0.000001) p_rel = ctr + r / r_len * max(0.0, r_len + dist);
		}
	} else if (type == 105) {
		k_color = clamp(k_color + A * (a1 - a0), 0.0, 1.0);
	} else if (type == 106) {
		k_scale = clamp(k_scale + A.x * (a1 - a0), A.y, A.z);
	} else if (type == 107) {
		float n = fbm1D(a1 * 1000.0 / max(1.0, B.y), int(B.w), B.z);
		k_color = vec4(A.rgb, clamp(A.a + (n * 2.0 - 1.0) * B.x / 255.0, 0.0, 1.0));
	} else if (type == 108 || type == 111) {
		// Mehrstufige Übergänge (Zeit in ms)
		int stage_cnt = int(c1.z);
		int stages = int(B.y);
		float t_ms = a1 * 1000.0;
		vec4 v_out = gd(cb + 4);
		float stage_t = 0.0;
		bool stage_done = false;
		for (int s = 0; s < 5; s++) {
			if (s >= stages) break;
			if (!stage_done && stage_cnt >= s + 1) {
				float st = max(0.0001, s < 4 ? A[s] : B.x);
				if (t_ms <= stage_t + st) {
					v_out = mix(gd(cb + 4 + s), gd(cb + 5 + s), clamp((t_ms - stage_t) / st, 0.0, 1.0));
					stage_done = true;
				}
				stage_t += st;
			}
		}
		if (!stage_done && stages > 0) {
			if (stage_cnt >= 1 && stage_cnt <= stages) v_out = gd(cb + 4 + stage_cnt);
			if (stage_cnt > stages) v_out = gd(cb + 4 + stages);
		}
		if (stage_cnt > 0) {
			if (type == 111) k_scale = v_out.x;
			else if (c1.y > 0.5) k_color.a = v_out.a;
			else k_color = v_out;
		}
	} else if (type == 109) {
		k_noise = fbm1D(a1 * 1000.0 / max(0.001, B.y), int(B.w), B.z) * B.x;
	} else if (type == 110) {
		// CurveMove: Position absolut auf den Pfad (Ratio = Zeit / Keypoint-Dauer)
		int n = int(A.x);
		if (n > 0) {
			int po = int(c1.w);
			int last = n - 1;
			float ratio = a1 / (ts < 0.0 ? %INF% : max(ts * 0.001, 0.000001));
			int seg = 0;
			for (int j = 0; j < last; j++) {
				if (ratio <= gd(po + (j + 1) * 2).w) break;
				seg = j + 1;
			}
			vec3 new_pos = gd(po + last * 2).xyz;
			vec4 new_q = gd(po + last * 2 + 1);
			if (seg < last) {
				vec4 p0 = gd(po + seg * 2);
				vec4 p1 = gd(po + seg * 2 + 2);
				float f = (ratio - p0.w) / max(0.000001, p1.w - p0.w);
				new_pos = mix(p0.xyz, p1.xyz, f);
				new_q = quat_slerp(gd(po + seg * 2 + 1), gd(po + seg * 2 + 3), f);
			}
			jump += new_pos - (p_rel + lin);
			p_rel = new_pos - lin;
			if (c1.y > 0.5) k_dir = new_q;
		}
	}
}

// --- A3DGFXKeyPointSet: Keypoint-Zustand span_ms nach StartTime ---
void kp_state(float span_ms, out vec3 k_pos, out vec4 k_dir, out vec4 k_color, out float k_scale, out float k_rad) {
	vec4 hdr = gd(0);
	int kp_n = int(hdr.x);
	int ctrl_base = int(hdr.y);
	// Resume(): m_KPProcess = Keypoint 0
	k_pos = gd(1).xyz;
	k_dir = gd(2);
	k_color = gd(3);
	k_scale = gd(4).x;
	k_rad = gd(4).y;
	float k_noise = 0.0;
	vec3 axis_off = vec3(0.0);
	float remaining = span_ms;
	for (int k = 0; k < kp_n; k++) {
		int b = 1 + k * %KT%;
		vec4 t0 = gd(b);
		vec4 t3 = gd(b + 3);
		vec4 t4 = gd(b + 4);
		float ts = t0.w;
		int mode = int(t3.z);
		bool is_last = k == kp_n - 1;
		bool inside = is_last || ts < 0.0 || remaining < ts;
		float t_in = inside ? remaining : ts;
		if (mode != 0) {
			if (is_last) {
				// Letzter Keypoint im Interpolationsmodus: m_KPProcess = m_KPOrg
				k_pos = t0.xyz;
				k_dir = gd(b + 1);
				k_color = gd(b + 2);
				k_scale = t3.x;
				k_rad = t3.y;
			} else {
				// A3DGFXKeyPointSet::Interpolate
				int b2 = b + %KT%;
				float f = ts < 0.0 ? 0.0 : clamp(t_in / max(ts, 0.001), 0.0, 1.0);
				vec4 n3 = gd(b2 + 3);
				k_color = mix(gd(b + 2), gd(b2 + 2), f);
				k_rad = mix(t3.y, n3.y, f);
				k_scale = mix(t3.x, n3.x, f);
				k_pos = mix(t0.xyz, gd(b2).xyz, f);
				if (mode == 1) k_dir = quat_slerp(gd(b + 1), gd(b2 + 1), f);
			}
		} else if (int(t4.y) > 0) {
			// CtrlMethods über die Keypoint-Zeit (Sekunden)
			float t = t_in * 0.001;
			vec3 lin = vec3(0.0);
			vec3 jump = vec3(0.0);
			vec3 p_rel = k_pos;
			for (int ci = 0; ci < int(t4.y); ci++) {
				ctrl_apply(ctrl_base + (int(t4.x) + ci) * %CT%, t, ts, axis_off, lin, jump, p_rel, k_dir, k_color, k_scale, k_rad, k_noise);
			}
			k_pos = p_rel + lin;
			axis_off += lin + jump;
		}
		if (inside) break;
		remaining -= ts;
	}
	// GetCurKeyPoint: Scale + m_fScaleNoise
	k_scale += k_noise;
}

""".replace("%W%", w).replace("%KT%", kt).replace("%CT%", ct).replace("%INF%", INFINITE_SPAN_SEC)

