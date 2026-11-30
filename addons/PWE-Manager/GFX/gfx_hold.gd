@tool
extends RefCounted

# ====================================================
# Nodes anhalten und wieder laufen lassen (Performance-Fahrplan P4-B).
# Im Spiel über process_mode. Im Editor nicht: Dort meldet jede process_mode-Änderung eines Nodes im
# Baum "tree_process_mode_changed" (Godot node.cpp, nur bei is_editor_hint). Daraufhin baut der
# Szenen-Dock seinen Baum samt Filter über alle Einträge neu auf, in jeder seiner Baum-Ansichten.
# Das passiert auch für Nodes, die er gar nicht zeigt. Bei einer großen Map (s1: ~4300 Einträge)
# kostet jede Änderung 0,25 bis 1,3 Sekunden. Beim Kameraflug, der Objekte ein- und ausschaltet,
# stand der Editor dann immer wieder.
# Im Editor schaltet set_running darum nur die vier Verarbeitungs-Schalter aller Nodes darunter
# (process, physics_process und ihre internen Varianten, z.B. für AnimationPlayer und Skeleton3D)
# und merkt sich, welche an waren. Nodes, die unter einer angehaltenen Wurzel neu entstehen (z.B. ein
# Modell, das sich verzögert aufbaut), hält tick() im nächsten Bild ebenfalls an, wenn watch() lief.
# Keine Metas: Auch set_meta meldet dem Szenen-Dock eine Änderung.
# ====================================================

var _held = {} # Instanz-ID einer angehaltenen Wurzel -> [[Instanz-ID, process, physics, internal, physics_internal], ...]
var _new: Array = [] # seit dem letzten tick() unter _scope hinzugekommen
var _scope: Node = null
var _tree: SceneTree = null


# run = false hält node samt allem darunter an, true lässt es wieder laufen
func set_running(node: Node, run: bool) -> void:
	if not Engine.is_editor_hint():
		var mode = Node.PROCESS_MODE_INHERIT if run else Node.PROCESS_MODE_DISABLED
		if node.process_mode != mode:
			node.process_mode = mode
		return
	if node.process_mode == Node.PROCESS_MODE_DISABLED:
		node.process_mode = Node.PROCESS_MODE_INHERIT # einmalig, z.B. aus einer früher gespeicherten Szene
	var id = node.get_instance_id()
	if not run:
		if not _held.has(id):
			var list = []
			_hold_tree(node, list)
			_held[id] = list
		return
	var list = _held.get(id)
	if list == null:
		return
	_held.erase(id)
	for f in list:
		var n = instance_from_id(f[0]) as Node
		if n == null:
			continue
		if f[1]:
			n.set_process(true)
		if f[2]:
			n.set_physics_process(true)
		if f[3]:
			n.set_process_internal(true)
		if f[4]:
			n.set_physics_process_internal(true)

func is_held(node: Node) -> bool:
	return _held.has(node.get_instance_id())

# Im Editor auch Nodes anhalten, die später unter einer angehaltenen Wurzel in scope entstehen
func watch(scope: Node) -> void:
	unwatch()
	if not Engine.is_editor_hint() or not scope.is_inside_tree():
		return
	_scope = scope
	_tree = scope.get_tree()
	_tree.node_added.connect(_on_node_added)

func unwatch() -> void:
	if _tree != null and _tree.node_added.is_connected(_on_node_added):
		_tree.node_added.disconnect(_on_node_added)
	_tree = null
	_scope = null
	_new.clear()

# Einmal je Bild: neue Nodes unter angehaltenen Wurzeln anhalten. Erst jetzt, weil Godot die
# Verarbeitung eines Skripts erst bei NOTIFICATION_READY einschaltet und ein AnimationPlayer erst
# beim Abspielen.
func tick() -> void:
	if _new.is_empty():
		return
	var nodes = _new
	_new = []
	for n in nodes:
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var p = n.get_parent()
		while p != null and p != _scope:
			var list = _held.get(p.get_instance_id())
			if list != null:
				_hold_node(n, list) # seine Kinder kamen als eigene node_added
				break
			p = p.get_parent()

func _on_node_added(n: Node) -> void:
	if not _held.is_empty() and _scope != null and _scope.is_ancestor_of(n):
		_new.append(n)

func _hold_tree(n: Node, list: Array) -> void:
	_hold_node(n, list)
	for c in n.get_children(true):
		_hold_tree(c, list)

func _hold_node(n: Node, list: Array) -> void:
	var p = n.is_processing()
	var pp = n.is_physics_processing()
	var pi = n.is_processing_internal()
	var ppi = n.is_physics_processing_internal()
	if not (p or pp or pi or ppi):
		return
	list.append([n.get_instance_id(), p, pp, pi, ppi])
	if p:
		n.set_process(false)
	if pp:
		n.set_physics_process(false)
	if pi:
		n.set_process_internal(false)
	if ppi:
		n.set_physics_process_internal(false)
