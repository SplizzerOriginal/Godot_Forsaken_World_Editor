extends RefCounted

# ====================================================
# Knoten- und Skript-Zähler (Performance-Fahrplan 4 A1; Wunsch des Spielers: sehen, wie viel "alte Technik" - Knoten mit
# GDScript - noch läuft und ob man sie herunterschrauben kann). Für den Ressourcenmonitor (F11) und den Bildraten-Prüfstand.
#   var c = NodeCensus.new()
#   c.start(get_tree())   zählt ab jetzt (einmal den ganzen Baum durchgehen, dann Signale node_added / node_removed)
#   c.step()              je Bild: prüft höchstens STEP_NODES Skript-Knoten, ob sie takten (ein Durchgang je PASS_MSEC)
#   c.full_pass()         alles auf einmal prüfen (Prüfstand, nicht im laufenden Spiel)
#   c.stop()
# Werte:
#   added / removed       eingehängte / ausgehängte Knoten seit start (laufen hoch; Umhängen zählt beides). Jeder neue Knoten
#                         kostet beim Anlegen (instantiate, _ready, Einhängen) - viele je Sekunde = teure alte Technik.
#   in_tree               Knoten im Baum (Performance OBJECT_NODE_COUNT zählt auch die außerhalb: Vorräte, Kopien)
#   scripted()            Knoten mit Skript im Baum
#   processing / physics  davon mit _process / _physics_process an (letzter vollständiger Durchgang): je Bild ein
#                         Skript-Aufruf je Knoten
#   by_script             Skript-Datei (ohne Endung) -> [Knoten, takten, Physik] (letzter Durchgang); top() sortiert
#   samples               Name -> Pfad eines Knotens damit (zum Finden der Skripte ohne Datei / eingebettet)
# Kosten, solange gezählt wird: ein Skript-Aufruf je ein- / ausgehängtem Knoten und STEP_NODES Prüfungen je Bild.
# ====================================================

const STEP_NODES = 400
const PASS_MSEC = 1000

var added = 0
var removed = 0
var in_tree = 0
var processing = 0
var physics = 0
var by_script = {}
var samples = {}
var passes = 0 # fertige Durchgänge

var _tree: SceneTree = null
var _nodes = {} # Instanz-ID -> Knoten mit Skript im Baum
var _names = {} # Skript -> Name
var _pass: Array = [] # Instanz-IDs des laufenden Durchgangs
var _i = 0
var _tally = {}
var _proc = 0
var _phys = 0
var _pass_at = 0


func start(tree: SceneTree) -> void:
	if _tree != null:
		return
	_tree = tree
	_nodes.clear()
	in_tree = 0
	var stack: Array = [tree.root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		in_tree += 1
		if n.get_script() != null:
			_nodes[n.get_instance_id()] = n
		stack.append_array(n.get_children(true))
	tree.node_added.connect(_on_added)
	tree.node_removed.connect(_on_removed)
	_begin_pass()

func stop() -> void:
	if _tree == null:
		return
	if _tree.node_added.is_connected(_on_added):
		_tree.node_added.disconnect(_on_added)
	if _tree.node_removed.is_connected(_on_removed):
		_tree.node_removed.disconnect(_on_removed)
	_tree = null
	_nodes.clear()
	_pass.clear()
	_names.clear()

func running() -> bool:
	return _tree != null

func scripted() -> int:
	return _nodes.size()

# Ein Stück des Durchgangs (je Bild aufrufen)
func step() -> void:
	if _tree == null:
		return
	if _i >= _pass.size():
		if Time.get_ticks_msec() - _pass_at < PASS_MSEC:
			return
		_begin_pass()
	_check(mini(_i + STEP_NODES, _pass.size()))

# Neuer Durchgang und gleich ganz durch
func full_pass() -> void:
	if _tree == null:
		return
	_begin_pass()
	_check(_pass.size())

# [[Name, Knoten, takten, Physik], ...] nach Takten (by_count: nach Anzahl), dann dem anderen; höchstens n
func top(n: int, by_count: bool = false) -> Array:
	var rows: Array = []
	for k in by_script:
		var t: Array = by_script[k]
		rows.append([k, t[0], t[1], t[2]])
	var a_i = 1 if by_count else 2
	var b_i = 2 if by_count else 1
	rows.sort_custom(func(a, b): return a[a_i] > b[a_i] if a[a_i] != b[a_i] else (a[b_i] > b[b_i] if a[b_i] != b[b_i] else a[0] < b[0]))
	return rows.slice(0, n)

func _begin_pass() -> void:
	_pass = _nodes.keys()
	_i = 0
	_tally = {}
	_proc = 0
	_phys = 0
	_pass_at = Time.get_ticks_msec()

func _check(end: int) -> void:
	while _i < end:
		var n = _nodes.get(_pass[_i])
		_i += 1
		if n == null or not is_instance_valid(n):
			continue
		var s = n.get_script()
		if s == null:
			continue
		var name = _name(s, n)
		var t = _tally.get(name)
		if t == null:
			t = [0, 0, 0]
			_tally[name] = t
			samples[name] = str(n.get_path())
		t[0] += 1
		if n.is_processing():
			t[1] += 1
			_proc += 1
		if n.is_physics_processing():
			t[2] += 1
			_phys += 1
	if _i >= _pass.size():
		processing = _proc
		physics = _phys
		by_script = _tally
		passes += 1

# Skript -> Name: Datei ohne Endung; eingebettet: Szene; ohne Datei (innere Klasse wie hud.gd CoolOverlay, gebaute Skripte):
# Name des ersten Knotens damit
func _name(s: Script, n: Node) -> String:
	var v = _names.get(s)
	if v != null:
		return v
	var p = s.resource_path
	var out = "(ohne Datei: %s)" % String(n.name).trim_prefix("@").get_slice("@", 0)
	if p.contains("::"): # eingebettet in eine Szene
		out = p.get_slice("::", 0).get_file().get_basename() + " (eingebettet)"
	elif p != "":
		out = p.get_file().get_basename()
	_names[s] = out
	return out

func _on_added(n: Node) -> void:
	added += 1
	in_tree += 1
	if n.get_script() != null:
		_nodes[n.get_instance_id()] = n

func _on_removed(n: Node) -> void:
	removed += 1
	in_tree -= 1
	_nodes.erase(n.get_instance_id())
