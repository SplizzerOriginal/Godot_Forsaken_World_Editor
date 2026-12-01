@tool
extends Node3D

# ====================================================
# Dummies an den Partikeln (A3DParticleSystemEx mit DummyEle, angelegt von create_id_120.gd):
# statt Quads zeigt Angelica an jedem Partikel eine Kopie des Dummy-Elements
# (Render_Dummy / TickDummy). Hier je Partikel-Slot eine Kopie mit eigenem GFX-Header. Ihre Zeit
# ist das Alter des Partikels (Stop() / Play() bei der Emission, dann DummyTick mit der
# GFX-Zeit), so folgen die Kopien auch Pause und Zeitregler des GFX-Players.
# Die Partikel rechnet gfx_particle_eval.gd auf der CPU wie der Partikel-Shader, mit der Zeit
# und den Werten aus dessen Material.
#   Container (200): die Unter-GFX selbst an der Partikel-Lage (SetParentTM, Scale wird
#     ignoriert), Scale = Partikel-Scale (DummyScale, mal GFX-Scale bei DummyUseGScale),
#     Alpha = Partikel-Alpha * KeyPoint-Alpha * GFX-Alpha, PlaySpeed des Containers.
#   Modell / Ring / ECModel (160 / 140 / 230): das Element unter der ganzen Partikel-Matrix
#     (samt Scale), mit der Dummy-Farbe als Alpha.
#   Decal (100 / 101 / 110): ohne DummyTick - Angelica zeichnet je lebendem Partikel eine
#     Kopie am ersten KeyPoint des Elements, angehalten.
# Facing: ausgerichtet nach der Flugrichtung (_build_matrix), Scale mit KeyPoint-Scale.
# NoChangeDir der Unter-GFX: ihre Drehung bleibt die der Welt (A3DGFXEx::SetParentTM).
# Zwei Wege:
#   Instanzen: besteht die Kopie nur aus Shader-Elementen (Zeit über "active_time" im
#     Vertex-Shader, z.B. Partikel, Decals, Ringe), zeichnet je Element ein MultiMesh alle Kopien;
#     Zeit und Alpha je Kopie kommen über INSTANCE_CUSTOM in eine Variante des Element-Shaders.
#     Je Frame nur ein Puffer je Element - so bleiben auch hunderte Dummies billig.
#   Nodes: sonst (Modelle, Lichter, Sounds, verschachtelte Container, FaceToViewer / FadeByDist
#     der Unter-GFX) je Partikel-Slot eine Kopie mit eigenem GFX-Header.
#   GPU-Weg (Performance-Fahrplan P7 A, Finsterer Schutz: 1.398 Kopien kosteten auf der CPU ~7 ms je Bild): wie
#     Instanzen, aber Lage, Zeit und Alpha jeder Kopie rechnet ihr Vertex-Shader selbst - die Shader-Variante bekommt die
#     Partikel-Rechnung des Emitters (create_id_120.gd dummy_state samt emitter_state / eval_particle, alle Namen mit
#     PE = "pe_" davor) und ruft sie mit INSTANCE_ID als Slot auf; die Werte des Emitter-Materials stehen unter pe_<Name>
#     in der Variante. Der Treiber reicht je Bild nur die Zeit (pe_Time), das Alpha des Headers und den Maßstab weiter.
#     Ohne dummy_state im Emitter (Importe davor) oder mit world_vertex_coords / MODEL_NORMAL_MATRIX in der Kopie: CPU wie
#     bisher. Die Lage-Geschichte (TrailCount, B10) bleibt dort wie auf der CPU aus.
# Außerhalb des Kamera-Sichtfelds (Kugel um die bisherige Ausdehnung der Partikel) rechnet der
# Treiber nichts und blendet die Kopien aus - die Partikel hängen nur von der Zeit ab, danach
# geht es ohne Versatz weiter.
# Die Kopien hängen intern darunter und werden nicht gespeichert.
# Node-Kopien (B30, Frost des Eispfeils 寒冰.gfx: 2 x 15 Kopien mit Modellen = 755 Knoten, ~50 ms in einem Bild bei jedem
# Treffer) entstehen erst, wenn ihr Partikel lebt, höchstens MAX_DUP_PER_FRAME neue je Bild; endet die GFX, kommen sie in
# einen Vorrat je Unter-GFX (_copies, unsichtbar und angehalten unter einem Knoten der Szene) und die nächste GFX nimmt sie
# von dort statt neu zu kopieren. Im Editor ohne Vorrat.
# ====================================================

const Eval = preload("gfx_particle_eval.gd")
const KP = preload("gfx_keypoint_eval.gd")
const HEADER_SCRIPT = preload("gfx_data_node.gd")
const Hold = preload("gfx_hold.gd")
const CONTAINER_NODE_NAME = "GfxContainer_GFX"
const SUB_GFX_NODE_NAME = "Sub_GFX"
const STATIC_DUMMY_IDS = ["100", "101", "110"]
# Zeit-Zeile der Element-Shader; die zweite aus Importen vor Time_Rate (Freilauf der Map-Effekte)
const ACTIVE_TIME_LINES = ["\tfloat active_time = Time_Manual ? Time : (TIME * 1000.0 * Time_Rate);\n",
	"\tfloat active_time = Time_Manual ? Time : (TIME * 1000.0);\n"]
const NO_LOOP_MS = 1000000000.0 # wie gfx_container_200.gd: die Kopie läuft einmal durch
const VARIANT_META = &"dummy_instance_variant"
const GPU_FUNC = "bool dummy_state(" # create_id_120.gd _gen_dummy_state
const PE = "pe_" # Namen der Emitter-Rechnung in der GPU-Variante
const SKIP_EMITTER_UNIFORMS = ["TrailCount", "TrailPos", "TrailRot"] # Lage-Geschichte: wie auf der CPU ohne
const GPU_GLSL = """
// --- KOPIEN AN DEN PARTIKELN: Lage, Zeit und Alpha je Instanz (gfx_dummy_particles.gd, GPU-Weg) ---
uniform int pe_kind = 0; // 0 Element, 1 Container (Unter-GFX), 2 fest (Decal: am ersten KeyPoint)
uniform float pe_sub_scale = 1.0;
uniform bool pe_use_gscale = true;
uniform float pe_parent_scale = 1.0;
uniform bool pe_no_dir = false;
uniform mat3 pe_no_dir_rot = mat3(1.0);
uniform float pe_speed = 1.0;
uniform float pe_sub_alpha = 1.0;
uniform float pe_gfx_alpha = 1.0;
uniform bool pe_facing_on = false;
uniform mat4 pe_local = mat4(1.0);

mat3 pe_build_matrix(vec3 dir) {
	if (length(dir) < 0.000001) return mat3(1.0);
	vec3 z = normalize(dir);
	vec3 x;
	vec3 y;
	if (abs(z.y) > 0.999) {
		y = normalize(cross(z, vec3(1.0, 0.0, 0.0)));
		x = cross(y, z);
	} else {
		x = normalize(cross(vec3(0.0, 1.0, 0.0), z));
		y = cross(z, x);
	}
	return mat3(x, y, z);
}

void pe_dummy_instance(int id, out mat4 inst, out float t_ms, out float alpha) {
	inst = mat4(0.0);
	t_ms = 0.0;
	alpha = 0.0;
	float at = pe_Time_Manual ? pe_Time : (TIME * 1000.0 * pe_Time_Rate);
	vec3 p; vec3 ax; vec3 ay; vec3 mv; float sz; float age; float a; float ks; bool bind;
	if (!pe_dummy_state(float(id), at, pe_facing_on, p, ax, ay, mv, sz, age, a, ks, bind)) return;
	alpha = clamp(a * pe_gfx_alpha, 0.0, 1.0);
	if (pe_kind == 2) {
		inst = pe_local;
		alpha = 1.0;
		return;
	}
	mat3 rot = mat3(1.0);
	float sc = sz;
	if (pe_facing_on) {
		rot = pe_build_matrix(mv);
		sc = sz * ks;
	} else {
		if (length(ax) > 0.000001 && length(ay) > 0.000001) {
			vec3 nx = normalize(ax);
			vec3 ny = normalize(ay);
			rot = mat3(nx, ny, cross(nx, ny));
		}
		if (bind) sc = sz * ks;
	}
	if (pe_kind == 1) {
		float s = sz * pe_sub_scale;
		if (!pe_use_gscale && abs(pe_parent_scale) > 0.000001) s /= pe_parent_scale;
		mat3 r = pe_no_dir ? pe_no_dir_rot : rot;
		inst = mat4(vec4(r[0] * s, 0.0), vec4(r[1] * s, 0.0), vec4(r[2] * s, 0.0), vec4(p, 1.0)) * pe_local;
		t_ms = age * 1000.0 * pe_speed;
		alpha *= pe_sub_alpha;
	} else {
		inst = mat4(vec4(rot[0] * sc, 0.0), vec4(rot[1] * sc, 0.0), vec4(rot[2] * sc, 0.0), vec4(p, 1.0)) * pe_local;
		t_ms = age * 1000.0;
	}
}

"""
const MAX_DUP_PER_FRAME = 4 # neue Node-Kopien je Bild (alle Treiber zusammen)
# Editor: alle Slots beim ersten Bedarf in einem Bild (bis zu diesem Zeitbudget) statt je Partikel-Geburt. Jedes Bild mit neuen
# Nodes in der Map lässt den Szenen-Dock alle Einträge neu aufbauen (s1: 0,13 s je Bild, 21 Bilder hintereinander, P4-B)
const EDITOR_FILL_BUDGET_US = 50000
const MAX_POOLED = 64 # Kopien je Unter-GFX im Vorrat
static var _copies = {} # Vorrat: Schlüssel der Unter-GFX -> [Slot-Knoten mit Kopie]
static var _holder: Node3D = null
static var _dup_frame = -1
static var _dup_count = 0
static var copies_made = 0 # neu kopiert (Test)
static var copies_reused = 0 # aus dem Vorrat (Test)
static var _gpu_variants = {} # "Kopie-Shader|Emitter-Shader" (Instanz-IDs) -> GPU-Variante
static var gpu_ticks = 0 # Takte der Treiber im GPU-Weg, laufend gezählt (Ressourcenmonitor des Clients, ausführlich)
static var cpu_ticks = 0 # ebenso im CPU-Weg (Instanzen oder Knoten-Kopien)

## Name des Dummy-Elements (DummyEle) in derselben GFX
@export var Dummy_Element: String = "":
	set(value):
		Dummy_Element = value
		_dirty = true
## Aufbau des Partikel-Shaders für die CPU (create_id_120.gd)
@export_storage var info: Dictionary = {}

var _eval = null
var _mat: ShaderMaterial = null
var _slots: Array = [] # Nodes: je Slot {node: Lage, gfx: Header der Kopie} (null, bis sein Partikel lebt)
var _template: Node = null # Vorlage der Node-Kopien
var _hold = Hold.new() # Slots anhalten: im Spiel process_mode, im Editor ohne (gfx_hold.gd, P4-B)
var _copy_key = "" # Schlüssel im Vorrat
var _copy_speed = 1.0
var _multis: Array = [] # Instanzen: je Element-Geometrie {mmi: MultiMeshInstance3D, local: Lage in der Kopie}
var _buf = PackedFloat32Array()
var _pool = 0
var _kind = "" # "container", "element", "static"
var _sub_scale = 1.0
var _use_gscale = true
var _no_dir = false # NoChangeDir der Unter-GFX
var _sub_alpha = 1.0 # DefaultAlpha der Unter-GFX (Instanzen; Nodes rechnen das selbst)
var _speed = 1.0 # PlaySpeed der Kopie (Container * Unter-GFX)
var force_nodes = false # immer Node-Kopien (zum Vergleich)
var force_cpu = false # Instanzen auf der CPU statt GPU-Weg (zum Vergleich)
var _gpu = false # GPU-Weg aktiv
var _gpu_mats: Array = [] # Materialien der MultiMeshes im GPU-Weg
var _gpu_last = {} # zuletzt weitergereichte Werte (nur bei Änderung setzen)
var _extent = -1.0 # größter Abstand eines Partikels vom Träger (lokal), < 0 = noch unbekannt
var _culled = false
var _dirty = true


func _process(_delta: float) -> void:
	if _dirty:
		_build()
	if _eval != null:
		tick()

func _exit_tree() -> void:
	_dirty = true

func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release_slots() # Kopien in den Vorrat, bevor sie mit der GFX verschwinden

func _clear() -> void:
	_release_slots()
	for m in _multis:
		if is_instance_valid(m["mmi"]):
			remove_child(m["mmi"])
			m["mmi"].queue_free()
	_multis.clear()
	_gpu_mats.clear()
	_gpu_last.clear()
	_gpu = false
	_eval = null

func _build() -> void:
	_dirty = false
	_clear()
	var particles = get_parent()
	_mat = particles.material_override as ShaderMaterial if particles is GeometryInstance3D else null
	if _mat == null or _mat.shader == null:
		return
	var element = particles.get_parent()
	var header = element.get_parent() if element != null else null
	var dummy = _find_dummy(header, element)
	if dummy == null:
		return
	var template: Node = null
	var container = dummy.get_node_or_null(CONTAINER_NODE_NAME)
	if container != null:
		template = container.get_node_or_null(SUB_GFX_NODE_NAME)
		_kind = "container"
		_sub_scale = float(container.get("Sub_Gfx_Scale")) if container.get("Sub_Gfx_Scale") != null else 1.0
		_use_gscale = bool(container.get("Dummy_Use_GScale")) if container.get("Dummy_Use_GScale") != null else true
	else:
		template = dummy
		_kind = "static" if str(dummy.get("parsed_data").get("_system_id", "")) in STATIC_DUMMY_IDS else "element"
	if template == null:
		return
	_eval = Eval.new(_mat, info)
	_pool = int(_eval._val("Pool_Size", 0))
	var speed = float(container.get("Play_Speed")) if container != null and container.get("Play_Speed") != null else 1.0
	var cfg: Dictionary = template.get("parsed_data") if _kind == "container" else {}
	_speed = speed * float(str(cfg.get("PlaySpeed", "1"))) if _kind == "container" else 1.0
	_no_dir = str(cfg.get("NoChangeDir", "0")).strip_edges() == "1"
	_sub_alpha = float(str(cfg.get("DefaultAlpha", "1")))
	var per_node = false
	for key in ["FaceToViewer", "FadeByDist", "ShakeCam"]:
		if str(cfg.get(key, "0")).strip_edges() not in ["0", ""]:
			per_node = true
	if not per_node and not force_nodes and _build_instances(template):
		return
	_template = template
	_copy_speed = speed
	_copy_key = ("c|%s" % str(container.get("Gfx_Path"))) if _kind == "container" else ("e|%s|%d" % [_kind, str(dummy.get("parsed_data")).hash()])
	for i in _pool:
		_slots.append({"node": null, "gfx": null})

# Node-Kopie für Slot i: aus dem Vorrat, sonst neu kopiert (höchstens MAX_DUP_PER_FRAME je Bild) -> false = erst nächstes Bild
func _take_slot(i: int, unlimited = false) -> bool:
	var slot: Node3D = null
	var list: Array = _copies.get(_copy_key, [])
	while slot == null and not list.is_empty():
		var c = list.pop_back()
		if is_instance_valid(c):
			slot = c
	if slot != null:
		slot.get_parent().remove_child(slot)
		copies_reused += 1
	else:
		var frame = Engine.get_process_frames()
		if frame != _dup_frame:
			_dup_frame = frame
			_dup_count = 0
		if _dup_count >= MAX_DUP_PER_FRAME and not unlimited:
			return false
		_dup_count += 1
		copies_made += 1
		slot = Node3D.new()
		var copy = _template.duplicate()
		var made: Node3D
		if _kind == "container":
			# Die Unter-GFX wird selbst zum Header (nicht mehr passiv unter dem Container)
			made = copy
		else:
			copy.visible = true
			made = Node3D.new()
			made.set_script(HEADER_SCRIPT)
			made.parsed_data = {}
			made.add_child(copy)
		slot.add_child(made)
	var gfx: Node3D = slot.get_child(0)
	slot.name = "Dummy_%d" % i
	slot.visible = false
	slot.process_mode = Node.PROCESS_MODE_INHERIT if Engine.is_editor_hint() else Node.PROCESS_MODE_DISABLED
	slot.transform = Transform3D.IDENTITY
	if _kind == "container":
		gfx.transform = Transform3D.IDENTITY
		gfx.Play_Speed = _copy_speed
	gfx.Time_Manual = true
	gfx.Time_Ms = 0.0
	add_child(slot, false, Node.INTERNAL_MODE_BACK)
	_hold.set_running(slot, false) # Editor: erst jetzt, Skripte schalten ihre Verarbeitung bei READY ein
	_slots[i] = {"node": slot, "gfx": gfx}
	return true

# Editor: fehlende Slots auf einmal anlegen, solange das Zeitbudget reicht (EDITOR_FILL_BUDGET_US)
func _fill_slots() -> void:
	var start = Time.get_ticks_usec()
	for i in _slots.size():
		if _slots[i]["node"] == null:
			_take_slot(i, true)
			if Time.get_ticks_usec() - start > EDITOR_FILL_BUDGET_US:
				return

# Node-Kopien in den Vorrat (zur Laufzeit) bzw. weg (Editor, Vorrat voll)
func _release_slots() -> void:
	var pool_ok = not Engine.is_editor_hint() and _copy_key != ""
	var holder = _pool_holder() if pool_ok else null
	for s in _slots:
		var slot = s["node"]
		if not is_instance_valid(slot):
			continue
		if slot.get_parent() != null:
			slot.get_parent().remove_child(slot)
		var list: Array = _copies.get(_copy_key, [])
		if holder != null and list.size() < MAX_POOLED:
			slot.visible = false
			slot.process_mode = Node.PROCESS_MODE_DISABLED
			holder.add_child(slot)
			list.append(slot)
			_copies[_copy_key] = list
		else:
			slot.queue_free()
	_slots.clear()
	_hold = Hold.new() # gemerkte Schalter der alten Slots verwerfen

# Vorrat freigeben (Weltwechsel, Performance-Fahrplan P5-A): die Kopien gehören zu den Effekten der alten Map und hielten
# sonst deren Knoten, Netze, Materialien und Texturen fest
static func release_pool() -> void:
	for list in _copies.values():
		for slot in list:
			if is_instance_valid(slot):
				slot.queue_free()
	_copies.clear()
	_sprite_meshes.clear()
	_gpu_variants.clear()

# Knoten für den Vorrat: unsichtbar und angehalten an der Wurzel der Szene (wird mit ihr frei)
static func _pool_holder() -> Node3D:
	if is_instance_valid(_holder):
		return _holder if _holder.is_inside_tree() else null # noch nicht eingehängt (call_deferred)
	var tree = Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return null
	_holder = Node3D.new()
	_holder.name = "GFX_Dummy_Vorrat"
	_holder.visible = false
	_holder.process_mode = Node.PROCESS_MODE_DISABLED
	tree.root.add_child.call_deferred(_holder)
	_copies.clear() # Kopien eines früheren Halters sind mit ihm frei
	return null # erst ab dem nächsten Bild im Baum

# Instanzen: je Geometrie der Kopie ein MultiMesh mit Pool_Size Instanzen. false = nicht möglich
func _build_instances(template: Node) -> bool:
	var geoms = []
	if not _collect_instanceable(template, template, geoms) or geoms.is_empty():
		return false
	var gpu = not force_cpu and GPU_FUNC in _mat.shader.code
	for g in geoms:
		if gpu and not _gpu_ok((g[0] as GeometryInstance3D).material_override.shader):
			gpu = false
	_gpu = gpu
	for g in geoms:
		var node: GeometryInstance3D = g[0]
		var mat: ShaderMaterial = node.material_override.duplicate()
		if gpu:
			mat.shader = _gpu_variant(mat.shader, _mat.shader)
			_gpu_setup(mat, g[1])
			_gpu_mats.append(mat)
		else:
			mat.shader = _variant(mat.shader)
		if _kind == "container":
			mat.set_shader_parameter("GlobalLoopTime", NO_LOOP_MS)
		var mm = MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = not gpu
		mm.mesh = g[2]
		mm.instance_count = _pool
		if gpu: # Lage rechnet der Shader; die Instanzen selbst stehen am Ursprung (nur INSTANCE_ID zählt)
			for i in _pool:
				mm.set_instance_transform(i, Transform3D.IDENTITY)
		var mmi = MultiMeshInstance3D.new()
		mmi.name = "Dummies_" + str(node.get_parent().name)
		mmi.multimesh = mm
		mmi.material_override = mat
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.extra_cull_margin = maxf(node.extra_cull_margin, 1000.0)
		add_child(mmi, false, Node.INTERNAL_MODE_BACK)
		_multis.append({"mmi": mmi, "local": g[1]})
	_buf.resize(_pool * 16)
	return true

# Geometrien der Kopie samt Lage darin und Netz ([Knoten, Lage, Mesh]); false bei CPU-Treibern (Zeit_Ms),
# verschachtelten Dummies oder Shadern ohne die active_time-Zeile
func _collect_instanceable(node: Node, root: Node, out: Array) -> bool:
	if node != root and "Time_Manual" in node and "Time_Ms" in node:
		return false
	if node.get_script() == get_script():
		return false
	if node is GeometryInstance3D:
		var mat = node.material_override
		if not (mat is ShaderMaterial) or mat.shader == null or not ACTIVE_TIME_LINES.any(func(l): return l in mat.shader.code):
			return false
		var mesh: Mesh = null
		if node is MeshInstance3D:
			mesh = node.mesh
		elif node is Sprite3D:
			if not _sprite_plain(node):
				return false
			mesh = sprite_mesh(node)
		else:
			return false
		if mesh != null and node.visible:
			var t: Transform3D = node.transform
			var p = node.get_parent()
			while p != root and p is Node3D:
				t = p.transform * t
				p = p.get_parent()
			out.append([node, t, mesh])
	for c in node.get_children():
		if not _collect_instanceable(c, root, out):
			return false
	return true

# Decals (100 / 101 / 110) sind Sprite3D mit eigenem Shader. Ohne Spiegeln, Ausschnitt und Billboard ist ihr Netz
# ein Rechteck in der XY-Ebene, UV (0, 0) oben links - das gleiche wie ein QuadMesh dieser Größe.
static func _sprite_plain(s: Sprite3D) -> bool:
	return not s.flip_h and not s.flip_v and not s.region_enabled and s.axis == Vector3.AXIS_Z \
		and s.billboard == BaseMaterial3D.BILLBOARD_DISABLED and s.hframes == 1 and s.vframes == 1

static var _sprite_meshes = {}

# Netz eines Sprite3D (SpriteBase3D: Rechteck = get_item_rect in Pixeln * pixel_size); null ohne Textur
static func sprite_mesh(s: Sprite3D) -> Mesh:
	if s.texture == null:
		return null
	var r: Rect2 = s.get_item_rect()
	var size = r.size * s.pixel_size
	var center = r.get_center() * s.pixel_size
	var key = "%s|%s" % [size, center]
	if not _sprite_meshes.has(key):
		var q = QuadMesh.new()
		q.size = size
		q.center_offset = Vector3(center.x, center.y, 0.0)
		_sprite_meshes[key] = q
	return _sprite_meshes[key]

# Shader-Variante: Zeit und Alpha je Instanz (INSTANCE_CUSTOM.x / .y), am Original gemerkt
static func _variant(shader: Shader) -> Shader:
	if shader.has_meta(VARIANT_META):
		return shader.get_meta(VARIANT_META)
	var code = shader.code
	for l in ACTIVE_TIME_LINES:
		code = code.replace(l, "\tfloat active_time = INSTANCE_CUSTOM.x;\n\tv_dummy_alpha = INSTANCE_CUSTOM.y;\n")
	code = code.replace("ALPHA *= GFX_Alpha;", "ALPHA *= GFX_Alpha * v_dummy_alpha;")
	var at = code.find("void vertex()")
	code = code.substr(0, at) + "varying float v_dummy_alpha;\n\n" + code.substr(at)
	var variant = preload("gfx_parser.gd").shared_shader(code) # gleiche Variante = ein Objekt (Performance-Fahrplan P1)
	shader.set_meta(VARIANT_META, variant)
	return variant

# Element derselben GFX mit Name = Dummy_Element und IsDummy (A3DGFXElement::SetDummyEle)
func _find_dummy(header: Node, element: Node) -> Node:
	if header == null or Dummy_Element == "":
		return null
	for sibling in header.get_children():
		var data = sibling.get("parsed_data")
		if sibling != element and typeof(data) == TYPE_DICTIONARY and str(data.get("Name", "")).strip_edges() == Dummy_Element:
			return sibling
	return null

# Ein Frame: Partikel zur Header-Zeit, Kopien nachführen (TickDummy)
func tick() -> void:
	if _gpu:
		gpu_ticks += 1
		_tick_gpu()
		return
	cpu_ticks += 1
	# nie gesetzte Uniforms liefern null (bool(null) bricht ab: SCRIPT ERROR "Nonexistent 'bool' constructor")
	var active_time = KP.material_clock_ms(_mat)
	if _off_screen():
		if not _culled:
			_culled = true
			for m in _multis:
				m["mmi"].visible = false
			for s in _slots:
				if s["node"] != null:
					s["node"].visible = false
					_hold.set_running(s["node"], false)
		return
	if _culled:
		_culled = false
		for m in _multis:
			m["mmi"].visible = true
	var parts = _eval.particles(active_time)
	for p in parts:
		if p != null:
			_extent = maxf(_extent, (p["pos"] as Vector3).length())
	if not _multis.is_empty():
		_tick_instances(parts)
		return
	var gfx_alpha = _gfx_alpha()
	var facing = bool(_eval._val("Facing", false))
	var parent_scale = get_parent().global_basis.get_scale().x
	for i in _slots.size():
		var s = _slots[i]
		var p = parts[i] if i < parts.size() else null
		var slot: Node3D = s["node"]
		if p == null:
			if slot != null and slot.visible:
				# Ohne Partikel ruht die Kopie ganz
				slot.visible = false
				_hold.set_running(slot, false)
			continue
		if slot == null:
			if Engine.is_editor_hint():
				_fill_slots()
			elif not _take_slot(i):
				continue
			if _slots[i]["node"] == null:
				continue
			s = _slots[i]
			slot = s["node"]
		var gfx = s["gfx"]
		if not slot.visible:
			slot.visible = true
			_hold.set_running(slot, true)
		if _kind == "static":
			continue # angehalten am ersten KeyPoint
		gfx.Time_Ms = p["age"] * 1000.0 * _speed
		var size: float = p["size"]
		var rot: Basis
		var scale = size
		if facing:
			rot = _build_matrix(p["move_dir"])
			scale = size * p["k_scale"]
		else:
			var q: Quaternion = p["rot"]
			rot = Basis(q.normalized() if q.length() > 0.000001 else Quaternion.IDENTITY)
			if p["bind"]:
				scale = size * p["k_scale"]
		gfx.Alpha = clampf((p["col"] as Vector4).w * p["k_alpha"] * gfx_alpha, 0.0, 1.0)
		if _kind == "container":
			# SetParentTM ohne Scale, SetScale(DummyScale [* GFX-Scale])
			slot.transform = Transform3D(rot, p["pos"])
			var s_gfx = size * _sub_scale
			if not _use_gscale and absf(parent_scale) > 0.000001:
				s_gfx /= parent_scale
			gfx.scale = Vector3.ONE * s_gfx
		else:
			slot.transform = Transform3D(rot.scaled(Vector3.ONE * scale), p["pos"])

# Kugel um die Partikel (bisherige Ausdehnung + Rand für die Kopien) außerhalb aller Ebenen des
# Kamera-Sichtfelds? Ohne Kamera oder vor dem ersten Rechnen: nein
func _off_screen() -> bool:
	if _extent < 0.0 or not is_inside_tree():
		return false
	var vp: Viewport = get_viewport()
	if Engine.is_editor_hint() and Engine.has_singleton(&"EditorInterface"):
		vp = Engine.get_singleton(&"EditorInterface").get_editor_viewport_3d(0)
	var cam = vp.get_camera_3d() if vp != null else null
	if cam == null:
		return false
	var s = global_basis.get_scale()
	var radius = (_extent + 10.0) * maxf(s.x, maxf(s.y, s.z))
	var center = global_position
	for plane in cam.get_frustum():
		if plane.distance_to(center) > radius:
			return true
	return false

# Instanzen: je Slot Lage (wie die Node-Kopien), Zeit = Partikel-Alter, Alpha; tote Slots
# bekommen eine leere Matrix (kein Pixel)
func _tick_instances(parts: Array) -> void:
	var gfx_alpha = _gfx_alpha()
	var facing = bool(_eval._val("Facing", false))
	var parent_scale = get_parent().global_basis.get_scale().x
	var no_dir_rot = global_basis.orthonormalized().inverse() if _no_dir else Basis.IDENTITY
	var xforms = []
	xforms.resize(_pool)
	var custom = []
	custom.resize(_pool)
	for i in _pool:
		var p = parts[i] if i < parts.size() else null
		if p == null:
			continue
		var size: float = p["size"]
		var alpha = clampf((p["col"] as Vector4).w * p["k_alpha"] * gfx_alpha, 0.0, 1.0)
		var t: Transform3D
		if _kind == "static":
			t = Transform3D.IDENTITY
			custom[i] = Vector2(0.0, 1.0)
		else:
			var rot: Basis
			var scale = size
			if facing:
				rot = _build_matrix(p["move_dir"])
				scale = size * p["k_scale"]
			else:
				var q: Quaternion = p["rot"]
				rot = Basis(q.normalized() if q.length() > 0.000001 else Quaternion.IDENTITY)
				if p["bind"]:
					scale = size * p["k_scale"]
			if _kind == "container":
				var s_gfx = size * _sub_scale
				if not _use_gscale and absf(parent_scale) > 0.000001:
					s_gfx /= parent_scale
				t = Transform3D((no_dir_rot if _no_dir else rot).scaled(Vector3.ONE * s_gfx), p["pos"])
				custom[i] = Vector2(p["age"] * 1000.0 * _speed, alpha * _sub_alpha)
			else:
				t = Transform3D(rot.scaled(Vector3.ONE * scale), p["pos"])
				custom[i] = Vector2(p["age"] * 1000.0, alpha)
		xforms[i] = t
	var base = PackedFloat32Array() # Puffer ohne eigene Lage der Geometrie, für alle mit local = 1
	for m in _multis:
		var local: Transform3D = m["local"]
		var plain = local == Transform3D.IDENTITY
		if plain and not base.is_empty():
			(m["mmi"] as MultiMeshInstance3D).multimesh.buffer = base
			continue
		for i in _pool:
			var o = i * 16
			if xforms[i] == null:
				for k in 16:
					_buf[o + k] = 0.0
				continue
			var t: Transform3D = xforms[i] if plain else xforms[i] * local
			var b = t.basis
			_buf[o] = b.x.x
			_buf[o + 1] = b.y.x
			_buf[o + 2] = b.z.x
			_buf[o + 3] = t.origin.x
			_buf[o + 4] = b.x.y
			_buf[o + 5] = b.y.y
			_buf[o + 6] = b.z.y
			_buf[o + 7] = t.origin.y
			_buf[o + 8] = b.x.z
			_buf[o + 9] = b.y.z
			_buf[o + 10] = b.z.z
			_buf[o + 11] = t.origin.z
			_buf[o + 12] = custom[i].x
			_buf[o + 13] = custom[i].y
			_buf[o + 14] = 0.0
			_buf[o + 15] = 0.0
		(m["mmi"] as MultiMeshInstance3D).multimesh.buffer = _buf
		if plain:
			base = _buf.duplicate()

# ====================================================
# GPU-WEG (P7 A)
# ====================================================
# Kopie-Shader geeignet: mit Zeit-Zeile, ohne Welt-Koordinaten im Vertex-Shader, ohne eigene pe_-Namen
static func _gpu_ok(shader: Shader) -> bool:
	if shader == null:
		return false
	var code = shader.code
	return ACTIVE_TIME_LINES.any(func(l): return l in code) and "void vertex()" in code and not "world_vertex_coords" in code \
		and not "MODEL_NORMAL_MATRIX" in code and not "INSTANCE_CUSTOM" in code and not RegEx.create_from_string("\\bpe_").search(code)

# Variante des Kopie-Shaders mit der Partikel-Rechnung des Emitters (je Paar einmal, gleiche Texte teilen ein Objekt)
static func _gpu_variant(sub: Shader, emitter: Shader) -> Shader:
	var key = "%d|%d" % [sub.get_instance_id(), emitter.get_instance_id()]
	var known = _gpu_variants.get(key)
	if known != null and is_instance_valid(known):
		return known
	var code = sub.code
	for l in ACTIVE_TIME_LINES:
		code = code.replace(l, "\tfloat active_time; float pe_alpha; mat4 pe_inst;\n\tpe_dummy_instance(INSTANCE_ID, pe_inst, active_time, pe_alpha);\n\tv_dummy_alpha = pe_alpha;\n")
	code = code.replace("ALPHA *= GFX_Alpha;", "ALPHA *= GFX_Alpha * v_dummy_alpha;")
	# vertex(): Modell-Matrizen mit der Lage der Kopie; ohne skip_vertex_transform am Ende die Punkte selbst umrechnen
	var at = code.find("void vertex()")
	var open = code.find("{", at)
	var close = _matching_brace(code, open)
	var body = code.substr(open, close - open)
	body = RegEx.create_from_string("\\bMODELVIEW_MATRIX\\b").sub(body, "(MODELVIEW_MATRIX * pe_inst)", true)
	body = RegEx.create_from_string("\\bMODEL_MATRIX\\b").sub(body, "(MODEL_MATRIX * pe_inst)", true)
	var head = code.substr(0, code.find("\n", code.find("render_mode")) if "render_mode" in code else 0)
	if not "skip_vertex_transform" in head:
		body += "\tVERTEX = (pe_inst * vec4(VERTEX, 1.0)).xyz;\n\tNORMAL = mat3(pe_inst) * NORMAL;\n"
	code = code.substr(0, open) + body + code.substr(close)
	code = code.substr(0, at) + "varying float v_dummy_alpha;\n\n" + emitter_glsl(emitter.code) + GPU_GLSL + code.substr(at)
	var variant = preload("gfx_parser.gd").shared_shader(code)
	_gpu_variants[key] = variant
	return variant

# Index der schließenden Klammer zu der öffnenden bei open
static func _matching_brace(code: String, open: int) -> int:
	var depth = 0
	for i in range(open, code.length()):
		var ch = code[i]
		if ch == "{":
			depth += 1
		elif ch == "}":
			depth -= 1
			if depth == 0:
				return i
	return code.length()

# Emitter-Shader ohne shader_type / render_mode / Gruppen / Varyings / globale Uniforms und ohne vertex() / fragment();
# alle eigenen Namen (Uniforms, Konstanten, Funktionen, Structs) mit PE davor
static func emitter_glsl(code: String) -> String:
	var out = PackedStringArray()
	var names = {}
	var lines = code.split("\n")
	var i = 0
	var re_fn = RegEx.create_from_string("^\\s*(?:\\w+\\s+)+?(\\w+)\\s*\\(")
	var re_uni = RegEx.create_from_string("^\\s*uniform\\s+(?:(?:highp|mediump|lowp)\\s+)?\\w+\\s+(\\w+)")
	var re_const = RegEx.create_from_string("^\\s*const\\s+(?:(?:highp|mediump|lowp)\\s+)?\\w+\\s+(\\w+)")
	var re_struct = RegEx.create_from_string("^\\s*struct\\s+(\\w+)")
	while i < lines.size():
		var l: String = lines[i]
		var t = l.strip_edges()
		if t.begins_with("shader_type") or t.begins_with("render_mode") or t.begins_with("group_uniforms") or t.begins_with("varying") \
				or t.begins_with("global uniform") or t.begins_with("instance uniform"):
			i += 1
			continue
		if t.begins_with("void vertex(") or t.begins_with("void fragment(") or t.begins_with("void light("):
			# ganze Funktion überspringen
			var depth = 0
			var started = false
			while i < lines.size():
				for ch in lines[i]:
					if ch == "{":
						depth += 1
						started = true
					elif ch == "}":
						depth -= 1
				i += 1
				if started and depth <= 0:
					break
			continue
		var m = re_uni.search(l)
		if m != null:
			names[m.get_string(1)] = true
		else:
			m = re_const.search(l)
			if m != null:
				names[m.get_string(1)] = true
			else:
				m = re_struct.search(l)
				if m != null:
					names[m.get_string(1)] = true
				elif not l.begins_with("\t") and not l.begins_with(" ") and not t.begins_with("//") and not t.begins_with("return"):
					m = re_fn.search(l)
					if m != null and not m.get_string(1) in ["if", "for", "while", "switch", "return"]:
						names[m.get_string(1)] = true
		out.append(l)
		i += 1
	var text = "\n".join(out)
	if names.is_empty():
		return text
	var keys = names.keys()
	keys.sort_custom(func(a, b): return a.length() > b.length())
	var re = RegEx.create_from_string("\\b(" + "|".join(keys) + ")\\b")
	return "// --- Partikel-Rechnung des Emitters (Namen mit " + PE + ") ---\n" + re.sub(text, PE + "$1", true) + "\n"

# Werte der Variante: die des Emitter-Materials unter pe_<Name>, Art und feste Werte der Kopie
func _gpu_setup(mat: ShaderMaterial, local: Transform3D) -> void:
	var re = RegEx.create_from_string("(?m)^\\s*uniform\\s+(?:(?:highp|mediump|lowp)\\s+)?\\w+\\s+(\\w+)")
	for m in re.search_all(_mat.shader.code):
		var n = m.get_string(1)
		if n in SKIP_EMITTER_UNIFORMS:
			continue
		var v = _mat.get_shader_parameter(n)
		if v != null:
			mat.set_shader_parameter(PE + n, v)
	mat.set_shader_parameter("pe_kind", 1 if _kind == "container" else (2 if _kind == "static" else 0))
	mat.set_shader_parameter("pe_sub_scale", _sub_scale)
	mat.set_shader_parameter("pe_use_gscale", _use_gscale)
	mat.set_shader_parameter("pe_no_dir", _no_dir)
	mat.set_shader_parameter("pe_speed", _speed)
	mat.set_shader_parameter("pe_sub_alpha", _sub_alpha)
	mat.set_shader_parameter("pe_facing_on", bool(_eval._val("Facing", false)))
	mat.set_shader_parameter("pe_local", local)

# Je Bild: Zeit des Emitters (vom Header gesetzt), Alpha des Headers, Maßstab und NoChangeDir - nur bei Änderung
func _tick_gpu() -> void:
	var manual = _mat.get_shader_parameter("Time_Manual") == true
	var rate = _mat.get_shader_parameter("Time_Rate")
	var vals = {"pe_Time_Manual": manual, "pe_Time_Rate": float(rate) if rate != null else 1.0, "pe_gfx_alpha": _gfx_alpha(),
		"pe_parent_scale": get_parent().global_basis.get_scale().x}
	if manual:
		var t = _mat.get_shader_parameter("Time")
		vals["pe_Time"] = float(t) if t != null else 0.0
	if _no_dir:
		vals["pe_no_dir_rot"] = global_basis.orthonormalized().inverse()
	for k in vals:
		if _gpu_last.get(k) != vals[k]:
			_gpu_last[k] = vals[k]
			for m in _gpu_mats:
				m.set_shader_parameter(k, vals[k])

# Alpha des GFX-Headers über dem Träger (m_pGfx->GetActualAlpha())
func _gfx_alpha() -> float:
	var element = get_parent().get_parent()
	var header = element.get_parent() if element != null else null
	if header != null and header.has_method("actual_alpha"):
		return float(header.actual_alpha(header._camera()))
	return 1.0

# _build_matrix(Richtung): +Z entlang dir (wie FaceToViewer in gfx_data_node.gd)
static func _build_matrix(dir: Vector3) -> Basis:
	if dir.length() < 0.000001:
		return Basis.IDENTITY
	var z = dir.normalized()
	var x: Vector3
	var y: Vector3
	if absf(z.y) > 0.999:
		y = z.cross(Vector3.RIGHT).normalized()
		x = y.cross(z)
	else:
		x = Vector3.UP.cross(z).normalized()
		y = z.cross(x)
	return Basis(x, y, z)
