@tool
extends RefCounted

# ====================================================
# Materialien der Figuren mit Licht wie Fixed Function (Licht-Fahrplan L1, angelica_model_light.gdshaderinc):
#   skin_material / reflect_material   für angelica_model_builder.gd (Skin, Waffen-Reflexion armor.sdr)
#   prepare(root, extra)                ältere Importe zur Laufzeit umstellen: StandardMaterial3D der Figur -> Skin-Shader,
#                                        eingebettete Reflexions-Shader -> Datei-Shader, Zusatz-Leuchten (NPCs, Spieler:
#                                        EXTRA_EMISSIVE wie ObjectUtil::SetExtraEmissive) einrechnen. Einmal je Netz: die
#                                        Netze einer geladenen Szene teilen alle Instanzen, Meta META am Netz merkt den Stand.
#                                        Effekte (Knoten mit Skript aus GFX/) bleiben, wie sie sind.
#   ensure_globals / set_ambient / set_light   globale Shader-Werte angelica_ambient (Umgebung, Gamma) und angelica_light
#                                        (x Tag-Nacht-Faktor, y Wrap, z Helligkeit, w 1 = Sonne mit Schatten unter
#                                        Compatibility: eigener Durchgang, den Godot in sRGB-Werten addiert); set_sun: angelica_sun0
#                                        (gebackene Sonnenrichtung, Anteil im gespeicherten Licht) und angelica_sun (Sonnenfarbe
#                                        der Gegend) für Gelände und Gebäude (angelica_baked_sun.gdshaderinc, Licht-Fahrplan L5)
# Material-Farbe und Leuchten der Shader sind Gamma-Werte wie in der .ski; Meta META am Material = enthaltenes Zusatz-Leuchten.
# ====================================================

const EXTRA_EMISSIVE = 0.22 # Zusatz-Leuchten von Spielern, NPCs, Monstern (ObjectUtil::SetExtraEmissive, Standard 0,22)
const DEFAULT_WRAP = 0.5 # Sonne weich über N·L = 0 hinaus (0 = wie das Original, 1 = halbe Kugel)
const DEFAULT_AMBIENT = Color(0.42, 0.42, 0.42) # Umgebung, solange der Client keine setzt (Editor)
const META = "ff_light"
const GLOBAL_AMBIENT = "angelica_ambient"
const GLOBAL_LIGHT = "angelica_light"
const GLOBAL_SUN0 = "angelica_sun0"
const GLOBAL_SUN = "angelica_sun"
# Anteil der Sonne im gespeicherten Licht je N·L (Lightmap / Vertexfarben, Rohwert vor x 2): im Licht ~ Umgebung + 0,55 * Sonne
# * N·L (gemessen s9 0,57, s31 0,53)
const LIGHTMAP_SUN = 0.55
const DEFAULT_SUN0 = Vector3(0.35, -0.8, 0.45)
const ALPHA_REF = 84.0 / 255.0
# Render-Ebene der Schattenwerfer (Licht-Fahrplan L4): die Sonne wirft Schatten nur von Geometrie mit dieser Ebene
# (DirectionalLight3D.shadow_caster_mask) - Figuren, Gebäude, Map-Modelle; Effekte, Gelände und Wasser nicht
const SHADOW_LAYER = 1 << 10
# Varianten: "" deckend, "_scissor" Alpha-Test, "_alpha" durchsichtig; "_2s" zweiseitig
const SKIN = {
	"": preload("angelica_skin.gdshader"), "_2s": preload("angelica_skin_2s.gdshader"),
	"_scissor": preload("angelica_skin_scissor.gdshader"), "_scissor_2s": preload("angelica_skin_scissor_2s.gdshader"),
	"_alpha": preload("angelica_skin_alpha.gdshader"), "_alpha_2s": preload("angelica_skin_alpha_2s.gdshader"),
}
const REFLECT = {
	"": preload("angelica_reflect.gdshader"), "_2s": preload("angelica_reflect_2s.gdshader"),
	"_alpha": preload("angelica_reflect_alpha.gdshader"), "_alpha_2s": preload("angelica_reflect_alpha_2s.gdshader"),
}

static var _globals_ok = false


# ====================================================
# GLOBALE WERTE
# ====================================================
# Die globalen Werte gibt es, sobald die project.godot sie nennt ([shader_globals]); sonst hier anlegen - vor dem ersten
# Figuren-Shader, sonst übersetzt der nicht (wie gfx_parser.gd ensure_fog_global)
static func ensure_globals() -> void:
	if _globals_ok:
		return
	_globals_ok = true
	if not ProjectSettings.has_setting("shader_globals/" + GLOBAL_AMBIENT):
		var a = DEFAULT_AMBIENT
		RenderingServer.global_shader_parameter_add(GLOBAL_AMBIENT, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(a.r, a.g, a.b, 0.0))
	if not ProjectSettings.has_setting("shader_globals/" + GLOBAL_LIGHT):
		RenderingServer.global_shader_parameter_add(GLOBAL_LIGHT, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(0.0, DEFAULT_WRAP, 1.0, 0.0))
	if not ProjectSettings.has_setting("shader_globals/" + GLOBAL_SUN0):
		var d = DEFAULT_SUN0.normalized()
		RenderingServer.global_shader_parameter_add(GLOBAL_SUN0, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(d.x, d.y, d.z, LIGHTMAP_SUN))
	if not ProjectSettings.has_setting("shader_globals/" + GLOBAL_SUN):
		RenderingServer.global_shader_parameter_add(GLOBAL_SUN, RenderingServer.GLOBAL_VAR_TYPE_VEC4, Vector4(1.0, 0.9, 0.8, 0.0))

# Umgebungslicht der Figuren (Gamma-Werte wie in der .ecbsd)
static func set_ambient(c: Color) -> void:
	ensure_globals()
	RenderingServer.global_shader_parameter_set(GLOBAL_AMBIENT, Vector4(c.r, c.g, c.b, 0.0))

# Tag-Nacht-Faktor (0 Tag .. 1 Nacht), Wrap der Sonne, Helligkeit (Gelände / Gebäude, 1 = wie gespeichert); shadow_pass: die
# Sonne hat Schatten und der Renderer ist Compatibility (sun_pass())
static func set_light(day_night: float, wrap: float = DEFAULT_WRAP, brightness: float = 1.0, shadow_pass: bool = false) -> void:
	ensure_globals()
	RenderingServer.global_shader_parameter_set(GLOBAL_LIGHT, Vector4(day_night, wrap, brightness, 1.0 if shadow_pass else 0.0))

# Gebackene Sonne der Map (Laufrichtung des Lichts aus dem Standard-Box-Bereich) und Sonnenfarbe der Gegend (Gamma, wie
# gebacken, ohne Mondlicht-Aufhellung): Gelände und Gebäude rechnen damit die gebackene Sonne heraus (L5)
static func set_sun(baked_dir: Vector3, sun_color: Color, share: float = LIGHTMAP_SUN) -> void:
	ensure_globals()
	var d = baked_dir.normalized() if baked_dir.length() > 0.0001 else DEFAULT_SUN0.normalized()
	RenderingServer.global_shader_parameter_set(GLOBAL_SUN0, Vector4(d.x, d.y, d.z, share))
	RenderingServer.global_shader_parameter_set(GLOBAL_SUN, Vector4(sun_color.r, sun_color.g, sun_color.b, 0.0))

# Zeichnet der Renderer eine Sonne mit Schatten in einem eigenen Durchgang? (Compatibility, gemessen)
static func sun_pass(shadow_on: bool) -> bool:
	return shadow_on and RenderingServer.get_current_rendering_method() == "gl_compatibility"


# ====================================================
# MATERIALIEN
# ====================================================
# Skin: Material-Farbe (Alpha < 1 -> durchsichtig), Leuchten samt Zusatz, Textur; scissor: Textur mit Alpha (Alpha-Test)
static func skin_material(diffuse: Color, emissive: Color, tex: Texture2D, two_sided: bool, scissor: bool, extra: float) -> ShaderMaterial:
	ensure_globals()
	var mode = "_alpha" if diffuse.a < 0.999 else ("_scissor" if scissor else "")
	var mat = ShaderMaterial.new()
	mat.shader = SKIN[mode + ("_2s" if two_sided else "")]
	mat.set_shader_parameter("albedo", diffuse)
	mat.set_shader_parameter("emission", _rgb(emissive))
	if tex != null:
		mat.set_shader_parameter("texture_albedo", tex)
	if scissor:
		mat.set_shader_parameter("alpha_ref", ALPHA_REF)
	mat.set_meta(META, extra)
	return mat

# Reflexion (armor.sdr): Material-Farbe (Alpha < 1 -> durchsichtig), Leuchten, Textur, Kugel-Map
static func reflect_material(diffuse: Color, emissive: Color, tex: Texture2D, reflect_map: Texture2D, two_sided: bool, extra: float) -> ShaderMaterial:
	ensure_globals()
	var mat = ShaderMaterial.new()
	mat.shader = REFLECT[("_alpha" if diffuse.a < 0.999 else "") + ("_2s" if two_sided else "")]
	mat.set_shader_parameter("albedo", diffuse)
	mat.set_shader_parameter("emission", _rgb(emissive))
	mat.set_shader_parameter("texture_albedo", tex)
	mat.set_shader_parameter("texture_reflect", reflect_map)
	mat.set_meta(META, extra)
	return mat

# Leuchten + Zusatz je Kanal, höchstens 1 (wie A3DCOLORVALUE::Clamp)
static func add_extra(e: Color, extra: float) -> Color:
	return Color(minf(e.r + extra, 1.0), minf(e.g + extra, 1.0), minf(e.b + extra, 1.0))

static func _rgb(c: Color) -> Vector3:
	return Vector3(c.r, c.g, c.b)


# ====================================================
# ÄLTERE IMPORTE UMSTELLEN
# ====================================================
# Figur unter root (Szene einer .ecm, Skins der Spielerfigur) auf den Licht-Teil umstellen und das Zusatz-Leuchten extra
# einrechnen -> Anzahl geänderter Flächen. Wirkt auf die geteilten Netze und Materialien (alle Instanzen der Szene).
static func prepare(root: Node, extra: float) -> int:
	if root == null:
		return 0
	ensure_globals()
	var done = {} # altes Material -> neues (geteilte Materialien nur einmal umstellen)
	return _prepare(root, extra, done)

static func _prepare(node: Node, extra: float, done: Dictionary) -> int:
	if _is_gfx(node):
		return 0
	var n = 0
	if node is MeshInstance3D and node.mesh != null:
		n += _prepare_mesh(node.mesh, extra, done)
	for child in node.get_children(true):
		n += _prepare(child, extra, done)
	return n

static func _prepare_mesh(mesh: Mesh, extra: float, done: Dictionary) -> int:
	if mesh.has_meta(META) and float(mesh.get_meta(META)) >= extra - 0.0001:
		return 0
	var n = 0
	for s in mesh.get_surface_count():
		var old: Material = mesh.surface_get_material(s)
		if old == null:
			continue
		if done.has(old):
			if done[old] != old:
				mesh.surface_set_material(s, done[old])
				n += 1
			continue
		var neu = _convert(old, extra)
		done[old] = neu if neu != null else old
		if neu != null and neu != old:
			mesh.surface_set_material(s, neu)
			n += 1
		elif neu == old:
			n += 1
	mesh.set_meta(META, extra)
	return n

# Material umstellen -> neues Material, dasselbe (geändert) oder null (bleibt)
static func _convert(old: Material, extra: float) -> Material:
	if old is ShaderMaterial and old.has_meta(META):
		var had = float(old.get_meta(META))
		if had >= extra - 0.0001:
			return null
		var ev = old.get_shader_parameter("emission")
		var e = Color(ev.x, ev.y, ev.z) if ev is Vector3 else (ev if ev is Color else Color.BLACK)
		var c = add_extra(e, extra - had)
		old.set_shader_parameter("emission", _rgb(c))
		old.set_meta(META, extra)
		return old
	if old is StandardMaterial3D:
		var m: StandardMaterial3D = old
		var e = m.emission if m.emission_enabled else Color.BLACK
		var scissor = m.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		var d = m.albedo_color
		if m.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA:
			d.a = 1.0
		var neu = skin_material(d, add_extra(e, extra), m.albedo_texture, m.cull_mode == BaseMaterial3D.CULL_DISABLED, scissor, extra)
		neu.resource_name = m.resource_name
		return neu
	if old is ShaderMaterial and old.shader != null and old.shader.resource_path == "" and "texture_reflect" in old.shader.code:
		# eingebetteter Reflexions-Shader der älteren Importe (REFLECT_SHADER, Licht von Godot)
		var code: String = old.shader.code
		var dv = old.get_shader_parameter("albedo")
		var d: Color = Color(dv.x, dv.y, dv.z, dv.w) if dv is Vector4 else (dv if dv is Color else Color.WHITE)
		if not "ALPHA = albedo.a" in code:
			d.a = 1.0
		var ev = old.get_shader_parameter("emission")
		var e = Color(ev.r, ev.g, ev.b) if ev is Color else (Color(ev.x, ev.y, ev.z) if ev is Vector3 else Color.BLACK)
		var neu = reflect_material(d, add_extra(e, extra), old.get_shader_parameter("texture_albedo"),
			old.get_shader_parameter("texture_reflect"), "cull_disabled" in code, extra)
		neu.resource_name = old.resource_name
		return neu
	return null

# Geometrie unter root als Schattenwerfer markieren (SHADOW_LAYER), ohne Effekte
static func cast_shadow(root: Node) -> void:
	if root == null or _is_gfx(root):
		return
	if root is GeometryInstance3D:
		root.layers |= SHADOW_LAYER
	for child in root.get_children(true):
		cast_shadow(child)

# Effekt-Knoten (Skript aus GFX/, z.B. CoGfx einer .ecm): eigene Materialien, bleiben
static func _is_gfx(node: Node) -> bool:
	var s = node.get_script()
	return s != null and s.resource_path.contains("/GFX/")
