extends Node3D

# ====================================================
# Wellen an der Wasseroberfläche um Figuren im Wasser (CECPlayer::_TickCommonGFX): steht der Wasserspiegel über den Füßen
# (höchstens DEPTH m darüber, mindestens 2 cm - das Original fragt "Spiegel 2 cm über dem Gelände"), liegt an der
# Oberfläche über der Figur, in ihrer Blickrichtung, 人物游动水圈.gfx (RES_GFX_WATER_WAVE_STILL, steht / treibt) bzw.
# 人物游动水波.gfx (RES_GFX_WATER_WAVE_MOVE, läuft / schwimmt) - 1 cm über dem Spiegel, ist die Kamera unter Wasser 1 cm
# darunter; die andere blendet aus (_fade_out_gfx), außerhalb des Wassers beide. Die Wasser-Blasen (RES_GFX_AIR_BUBBLE /
# SWIM_BUBBLE) lädt das Original nicht (auskommentiert).
# Die Ringe (Partikel, IsBind 0) bleiben, wo sie entstanden sind (Lage-Geschichte gfx_world_trail.gd). Abweichend vom Original
# (SetParentTM mit der Blickrichtung) behalten beide Wellen die Richtung, mit der sie begannen, und folgen der Figur nur im
# Ort: die Ring-Textur ist unregelmäßig, neue Ringe in der jeweils neuen Blickrichtung sahen aus, als drehten sich die Wellen
# mit der Figur (Vermerk des Spielers 06.12.).
# update([[Figur, Modell, bewegt sich], ...], Kamera) jedes Bild (world_screen.gd).
# ====================================================

const WorldTrail = preload("res://addons/PWE-Manager/GFX/gfx_world_trail.gd") # die Spur bleibt hinter der Figur
const Water = preload("water.gd")
const STILL_GFX = "程序联入/人物游动水圈.gfx"
const MOVE_GFX = "程序联入/人物游动水波.gfx"
const DEPTH = 4.0 # m
const FADE_MS = 500

var attack_fx # attack_fx.gd: GFX-Szenen (_scene) und Ausblenden (fade_out)
var water # water.gd der Map
var _waves = {} # Instanz-ID der Figur -> {"still": Halter, "move": Halter}

func update(figs: Array, camera: Camera3D) -> void:
	var seen = {}
	var cam_under = camera != null and water != null and water.under(camera.global_position)
	for e in figs:
		var fig = e[0]
		if not is_instance_valid(fig) or not fig.is_inside_tree():
			continue
		var key = fig.get_instance_id()
		seen[key] = true
		var w: Dictionary = _waves.get(key, {})
		_waves[key] = w
		var pos: Vector3 = fig.global_position
		var wh = water.height_at(pos) if water != null else Water.NONE
		var off = pos.y - wh
		if wh == Water.NONE or off <= -DEPTH or off > -0.02:
			_fade(w, "still")
			_fade(w, "move")
			continue
		var kind = "move" if e[2] else "still"
		_fade(w, "still" if e[2] else "move")
		var h = w.get(kind)
		if h == null or not is_instance_valid(h) or h.has_meta("fading"):
			h = _start(kind)
			w[kind] = h
		if h != null:
			var model = e[1] as Node3D
			var yaw = model.global_rotation.y if model != null and is_instance_valid(model) else fig.global_rotation.y
			if not h.has_meta("yaw"):
				h.set_meta("yaw", yaw)
			yaw = float(h.get_meta("yaw"))
			h.global_transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(pos.x, wh + (-0.01 if cam_under else 0.01), pos.z))
	for key in _waves.keys():
		if not seen.has(key):
			_fade(_waves[key], "still")
			_fade(_waves[key], "move")
			_waves.erase(key)

# Wellen einer Figur (Test)
func waves_of(fig: Node) -> Dictionary:
	var out = {}
	var w: Dictionary = _waves.get(fig.get_instance_id(), {})
	for k in w:
		if is_instance_valid(w[k]) and not w[k].has_meta("fading"):
			out[k] = w[k]
	return out

func _start(kind: String) -> Node3D:
	var scene = attack_fx._scene(MOVE_GFX if kind == "move" else STILL_GFX) if attack_fx != null else null
	if scene == null:
		return null
	var holder = Node3D.new()
	holder.name = "Welle_" + kind
	add_child(holder)
	var gfx = scene.instantiate()
	holder.add_child(gfx)
	if gfx is Node3D:
		WorldTrail.enable(gfx)
	holder.set_meta("fade_gfx", gfx)
	holder.set_meta("fade_ms", FADE_MS)
	return holder

func _fade(w: Dictionary, kind: String) -> void:
	var h = w.get(kind)
	w.erase(kind)
	if h != null and is_instance_valid(h) and attack_fx != null:
		attack_fx.fade_out(h)
