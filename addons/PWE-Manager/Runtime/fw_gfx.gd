@tool
extends RefCounted

# ====================================================
# Anbindung der nativen GFX-Laufzeit (Performance-Fahrplan 3, N2 Durchstich; rust/src, Klassen FwGfxRuntime / FwGfxPlayer)
# ====================================================
#   available()                 Erweiterung geladen?
#   compile_text(Text)          .gfx-Text -> {ok, data (Kompilat), problems, notes, elements}
#   compile_path(GfxPath)       dasselbe für eine GFX der Spieldaten (Pfad relativ zu gfx\, gfx_sources.gd), dazu "path"
#   spawn(Kompilat[, Texturen]) -> FwGfxPlayer (MeshInstance3D) mit Materialien und Scale = DedaultScale; null wenn die
#                               Erweiterung fehlt oder das Kompilat nicht lesbar ist. GFX-Alpha: player.alpha (mal
#                               DefaultAlpha, rechnet der Player in die Vertex-Farbe)
#   open_pack(Bytes)            Paket übersetzter GFX (X1, Format in rust/src/pack.rs) -> FwGfxPack (count, has, paths,
#                               textures, error); null wenn die Erweiterung fehlt
#   spawn_from_pack(Paket, GfxPath[, Texturen])  wie spawn für eine GFX aus dem Paket (Pfad wie unter gfx\, Groß / klein
#                               und \ / egal); null wenn sie nicht im Paket ist
#   release()                   Shader und Materialien freigeben (Weltwechsel, Ende)
# Materialien: ein fester Shader je Mischmodus (additiv / Alpha) und Tiefentest, durch dieselben Nachbearbeitungen wie die
# Knoten-GFX (gfx_parser.gd add_gfx_alpha: GFX_Alpha, SrcBlend ONE, Pixel-Shader-Platz, sRGB-Mischen unter Vulkan, Nebel
# nach Schwarz) - so zeigen Knoten und native Laufzeit dieselben Farben. Je Element ein ShaderMaterial (Textur, Src_One,
# Zeichenrang wie gfx_parser.gd element_priority), geteilt von allen Kopien derselben GFX (GFX_Alpha bleibt 1). Die Farbe
# kommt als Vertex-Farbe (RGBA8) mal UV2.x (Helligkeit über 1).
# Texturen: Callable(TexFile) -> Texture2D; Standard gfx_sources.gd (Spieldaten, wie die Knoten-GFX).
# ====================================================

const RUNTIME = "FwGfxRuntime"
const PLAYER = "FwGfxPlayer"
const PACK = "FwGfxPack"
const Parser = preload("../GFX/gfx_parser.gd")
const Sources = preload("../GFX/gfx_sources.gd")

static var _shaders = {} # "add|z" -> Shader
static var _materials = {} # Hash des Kompilats -> [ShaderMaterial je Element]

const SHADER = """shader_type spatial;
render_mode %s, depth_draw_opaque, cull_disabled, unshaded%s;

// Native Decals (addons/PWE-Manager/Runtime/fw_gfx.gd): Ecken, Bildkoordinaten und Farbe rechnet FwGfxPlayer
uniform sampler2D TexFile;

void fragment() {
	vec4 tex_color = texture(TexFile, UV);
	tex_color *= vec4(COLOR.rgb * UV2.x, COLOR.a);
	ALBEDO = tex_color.rgb;
	ALPHA = tex_color.a;
}
"""


static func available() -> bool:
	return ClassDB.class_exists(PLAYER)

static func compile_text(text: String) -> Dictionary:
	if not ClassDB.class_exists(RUNTIME):
		return {"ok": false, "data": PackedByteArray(), "problems": PackedStringArray(["native Laufzeit nicht geladen"]),
			"notes": PackedStringArray(), "elements": 0}
	return ClassDB.class_call_static(RUNTIME, "compile_gfx", text)

static func compile_path(gfx_path: String) -> Dictionary:
	var file = Sources.gfx_file(gfx_path)
	if file == "":
		return {"ok": false, "data": PackedByteArray(), "problems": PackedStringArray(["GFX nicht in den Spieldaten"]),
			"notes": PackedStringArray(), "elements": 0, "path": ""}
	var r = compile_text("\n".join(Parser._decoder().read_lines(file)))
	r["path"] = file
	return r

# Fester Shader (aus dem gemeinsamen Vorrat der GFX-Shader)
static func shader(blend_add: bool, z_off: bool) -> Shader:
	var key = "%s|%s" % [blend_add, z_off]
	if not _shaders.has(key):
		var code = SHADER % ["blend_add" if blend_add else "blend_mix", ", depth_test_disabled" if z_off else ""]
		_shaders[key] = Parser.shared_shader(Parser.add_gfx_alpha(code))
	return _shaders[key]

static func release() -> void:
	_shaders.clear()
	_materials.clear()

static func spawn(data: PackedByteArray, textures: Callable = Callable()) -> Node3D:
	if not available():
		return null
	var player: Node3D = ClassDB.instantiate(PLAYER)
	if not player.load_program(data):
		push_warning("Native GFX: " + str(player.error()))
		player.free()
		return null
	return _dress(player, "%d_%d" % [hash(data), data.size()], textures)

static func open_pack(data: PackedByteArray) -> RefCounted:
	if not ClassDB.class_exists(PACK):
		return null
	var pack: RefCounted = ClassDB.instantiate(PACK)
	pack.open(data)
	return pack

static func spawn_from_pack(pack: RefCounted, gfx_path: String, textures: Callable = Callable()) -> Node3D:
	if pack == null or not available():
		return null
	var player: Node3D = ClassDB.instantiate(PLAYER)
	if not player.load_from_pack(pack, gfx_path):
		player.free()
		return null
	return _dress(player, "%d:%s" % [pack.get_instance_id(), gfx_path.replace("\\", "/").to_lower()], textures)

# Materialien (je GFX einmal, von allen Kopien geteilt) und DedaultScale
static func _dress(player: Node3D, key: String, textures: Callable) -> Node3D:
	var mats: Array = _materials.get(key, [])
	if mats.size() != player.element_count():
		mats = []
		var cache = {}
		for i in player.element_count():
			var info: Dictionary = player.element_info(i)
			var mat = ShaderMaterial.new()
			mat.shader = shader(info["blend_add"], info["z_off"])
			var tex_path = str(info["texture"])
			if tex_path != "":
				if not cache.has(tex_path):
					cache[tex_path] = textures.call(tex_path) if textures.is_valid() else Sources.texture(tex_path)
				if cache[tex_path] != null:
					mat.set_shader_parameter("TexFile", cache[tex_path])
			if info["src_one"]:
				mat.set_shader_parameter(Parser.SRC_ONE, true)
			mat.render_priority = int(info["priority"])
			mats.append(mat)
		_materials[key] = mats
	for i in mats.size():
		player.set_element_material(i, mats[i])
	player.scale = Vector3.ONE * player.default_scale()
	return player
