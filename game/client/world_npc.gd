extends Node3D

# ====================================================
# NPC oder Monster in der Welt des Clients: Modell (importierte oder zur Laufzeit gebaute Szene,
# world_screen.gd; kommt es später, set_model), darüber Titel und Name in der Namensfarbe;
# Animation 站立 (Stehen; Tiere und Gegenstände ohne 站立: 动作 bzw. 休闲), ab und zu 休闲 / 休闲1
# (CECNPC: ACT_IDLE1 + 0 / 1), beim Gehen 行走 bzw. 奔跑 (über 2,5 m/s). Position und Richtung vom
# Server (npc_enter);
# npc_move: läuft mit dem Tempo des Servers geradeaus zum Ziel, die Höhe folgt dem Boden
# (Strahl nach unten auf Ebene 1: Terrain und Gebäude) und endet genau am Ziel.
# Namen ab NAME_RANGE weich ausgeblendet (nShowHeadInfoDist 25 m des Originals); Monster-Namen nur als Hinweis (Video-Fahrplan
# V6, GetRenderNameFlag mit cMonsterName = HEAD_INFO_SHOW_HINT): am gewählten Monster und dem unter dem Mauszeiger
# (set_name_hint aus world_screen.gd), dann auch weiter weg; ebenso ein NPC-Name über NAME_RANGE hinaus. Namen und Quest-Symbol mit Tiefentest wie im Original (CECNPC::FillPateContent:
# der Text liegt in der Tiefe des Kopfpunkts) - Gebäude, Gelände und Bäume davor verdecken sie Pixel für Pixel (B11).
# Fehlt das Modell, steht ein Platzhalter (Kapsel) da.
# Gedreht wird nur bis zur Richtung (P7 D: sonst bekam jedes Modell jedes Bild eine neue Lage samt Skelett und Netzen).
# Klick-Auswahl: Kapsel in Modellhöhe auf Ebene PICK_LAYER (Meta "pick_id" = ID, local_player.gd).
# Quest-Symbol über dem Namen (set_quest_icon, Bild aus quest_data.gd: annehmbar / abschließbar ...).
# Kampf (configs\actions_npc.txt): play_attack 普通攻击1 / 2 (sonst 攻击1 / 攻击), play_hurt 受伤1,
# die 死亡; face dreht zum Gegner. Im Kampf (bis FIGHT_HOLD s nach dem letzten eigenen Angriff oder Treffer) steht das
# Monster in der Kampfhaltung 战斗站立 statt 站立, ohne Leerlauf-Bewegungen (Video-Fahrplan V4; Video 1: gesenkter Kopf).
# Tod: der Server meldet bei Monstern ohne Leichenzeit (dead_body_exist_time 0, fast alle) das Verschwinden gleich mit dem
# Tod (gs/npc.cpp GM_MSG_OBJ_ZOMBIE_END) - die Sterbe-Aktion läuft ganz durch (world_screen.gd führt sie in corpses weiter),
# die Leiche liegt CORPSE_HOLD s und blendet in CORPSE_FADE s aus (Video 1: das Wildschwein bäumt sich auf und ist bald weg).
# Rückstoß (Video-Fahrplan V5, CECNPC::TickWork_Dead): meldet der Server ein Ziel (die(knock), npc_leave info.knock), gleitet
# die Leiche dorthin, Tempo 0,5 * Abstand² + 10 m/s (KNOCK_MIN - KNOCK_MAX), die Höhe folgt dem Boden - 10 m in ~0,5 s.
# ====================================================

const ACT_STANDS = ["站立", "动作", "休闲"] # erste vorhandene = Stehen
const ACT_WALK = "行走"
const ACT_RUN = "奔跑"
const ACT_IDLES = ["休闲", "休闲1"]
const ACT_ATTACKS = ["普通攻击1", "普通攻击2", "攻击1", "攻击"]
const ACT_HURTS = ["受伤1", "受伤"]
const ACT_DIE = "死亡"
const ACT_FIGHT_STAND = "战斗站立"
const FIGHT_HOLD = 6.0 # s Kampfhaltung nach dem letzten Angriff / Treffer (wie die Figur, local_player.gd FIGHT_TIME)
const CORPSE_HOLD = 0.4 # s nach dem Ende der Sterbe-Aktion
const CORPSE_FADE = 0.5 # s Ausblenden der Leiche
const CORPSE_NO_ACTION = 1.5 # s Leiche ohne Sterbe-Aktion
const KNOCK_MIN = 5.0 # m/s Rückstoß der Leiche
const KNOCK_MAX = 80.0
const RUN_FROM = 2.5 # m/s
const IDLE_MIN = 8.0
const IDLE_MAX = 20.0
const TURN_RATE = 10.0
const TURN_DONE = 0.0005 # rad: so nah an der Richtung wird nicht mehr gedreht
const GROUND_UP = 0.6 # Strahl ab so weit über der Höhe (nicht höher: Vordächer, Tische über NPCs) ...
const GROUND_DOWN = 4.0 # ... bis so weit darunter
const LABEL_GAP = 0.35
const NAME_RANGE = 25.0 # m: weiter weg kein Name (nShowHeadInfoDist, EC_Configs Standard 25)
const NAME_FADE = 5.0
const FALLBACK_HEIGHT = 1.8
const PICK_LAYER = 4 # Ebene 3: Klick-Auswahl (local_player.gd)
const ModelLight = preload("res://addons/PWE-Manager/ECM/angelica_model_light.gd")
const MirrorView = preload("mirror_view.gd")
const Pate = preload("pate.gd") # Kopf-Texte wie das Original (Schrift, feste Bildschirmgröße)
const PICK_RADIUS = 0.5

var id = 0
var tid = 0
var level = 0
var model: Node3D
var anim: AnimationPlayer
var label: Label3D
var pick: Area3D
var quest_icon: Sprite3D
var dead = false
var monster = false # Monster: Name nur als Hinweis (set_name_hint)
var name_hint = false
var height = FALLBACK_HEIGHT
var target = null # Vector3: läuft dorthin
var speed = 0.0
var _dir = 0.0
var _idle_t = 0.0
var _idle_end = 0.0
var _fight_t = 0.0 # s Kampfhaltung übrig
var _fade_t = -1.0 # s Ausblenden der Leiche (>= 0: läuft)
var knock = null # Vector3: Ziel des Rückstoßes der Leiche (null = keiner / angekommen)


# entry: [id, Vorlage, x, y, z, Richtung, Stufe, Gang]; scene: PackedScene oder null;
# pending: das Modell wird noch gebaut (bis dahin nur der Name), sonst ohne Szene ein Platzhalter
func setup(entry: Array, info: Dictionary, scene: PackedScene, display_name: String, color: Color, pending: bool = false) -> void:
	id = int(entry[0])
	tid = int(entry[1])
	level = int(entry[6])
	name = "NPC_%d" % id
	if scene != null:
		_attach(scene.instantiate(), float(info["scale"]))
	elif not pending:
		_attach(_placeholder(), 1.0)
	label = Label3D.new()
	label.text = display_name if info["title"] == "" else "<%s>\n%s" % [info["title"], display_name]
	monster = info.has("size") # MONSTER_ESSENCE (npc_data.gd)
	label.visible = label.text.strip_edges() != "" and not monster
	MirrorView.setup_label(label) # lesbar trotz gespiegeltem Bild (mirror_view.gd)
	label.position.y = height + LABEL_GAP
	label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	Pate.setup_label(label) # Schrift und feste Bildschirmgröße wie das Original (pate.gd)
	label.modulate = color
	label.visibility_range_end = 0.0 if monster else NAME_RANGE
	label.visibility_range_end_margin = NAME_FADE
	label.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	add_child(label)
	_make_pick()
	position = Vector3(entry[2], entry[3], entry[4])
	set_dir(float(entry[5]))
	_idle_t = randf_range(IDLE_MIN, IDLE_MAX)
	var mv: Array = entry[7]
	if mv.size() == 4:
		move_to(position, Vector3(mv[0], mv[1], mv[2]), float(mv[3]))
	else:
		_play(_stand())

# Modell nachreichen (zur Laufzeit gebaut); null = Platzhalter
func set_model(scene: PackedScene, scale_factor: float) -> void:
	if model != null:
		model.queue_free()
		model = null
		anim = null
	if scene != null:
		_attach(scene.instantiate(), scale_factor)
	else:
		_attach(_placeholder(), 1.0)
	model.rotation.y = _dir
	label.position.y = height + LABEL_GAP
	_make_pick()
	_place_icon()
	if target != null:
		_play(ACT_RUN if speed > RUN_FROM and _has(ACT_RUN) else ACT_WALK)
	else:
		_play(_stand())

func _attach(node: Node3D, scale_factor: float) -> void:
	model = node
	# Licht wie Fixed Function, Zusatz-Leuchten der NPCs und Monster (EC_NPC: ObjectUtil::SetExtraEmissive, Licht-Fahrplan L1)
	ModelLight.prepare(model, ModelLight.EXTRA_EMISSIVE)
	ModelLight.cast_shadow(model) # wirft Schatten (Licht-Fahrplan L4)
	model.scale = Vector3.ONE * scale_factor
	add_child(model)
	anim = model.get_node_or_null("AnimationPlayer")
	# Effekte des Modells (CoGfx) laufen endlos: Freilauf ohne Takt je Bild (gfx_data_node.gd)
	for h in model.find_children("*", "Node3D", true, false):
		if "free_run" in h:
			h.free_run = true
	height = FALLBACK_HEIGHT
	var aabb = AABB()
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		aabb = aabb.merge(mi.get_aabb())
	if aabb.size.y > 0.1:
		# Knochen-Maßstab der .ecm (B9, angelica_model_builder.gd): die Netze kennen ihn nicht, das Modell schon
		height = aabb.end.y * scale_factor * float(model.get_meta("bone_scale_height", 1.0))

# Quest-Symbol (null = keins)
func set_quest_icon(tex: Texture2D) -> void:
	if tex == null:
		if quest_icon != null:
			quest_icon.visible = false
		return
	if quest_icon == null:
		quest_icon = Sprite3D.new()
		quest_icon.name = "QuestSymbol"
		MirrorView.setup_sprite(quest_icon) # Billboard, gespiegelt wie das Bild (mirror_view.gd)
		Pate.setup_icon(quest_icon) # in Bildschirmpixeln über dem Namen (pate.gd)
		quest_icon.render_priority = 1
		quest_icon.visibility_range_end = NAME_RANGE
		quest_icon.visibility_range_end_margin = NAME_FADE
		quest_icon.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		add_child(quest_icon)
	quest_icon.texture = tex
	quest_icon.visible = true
	_place_icon()

func _place_icon() -> void:
	Pate.place_icon(quest_icon, label)

# Auswahl-Kapsel (neu, wenn sich die Höhe ändert)
func _make_pick() -> void:
	if pick != null:
		pick.queue_free()
	pick = Area3D.new()
	pick.name = "Auswahl"
	pick.collision_layer = PICK_LAYER
	pick.collision_mask = 0
	pick.monitoring = false
	pick.set_meta("pick_id", id)
	var shape = CapsuleShape3D.new()
	shape.radius = PICK_RADIUS
	shape.height = maxf(height, PICK_RADIUS * 2.0)
	var cs = CollisionShape3D.new()
	cs.shape = shape
	cs.position.y = shape.height / 2.0
	pick.add_child(cs)
	add_child(pick)

func set_dir(dir: float) -> void:
	_dir = dir
	if model != null:
		model.rotation.y = dir

# npc_move: von pos nach to mit speed
func move_to(pos: Vector3, to: Vector3, p_speed: float) -> void:
	var flat = Vector2(to.x - pos.x, to.z - pos.z)
	if flat.length() <= 0.01: # Halt des Servers (Ziel = Ort, z.B. am Ziel angekommen, um anzugreifen): stehen, laufende
		position = Vector3(pos.x, _ground(pos.x, pos.y, pos.z), pos.z) # Aktion (Angriff) nicht abschneiden; auf den Boden wie beim Laufen
		var was_moving = target != null
		target = null
		if was_moving and _idle_end <= 0.0:
			_play(_stand())
		return
	position = pos
	target = to
	speed = maxf(0.05, p_speed)
	_dir = atan2(flat.x, flat.y)
	_play(ACT_RUN if speed > RUN_FROM and _has(ACT_RUN) else ACT_WALK)

func is_moving() -> bool:
	return target != null

func face(p: Vector3) -> void:
	var flat = Vector2(p.x - position.x, p.z - position.z)
	if flat.length() > 0.05:
		_dir = atan2(flat.x, flat.y)

# -> gespielte Aktion (für die Angriffs-Effekte), "" ohne
func play_attack() -> String:
	var acts = ACT_ATTACKS.filter(func(a): return _has(a)).slice(0, 2)
	if acts.is_empty() or dead:
		return ""
	var a = acts[randi() % acts.size()]
	_fight_t = FIGHT_HOLD
	target = null # wer schlägt, steht (der Server hält es für den Angriffszyklus an, B5) - kein Gleiten mit Angriffsaktion
	_play_once(a)
	return a

func play_hurt() -> void:
	if dead:
		return
	_fight_t = FIGHT_HOLD
	if target != null or _idle_end > 0.0:
		return
	for a in ACT_HURTS:
		if _has(a):
			_play_once(a)
			return
	_play(_stand()) # ohne Treffer-Aktion gleich in die Kampfhaltung

# Name als Hinweis (ausgewählt / unter dem Mauszeiger): Monster zeigen ihn nur dann, NPCs dann auch über NAME_RANGE hinaus
func set_name_hint(on: bool) -> void:
	name_hint = on
	if label == null:
		return
	if monster:
		label.visible = on and not dead and label.text.strip_edges() != ""
	else:
		label.visibility_range_end = 0.0 if on else NAME_RANGE

# Tod: Sterbe-Aktion bis zum Ende, keine Auswahl mehr, dann CORPSE_HOLD s liegen und CORPSE_FADE s ausblenden;
# knock_to (Vector3): Rückstoß der Leiche dorthin
func die(knock_to = null) -> void:
	dead = true
	target = null
	knock = knock_to if knock_to is Vector3 else null
	if label != null:
		label.visible = false
	if quest_icon != null:
		quest_icon.visible = false
	if pick != null:
		pick.queue_free()
		pick = null
	var hold = CORPSE_NO_ACTION
	if _has(ACT_DIE):
		anim.get_animation(ACT_DIE).loop_mode = Animation.LOOP_NONE
		anim.play(ACT_DIE, 0.1)
		hold = anim.get_animation(ACT_DIE).length + CORPSE_HOLD
	get_tree().create_timer(hold).timeout.connect(_start_fade)

# Leiche ausblenden (Durchsichtigkeit aller Netze, auch der CoGfx-Modelle), dann weg
func _start_fade() -> void:
	_fade_t = 0.0
	if not is_instance_valid(model):
		queue_free()

func is_fading() -> bool:
	return _fade_t >= 0.0

func _play_once(act: String) -> void:
	anim.get_animation(act).loop_mode = Animation.LOOP_NONE
	anim.play(act, 0.1)
	_idle_end = anim.get_animation(act).length

func _process(delta: float) -> void:
	# mit Toleranz: rotation.y ist float32, _dir float64 - gleich sind sie fast nie
	if model != null and absf(angle_difference(model.rotation.y, _dir)) > TURN_DONE:
		model.rotation.y = lerp_angle(model.rotation.y, _dir, clampf(TURN_RATE * delta, 0.0, 1.0))
	if dead:
		if knock != null:
			_knock_step(delta)
		if _fade_t >= 0.0:
			_fade_t += delta
			var a = clampf(_fade_t / CORPSE_FADE, 0.0, 1.0)
			if model != null:
				for g in model.find_children("*", "GeometryInstance3D", true, false):
					(g as GeometryInstance3D).transparency = a
			if _fade_t >= CORPSE_FADE:
				queue_free()
		return
	if _fight_t > 0.0:
		_fight_t -= delta
		if _fight_t <= 0.0 and target == null and _idle_end <= 0.0:
			_play(_stand()) # Kampf vorbei: wieder normal stehen
	if target != null:
		var to: Vector3 = target
		var flat = Vector2(to.x - position.x, to.z - position.z)
		var step = speed * delta
		if flat.length() <= step:
			position = to
			target = null
			_play(_stand())
			_idle_t = randf_range(IDLE_MIN, IDLE_MAX)
		else:
			var f = flat.normalized() * step
			var rest = flat.length()
			var y = lerpf(position.y, to.y, step / rest)
			position = Vector3(position.x + f.x, _ground(position.x + f.x, y, position.z + f.y), position.z + f.y)
		return
	# stehend: ab und zu eine Leerlauf-Bewegung (nicht im Kampf)
	if _idle_end > 0.0:
		_idle_end -= delta
		if _idle_end <= 0.0:
			_play(_stand())
		return
	if _fight_t > 0.0:
		return
	_idle_t -= delta
	if _idle_t <= 0.0:
		_idle_t = randf_range(IDLE_MIN, IDLE_MAX)
		var act = ACT_IDLES[randi() % ACT_IDLES.size()]
		if _has(act):
			anim.play(act, 0.2)
			_idle_end = anim.get_animation(act).length

# Rückstoß der Leiche ein Bild weiter (CECNPC::TickWork_Dead: m_fMoveSpeed = 0,5 * d² + 10, begrenzt auf 5 - 80 m/s)
func _knock_step(delta: float) -> void:
	var to: Vector3 = knock
	var flat = Vector2(to.x - position.x, to.z - position.z)
	var d = flat.length()
	var step = clampf(0.5 * d * d + 10.0, KNOCK_MIN, KNOCK_MAX) * delta
	if d <= step:
		position = Vector3(to.x, _ground(to.x, to.y, to.z), to.z)
		knock = null
		return
	var f = flat / d * step
	var y = lerpf(position.y, to.y, step / d)
	position = Vector3(position.x + f.x, _ground(position.x + f.x, y, position.z + f.y), position.z + f.y)

# Bodenhöhe unter (x, z) nahe y (Ebene 1), sonst y
func _ground(x: float, y: float, z: float) -> float:
	if not is_inside_tree():
		return y
	var q = PhysicsRayQueryParameters3D.create(Vector3(x, y + GROUND_UP, z), Vector3(x, y - GROUND_DOWN, z), 1)
	var hit = get_world_3d().direct_space_state.intersect_ray(q)
	return hit["position"].y if not hit.is_empty() else y

func _stand() -> String:
	if _fight_t > 0.0 and _has(ACT_FIGHT_STAND):
		return ACT_FIGHT_STAND
	for act in ACT_STANDS:
		if _has(act):
			return act
	return ACT_STANDS[0]

func _has(act: String) -> bool:
	return anim != null and anim.has_animation(act)

func _play(act: String) -> void:
	_idle_end = 0.0
	if _has(act) and anim.current_animation != act:
		anim.play(act, 0.2)

func _placeholder() -> Node3D:
	var mi = MeshInstance3D.new()
	var capsule = CapsuleMesh.new()
	capsule.radius = 0.35
	capsule.height = FALLBACK_HEIGHT
	mi.mesh = capsule
	mi.position.y = FALLBACK_HEIGHT / 2.0
	var mat = StandardMaterial3D.new()
	mat.albedo_color = Color(0.8, 0.75, 0.6)
	mi.material_override = mat
	var root = Node3D.new()
	root.name = "Platzhalter"
	root.add_child(mi)
	return root
