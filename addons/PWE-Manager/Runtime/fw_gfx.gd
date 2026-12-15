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
#                               spielt der Aufrufer die Knoten-Szene). Lichter (130, G8a) legt der Manager selbst an.
#   release()                   Shader und Materialien freigeben (Weltwechsel, Ende)
#   nativize_tree(Wurzel, native)  native GFX eines Baums gegen Platzhalter tauschen (C1d, fw_gfx_slot.gd): jede GFX-Wurzel
#                               mit Pfad (gfx_path_of), für die native.call(Pfad) true sagt -> Anzahl getauschter
#   nativize_scene(Szene, native)  dasselbe für eine PackedScene (neu gepackt; ohne native GFX dieselbe Szene)
# Materialien: ein fester Shader je Mischmodus (additiv / Alpha / Warp) und Tiefentest, durch dieselben Nachbearbeitungen wie die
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
const Slot = preload("fw_gfx_slot.gd")
const IMPORT_GFX_DIR = "res://ECM_Import/gfx/" # importierte GFX-Szenen (Karten-Effekte), wie gfx_refresh.gd
const GFX_PATH_META = &"gfx_path" # CoGfx (ecm_cogfx.gd): GfxPath der GFX
const PARAM_NODE = "CoGfx_Param" # Blitz-Endpunkte an Haken (ecm_cogfx_param.gd): bleibt Knoten-GFX

static var _shaders = {} # "add|z" -> Shader
static var _materials = {} # Hash des Kompilats -> [ShaderMaterial je Element]
static var _mat_cache = {} # "add|z|one|Rang|Textur" -> ShaderMaterial: gleiche Materialien über alle GFX (C3: ein Bündel je Material)
static var _warm = [] # je Shader-Variante ein Material mit weißer Textur (warm_materials)
static var _groups = {} # Gruppe -> FwGfxPack oder Text (warum nicht)

const SHADER = """shader_type spatial;
render_mode %s, depth_draw_opaque, cull_disabled, unshaded%s;

// Native Decals (addons/PWE-Manager/Runtime/fw_gfx.gd): Ecken, Bildkoordinaten und Farbe rechnet FwGfxPlayer
uniform sampler2D TexFile;
%s
void fragment() {
	vec4 tex_color = texture(TexFile, UV);
%s}
"""
const COLOR_OUT = "\ttex_color *= vec4(COLOR.rgb * UV2.x, COLOR.a);\n\tALBEDO = tex_color.rgb;\n\tALPHA = tex_color.a;\n"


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

# Fester Shader (aus dem gemeinsamen Vorrat der GFX-Shader). warp: Hitzeflimmern wie die Knoten-GFX (gfx_parser.gd
# warp_fragment: die Textur verschiebt das Bild dahinter, Stärke = Alpha der Vertex-Farbe; immer Alpha-Mischen)
static func shader(blend_add: bool, z_off: bool, warp: bool = false) -> Shader:
	var key = "%s|%s|%s" % [blend_add and not warp, z_off, warp]
	if not _shaders.has(key):
		var code = SHADER % ["blend_add" if blend_add and not warp else "blend_mix", ", depth_test_disabled" if z_off else "",
			Parser.WARP_UNIFORM if warp else "", Parser.warp_fragment("tex_color", "COLOR.a") if warp else COLOR_OUT]
		_shaders[key] = Parser.shared_shader(Parser.add_gfx_alpha(code))
	return _shaders[key]

static func release() -> void:
	_shaders.clear()
	_materials.clear()
	_mat_cache.clear()
	_warm.clear()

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

# Ein Material je Element (element_info: Textur, Mischmodus, Tiefentest, SrcBlend ONE, Zeichenrang); gleiche Werte = dasselbe
# Material über alle GFX (C3: der Manager zeichnet je Material ein Bündel). strict: fehlt eine Textur, [] (der Manager spielt
# die GFX dann nicht)
static func element_materials(infos: Array, textures: Callable = Callable(), strict: bool = false) -> Array:
	var mats = []
	var cache = {}
	for info in infos:
		var tex_path = str(info["texture"])
		var warp = bool(info.get("warp", false))
		var key = "%s|%s|%s|%d|%s|%s" % [info["blend_add"], info["z_off"], info["src_one"], int(info["priority"]),
			tex_path.replace("\\", "/").to_lower(), warp]
		if _mat_cache.has(key):
			mats.append(_mat_cache[key])
			continue
		var mat = ShaderMaterial.new()
		mat.shader = shader(info["blend_add"], info["z_off"], warp)
		if info["src_one"]:
			mat.set_shader_parameter(Parser.SRC_ONE, true)
		mat.render_priority = int(info["priority"])
		mats.append(mat)
		if tex_path != "":
			if not cache.has(tex_path):
				cache[tex_path] = textures.call(tex_path) if textures.is_valid() else Sources.texture(tex_path)
			if cache[tex_path] == null:
				if strict:
					return []
				continue # ohne Textur nicht teilen (eine spätere Quelle findet sie vielleicht)
			mat.set_shader_parameter("TexFile", cache[tex_path])
		_mat_cache[key] = mat
	return mats

# Feste Shader-Menge (C3): je Variante (additiv / Alpha / Warp, mit / ohne Tiefentest) ein Material mit weißer Textur - zum
# Vorwärmen (FwGfxManager.warm zeichnet damit ein Bild lang je ein kleines Viereck über den Bündel-Weg: gleicher Shader,
# gleicher Netz-Aufbau, also dieselben Pipelines wie jede native GFX)
static func warm_materials() -> Array:
	if _warm.is_empty():
		var img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
		img.fill(Color.WHITE)
		var tex = ImageTexture.create_from_image(img)
		for v in [[false, false], [true, false], [false, true]]: # [additiv, Warp]
			for z in [false, true]:
				var mat = ShaderMaterial.new()
				mat.shader = shader(v[0], z, v[1])
				mat.set_shader_parameter("TexFile", tex)
				_warm.append(mat)
	return _warm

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
		if not manager.has(gfx_path):
			return false
		var infos: Array = manager.element_infos(gfx_path) # leer: nur Lichter (G8a), keine Materialien nötig
		var mats = element_materials(infos, textures, true)
		if mats.is_empty() and not infos.is_empty():
			return false
		manager.set_materials(gfx_path, mats)
	if count > 0:
		manager.reserve(gfx_path, count)
	return true

# GfxPath einer GFX-Wurzel: Meta gfx_path (CoGfx, ecm_cogfx.gd) bzw. Instanz einer importierten GFX-Szene
# (ECM_Import/gfx/<Pfad>.scn); "" = keine
static func gfx_path_of(n: Node) -> String:
	var p = str(n.get_meta(GFX_PATH_META, ""))
	if p == "" and n.scene_file_path.begins_with(IMPORT_GFX_DIR):
		p = n.scene_file_path.substr(IMPORT_GFX_DIR.length()).get_basename() + ".gfx"
	return p

# Native GFX unter root gegen Platzhalter tauschen (Performance-Fahrplan 3, C1d): jede GFX-Wurzel mit Pfad, für die
# native.call(Pfad) true sagt (der Aufrufer bereitet sie dabei vor, attack_fx.gd native), ohne GfxParam-Knoten und nicht
# selbst Teil einer anderen GFX (Unter-GFX eines Containers), wird ein fw_gfx_slot.gd mit Name, Lage, Sichtbarkeit, Metas,
# Besitzer, Tempo (Play_Speed) und Alpha der alten; die alte ist danach frei. -> Anzahl getauschter
static func nativize_tree(root: Node, native: Callable) -> int:
	if root == null or not native.is_valid():
		return 0
	var n = 0
	for c in root.find_children("*", "Node3D", true, false):
		if not is_instance_valid(c) or c.get_script() == Slot:
			continue # Teil einer schon getauschten GFX bzw. schon ein Platzhalter
		var p = gfx_path_of(c)
		if p == "" or c.get_node_or_null(PARAM_NODE) != null or _inside_gfx(c, root) or not native.call(p):
			continue
		_swap(c, p)
		n += 1
	return n

# Szene mit nativen GFX -> neu gepackte Szene mit Platzhaltern; ohne (oder Fehler beim Packen) dieselbe Szene. Prüft erst den
# Zustand der Szene (ohne zu instanzieren)
static func nativize_scene(packed: PackedScene, native: Callable) -> PackedScene:
	if packed == null or not native.is_valid() or not _scene_has_native(packed, native):
		return packed
	var root = packed.instantiate()
	var out = packed
	if nativize_tree(root, native) > 0:
		var neu = PackedScene.new()
		if neu.pack(root) == OK:
			out = neu
	root.free()
	return out

static func _scene_has_native(packed: PackedScene, native: Callable) -> bool:
	var st = packed.get_state()
	if st == null:
		return false
	var want = "metadata/" + str(GFX_PATH_META)
	for i in st.get_node_count():
		var inst = st.get_node_instance(i)
		if inst != null and inst.resource_path.begins_with(IMPORT_GFX_DIR):
			if native.call(inst.resource_path.substr(IMPORT_GFX_DIR.length()).get_basename() + ".gfx"):
				return true
		for k in st.get_node_property_count(i):
			if st.get_node_property_name(i, k) == want and native.call(str(st.get_node_property_value(i, k))):
				return true
	return false

# Liegt n in einer anderen GFX (Datei-Knoten gfx_data_node.gd bzw. GFX mit Pfad zwischen n und root)?
static func _inside_gfx(n: Node, root: Node) -> bool:
	var p = n.get_parent()
	while p != null and p != root:
		if gfx_path_of(p) != "" or "Play_Speed" in p:
			return true
		p = p.get_parent()
	return false

static func _swap(old: Node3D, path: String) -> Node3D:
	var s: Node3D = Slot.new()
	s.gfx_path = path
	var sp = old.get("Play_Speed")
	var al = old.get("Alpha")
	s.speed = float(sp) if sp != null else 1.0
	s.alpha = float(al) if al != null else 1.0
	s.transform = old.transform
	s.visible = old.visible
	for m in old.get_meta_list():
		s.set_meta(m, old.get_meta(m))
	s.set_meta(GFX_PATH_META, path)
	var parent = old.get_parent()
	var idx = old.get_index()
	var own = old.owner
	s.name = old.name
	parent.remove_child(old)
	old.free()
	parent.add_child(s)
	parent.move_child(s, idx)
	if own != null:
		s.owner = own
	return s
