@tool
extends Node3D

# ====================================================
# ECModel einer Map (ECWDFILEECMODEL, angelica_world.gd): die Szene der .ecm läuft mit der
# Aktion aus der Map, im Spiel wie im Editor. Die Aktion ist meist eine kombinierte der
# .ecm; fehlt sie im AnimationPlayer, gelten ihre Basis-Aktionen, und ein Modell mit nur einer
# Animation spielt diese (wie gfx_ecmodel_230.gd).
# Wie oft: wie das Original (CECOrnamentMan: PlayActionByName mit den Durchläufen der .ecm) - endlose Aktionen immer
# wieder, endliche (Meta action_loops der Szene, ecm_importer.gd) so oft wie die .ecm sagt, danach bleibt das letzte Bild
# stehen. Ohne die Meta (älterer Import) endlos. Jedes Modell beginnt bis zu 1 s versetzt (pModel->Tick(rand() % 1000)).
# Im Spiel auf der GPU (angelica_gpu_anim.gd, Performance-Fahrplan 4 W5): die Aktion einmal je Modell-Typ gebacken, je Bild
# kein Prozessor mehr (vorher lief jeder AnimationPlayer immer, auch außerhalb des Bildes); im Editor und ohne passende
# Materialien der AnimationPlayer.
# Das Modell hängt als interner Knoten darunter und wird nicht mit der Map gespeichert.
# ====================================================

const ModelLight = preload("../ECM/angelica_model_light.gd")
const GpuAnim = preload("../ECM/angelica_gpu_anim.gd")

## Importierte Szene der .ecm
@export var Model_Scene: PackedScene:
	set(value):
		Model_Scene = value
		_queue()
## Aktion aus der Map (kombinierte Aktion der .ecm)
@export var Action_Name: String = "":
	set(value):
		Action_Name = value
		_queue()
## Basis-Aktionen der kombinierten Aktion (aus der .ecm)
@export var Base_Actions: PackedStringArray = []:
	set(value):
		Base_Actions = value
		_queue()

var _model: Node = null
var _player: AnimationPlayer = null
var _anim: StringName = &""
var _queued = false
var _runs_left = -1 # Durchläufe der Aktion übrig (-1 = endlos)
var _fig = null # GPU-Figur (angelica_gpu_anim.gd) oder null


func _ready() -> void:
	_queue()

# Einmal je Frame neu aufbauen, auch wenn mehrere Eigenschaften zugleich gesetzt werden
func _queue() -> void:
	if not _queued:
		_queued = true
		_rebuild.call_deferred()

func _rebuild() -> void:
	_queued = false
	if not is_inside_tree():
		return
	if _model != null:
		remove_child(_model)
		_model.queue_free()
	_model = null
	_player = null
	_fig = null
	_anim = &""
	if Model_Scene == null:
		return
	_model = Model_Scene.instantiate()
	ModelLight.prepare(_model, 0.0) # Licht wie Fixed Function, ohne Zusatz-Leuchten (Licht-Fahrplan L1)
	ModelLight.cast_shadow(_model) # wirft Schatten (L4)
	add_child(_model, false, Node.INTERNAL_MODE_BACK)
	_player = _find_player(_model)
	if _player == null:
		return
	_anim = _match(Action_Name)
	for base in Base_Actions:
		if _anim == &"":
			_anim = _match(base)
	if _anim == &"":
		var names = Array(_player.get_animation_list()).filter(func(n): return n.get_slice("/", n.get_slice_count("/") - 1) != "RESET")
		if names.size() == 1:
			_anim = StringName(names[0])
	if _anim == &"":
		return
	_runs_left = -1
	var loops: Dictionary = _model.get_meta("action_loops", {})
	var act = String(_anim).get_slice("/", String(_anim).get_slice_count("/") - 1)
	for n in [Action_Name, act]:
		if loops.has(n):
			if int(loops[n][0]) > 0:
				_runs_left = randi_range(int(loops[n][0]), int(loops[n][1]))
				_player.get_animation(_anim).loop_mode = Animation.LOOP_NONE
			break
	_fig = GpuAnim.adopt(_model, Model_Scene, [])
	if _fig != null and _fig.play(String(_anim), 0.0, _runs_left, randf()):
		return
	_player.animation_finished.connect(_on_finished)
	_player.play(_anim)
	_player.advance(randf()) # versetzt wie das Original (Tick(rand() % 1000) gleich nach dem Start)

# Ende eines Durchlaufs: endlos (oder fremd auf einmal gestellt) von vorn, endlich bis die Zahl erreicht ist
func _on_finished(_name: StringName) -> void:
	if _runs_left > 0:
		_runs_left -= 1
	if _runs_left != 0:
		_player.play(_anim)

# AnimationPlayer des Modells (null ohne / vor dem Aufbau), z.B. für Tests und Messungen
func animation_player() -> AnimationPlayer:
	return _player

# GPU-Figur des Modells (null: der AnimationPlayer spielt)
func gpu_figure():
	return _fig

# Läuft die Aktion noch (GPU oder AnimationPlayer)?
func playing() -> bool:
	if _fig != null:
		return _fig.is_playing()
	return _player != null and _player.is_playing()

func _find_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node
	for child in node.get_children(true):
		var p = _find_player(child)
		if p != null:
			return p
	return null

# Angelica-Aktionsname -> Animation (auch in benannten Bibliotheken, ohne Groß/Klein)
func _match(act_name: String) -> StringName:
	if act_name == "":
		return &""
	for n in _player.get_animation_list():
		if n == act_name or n.get_slice("/", n.get_slice_count("/") - 1).to_lower() == act_name.to_lower():
			return StringName(n)
	return &""
