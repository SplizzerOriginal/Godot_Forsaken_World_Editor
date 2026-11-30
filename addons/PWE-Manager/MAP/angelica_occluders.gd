@tool
extends RefCounted

# ====================================================
# Verdecker einer Kachel (Performance-Fahrplan P6 E, Occlusion Culling): split_tiles (angelica_terrain.gd) legt je Kachel einen
# OccluderInstance3D "Verdecker" an. Mit eingeschalteter Verdeckung (Viewport.use_occlusion_culling, der Client ab den
# erweiterten Sichtstufen) zeichnet Godot die Verdecker je Bild in ein kleines Tiefenbild und lässt Objekte weg, die ganz
# dahinter liegen - Port Kalaires bei Sicht 10 im dichtesten Blick 5.469 -> 2.323 Draw-Calls, 12,0 -> 5,7 ms je Bild.
# Ein Verdecker darf nie etwas verdecken, das man sieht. Darum nur:
#   - Gebäude: einseitige Flächen (zweiseitige sind Laub, Fahnen, Tücher) mit Texturen ohne Alpha (sonst Gitter, Zäune,
#     Fenster mit Durchblick), aus Netzen ab MIN_SIZE m in der zweitgrößten Ausdehnung (Kisten, Laternen, Zäune nicht),
#     Dreiecke ab MIN_AREA m² (Kleinteile tragen im groben Tiefenbild nichts bei, Lücken machen nur vorsichtiger)
#   - Gelände: grobes Gitter (jeder TERRAIN_STEP. Punkt) mit der kleinsten Höhe ringsum minus TERRAIN_DROP - liegt nie über
#     dem echten Boden (Hügel verdecken die Täler dahinter)
# Wasser, Effekte und Modelle verdecken nichts.
# Die Kachel speichert nur die Punkte / Dreiecke (Metas VERTS_META, INDICES_META am Knoten), den ArrayOccluder3D legt attach()
# erst auf dem Hauptthread an (angelica_tiles.gd beim Einhängen): im Lade-Thread angelegt war er im Renderer noch nicht
# fertig, wenn die Kachel ihn benutzte ("Attempting to use an uninitialized RID" beim Flug mit Verdeckung).
# ====================================================

const NODE_NAME = "Verdecker"
const MIN_SIZE = 4.0 # m
const MIN_AREA = 0.5 # m²
const TERRAIN_STEP = 4
const TERRAIN_DROP = 0.5 # m
const SHADER_2SIDED = "angelica_litmodel_2s.gdshader"
const VERTS_META = &"occluder_vertices"
const INDICES_META = &"occluder_indices"

var stats = {"tris_buildings": 0, "tris_terrain": 0, "skip_two_sided": 0, "skip_alpha": 0, "skip_small": 0, "skip_tiny_tris": 0}
var _opaque = {} # Textur (Instanz-ID) -> ohne Alpha


# Verdecker der Kachel (Kinder Buildings / Terrain, Lagen relativ zur Kachel); null ohne Flächen
func build(tile_root: Node3D) -> OccluderInstance3D:
	var verts = PackedVector3Array()
	var idx = PackedInt32Array()
	var b = tile_root.get_node_or_null("Buildings")
	if b != null:
		for mi in b.find_children("*", "MeshInstance3D", true, false):
			_add_building(mi, _xform_to(mi, tile_root), verts, idx)
	var t = tile_root.get_node_or_null("Terrain")
	if t != null:
		for mi in t.find_children("*", "MeshInstance3D", true, false):
			_add_terrain(mi, _xform_to(mi, tile_root), verts, idx)
	if idx.is_empty():
		return null
	var oi = OccluderInstance3D.new()
	oi.name = NODE_NAME
	oi.set_meta(VERTS_META, verts)
	oi.set_meta(INDICES_META, idx)
	return oi

# Verdecker einer eingehängten Kachel anlegen (Hauptthread); ohne Verdecker-Knoten nichts
static func attach(tile: Node) -> void:
	var oi = tile.get_node_or_null(NODE_NAME)
	if oi is OccluderInstance3D and oi.occluder == null and oi.has_meta(INDICES_META):
		var occ = ArrayOccluder3D.new()
		occ.set_arrays(oi.get_meta(VERTS_META), oi.get_meta(INDICES_META))
		oi.occluder = occ

func _add_building(mi: MeshInstance3D, x: Transform3D, verts: PackedVector3Array, idx: PackedInt32Array) -> void:
	if mi.mesh == null:
		return
	var sz = (x * mi.mesh.get_aabb()).size
	var dims = [sz.x, sz.y, sz.z]
	dims.sort()
	if dims[1] < MIN_SIZE:
		stats["skip_small"] += 1
		return
	for s in mi.mesh.get_surface_count():
		var mat = mi.get_surface_override_material(s)
		if mat == null:
			mat = mi.mesh.surface_get_material(s)
		if mat is ShaderMaterial and mat.shader != null and mat.shader.resource_path.get_file() == SHADER_2SIDED:
			stats["skip_two_sided"] += 1
			continue
		if not _opaque_material(mat):
			stats["skip_alpha"] += 1
			continue
		var arr = mi.mesh.surface_get_arrays(s)
		var v: PackedVector3Array = x * (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array)
		var ii = arr[Mesh.ARRAY_INDEX]
		var n = (ii as PackedInt32Array).size() if ii != null else v.size()
		var base = verts.size()
		verts.append_array(v)
		var kept = 0
		for k in range(0, n - 2, 3):
			var a = ii[k] if ii != null else k
			var c = ii[k + 1] if ii != null else k + 1
			var d = ii[k + 2] if ii != null else k + 2
			if (v[c] - v[a]).cross(v[d] - v[a]).length() * 0.5 < MIN_AREA:
				stats["skip_tiny_tris"] += 1
				continue
			idx.append(base + a)
			idx.append(base + c)
			idx.append(base + d)
			kept += 1
		stats["tris_buildings"] += kept

# Textur ohne Alpha (Image.detect_alpha); unbekannt = mit Alpha (vorsichtig)
func _opaque_material(mat: Material) -> bool:
	if not mat is ShaderMaterial:
		return false
	var tex = mat.get_shader_parameter("texture_albedo")
	if not tex is Texture2D:
		return false
	var id = tex.get_instance_id()
	if _opaque.has(id):
		return _opaque[id]
	var img: Image = tex.get_image()
	if (img == null or img.is_empty()) and tex.resource_path != "":
		img = Image.load_from_file(tex.resource_path)
	var ok = false
	if img != null and not img.is_empty():
		img = img.duplicate()
		if img.is_compressed():
			img.decompress()
		ok = not img.is_compressed() and img.detect_alpha() == Image.ALPHA_NONE
	_opaque[id] = ok
	return ok

# Gelände: (n+1)² Punkte zeilenweise (angelica_terrain.gd _area_mesh) -> grobes Gitter mit der kleinsten Höhe ringsum
func _add_terrain(mi: MeshInstance3D, x: Transform3D, verts: PackedVector3Array, idx: PackedInt32Array) -> void:
	if mi.mesh == null or mi.mesh.get_surface_count() == 0:
		return
	var v: PackedVector3Array = x * (mi.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array)
	var n1 = int(round(sqrt(float(v.size()))))
	if n1 < 2 or n1 * n1 != v.size():
		return
	var n = n1 - 1
	var step = mini(TERRAIN_STEP, n)
	var m = n / step
	var base = verts.size()
	for i in m + 1:
		for j in m + 1:
			var ci = mini(i * step, n)
			var cj = mini(j * step, n)
			var h = INF
			for di in range(-step, step + 1):
				for dj in range(-step, step + 1):
					h = minf(h, v[clampi(ci + di, 0, n) * n1 + clampi(cj + dj, 0, n)].y)
			var p = v[ci * n1 + cj]
			verts.append(Vector3(p.x, h - TERRAIN_DROP, p.z))
	for i in m:
		for j in m:
			var a = base + i * (m + 1) + j
			idx.append_array([a, a + 1, a + m + 1, a + 1, a + m + 2, a + m + 1])
	stats["tris_terrain"] += m * m * 2

# Lage von n relativ zu top (ohne Szenenbaum)
static func _xform_to(n: Node, top: Node) -> Transform3D:
	var x = Transform3D.IDENTITY
	var p = n
	while p != null and p != top:
		if p is Node3D:
			x = (p as Node3D).transform * x
		p = p.get_parent()
	return x
