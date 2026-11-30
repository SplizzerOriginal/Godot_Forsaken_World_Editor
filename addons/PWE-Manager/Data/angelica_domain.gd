@tool
extends RefCounted

# ====================================================
# Gebiete der Weltkarte (data\domain.dat, CECDomainInfoFunc::LoadDomainData; Sprachordner zuerst, z.B. Deu\data\domain.dat).
# Aufbau (little endian): im neueren Client zuerst "MOXB", dann Anzahl; je Gebiet Name (16 UTF-16-Zeichen), ID, Typ,
# Belohnung, Mitte (x, y), Anzahl Ecken + Ecken (x, y als int), Anzahl Dreiecke + je 3 Indizes, Anzahl Nachbarn + IDs;
# danach Kampfzeiten (für die Weltkarte ohne Belang). Punkte in Pixeln von worldmaps\worldmap.dds (1024 x 1024); die
# Teleport-Weltkarte worldmaps\worldmap_t.dds (960 x 960) ist derselbe Ausschnitt ohne 32 Pixel Rand (FRAME_OFFSET).
# Die Gebiets-ID n gehört zu Instance.mapIndexToPrecinct[n] (InstanceWorld.lua: Welt und Gebiete der Gebietskarte).
# ====================================================

const MAGIC = "MOXB"
const FRAME_OFFSET = 32 # domain.dat-Pixel - FRAME_OFFSET = Pixel von worldmap_t.dds

# Datei der Sprache (sonst data\domain.dat) über angelica_files.gd -> [{id, name, center: Vector2, poly: PackedVector2Array}]
static func load_for(files, language: String) -> Array:
	for rel in [language + "/data/domain.dat", "data/domain.dat"]:
		var p = files.resolve(rel)
		if p != "":
			return parse(files.get_bytes(p))
	return []

static func parse(b: PackedByteArray) -> Array:
	var out = []
	if b.size() < 8:
		return out
	var o = 4 if b.slice(0, 4).get_string_from_ascii() == MAGIC else 0
	var n = b.decode_s32(o)
	o += 4
	for i in n:
		if o + 60 > b.size():
			break
		var raw = b.slice(o, o + 32)
		var end = 0
		while end + 1 < raw.size() and (raw[end] != 0 or raw[end + 1] != 0):
			end += 2
		var name = raw.slice(0, end).get_string_from_utf16()
		o += 32
		var d = {"id": b.decode_s32(o), "name": name.strip_edges(), "center": Vector2(b.decode_s32(o + 12), b.decode_s32(o + 16))}
		o += 20
		var nv = b.decode_s32(o)
		o += 4
		if nv < 0 or o + nv * 8 > b.size():
			break
		var poly = PackedVector2Array()
		for j in nv:
			poly.append(Vector2(b.decode_s32(o), b.decode_s32(o + 4)))
			o += 8
		d["poly"] = poly
		var nf = b.decode_s32(o)
		o += 4 + maxi(0, nf) * 12
		if o + 4 > b.size():
			break
		var nn = b.decode_s32(o)
		o += 4 + maxi(0, nn) * 4
		out.append(d)
	return out

# Gebiet (Eintrag aus parse) mit dem Punkt px (domain.dat-Pixel), sonst {}
static func at(domains: Array, px: Vector2) -> Dictionary:
	for d in domains:
		if (d["poly"] as PackedVector2Array).size() >= 3 and Geometry2D.is_point_in_polygon(px, d["poly"]):
			return d
	return {}
