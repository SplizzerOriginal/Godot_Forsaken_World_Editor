extends Node3D

# ====================================================
# Seelen-Kugeln nach einem Kill (Video-Fahrplan V5) wie CECPlayer::AddEnergyGfx / _TickEnergyGFX des Original-Clients:
# Der Server schickt mit dem Tod eines Monsters (npc_leave info.soul) die Anzahl je Art an alle Zuschauer; je Kugel eine
# GFX aus gfx\程序联入 (Art 0 grün 绿魂, 1 gelb 黄魂, 2 blau 蓝魂, 3 rot 红魂), Start am Todesort.
#   Steigen   die erste Sekunde zu einem Punkt size m (Größe des Monsters) über dem Todesort, zufällig bis size / 8 m daneben
#             (nur, wenn soul_delay über STAGE s liegt)
#   Fliegen   dann ein Kontrollpunkt seitlich (Kreuzprodukt mit der Senkrechten, zufällig +- halber Abstand) und bis zu einem
#             halben Abstand höher; der Kontrollpunkt wandert zum Ziel (Figur + TARGET_UP m), die Kugel folgt ihm - eine Kurve,
#             die nach soul_delay s (Vorlage des Monsters) genau an der Figur endet
#   Ankunft   die Kugel verschwindet, an der Figur spielt 魂吸收.gfx am Haken HH_spine (grüner Wirbel)
# Das Original dreht die Kugel mit der Figur (SetParentTM); die Kugeln sind rund, hier bleibt die Drehung fest. Ungebundene
# Partikel der Kugel (der grüne Schweif) bleiben in der Welt zurück (gfx_world_trail.gd, wie bei Fertigkeiten an Figuren).
# Video 9 (3:53): Kugel erscheint mit dem Rückstoß der Leiche, schwebt ~1 s, fliegt mit grünem Schweif in einer Kurve zur
# Figur und leuchtet dort ~0,5 s als grüner Wirbel auf.
# ====================================================

const WorldTrail = preload("res://addons/PWE-Manager/GFX/gfx_world_trail.gd")
const GFX = ["程序联入/绿魂.gfx", "程序联入/黄魂.gfx", "程序联入/蓝魂.gfx", "程序联入/红魂.gfx"] # RES_GFX_ENERGY1 ... 4
const ABSORB = "程序联入/魂吸收.gfx" # RES_GFX_ENERGY_IN
const ABSORB_HOOK = "HH_spine"
const STAGE = 1.0 # s Steigen (dwTickStage = dwTickLeft - 1000)
const SNAP = 0.2 # s: so kurz vor dem Ende des Steigens gleich am Punkt
const TARGET_UP = 1.0 # m über den Füßen der Figur
const ABSORB_MAX = 3.0 # s höchstens (das GFX wiederholt sich sonst)
const MAX_ORBS = 64 # mehr gleichzeitig nicht (viele Kills auf einmal)

var attack_fx # attack_fx.gd: Szenen (gfx_scene) und attach
var started = 0 # Kugeln gestartet (Tests)
var absorbed = 0 # Kugeln angekommen
var absorb_bone = "" # Knochen, an dem der letzte Wirbel hing (Tests)
var _orbs: Array = [] # {node, fig, pos, ref, left, stage}


# Kugeln vom Todesort from zur Figur fig: counts = Anzahl je Art (n aus info.soul), size / delay aus der Monster-Vorlage
func add(fig: Node3D, from: Vector3, counts: Array, size: float, delay: float) -> int:
	if attack_fx == null or not is_instance_valid(fig) or delay <= 0.0:
		return 0
	var n = 0
	for kind in mini(counts.size(), GFX.size()):
		var scene: PackedScene = attack_fx._scene(GFX[kind])
		if scene == null:
			continue
		for i in int(counts[kind]):
			if _orbs.size() >= MAX_ORBS:
				return n
			var node: Node3D = scene.instantiate()
			add_child(node)
			node.global_position = from # Maßstab der Szene bleibt (DedaultScale)
			WorldTrail.enable(node)
			var deg = TAU * randf()
			var radius = size / 8.0 * randf()
			var ref = from + Vector3(sin(deg) * radius, size, cos(deg) * radius)
			_orbs.append({"node": node, "fig": fig, "pos": from, "ref": ref, "left": delay,
				"stage": delay - STAGE if delay > STAGE else 0.0, "ctrl": delay <= STAGE})
			n += 1
	started += n
	return n

func active() -> int:
	return _orbs.size()

func _process(delta: float) -> void:
	for o in _orbs.duplicate():
		var fig = o["fig"]
		var node: Node3D = o["node"]
		if not is_instance_valid(fig) or not fig.is_inside_tree() or not is_instance_valid(node):
			_drop(o)
			continue
		var target: Vector3 = fig.global_position + Vector3.UP * TARGET_UP
		var pos: Vector3 = o["pos"]
		var left: float = o["left"]
		if o["stage"] > 0.0 or o["ctrl"]:
			if not o["ctrl"] and left > o["stage"] + delta:
				if left > o["stage"] + delta + SNAP:
					pos += (o["ref"] - pos) * (delta / (left - o["stage"]))
				else:
					pos = o["ref"]
			else:
				# Kontrollpunkt der Kurve: seitlich (Kreuzprodukt mit der Senkrechten) und etwas höher als die Kugel
				var dir: Vector3 = o["ref"] - fig.global_position
				var side = dir.cross(Vector3.UP)
				side = side.normalized() if side.length() > 0.0001 else Vector3.ZERO
				var ref = side * dir.length() * (randf() - 0.5)
				ref.y += dir.length() * 0.5 * randf()
				o["ref"] = ref + pos
				o["stage"] = 0.0
				o["ctrl"] = false
			left -= delta
		elif left > delta:
			var p = delta / left
			o["ref"] += (target - o["ref"]) * p
			var dist = (target - pos).length() * p
			var to_ref: Vector3 = o["ref"] - pos
			if to_ref.length() > 0.0001:
				pos += to_ref.normalized() * dist
			left -= delta
		elif left > 0.0:
			pos = target
			left = 0.0
		else:
			_arrive(o)
			continue
		o["pos"] = pos
		o["left"] = left
		node.global_position = pos

# angekommen: Kugel weg, Wirbel an der Figur
func _arrive(o: Dictionary) -> void:
	_drop(o)
	absorbed += 1
	var fig = o["fig"]
	if not is_instance_valid(fig) or not fig.is_inside_tree():
		return
	var n = attack_fx.attach(fig, fig.get("model"), ABSORB, ABSORB_HOOK)
	if n == null:
		return
	absorb_bone = str(n.bone_name) if n is BoneAttachment3D else ""
	var g = n if n.has_method("player_length_ms") else n.find_child("*", false, false)
	var life = ABSORB_MAX
	if g != null and g.has_method("player_length_ms"):
		life = clampf(g.player_length_ms() / 1000.0, 0.3, ABSORB_MAX)
	get_tree().create_timer(life).timeout.connect(n.queue_free)

func _drop(o: Dictionary) -> void:
	_orbs.erase(o)
	if is_instance_valid(o["node"]):
		o["node"].queue_free()

# alle Kugeln weg (Weltwechsel)
func clear() -> void:
	for o in _orbs.duplicate():
		_drop(o)
