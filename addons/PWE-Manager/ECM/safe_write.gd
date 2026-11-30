@tool
extends RefCounted

# ====================================================
# Dateien so schreiben, dass kein anderer Prozess eine halb geschriebene Datei sieht (Performance-Fahrplan P4-C: der
# Export wandelt mehrere Maps / Teile gleichzeitig um, und sie teilen sich Modelle, GFX, Shader, Texturen und Caches).
# Erst in eine Zwischendatei im selben Ordner (gleiche Endung, damit ResourceSaver den passenden Speicherer findet), dann
# umbenennen - rename ersetzt unter Linux atomar. Schreiben zwei Prozesse dieselbe Datei, gewinnt der letzte; beide Fassungen
# sind vollständig und gleich. Die Umwandlungs-Prozesse speichern ohne UID (kein Editor), Verweise gehen über den Pfad - das
# Umbenennen ändert daran nichts.
# Im Editor (Leiste ECM-GFX-MAP, einzelne ECM / GFX) direkt wie bisher: dort vergibt der Editor UIDs je Pfad, eine
# Zwischendatei bekäme eine eigene.
# Bleibt nach einem Abbruch eine Zwischendatei liegen (Name mit TEMP_MARK), räumt export_job.gd --job=cleanup sie weg.
# ====================================================

const TEMP_MARK = ".~tmp"

# Ressource speichern (wie ResourceSaver.save) -> Fehlercode
static func save_resource(res: Resource, path: String, flags: int = 0) -> int:
	if Engine.is_editor_hint():
		return ResourceSaver.save(res, path, flags)
	var tmp = temp_path(path)
	var err = ResourceSaver.save(res, tmp, flags)
	if err != OK:
		DirAccess.remove_absolute(tmp)
		return err
	return _commit(tmp, path)

# Bytes als Datei -> Fehlercode
static func store_bytes(path: String, bytes: PackedByteArray) -> int:
	var tmp = path if Engine.is_editor_hint() else temp_path(path)
	var f = FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_buffer(bytes)
	f.close()
	return OK if tmp == path else _commit(tmp, path)

# Wert (store_var) als Datei -> Fehlercode
static func store_var(path: String, value: Variant) -> int:
	var tmp = path if Engine.is_editor_hint() else temp_path(path)
	var f = FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return FileAccess.get_open_error()
	f.store_var(value)
	f.close()
	return OK if tmp == path else _commit(tmp, path)

# Zwischendatei neben path: <Name>.~tmp<Prozess-ID>.<Endung>
static func temp_path(path: String) -> String:
	return "%s%s%d.%s" % [path.get_basename(), TEMP_MARK, OS.get_process_id(), path.get_extension()]

static func is_temp(path: String) -> bool:
	return TEMP_MARK in path.get_file()

static func _commit(tmp: String, path: String) -> int:
	var err = DirAccess.rename_absolute(tmp, path)
	if err != OK:
		DirAccess.remove_absolute(tmp)
	return err
