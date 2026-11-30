extends Node

# ====================================================
# Klang-Einstellungen des Clients (Bug-Fahrplan B28) wie CECGame::SetGameVolume: drei Busse unter "Master"
#   Musik     Hintergrundmusik (music.gd)                  an mit "Spielsounds" (music), Lautstärke music_vol
#   Effekte   alle übrigen Klänge (Fertigkeiten, GFX, ...)  an mit "Effekte" (sound), Lautstärke sound_vol
#   Umgebung  Umgebungsklang der Gebiete (music.gd) und die  an mit "Effekte" (sound), Lautstärke env_vol
#             Klangpunkte der Map (Gruppe "Sounds" des Map-Imports)
# Lautstärken 0 - 99 (Regler mit 100 Stufen), linear vol / 99, 0 = stumm.
# Hängt als Knoten unter dem Spiel (main.gd, Rolle Client): wendet die Einstellungen beim Start an und legt jeden neuen
# Klang-Spieler, der noch auf "Master" steht, auf "Effekte" bzw. "Umgebung" (SceneTree.node_added) - so braucht weder der
# Map-Import noch das GFX-Plugin einen eigenen Bus.
# ====================================================

const Settings = preload("../common/settings.gd")
const MUSIC = &"Musik"
const EFFECTS = &"Effekte"
const AMBIENCE = &"Umgebung"
const MAP_SOUNDS = "Sounds" # Gruppe der Klangpunkte im Map-Import (angelica_world.gd _build_sounds)

var routed = 0 # Klang-Spieler umgelegt (Tests)


func _ready() -> void:
	ensure_buses()
	apply_settings(Settings.new("client"))
	get_tree().node_added.connect(_on_node_added)

static func ensure_buses() -> void:
	for bus in [MUSIC, EFFECTS, AMBIENCE]:
		if AudioServer.get_bus_index(bus) < 0:
			var i = AudioServer.bus_count
			AudioServer.add_bus(i)
			AudioServer.set_bus_name(i, bus)
			AudioServer.set_bus_send(i, &"Master")

# Wie SetGameVolume(bEnableMusic, bEnableSound, nMusicVol, nSoundVol, nEnvSoundVol)
static func apply(music_on: bool, sound_on: bool, music_vol: int, sound_vol: int, env_vol: int) -> void:
	ensure_buses()
	_set_bus(MUSIC, music_vol if music_on else 0)
	_set_bus(EFFECTS, sound_vol if sound_on else 0)
	_set_bus(AMBIENCE, env_vol if sound_on else 0)

static func apply_settings(s: Settings) -> void:
	apply(s.value("music"), s.value("sound"), s.value("music_vol"), s.value("sound_vol"), s.value("env_vol"))

static func _set_bus(bus: StringName, vol: int) -> void:
	var i = AudioServer.get_bus_index(bus)
	var v = clampf(vol / 99.0, 0.0, 1.0)
	AudioServer.set_bus_mute(i, v <= 0.0)
	AudioServer.set_bus_volume_db(i, linear_to_db(maxf(v, 0.0001)))

# Lautstärke eines Busses 0 .. 1 (0 auch bei stumm; Tests)
static func level(bus: StringName) -> float:
	var i = AudioServer.get_bus_index(bus)
	if i < 0 or AudioServer.is_bus_mute(i):
		return 0.0
	return db_to_linear(AudioServer.get_bus_volume_db(i))

func _on_node_added(n: Node) -> void:
	if not (n is AudioStreamPlayer or n is AudioStreamPlayer2D or n is AudioStreamPlayer3D):
		return
	if n.bus != &"Master":
		return
	var parent = n.get_parent()
	n.bus = AMBIENCE if parent != null and str(parent.name) == MAP_SOUNDS else EFFECTS
	routed += 1
