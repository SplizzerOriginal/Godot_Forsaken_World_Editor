extends RefCounted

# ====================================================
# Wasser der Map wie A3DTerrainWater: die Bereiche kommen aus den Wasser-Meshes des Map-Imports (Knoten "Water",
# angelica_world.gd _build_water - je Bereich ein Raster aus Breite x Länge Feldern zu je grid m, alle Ecken als Punkte,
# die sichtbaren Felder (WATERGRID_VISIBLE) als zwei Dreiecke, alle Punkte auf dem Wasserspiegel). So gilt es auch für
# Karten, die vor dem Schwimmen importiert wurden.
# height_at wie A3DTerrainWater::GetWaterHeight: der erste Bereich, dessen Rechteck den Punkt enthält, entscheidet - ist
# sein Feld belegt (A3DWaterArea::IsUnderWater, Feldnummer am Rand geklemmt), gilt seine Höhe, sonst gibt es dort kein
# Wasser (NONE, das Original nimmt 0). under(pos): liegt der Punkt unter dem Wasserspiegel (Kamera: Nebel unter Wasser).
# ====================================================

const NONE = -1.0e9

var areas: Array = [] # {x0, z1 (Ecke -X / +Z), grid, w, l, cx, cz, half_x, half_z, h, cells}

func setup(map_root: Node) -> void:
	areas.clear()
	var wn = map_root.get_node_or_null("Water") if map_root != null else null
	if wn == null:
		return
	for mi in wn.get_children():
		if mi is MeshInstance3D and mi.mesh != null and mi.mesh.get_surface_count() > 0:
			var a = _area(mi)
			if not a.is_empty():
				areas.append(a)

# Raster eines Wasser-Meshes: Abstand der ersten zwei Punkte = Feldgröße, Ausdehnung / Feldgröße = Felder, das erste
# Dreieck eines Feldes beginnt an seiner Ecke (Zeile y nach -Z, Spalte x nach +X)
static func _area(mi: MeshInstance3D) -> Dictionary:
	var arrays = mi.mesh.surface_get_arrays(0)
	if arrays.is_empty():
		return {}
	var v: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if v.size() < 4 or idx.is_empty():
		return {}
	var xf = mi.global_transform if mi.is_inside_tree() else mi.transform
	var p0 = xf * v[0]
	var g = (xf * v[1]).x - p0.x
	if g <= 0.001:
		return {}
	var aabb: AABB = xf * mi.mesh.get_aabb()
	var w = int(round(aabb.size.x / g))
	var l = int(round(aabb.size.z / g))
	if w <= 0 or l <= 0 or v.size() != (w + 1) * (l + 1):
		return {}
	var cells = PackedByteArray()
	cells.resize(w * l)
	for i in range(0, idx.size() - 5, 6):
		var c = idx[i]
		var cx = c % (w + 1)
		var cy = c / (w + 1)
		if cx < w and cy < l:
			cells[cy * w + cx] = 1
	return {"x0": p0.x, "z1": p0.z, "grid": g, "w": w, "l": l, "cx": p0.x + g * w * 0.5, "cz": p0.z - g * l * 0.5,
		"half_x": g * w * 0.5, "half_z": g * l * 0.5, "h": p0.y, "cells": cells}

# Wasserspiegel über / unter dem Punkt (x, z zählen), NONE = kein Wasser
func height_at(pos: Vector3) -> float:
	for a in areas:
		if absf(pos.x - a["cx"]) < a["half_x"] and absf(pos.z - a["cz"]) < a["half_z"]:
			var nx = clampi(int((pos.x - a["x0"]) / a["grid"]), 0, a["w"] - 1)
			var ny = clampi(int((a["z1"] - pos.z) / a["grid"]), 0, a["l"] - 1)
			return a["h"] if a["cells"][ny * a["w"] + nx] != 0 else NONE
	return NONE

func under(pos: Vector3) -> bool:
	var h = height_at(pos)
	return h != NONE and pos.y < h
