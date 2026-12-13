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
#   open_group(Gruppe)          Paket einer Gruppe aus der Leiste EXPORT (X2: PACK_DIR/<Gruppe>.fwgx, GROUPS) -> FwGfxPack,
#                               einmal geöffnet und behalten; null wenn es fehlt, unlesbar ist oder die Erweiterung fehlt
#                               (Grund: group_error(Gruppe)). close_groups() vergisst sie (neuer Export im Editor).
#   new_manager()               Effekt-Manager einer Welt (C1, FwGfxManager in rust/src/manager.rs) mit den Paketen aus
#                               open_group; null ohne Erweiterung. Abspielen über Griffnummern (play / play_on_node /
#                               play_on_bone, set_once, set_life, fade_out, stop, alive ...), siehe manager.rs
#   prepare(Manager, GfxPath[, Vorrat, Texturen])  Vorlage vorbereiten: Materialien wie bei spawn, Vorrat an Netzen
#                               -> false, wenn die GFX nicht nativ geht (nicht im Paket oder eine Textur fehlt - dann
#                               spielt der Aufrufer die Knoten-Szene)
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
const MANAGER = "FwGfxManager"
const PACK_DIR = "res://ECM_Import/GFX_Pakete" # schreibt Export/client_gfx.gd, kommt ins Daten-Paket
const PACK_EXT = "fwgx"
const GROUPS = ["fertigkeiten", "uebrige"]
const Parser = preload("../GFX/gfx_parser.gd")
const Sources = preload("../GFX/gfx_sources.gd")

static var _shaders = {} # "add|z" -> Shader
static var _materials = {} # Hash des Kompilats -> [ShaderMaterial je Element]
static var _groups = {} # Gruppe -> FwGfxPack oder Text (warum nicht)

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

static func group_path(group: String) -> String:
	return PACK_DIR.path_join("%s.%s" % [group, PACK_EXT])

static func open_group(group: String) -> RefCounted:
	if not _groups.has(group):
		var path = group_path(group)
		if not ClassDB.class_exists(PACK):
			_groups[group] = "native Laufzeit nicht geladen"
		elif not FileAccess.file_exists(path):
			_groups[group] = path + " fehlt (Leiste EXPORT, Schritt GFX-Pakete)"
		else:
			var pack: RefCounted = ClassDB.instantiate(PACK)
			if pack.open(FileAccess.get_file_as_bytes(path)):
				_groups[group] = pack
				if str(pack.error()) != "":
					push_warning("%s: %s" % [path, pack.error()])
			else:
				_groups[group] = "%s: %s" % [path, pack.error()]
	return _groups[group] if _groups[group] is RefCounted else null

static func group_error(group: String) -> String:
	var g = _groups.get(group, "")
	return g if g is String else str(g.error())

static func close_groups() -> void:
	_groups.clear()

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
		var infos = []
		for i in player.element_count():
			infos.append(player.element_info(i))
		mats = element_materials(infos, textures, false)
		_materials[key] = mats
	for i in mats.size():
		player.set_element_material(i, mats[i])
	player.scale = Vector3.ONE * player.default_scale()
	return player

# Ein Material je Element (element_info: Textur, Mischmodus, Tiefentest, SrcBlend ONE, Zeichenrang); strict: fehlt eine
# Textur, [] (der Manager spielt die GFX dann nicht)
static func element_materials(infos: Array, textures: Callable = Callable(), strict: bool = false) -> Array:
	var mats = []
	var cache = {}
	for info in infos:
		var mat = ShaderMaterial.new()
		mat.shader = shader(info["blend_add"], info["z_off"])
		var tex_path = str(info["texture"])
		if tex_path != "":
			if not cache.has(tex_path):
				cache[tex_path] = textures.call(tex_path) if textures.is_valid() else Sources.texture(tex_path)
			if cache[tex_path] != null:
				mat.set_shader_parameter("TexFile", cache[tex_path])
			elif strict:
				return []
		if info["src_one"]:
			mat.set_shader_parameter(Parser.SRC_ONE, true)
		mat.render_priority = int(info["priority"])
		mats.append(mat)
	return mats

static func new_manager() -> Node3D:
	if not ClassDB.class_exists(MANAGER):
		return null
	var m: Node3D = ClassDB.instantiate(MANAGER)
	m.name = "Effekte nativ"
	for g in GROUPS:
		var pack = open_group(g)
		if pack != null:
			m.add_pack(pack)
	return m

static func prepare(manager: Node3D, gfx_path: String, count: int = 0, textures: Callable = Callable()) -> bool:
	if manager == null:
		return false
	if not manager.is_prepared(gfx_path):
		var infos: Array = manager.element_infos(gfx_path)
		if infos.is_empty():
			return false
		var mats = element_materials(infos, textures, true)
		if mats.is_empty():
			return false
		manager.set_materials(gfx_path, mats)
	if count > 0:
		manager.reserve(gfx_path, count)
	return true
