@tool
extends Texture2DArray

# ====================================================
# Texture2DArray, das sich selbst speichern lässt (Terrain: Bodentexturen und Masken).
# Ein zur Laufzeit gebautes Texture2DArray speichert Godot über die Grafikkarte zurück -
# headless gar nicht, das Array wäre nach dem Laden leer. Hier liegen die Bilder selbst in der
# Datei (layer_images), beim Laden entsteht das Array daraus neu.
# ====================================================

# Der Client (main.gd) stellt keep_images aus: nach dem Aufbau des Arrays braucht er die Bilder nicht mehr, sie lagen sonst
# doppelt im RAM (Performance-Fahrplan P7 F, s1 Sicht 10: 12 MB). Die Umwandlung behält sie - sie speichert damit.
static var keep_images = true

@export_storage var layer_images: Array = []: # Image je Ebene, alle gleich groß und gleiches Format
	set(value):
		layer_images = value
		if not value.is_empty():
			create_from_images(value)
			if not keep_images:
				layer_images = []

func _validate_property(property: Dictionary) -> void:
	if property.name == "_images":
		property.usage &= ~PROPERTY_USAGE_STORAGE
