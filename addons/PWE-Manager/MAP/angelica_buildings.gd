@tool
extends RefCounted

# ====================================================
# Gebäude einer Map (litmodels\<map>\<teil>\litmodel_<n>.bmd, A3DLitModel) -> Godot.
# .bmd (AFile "MOXB"): Gebäudeversion (ab 0x80000001 mit Flag "nur Kollision"), dann das LitModel
# (A3DLitModel::Load 0x10000002): Skalierung, Richtung, Oben, Position und die Meshes
# (A3DLitMesh::Load 0x10000002 - 0x10000006): Name, Textur, Vertices (Position, Farbe, UV),
# WORD-Indizes, Normalen, Vertexfarben Tag / Nacht (vorberechnetes Licht), AABB, Material
# (2Sided). Danach die Kollisions-Hüllen (CELBrushBuilding::Load): Anzahl, je Hülle die Liste ihrer Meshes, dann je Hülle
# ein CCDBrush (Format wie die map.bht des Servers, Server/brushes.gd read_brush) in Welt-Koordinaten der Map - daraus baut
# das Original die Kollision der Gebäude (CECOrnament / CECBrushMan), auch für Gebäude "nur Kollision". read_hulls liest
# nur diese (Meshes übersprungen, ohne die Vertices zu lesen).
# Nur die Gebäude, die die Map nennt (.ecbsd, angelica_world.gd), wie im Spiel; ohne Szenen-Datei
# alle im Ordner.
# Jedes Gebäude trägt seine Weltlage selbst (A3DLitModel::UpdateAbsoluteTM):
#   Scaling(Scale) * TransformMatrix(Dir, Up, Pos), Z = Dir, X = Up x Z, Y = Z x X
# Je Gebäude ein MeshInstance3D "litmodel_<n>" unter einem Node je Teilordner, alle zusammen in
# <map>_buildings.scn (binär). Material je Textur und Seitigkeit geteilt (angelica_litmodel.gdshader
# bzw. _2s). Vertexfarben Tag als COLOR, Nacht als CUSTOM0 (RGBA8; der Shader blendet nach dem Tag-Nacht-Faktor über,
# A3DLitModelRender::SetDNFactor, Licht-Fahrplan L2). Gebäude nur für die Kollision bleiben weg. Koordinaten wie in Angelica, Dreiecke
# umgedreht wie bei den Modellen (angelica_model_reader.gd).
# ====================================================

const SHADER = preload("../ECM/angelica_litmodel.gdshader")
const Brushes = preload("../Server/brushes.gd")
const SHADER_2SIDED = preload("../ECM/angelica_litmodel_2s.gdshader")
const BUILDING_FLAGS_VERSION = 0x80000001
const MESH_VERSIONS = [0x10000002, 0x10000003, 0x10000004, 0x10000005, 0x10000006, 0x10000100]
const MESH_LIGHTMAP_VERSION = 0x10000100
# Nachtfarben in CUSTOM0: die drei Bytes als Bitmuster eines Floats (R_FLOAT; pack_night). Godots Compatibility-Renderer liest
# gepackte Zusatzkanäle nur zum Teil (gemessen: RGBA8 nur Rot, Halbfloat RGBA nur Rot und Grün - nachts rote Bäume); ein
# Float kommt in beiden Renderern unverändert an. Das vierte Byte 0x3F hält den Float im Normalbereich (kein NaN / Denormal).
const NIGHT_FORMAT = Mesh.ARRAY_CUSTOM_R_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
const NIGHT_TAG = 0x3F
# Gebäude-Kollision vorab (Performance-Fahrplan P2b): der Map-Import speichert sie als <map><COLLISION_SUFFIX> neben die
# Map-Szene, der Client lädt sie statt sie bei jedem Betreten aus den Hüllen zu rechnen (s9 3,1 s, s31 2,1 s)
const COLLISION_SUFFIX = "_collision.res"
const COLLISION_STAMP_META = "collision_code"
static var _collision_stamp = ""

var importer # ecm_importer.gd
var _builder = null
var _materials = {}


func _init(p_importer) -> void:
	importer = p_importer
	_builder = importer.new_builder()

func _warn(msg: String) -> void:
	importer.warn(msg)


# ====================================================
# LESEN
# ====================================================
# .bmd -> {collide_only, scale, dir, up, pos, meshes: [{name, texture, two_sided, positions,
# normals, uvs, colors, indices}]} oder {"error"}
func read_bmd(path: String) -> Dictionary:
	var b = importer.files.get_bytes(path)
	if b.size() < 64 or b.slice(0, 4).get_string_from_ascii() != "MOXB":
		return {"error": path.get_file() + ": keine Gebäude-Datei"}
	var p = 4
	var out = {"collide_only": false}
	if b.decode_u32(p) >= BUILDING_FLAGS_VERSION:
		out["collide_only"] = b[p + 4] != 0
		p += 5
	var ver = b.decode_u32(p)
	if ver != 0x10000001 and ver != 0x10000002:
		return {"error": path.get_file() + ": LitModel-Version 0x%x wird nicht unterstützt" % ver}
	p += 4
	var v = []
	for k in 4:
		v.append(Vector3(b.decode_float(p), b.decode_float(p + 4), b.decode_float(p + 8)))
		p += 12
	out["scale"] = v[0]
	out["dir"] = v[1]
	out["up"] = v[2]
	out["pos"] = v[3]
	var meshes = []
	var n = b.decode_s32(p)
	p += 4
	for i in n:
		var m = _read_mesh(b, p)
		if m.has("error"):
			return {"error": path.get_file() + ": Mesh " + str(i) + ": " + m["error"]}
		p = m["end"]
		meshes.append(m)
	out["meshes"] = meshes
	return out

# Stand des Codes, der die Kollision baut (MD5 über dieses Skript und Server/brushes.gd): eine gespeicherte Kollision mit
# anderem Stand rechnet der Client neu
static func collision_stamp() -> String:
	if _collision_stamp == "" and OS.has_feature("template"):
		_collision_stamp = "export" # exportiertes Spiel ohne Quelltext (world_screen.gd nimmt die gespeicherte Kollision)
	if _collision_stamp == "":
		var ctx = HashingContext.new()
		ctx.start(HashingContext.HASH_MD5)
		var own: Script = load("res://addons/PWE-Manager/MAP/angelica_buildings.gd")
		var br: Script = Brushes
		for p in [own.resource_path, br.resource_path]:
			ctx.update(FileAccess.get_file_as_bytes(p))
		_collision_stamp = ctx.finish().hex_encode()
	return _collision_stamp

# Kollision der Gebäude einer Map als Form (Dreiecke beider Seiten) mit Meta buildings / hulls / errors / source und dem
# Stand des Codes -> ConcavePolygonShape3D, null ohne Gebäude-Liste bzw. ohne Dreiecke
func collision_shape(map_name: String) -> ConcavePolygonShape3D:
	var r = collision_faces(map_name)
	if (r["faces"] as PackedVector3Array).is_empty():
		return null
	var shape = ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(r["faces"])
	for k in ["buildings", "hulls", "errors"]:
		shape.set_meta(k, r[k])
	shape.set_meta("source", "Gebäude")
	shape.set_meta(COLLISION_STAMP_META, collision_stamp())
	return shape

# Kollision der Gebäude einer Map wie CECOrnament / CECBrushMan: die Hüllen aller Gebäude, die die Map nennt (.ecbsd, auch
# "nur Kollision", z.B. die Höhlenwände von s11), als Dreiecke (Server/brushes.gd triangles, beide Seiten nutzen) ->
# {faces: PackedVector3Array, buildings, hulls, errors: []}. Ohne Gebäude-Liste: faces leer (Aufrufer nimmt die map.bht)
func collision_faces(map_name: String) -> Dictionary:
	var out = {"faces": PackedVector3Array(), "buildings": 0, "hulls": 0, "errors": []}
	var trn = importer.find_game_file("maps/%s/%s.trn2" % [map_name, map_name])
	var dir = importer.find_game_dir("litmodels/" + map_name)
	if trn == "" or dir == "":
		out["errors"].append("maps/%s oder litmodels/%s fehlt" % [map_name, map_name])
		return out
	var world = load(get_script().resource_path.get_base_dir().path_join("angelica_world.gd")).new(importer)
	var list = world.building_files(trn)
	if list == null:
		out["errors"].append(map_name + ": keine Gebäude-Liste (.ecwld / .ecbsd)")
		return out
	for rel in list:
		var h = read_hulls(dir.path_join(str(rel).replace("\\", "/")))
		if h is Dictionary:
			out["errors"].append(h["error"])
			continue
		out["buildings"] += 1
		out["hulls"] += h.size()
		for br in h:
			out["faces"].append_array(Brushes.triangles(br))
	return out

# Kollisions-Hüllen eines Gebäudes -> [Brush] (Server/brushes.gd Form; leer ohne Hüllen) oder {"error"}
func read_hulls(path: String) -> Variant:
	var b = importer.files.get_bytes(path)
	return hulls_of(b, path.get_file())

static func hulls_of(b: PackedByteArray, label: String = "") -> Variant:
	if b.size() < 64 or b.slice(0, 4).get_string_from_ascii() != "MOXB":
		return {"error": label + ": keine Gebäude-Datei"}
	var p = 4
	if b.decode_u32(p) >= BUILDING_FLAGS_VERSION:
		p += 5
	var ver = b.decode_u32(p)
	if ver != 0x10000001 and ver != 0x10000002:
		return {"error": label + ": LitModel-Version 0x%x wird nicht unterstützt" % ver}
	p += 4 + 48
	var n = b.decode_s32(p)
	p += 4
	for i in n:
		p = _mesh_end(b, p)
		if p < 0:
			return {"error": label + ": Mesh %d nicht lesbar" % i}
	if p + 4 > b.size():
		return [] # alte Gebäude ohne Hüllen
	var hulls = b.decode_s32(p)
	p += 4
	if hulls < 0 or hulls > 100000:
		return {"error": label + ": %d Hüllen?" % hulls}
	for i in hulls: # Meshes je Hülle (für das Ausblenden im Editor)
		if p + 4 > b.size():
			return {"error": label + ": Hüllen-Liste zu kurz"}
		p += 4 + maxi(0, b.decode_s32(p)) * 4
	var out = []
	for i in hulls:
		var r = Brushes.read_brush(b, p)
		if r[0] == null:
			return {"error": label + ": Hülle %d zu kurz" % i}
		out.append(r[0])
		p = r[1]
	return out

# Ende eines A3DLitMesh ab p ohne die Daten zu lesen (gleiche Rechnung wie _read_mesh), -1 bei Fehler
static func _mesh_end(b: PackedByteArray, p: int) -> int:
	if p + 336 > b.size():
		return -1
	var ver = b.decode_u32(p)
	if not ver in MESH_VERSIONS:
		return -1
	var nv = b.decode_s32(p + 324)
	var nf = b.decode_s32(p + 328)
	p += 332
	var extra = false
	if ver == 0x10000006:
		extra = b[p] != 0
		p += 1
	var vsize = 28 if ver <= 0x10000003 else 24
	p += nv * vsize + nf * 6 + nv * 12 + (0 if ver == 0x10000002 else nv * 8) + (nv * 8 if extra else 0) + 48
	if nv < 0 or nf < 0 or p > b.size():
		return -1
	if ver >= 0x10000005:
		var e = b.find(0, p)
		if e < 0 or e + 70 > b.size():
			return -1
		p = e + 1 + 64 + 4 + 1
	if ver == MESH_LIGHTMAP_VERSION:
		p += nv * 8
	return p

func _read_mesh(b: PackedByteArray, p: int) -> Dictionary:
	if p + 336 > b.size():
		return {"error": "Datei zu kurz"}
	var ver = b.decode_u32(p)
	if not ver in MESH_VERSIONS:
		return {"error": "Version 0x%x wird nicht unterstützt" % ver}
	var m = {"name": _cstr(b, p + 4, 64), "texture": _cstr(b, p + 68, 256), "two_sided": false}
	var nv = b.decode_s32(p + 324)
	var nf = b.decode_s32(p + 328)
	p += 332
	var extra = false
	if ver == 0x10000006:
		extra = b[p] != 0
		p += 1
	# A3DLVERTEX (x, y, z, diffuse, specular, tu, tv) bzw. A3DLMVERTEX_WITHOUTNORMAL (pos, diffuse, u, v)
	var vsize = 28 if ver <= 0x10000003 else 24
	var need = p + nv * vsize + nf * 6 + nv * 12 + (0 if ver == 0x10000002 else nv * 8) + (nv * 8 if extra else 0) + 48
	if nv < 0 or nf < 0 or need > b.size():
		return {"error": "Datei zu kurz"}
	var vf = b.slice(p, p + nv * vsize).to_float32_array()
	var vb = b.slice(p, p + nv * vsize)
	p += nv * vsize
	var ib = b.slice(p, p + nf * 6)
	p += nf * 6
	var nf32 = b.slice(p, p + nv * 12).to_float32_array()
	p += nv * 12
	var cb: PackedByteArray # Tagfarben je Vertex (A3DCOLOR, ARGB)
	var cbn: PackedByteArray # Nachtfarben (A3DCOLOR, ARGB; ältestes Format ohne: wie Tag)
	var c_stride = 4
	var c_off = 0
	if ver == 0x10000002:
		cb = vb # A3DLitMesh::Load: Tagfarbe = diffuse des Vertex
		c_stride = vsize
		c_off = 12
	else:
		cb = b.slice(p, p + nv * 4)
		cbn = b.slice(p + nv * 4, p + nv * 8)
		p += nv * 8 # Tag + Nacht
	if extra:
		p += nv * 8 # zusätzliche Tag- / Nachtfarben (nicht genutzt)
	p += 48 # AABB
	if ver >= 0x10000005:
		# A3DMaterial::Load (binär): "MATERIAL: <Name>\0", Ambient, Diffuse, Emissive, Specular, Power, 2Sided
		var e = b.find(0, p)
		if e < 0 or e + 70 > b.size():
			return {"error": "Material nicht lesbar"}
		p = e + 1 + 64 + 4
		m["two_sided"] = b[p] != 0
		p += 1
	if ver == MESH_LIGHTMAP_VERSION:
		p += nv * 8 # Lightmap-Koordinaten (nicht genutzt)
	m["end"] = p

	var stride = vsize / 4
	var uv_off = 5 if vsize == 28 else 4
	var positions = PackedVector3Array()
	var normals = PackedVector3Array()
	var uvs = PackedVector2Array()
	var colors = PackedColorArray()
	var night = PackedByteArray() # RGB + NIGHT_TAG je Vertex (CUSTOM0 als Float, pack_night)
	positions.resize(nv)
	normals.resize(nv)
	uvs.resize(nv)
	colors.resize(nv)
	night.resize(nv * 4)
	for i in nv:
		var k = i * stride
		positions[i] = Vector3(vf[k], vf[k + 1], vf[k + 2])
		uvs[i] = Vector2(vf[k + uv_off], vf[k + uv_off + 1])
		normals[i] = Vector3(nf32[i * 3], nf32[i * 3 + 1], nf32[i * 3 + 2])
		var c = cb.decode_u32(i * c_stride + c_off)
		colors[i] = Color8((c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF)
		var cn = cbn.decode_u32(i * 4) if not cbn.is_empty() else c
		night[i * 4] = (cn >> 16) & 0xFF
		night[i * 4 + 1] = (cn >> 8) & 0xFF
		night[i * 4 + 2] = cn & 0xFF
		night[i * 4 + 3] = NIGHT_TAG
	# WORD-Indizes, Dreiecke umgedreht (gespiegelte Koordinaten)
	var indices = PackedInt32Array()
	indices.resize(nf * 3)
	for t in nf:
		var a = ib.decode_u16(t * 6)
		var c1 = ib.decode_u16(t * 6 + 2)
		var c2 = ib.decode_u16(t * 6 + 4)
		if a >= nv or c1 >= nv or c2 >= nv:
			return {"error": "Index außerhalb der Vertices"}
		indices[t * 3] = a
		indices[t * 3 + 1] = c2
		indices[t * 3 + 2] = c1
	m["positions"] = positions
	m["normals"] = normals
	m["uvs"] = uvs
	m["colors"] = colors
	m["night"] = night
	m["indices"] = indices
	return m

func _cstr(b: PackedByteArray, at: int, n: int) -> String:
	var s = b.slice(at, at + n)
	var e = s.find(0)
	return importer.files.decode_gbk(s.slice(0, e) if e >= 0 else s)


# ====================================================
# BAUEN
# ====================================================
# Gebäude der Map -> Szene scene_path. only: Pfade relativ zu litmodels\<map>\, die die Map nennt
# (angelica_world.gd building_files), null = alle im Ordner. {"scene", "count", "skipped",
# "unused"}; "scene" fehlt, wenn die Map keine Gebäude hat
func build(map_name: String, scene_path: String, only = null) -> Dictionary:
	var dir = importer.find_game_dir("litmodels/" + map_name)
	if dir == "":
		return {"count": 0, "skipped": 0, "unused": 0}
	var files = []
	_collect(dir, files)
	var unused = 0
	if only != null:
		var wanted = {}
		for rel in only:
			wanted[rel.replace("\\", "/").to_lower()] = true
		var all_files = files
		files = all_files.filter(func(f): return wanted.has(f.substr(dir.length() + 1).to_lower()))
		unused = all_files.size() - files.size()
	files.sort_custom(func(a, b): return a.naturalnocasecmp_to(b) < 0)
	var root = Node3D.new()
	root.name = "Buildings"
	var groups = {}
	var count = 0
	var skipped = 0
	for f in files:
		var d = read_bmd(f)
		if d.has("error"):
			_warn(d["error"])
			continue
		if d["collide_only"]:
			skipped += 1
			continue
		var mesh = _mesh(d)
		if mesh == null:
			continue
		var group_name: String = f.get_base_dir().substr(dir.length()).trim_prefix("/")
		if group_name == "":
			group_name = "Main"
		if not groups.has(group_name):
			var g = Node3D.new()
			g.name = group_name.replace("/", "_")
			root.add_child(g)
			g.owner = root
			groups[group_name] = g
		var mi = MeshInstance3D.new()
		mi.name = f.get_file().get_basename()
		mi.mesh = mesh
		mi.transform = _transform(d)
		groups[group_name].add_child(mi)
		mi.owner = root
		count += 1
	if count == 0:
		root.free()
		return {"count": 0, "skipped": skipped, "unused": unused}
	var packed = PackedScene.new()
	var err = packed.pack(root)
	root.free()
	if err == OK:
		err = importer.save_resource(packed, scene_path)
	if err != OK:
		return {"error": "Gebäude nicht gespeichert (%s)" % error_string(err)}
	return {"scene": scene_path, "count": count, "skipped": skipped, "unused": unused}

func _collect(dir: String, out: Array) -> void:
	var l = importer.files.list_dir(dir)
	for f in l["files"]:
		if f.get_extension().to_lower() == "bmd":
			out.append(dir.path_join(f))
	for d in l["dirs"]:
		_collect(dir.path_join(d), out)

# A3DLitModel::UpdateAbsoluteTM: Scaling * TransformMatrix(Dir, Up, Pos)
func _transform(d: Dictionary) -> Transform3D:
	return transform_of(d["dir"], d["up"], d["pos"], d["scale"])

# Scaling(s) * a3d_TransformMatrix(dir, up, pos): Z = Dir, X = Up x Z, Y = Z x X
static func transform_of(dir: Vector3, up: Vector3, pos: Vector3, s: Vector3) -> Transform3D:
	var z: Vector3 = dir.normalized()
	var x: Vector3 = up.normalized().cross(z)
	if x.length() < 0.000001:
		x = (Vector3.RIGHT if absf(z.y) > 0.999 else Vector3.UP).cross(z)
	x = x.normalized()
	var y = z.cross(x)
	return Transform3D(Basis(x * s.x, y * s.y, z * s.z), pos)

func _mesh(d: Dictionary) -> ArrayMesh:
	var mesh = ArrayMesh.new()
	for m in d["meshes"]:
		if m["indices"].is_empty():
			continue
		var arrays = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = m["positions"]
		# verdichtet (Performance-Fahrplan P7 G): Lage und UV 16 Bit über die Ausdehnung des Netzes, Normalen oktaedrisch. Die
		# Gebäude zeichnen ohne Licht, die Normalen bleiben trotzdem: ohne sie liefert Godot bei verdichteten Netzen keine Punkte
		# mehr zurück (surface_get_arrays) - das Zusammenlegen je Block und die Verdecker lesen sie aber
		arrays[Mesh.ARRAY_NORMAL] = m["normals"]
		arrays[Mesh.ARRAY_TEX_UV] = m["uvs"]
		arrays[Mesh.ARRAY_COLOR] = m["colors"]
		arrays[Mesh.ARRAY_CUSTOM0] = pack_night(m["night"])
		arrays[Mesh.ARRAY_INDEX] = m["indices"]
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES | NIGHT_FORMAT)
		var s = mesh.get_surface_count() - 1
		mesh.surface_set_name(s, m["name"])
		mesh.surface_set_material(s, _material(m["texture"], m["two_sided"]))
	return mesh if mesh.get_surface_count() > 0 else null

# Nachtfarben (je Vertex 4 Bytes RGB + beliebig) -> Floats für CUSTOM0 (NIGHT_FORMAT), viertes Byte NIGHT_TAG
static func pack_night(bytes: PackedByteArray) -> PackedFloat32Array:
	var b = bytes.duplicate()
	for i in range(3, b.size(), 4):
		b[i] = NIGHT_TAG
	return b.to_float32_array()

# Material je Textur und Seitigkeit, für alle Gebäude der Map geteilt
func _material(tex_name: String, two_sided: bool) -> ShaderMaterial:
	var key = tex_name.to_lower() + ("|2" if two_sided else "")
	if _materials.has(key):
		return _materials[key]
	var mat = ShaderMaterial.new()
	mat.shader = SHADER_2SIDED if two_sided else SHADER
	mat.set_shader_parameter("has_night", true) # Nachtfarben in CUSTOM0
	mat.set_shader_parameter("night_packed", true) # als Float-Bitmuster (NIGHT_FORMAT)
	if tex_name != "":
		var src = importer.find_game_file(tex_name)
		if src == "":
			_warn("Gebäude-Textur " + tex_name + " nicht gefunden")
		else:
			var tex = _builder.texture_file(src, "Gebäude-Textur " + tex_name, true)
			importer.take_builder(_builder) # Hinweise und geschriebene Dateien
			if tex != null:
				mat.set_shader_parameter("texture_albedo", tex)
	_materials[key] = mat
	return mat
