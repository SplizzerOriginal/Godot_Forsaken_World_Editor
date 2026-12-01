extends RefCounted

# ====================================================
# Animationen nach Abstand (Performance: Port Kalaires lief mit 30 FPS, 2026-11-30). Die AnimationPlayer der NPCs, fremden
# Figuren und Map-Modelle (angelica_world_model.gd) laufen nicht mehr jedes Bild von selbst (callback_mode_process MANUAL):
# update() schiebt sie mit advance() weiter - nah jedes Bild, weiter weg seltener (STEPS), außerhalb des Bildes oder
# unsichtbar alle HIDDEN_STEP s. Die Zeit geht nicht verloren: advance() bekommt die ganze Zeit seit dem letzten Schritt, Abläufe
# enden also pünktlich. Die eigene Figur läuft wie bisher jedes Bild.
# Gemessen in Port Kalaires (141 Animationen, 10.800 Spuren, 5.700 Knochen): alle jedes Bild 3,4 ms; davon nur 14 näher als
# 20 m und 65 im Bild.
# Mixer, die schon jemand anderes von Hand führt (MANUAL, z.B. gfx_model_160.gd), bleiben unberührt.
# ====================================================

const STEPS = [[20.0, 0.0], [45.0, 1.0 / 30.0], [90.0, 1.0 / 15.0], [INF, 1.0 / 8.0]] # bis Abstand (m): kleinster Schritt (s)
const HIDDEN_STEP = 0.25 # s: außerhalb des Bildes / unsichtbar
const VIEW_RADIUS = 5.0 # m: Kugel um die Figur für den Blick-Test (auch große Monster am Bildrand)
const ACC_META = &"anim_lod_acc"
const OWN_META = &"anim_lod" # dieser Mixer steht auf MANUAL, weil anim_lod ihn führt

static var last_managed = 0 # Ressourcenmonitor (ausführlich): geführte Mixer im letzten update
static var advanced_total = 0 # ebenso: Schritte insgesamt (je Bild = Zuwachs / Bilder)
var _models: Array = [] # Map-Modelle (animation_player()), aus den Kacheln
var advanced = 0 # Messung / Test: Schritte im letzten update
var managed = 0 # Messung / Test: geführte Mixer im letzten update


# Map-Modelle unter node (Objects/Models einer Kachel oder Map) mitführen
func add_models(node: Node) -> void:
	if node == null:
		return
	for c in node.get_children():
		if c.has_method("animation_player"):
			_models.append(c)

# Einmal je Bild: figures = Knoten mit der Eigenschaft anim (world_npc.gd, remote_player.gd)
func update(delta: float, cam: Camera3D, figures: Array) -> void:
	advanced = 0
	managed = 0
	var planes: Array = cam.get_frustum() if cam != null and cam.is_inside_tree() else []
	var cam_pos = cam.global_position if not planes.is_empty() else Vector3.ZERO
	for f in figures:
		if is_instance_valid(f) and f.anim != null:
			_step(f.anim, f, delta, planes, cam_pos)
	var i = 0
	while i < _models.size():
		var m = _models[i]
		if not is_instance_valid(m):
			_models.remove_at(i)
			continue
		var p = m.animation_player()
		if p != null:
			_step(p, m, delta, planes, cam_pos)
		i += 1
	last_managed = managed
	advanced_total += advanced

func _step(a: AnimationMixer, at: Node3D, delta: float, planes: Array, cam_pos: Vector3) -> void:
	if not is_instance_valid(a):
		return
	if a.callback_mode_process != AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL:
		a.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		a.set_meta(OWN_META, true)
	elif not a.has_meta(OWN_META):
		return # führt schon ein anderer
	if not a.active or not a.is_inside_tree() or not a.can_process():
		return # angehalten (z.B. ferne Map-Objekte, angelica_world_objects.gd)
	managed += 1
	var acc = float(a.get_meta(ACC_META, 0.0)) + delta
	var step = 0.0
	if not planes.is_empty():
		step = HIDDEN_STEP
		if at.is_visible_in_tree():
			var p = at.global_position + Vector3.UP
			var inside = true
			for pl in planes:
				if (pl as Plane).distance_to(p) > VIEW_RADIUS:
					inside = false
					break
			if inside:
				var d = p.distance_to(cam_pos)
				for s in STEPS:
					if d <= s[0]:
						step = s[1]
						break
	if acc >= step:
		a.advance(acc)
		acc = 0.0
		advanced += 1
	a.set_meta(ACC_META, acc)
