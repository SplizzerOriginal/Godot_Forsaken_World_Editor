@tool
extends RefCounted

# ====================================================
# Gelände-Kollision als Höhenfeld (Performance-Fahrplan P7 H): ein Bereich des Geländes (angelica_terrain.gd _area_mesh) ist ein
# regelmäßiges Gitter (n + 1)² Punkte, Zeilen nach -Z, Spalten nach +X, je Viereck die Dreiecke (a, d, b) und (b, d, d + 1).
# Statt eines Dreiecksnetzes (create_trimesh_shape: je Dreieck Punkte und Suchbaum, Port Kalaires bei Sicht 10 ~1 Mio.
# Dreiecke) reicht eine Höhe je Punkt: HeightMapShape3D, Abstand = Rasterweite über die Skalierung des CollisionShape3D. Die
# Diagonale der Vierecke muss die des Netzes sein (sonst bis 17 m Unterschied an steilen Hängen): das Höhenfeld liegt darum
# um 90° gedreht (seine Zeilen = Gitterspalten nach +X, seine Spalten = Gitterzeilen nach -Z) - gegen das Dreiecksnetz mit
# Strahlen geprüft: größte Abweichung 3 mm. Hat der Bereich Löcher (Blöcke mit NORENDER, z.B. Höhleneingänge) oder ist er kein volles Gitter,
# bleibt es beim Dreiecksnetz (build liefert ein leeres Array).
# ====================================================

# [HeightMapShape3D, Lage (Transform3D) relativ zum Netz] oder [] (Dreiecksnetz nehmen)
static func build(mesh: Mesh) -> Array:
	if mesh == null or mesh.get_surface_count() == 0:
		return []
	var arr = mesh.surface_get_arrays(0)
	var v: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var idx = arr[Mesh.ARRAY_INDEX]
	var n1 = int(round(sqrt(float(v.size()))))
	if n1 < 2 or n1 * n1 != v.size():
		return []
	var n = n1 - 1
	if idx == null or (idx as PackedInt32Array).size() != n * n * 6:
		return [] # Löcher: es fehlen Vierecke
	var g = v[1].x - v[0].x
	var gz = v[0].z - v[n1].z
	if g <= 0.0 or absf(gz - g) > 0.001:
		return []
	var data = PackedFloat32Array()
	data.resize(n1 * n1)
	for r in n1:
		for c in n1:
			data[r * n1 + c] = v[c * n1 + r].y # gedreht: lokal +Z -> Welt +X (Spalte r), lokal +X -> Welt -Z (Zeile c)
	var shape = HeightMapShape3D.new()
	shape.map_width = n1
	shape.map_depth = n1
	shape.map_data = data
	var center = Vector3((v[0].x + v[n].x) * 0.5, 0.0, (v[0].z + v[n * n1].z) * 0.5)
	return [shape, Transform3D(Basis(Vector3.UP, PI / 2.0) * Basis.from_scale(Vector3(g, 1.0, g)), center)]
