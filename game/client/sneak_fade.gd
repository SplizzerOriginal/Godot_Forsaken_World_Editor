extends RefCounted

# ====================================================
# Tarnung einer Figur (Video-Fahrplan V9) wie CECObject::SetSneak / _TickSneak: Ein- und Ausblenden in FADE_MS linear bis zur
# Ziel-Durchsichtigkeit, beim Erscheinen in Sicht sofort. Ziel (GetSneakDestTrans): die eigene Figur 0,5 (CECHostPlayer),
# andere 1,0 = unsichtbar (CECElsePlayer; Gruppenmitglieder 0,5 - Gruppen gibt es noch nicht).
# Durchsichtig werden die Netze über Varianten ihrer Figur-Shader (angelica_skin / body / reflect mit #define SNEAK_ALPHA:
# ALPHA = sneak_alpha, die Alpha-Schere als discard): GeometryInstance3D.transparency wirkt unter GL nicht und übergeht Netze
# mit Alpha-Schere (Stiefel blieben deckend). Zwei Durchgänge: erst schreiben alle Netze der Figur nur ihre Tiefe (Variante
# SNEAK_DEPTH, ALPHA 0, depth_draw_always, render_priority eins tiefer: vor allen Farb-Durchgängen), dann die durchsichtige
# Farbe (next_pass) - sichtbar ist so die vorderste Fläche. Vorher (Tiefen-Vorpass depth_prepass_alpha) schrieb bei Alpha 0,5
# kein Netz Tiefe: Godot sortiert die Netze (Körper, Kopf, Waffe ...) je Bild nach Abstand, beim Atmen der Kampfhaltung
# wechselte die Reihenfolge und Teile sprangen vor und zurück (die Figur flackerte). Getauscht wird nur, solange die Figur
# nicht ganz deckend ist (eigene Material-Kopien als Oberflächen-Override, danach die alten zurück); andere Netze (Effekte)
# über transparency.
# Assassinen schleichen getarnt (CECPlayer::PlayAction, MapPlayerActionWhenSneak): Rennen -> 潜行_<Waffenart>, Stehen ->
# Kampfhaltung 战斗站立_<Waffenart>.
# ====================================================

const FADE_MS = 2000.0
const OWN = 0.5
const OTHER = 1.0
const THIEF_CLASS = 3 # Assassine (PROF_THIEF)
const SNEAK_ANIM = {"stand": "战斗站立_%s", "run": "潜行_%s"}

var on = false
var cur = 0.0 # Durchsichtigkeit 0 (sichtbar) .. 1 (unsichtbar)
var dest = 0.0
var _rate = 0.0 # je s

# An / aus; dest_trans = Ziel getarnt, ms = Übergang (0 = sofort). -> true bei einer Änderung
func set_sneak(p_on: bool, dest_trans: float, ms: float = FADE_MS) -> bool:
	var want = dest_trans if p_on else 0.0
	if p_on == on and is_equal_approx(want, dest):
		return false
	on = p_on
	dest = want
	if ms <= 0.0:
		cur = dest
		_rate = 0.0
	else:
		_rate = absf(dest - cur) / (ms / 1000.0)
	return true

# Ein Schritt des Übergangs; -> true, wenn sich die Durchsichtigkeit änderte
func step(delta: float) -> bool:
	if cur == dest: # genau: is_equal_approx hielte 0,000005 schon für 0, die alten Materialien kämen nie zurück
		return false
	cur = move_toward(cur, dest, _rate * delta) if _rate > 0.0 else dest
	return true

func hidden() -> bool:
	return cur >= 0.999

const META = &"sneak_mats" # am Modell: [[Netz, Oberfläche, altes Override, Farb-Kopie, Tiefen-Kopie]]
const SHADER_MARK = "res://addons/PWE-Manager/ECM/angelica_" # Figur-Shader (Include)
static var _variants = {} # [Shader, Tiefe] -> Tarn-Variante

static func apply(model: Node, trans: float) -> void:
	if model == null or not is_instance_valid(model):
		return
	if trans <= 0.0:
		_restore(model)
		for g in model.find_children("*", "GeometryInstance3D", true, false):
			(g as GeometryInstance3D).transparency = 0.0
		return
	if not model.has_meta(META):
		_swap(model)
	var a = clampf(1.0 - trans, 0.0, 1.0)
	var swapped = {}
	for e in model.get_meta(META):
		if is_instance_valid(e[0]):
			(e[3] as ShaderMaterial).set_shader_parameter("sneak_alpha", a)
			swapped[e[0]] = true
	for g in model.find_children("*", "GeometryInstance3D", true, false):
		if not swapped.has(g):
			(g as GeometryInstance3D).transparency = trans # Effekte u.a. (unter GL ohne Wirkung)
	for g in swapped:
		(g as GeometryInstance3D).visible = trans < 0.999 # ganz unsichtbar: gar nicht zeichnen

# Figur-Materialien gegen Tarn-Varianten tauschen
static func _swap(model: Node) -> void:
	var list = []
	for g in model.find_children("*", "MeshInstance3D", true, false):
		var mi: MeshInstance3D = g
		if mi.mesh == null:
			continue
		for s in mi.mesh.get_surface_count():
			var mat = mi.get_active_material(s)
			if not (mat is ShaderMaterial) or mat.shader == null or not SHADER_MARK in mat.shader.code:
				continue
			var dup: ShaderMaterial = mat.duplicate()
			dup.shader = _variant(mat.shader, false)
			var dep: ShaderMaterial = mat.duplicate()
			dep.shader = _variant(mat.shader, true)
			dep.render_priority = clampi(mat.render_priority - 1, Material.RENDER_PRIORITY_MIN, Material.RENDER_PRIORITY_MAX)
			dep.next_pass = dup
			list.append([mi, s, mi.get_surface_override_material(s), dup, dep])
			mi.set_surface_override_material(s, dep)
	model.set_meta(META, list)

static func _restore(model: Node) -> void:
	if not model.has_meta(META):
		return
	for e in model.get_meta(META):
		if is_instance_valid(e[0]):
			(e[0] as MeshInstance3D).set_surface_override_material(int(e[1]), e[2])
			(e[0] as MeshInstance3D).visible = true
	model.remove_meta(META)

# Tarn-Variante eines Figur-Shaders: #define SNEAK_ALPHA, uniform sneak_alpha; depth: Tiefen-Durchgang (SNEAK_DEPTH)
static func _variant(sh: Shader, depth: bool) -> Shader:
	var key = [sh, depth]
	if _variants.has(key):
		return _variants[key]
	var code = sh.code
	if depth:
		var rm = code.find("render_mode ")
		if rm >= 0:
			code = code.substr(0, rm) + "render_mode depth_draw_always, " + code.substr(rm + "render_mode ".length())
	var at = code.find("\n#") + 1 # erste Präprozessor-Zeile (#define / #include)
	var head = "#define SNEAK_ALPHA\n" + ("#define SNEAK_DEPTH\n" if depth else "") + "uniform float sneak_alpha = 1.0;\n"
	code = code.substr(0, at) + head + code.substr(at) if at > 0 else code + "\n" + head
	var v = Shader.new()
	v.code = code
	_variants[key] = v
	return v

# Aktion getarnt (Assassine): Stehen / Rennen; "" = keine eigene
static func sneak_anim(anim: AnimationPlayer, key: String, suffix: String) -> String:
	if anim == null or not SNEAK_ANIM.has(key):
		return ""
	for s in [suffix, "空手"]:
		var a = SNEAK_ANIM[key] % s
		if anim.has_animation(a):
			return a
	return ""
