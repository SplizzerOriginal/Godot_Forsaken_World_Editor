extends RefCounted

# ====================================================
# Animationen der Figuren wie das Original (Performance-Fahrplan 4, W7; ersetzt anim_lod.gd, dessen Stufen nach Abstand -
# fern nur alle 1/30 - 1/8 s ein Schritt - in der Ferne sichtbar ruckelten): CECNPC::Tick schiebt das Modell nur, wenn es
# im Bild ist (TickInView, CECObject::IsInView: Mittelpunkt im Sichtkegel, große Modelle mit ihrer AABB, näher als 7 m
# immer), dann aber jedes Bild mit der vollen Zeit - ohne Stufen nach Abstand. Außerhalb des Bildes ruht die Aktion, die
# Zeit läuft dort nicht nach (wie im Original). Map-Modelle laufen im Original immer (CECOrnamentMan::Tick) und hier
# ebenso (bis Load_Radius, angelica_world_objects.gd).
# Umsetzung nativ, ohne Skript je Bild: ein VisibleOnScreenEnabler3D je Figur schaltet ihren AnimationPlayer an und ab
# (process_mode); ob die AABB des Modells (mit Rand für Bewegungen über die Ruhelage hinaus) im Bild ist, prüft der Renderer
# beim Aussortieren ohnehin. Ohne Bild (headless) laufen die Animationen immer.
# ====================================================

const GROUP = &"anim_sicht" # alle Schalter (Ressourcenmonitor: wie viele im Bild)
const MARGIN = 0.5 # m Rand um die AABB
const GROW = 0.25 # dazu dieser Anteil der Größe (Flügel, Schwänze, weit ausholende Angriffe)
const FALLBACK = AABB(Vector3(-1.0, 0.0, -1.0), Vector3(2.0, 2.5, 2.0)) # ohne Netze


# Schalter für die Animation von model (Kind von owner) anlegen; old = der bisherige (wird ersetzt) -> neuer oder null
static func attach(owner: Node3D, model: Node3D, anim: AnimationPlayer, old: Node = null) -> Node:
	if old != null and is_instance_valid(old):
		old.queue_free()
	if anim == null or model == null or DisplayServer.get_name() == "headless":
		if anim != null:
			anim.process_mode = Node.PROCESS_MODE_INHERIT
		return null
	var e = VisibleOnScreenEnabler3D.new()
	e.name = "AnimSicht"
	var box = model_aabb(owner, model)
	e.aabb = box.grow(MARGIN + GROW * maxf(box.size.x, maxf(box.size.y, box.size.z)))
	e.enable_node_path = NodePath("../" + str(owner.get_path_to(anim)))
	e.add_to_group(GROUP)
	owner.add_child(e)
	return e

# AABB aller Netze von model im Raum von owner (ohne Baum: über die Transformationen der Knoten dazwischen)
static func model_aabb(owner: Node3D, model: Node3D) -> AABB:
	var box = AABB()
	var first = true
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		var t = Transform3D.IDENTITY
		var n: Node = mi
		while n != null and n != owner:
			if n is Node3D:
				t = (n as Node3D).transform * t
			n = n.get_parent()
		var b = t * (mi as MeshInstance3D).get_aabb()
		box = b if first else box.merge(b)
		first = false
	return FALLBACK if first or box.size.length() < 0.05 else box

# -> [Schalter, davon im Bild] (Ressourcenmonitor)
static func count(tree: SceneTree) -> Array:
	var all = tree.get_nodes_in_group(GROUP)
	return [all.size(), all.filter(func(e): return (e as VisibleOnScreenEnabler3D).is_on_screen()).size()]
