extends Node3D

# ====================================================
# Platzhalter einer nativen GFX in einer Szene (Performance-Fahrplan 3, C1d): steht dort, wo vorher die Knoten-GFX stand
# (Karten-Effekt, CoGfx eines Modells oder einer Waffe) - mit ihrem Namen, ihrer Lage samt Grundgröße und ihren Metas (z.B.
# valid_time der Karten-Objekte, angelica_world_objects.gd). Im Baum spielt er die GFX endlos über den Effekt-Manager der
# Welt (manager, setzt der Client), an sich selbst gebunden, mit Tempo und Alpha der alten GFX: unsichtbar geschaltet
# (Tageszeit, Abstand, ausgeblendete Figur) zeichnet der Manager sie nicht, aus dem Baum genommen endet sie, wieder
# eingehängt beginnt sie neu. Ohne Manager oder mit einer nicht vorbereiteten Vorlage bleibt er leer.
# Angelegt von fw_gfx.gd nativize_tree / nativize_scene.
# ====================================================

static var manager: Node3D = null # FwGfxManager der laufenden Welt (attack_fx.gd setup), null = keiner

@export var gfx_path: String = ""
@export var speed: float = 1.0
@export var alpha: float = 1.0
var handle: int = -1


func _enter_tree() -> void:
	var m = manager
	if handle >= 0 or gfx_path == "" or m == null or not is_instance_valid(m) or not m.is_inside_tree() \
			or not m.is_prepared(gfx_path):
		return
	handle = m.play_on_node(gfx_path, self, Transform3D.IDENTITY)
	if handle >= 0:
		m.set_speed(handle, speed)
		m.set_alpha(handle, alpha)

func _exit_tree() -> void:
	var m = manager
	if handle >= 0 and m != null and is_instance_valid(m):
		m.stop(handle)
	handle = -1

# Läuft die GFX (Test)?
func playing() -> bool:
	var m = manager
	return handle >= 0 and m != null and is_instance_valid(m) and m.alive(handle)
