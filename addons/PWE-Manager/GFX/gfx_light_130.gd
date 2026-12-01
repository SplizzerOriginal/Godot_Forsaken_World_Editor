@tool
extends Light3D

# ====================================================
# Laufzeit-Treiber für GFXELEMENTID 130 (A3DGFXLight), angelegt von create_id_130.gd.
# A3DGFXLight::TickAnimation übernimmt jeden Frame aus dem aktuellen KeyPoint:
#   Position = kp.m_vPos
#   Richtung = kp.m_vDir * (0, 0, 1)      (nur Spot / Directional)
#   Diffuse  = kp.m_color                 (RGB + Alpha)
# Den KeyPoint-Zustand bestimmt gfx_keypoint_eval.gd wie A3DGFXKeyPointSet::TickAnimation,
# die Zeit läuft wie in den ID_100-Shadern (Time_Manual / GlobalLoopTime / RepeatCount ...).
# Im Spiel fern oder außerhalb des Bildes seltener (Performance-Fahrplan P7 D): Port Kalaires hat 131 Lichter (Laternen, fast
# alle mit Farb-Rauschen 107, flackern also wirklich), je Bild alle zusammen 0,9 ms - davon nur 7 näher als 60 m. Der Zustand
# hängt nur an der Uhr, ein ausgelassenes Bild holt das nächste nach. Gesetzt wird nur, was sich geändert hat.
# ====================================================

const KP = preload("gfx_keypoint_eval.gd")

const LIGHT_POINT = 1
const LIGHT_SPOT = 2
const LIGHT_DIRECTIONAL = 3

@export_group("Time_Settings")
@export var Time_Manual: bool = false
## Manuelle Zeit in ms (entspricht dem Shader-Parameter "Time")
@export var Time_Ms: float = 0.0
var Time_Rate = 1.0 # Tempo der eigenen Uhr ohne Time_Manual (Freilauf des Kopfs, gfx_data_node.gd), nicht gespeichert
@export var GlobalLoopTime: float = 3000.0
@export var LocalStartTime: float = 0.0
@export var LocalTotalTime: float = 3000.0
@export var Is_Endless: bool = false
@export var RepeatCount: int = 1
@export var RepeatDelay: float = 0.0

@export_group("Light")
## A3DLIGHTTYPE: 1 = Point, 2 = Spot, 3 = Directional
@export var Light_Type: int = LIGHT_POINT
## Helligkeit aus Range + Attenuation0..2 (siehe create_id_130.gd)
@export var Energy_Base: float = 1.0
## true: Diffuse * Alpha * 2 (Szenenlicht), false: Diffuse ohne Alpha (InnerUse)
@export var Use_Alpha_Energy: bool = true

@export_group("KeyPoints")
@export var keypoints: Array = []

const LOD_CHECK = 0.5 # s zwischen zwei Prüfungen
const LOD_STEPS = [[30.0, 0.0], [90.0, 1.0 / 15.0], [INF, 1.0 / 8.0]] # bis Abstand (m) zum Rand der Reichweite: kleinster Schritt (s)
const LOD_HIDDEN = 0.25 # s: die Reichweite liegt außerhalb des Bildes
var _lod_check = 0.0
var lod_step = 0.0 # s (auch für den Welt-Test)
var _lod_acc = INF # das erste Bild setzt sofort


func _process(delta: float) -> void:
	if not Engine.is_editor_hint():
		_lod_check -= delta
		if _lod_check <= 0.0:
			_lod_check = LOD_CHECK
			lod_step = _camera_step()
		_lod_acc += delta
		if _lod_acc < lod_step:
			return
		_lod_acc = 0.0
	apply_time(_clock_ms())

# Kleinster Abstand zwischen zwei Takten (s) nach Abstand der Kamera zur Reichweite des Lichts und Blick
func _camera_step() -> float:
	var cam = get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return 0.0
	var p = global_position
	var r = INF # Richtungslicht: überall
	var me: Node = self # "self is OmniLight3D" lehnt GDScript ab (das Skript erweitert Light3D)
	if me is OmniLight3D:
		r = me.omni_range
	elif me is SpotLight3D:
		r = me.spot_range
	var d = maxf(0.0, p.distance_to(cam.global_position) - r)
	if d > 0.0:
		for pl in cam.get_frustum():
			if (pl as Plane).distance_to(p) > r:
				return LOD_HIDDEN
	for st in LOD_STEPS:
		if d <= st[0]:
			return st[1]
	return LOD_HIDDEN

func _clock_ms() -> float:
	return KP.driver_clock_ms(Time_Manual, Time_Ms, Time_Rate)

# Setzt das Licht auf den Zustand zur globalen Zeit active_time (ms)
func apply_time(active_time: float) -> void:
	var t = element_time(active_time)
	var active = Is_Endless or (t >= LocalStartTime and t <= LocalTotalTime)
	if not active or keypoints.is_empty():
		# Vor StartTime, in der RepeatDelay-Pause und nach dem Ende ist das Licht aus
		visible = false
		return

	var state = evaluate(t - LocalStartTime)
	var basis = transform.basis
	if Light_Type != LIGHT_POINT:
		# Angelica leuchtet entlang +Z der KeyPoint-Richtung, Godot-Lichter entlang -Z
		var dir: Vector3 = ((state["dir"] as Quaternion) * Vector3.BACK).normalized()
		if dir.length() > 0.000001:
			var up = Vector3.RIGHT if absf(dir.y) > 0.999 else Vector3.UP
			basis = Basis.looking_at(dir, up)
	# Nur bei Änderung: Light3D meldet jede gesetzte Lage dem Editor als neue Konfigurations-Warnung, auch dieselbe, und
	# der Szenen-Dock baut darauf alle Einträge neu auf (bei einer großen Map Hänger von 0,13 s, P4-B)
	var xf = Transform3D(basis, state["pos"])
	if not transform.is_equal_approx(xf):
		transform = xf

	var c: Color = state["color"]
	var col = Color(c.r, c.g, c.b)
	if light_color != col:
		light_color = col
	var e = Energy_Base * (c.a * 2.0 if Use_Alpha_Energy else 1.0)
	if light_energy != e:
		light_energy = e
	if not visible:
		visible = true

# Element-Zeit in ms (identisch zur Zeit-Synchronisation der ID_100-Shader)
func element_time(active_time: float) -> float:
	return KP.element_time(active_time, GlobalLoopTime, LocalStartTime, LocalTotalTime, RepeatCount, RepeatDelay)

# span_ms = Zeit seit StartTime. Liefert {pos, dir, color, scale, rad}.
func evaluate(span_ms: float) -> Dictionary:
	return KP.evaluate(keypoints, span_ms)
