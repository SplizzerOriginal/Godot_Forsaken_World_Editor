@tool
extends RefCounted

# ====================================================
# Weltkarte ohne die rote Zerstörung (Bug-Fahrplan B31b, Wunsch des Spielers): die Client-Daten zeigen die Gebiete der
# Sturmlegion (Düsterwald, Mondwald, Nebelwildnis, Kalaires-Ebene, Winterhöhen, Morgental, Cintura) dunkelrot überblendet
# mit rotem Leuchtrand; die Server-Daten (Teleportsteine) gehören zur Welt davor. Ergebnis je Sprache:
#   OUT_DIR/worldmap_<Sprache>.res       960 x 960 wie worldmaps\worldmap_t.dds (Teleportfenster, hud.gd): dazu gehören
#                                        screen_x / screen_y der Teleport-Dienste
#   OUT_DIR/worldmap_<Sprache>_1024.res  1024 x 1024 wie worldmaps\worldmap.dds (Weltkarte der Gebietskarte, B31e /
#                                        Nachtrag): dazu gehören die Gebiete aus data\domain.dat; die 960er ist ihre Mitte
#                                        (32 Pixel Rand weniger) - in der 960er ragen Polar-Grenzland und Sanktuarium hinaus
# Vorschau als PNG in PREVIEW_DIR (.gdignore). Aufruf: Leiste EXPORT (Oberfläche, je Sprache) oder
# tools/worldmap/worldmap_restore.gd.
# Bilder (alle über angelica_files; Lagen per Bildvergleich gefunden, Küsten und Berge decken sich pixelgenau). Gebaut wird
# im Rahmen von worldmap.dds (FULL x FULL):
#   Grundbild  worldmaps\worldmap_t_3.dds (Deu, 1024) bzw. worldmap_t_2.dds (Eng / Franz: 1024 auf 960 verkleinert, englisch
#              beschriftet; t_3 dort chinesisch) - auf 1024 gebracht = Rahmen; hier sind Tal des Mondes und Meer der
#              Vergänglichkeit nicht rot
#   Sicherung  sm\smframe\世界地图公会战_大区域.dds (896 x 672, Gildenkrieg-Karte ohne Rot): derselbe Maßstab, ab (OX | OY);
#              ohne Freie Inseln, Land der Entstehung, Polar-Grenzland, Luftiges Tal, Niemandsland, Tal des Mondes, Cintura-Süden
#   Weltkarte  ganz übernommen, mit weichem Rand: in die 1024er PATCHES_FULL aus worldmap.dds (Land der Entstehung, Dunkler
#              Abgrund - fehlt im deutschen Grundbild, dort auch eine andere Küste; nur so deckt sich sein Umriss aus
#              domain.dat -, Schrift Cintura), in die 960er wie bisher PATCHES aus worldmap_t.dds (dort sind Land der Entstehung
#              und Dunkler Abgrund anders gezeichnet als in worldmap.dds)
# Ablauf:
#   1. getönt (T): das Grundbild ist dort die Sicherung zu TINT_ALPHA mit TINT überblendet (gemessen); im Cintura-Kasten:
#      kräftig rote Pixel. Leuchtrand (G): viel röter als die Sicherung, nahe einem roten Gebiet
#   2. Kern = Anteil getönter Pixel im Fenster 31 x 31 > 0,6 (Beschriftungen und Umrisse anderswo fallen so heraus);
#      Maske = getönt nahe dem Kern + Leuchtrand, dann geschlossen (Lücken der Schrift gefüllt)
#   3. Beschriftungen (heller Kern neben dunklem Rand, zu Wörtern verbunden) ganz aus einem Bild: Wörter des Grundbilds
#      überwiegend im Kern -> ganz ersetzen, sonst ihre Schrift behalten; Wörter der Sicherung zu >= 1/4 im Kern -> ganz
#      übernehmen (wenn dort keine behaltene Schrift steht), sonst ihre Schrift aus der Umgebung übermalen
#   4. Ersatz: die Sicherung; im Cintura-Kasten (keine Sicherung bzw. Naht) die Helligkeit des Grundbilds in Landbraun
#   5. 1024er: PATCHES_FULL aus worldmap.dds; 960er: Mitte des Bildes vor Schritt 5, PATCHES aus worldmap_t
# Bekannt: ein kleiner roter Fleck an der Küste östlich von Mondwald.
# ====================================================

const Files = preload("../Data/angelica_files.gd")
const Domain = preload("../Data/angelica_domain.gd")
const OUT_DIR = "res://ECM_Import/ui/worldmap"
const PREVIEW_DIR = "res://ECM_Import/ui/worldmap/vorschau"
const FRAME = "worldmaps/worldmap_t.dds" # Teleportfenster (960)
const FULL_MAP = "worldmaps/worldmap.dds" # Gebietskarte (1024)
const BASE = {"Deu": "worldmaps/worldmap_t_3.dds"}
const BASE_OTHER = "worldmaps/worldmap_t_2.dds"
const FULL = 1024 # Rahmen von worldmap.dds; die Fassungen zeigen ihn ganz
const SMALL = 960 # Rahmen von worldmap_t.dds = Mitte von FULL
const SMALL_OFF = (FULL - SMALL) / 2
const BACKUP = "sm/smframe/世界地图公会战_大区域.dds"
const OX = 128 # Sicherung ab (OX | OY) im Rahmen FULL (in worldmap_t: 96 | 165)
const OY = 197
const CX = 812 # Cintura-Kasten (x, y bis zum Rand von worldmap_t; im Rand darum nur im Umriss des Sanktuariums, sonst fiele der
const CY = 742 # dunkelbraune Pergamentrand mit unter "rot")
const SANCTUARY = 3 # data\domain.dat: Das Sanktuarium (rot bis an den rechten Bildrand)
const SANCTUARY_GROW = 8.0 # Pixel um den Umriss (Leuchtrand)
# in die 960er aus worldmap_t (Pixel von worldmap_t): Land der Entstehung, Dunkler Abgrund, Schrift Cintura
const PATCHES = [Rect2i(-6, 105, 282, 115), Rect2i(60, 560, 380, 240), Rect2i(818, 734, 148, 52)]
# in die 1024er aus worldmap.dds: Land der Entstehung (ganz), Dunkler Abgrund, Schrift Cintura (die des Grundbilds steht weiter
# rechts; darunter beginnt das rote Sanktuarium)
const PATCHES_FULL = [Rect2i(-10, 135, 225, 150), Rect2i(92, 592, 380, 240), Rect2i(846, 760, 178, 56)]
const PATCHES_FULL_RED = [false, false, true] # grell Rotes draußen lassen: nur bei Cintura (Sanktuarium); am Rand von Land der
# Entstehung ist der Lichtkreis in worldmap.dds so rot, dass sonst ein Rest der Schrift des Grundbilds stehen bliebe
const TINT = [75, 45, 30]
const TINT_ALPHA = 0.85
const LAND = [140, 99, 41]

var log_lines: Array = []
var W = FULL # Breite der Masken (FULL; beim Übernehmen in die 960er SMALL)


static func path_for(lang: String) -> String:
	return OUT_DIR.path_join("worldmap_%s.res" % lang)

static func path_full(lang: String) -> String:
	return OUT_DIR.path_join("worldmap_%s_1024.res" % lang)

# Karte der Sprache lang aus den Spieldaten unter data_root bauen und speichern; "" oder Fehlertext
func restore(data_root: String, lang: String) -> String:
	var t0 = Time.get_ticks_msec()
	var files = Files.new(data_root)
	var bname: String = BASE.get(lang, BASE_OTHER)
	W = FULL
	var frame = _image(files, lang, FRAME)
	var full_map = _image(files, lang, FULL_MAP)
	var base_img = _image(files, lang, bname)
	var bk_img = _image(files, lang, BACKUP)
	if frame == null or full_map == null or base_img == null or bk_img == null:
		return "%s: Weltkarte, Fassung oder Sicherung fehlt (%s, %s, %s, %s)" % [lang, FRAME, FULL_MAP, bname, BACKUP]
	if frame.get_size() != Vector2i(SMALL, SMALL) or full_map.get_size() != Vector2i(FULL, FULL):
		return "%s: Weltkarten %s / %s statt %d / %d" % [lang, str(frame.get_size()), str(full_map.get_size()), SMALL, FULL]
	if base_img.get_size() != Vector2i(FULL, FULL):
		base_img.resize(FULL, FULL, Image.INTERPOLATE_CUBIC)
	var base = base_img
	var sanct = PackedVector2Array()
	for dm in Domain.load_for(files, lang):
		if int(dm["id"]) == SANCTUARY:
			var grown = Geometry2D.offset_polygon(dm["poly"], SANCTUARY_GROW)
			sanct = grown[0] if not grown.is_empty() else dm["poly"]
	var inner = FULL - SMALL_OFF
	var k_img = Image.create_empty(W, W, false, Image.FORMAT_RGB8)
	k_img.blit_rect(bk_img, Rect2i(Vector2i.ZERO, bk_img.get_size()), Vector2i(OX, OY))
	var b: PackedByteArray = base.get_data()
	var k: PackedByteArray = k_img.get_data()
	var n = W * W
	var bx1 = mini(W, OX + bk_img.get_width())
	var by1 = mini(W, OY + bk_img.get_height())
	var cov = _mask()
	var outc = _mask()
	var T = _mask()
	var G = _mask()
	var DB = _mask()
	var LB = _mask()
	var DK = _mask()
	var LK = _mask()
	for y in W:
		for x in W:
			var i = y * W + x
			var j = i * 3
			var R = b[j]
			var Gg = b[j + 1]
			var B = b[j + 2]
			var t = false
			var cintura = x >= CX and y >= CY and ((x < inner and y < inner) or (sanct.size() >= 3
				and Geometry2D.is_point_in_polygon(Vector2(x, y), sanct)))
			if cintura:
				outc[i] = 1
				t = R > 60 and R > 1.5 * Gg and B < Gg + 10
			elif x >= OX and x < bx1 and y >= OY and y < by1:
				cov[i] = 1
				var r = k[j]
				var g = k[j + 1]
				var bb = k[j + 2]
				t = _tinted(R, Gg, B, r, g, bb)
				if _glow(R, Gg, r, g):
					G[i] = 1
				if r + g + bb < 200:
					DK[i] = 1
				if r + g + bb > 480 and r > bb + 60 and g > 0.6 * r:
					LK[i] = 1
			if t:
				T[i] = 1
			if R + Gg + B < 200:
				DB[i] = 1
			if R + Gg + B > 480 and R > B + 60 and Gg > 0.6 * R:
				LB[i] = 1
	var core = _threshold(_box_mean(T, 15), 0.6)
	var core6 = _dilate(core, 6)
	G = _and(G, _dilate(core, 30))
	var M = _mask()
	for i in n:
		if (T[i] and core6[i]) or G[i]:
			M[i] = 1
	M = _erode(_dilate(M, 15), 15)
	var TB = _text(LB, DB)
	var TK = _text(LK, DK)
	var keep = _mask()
	for w in _words(TB, M, core):
		var pts: PackedInt32Array = w[0]
		if w[1] >= 0.6:
			for i in pts:
				M[i] = 1
		else:
			for i in pts:
				if TB[i]:
					keep[i] = 1
	var kept = _dilate(keep, 2)
	var hole = _mask()
	for w in _words(TK, M, core):
		var pts: PackedInt32Array = w[0]
		var whole = w[1] >= 0.25
		if whole:
			for i in pts:
				if kept[i]:
					whole = false
					break
		for i in pts:
			if whole and cov[i]:
				M[i] = 1
			elif TK[i]:
				hole[i] = 1
	keep = _dilate(keep, 1)
	hole = _dilate(hole, 1)
	# Schrift der Sicherung, die nicht hierher gehört: aus der Umgebung übermalen (Mittel der übrigen Pixel im Umkreis 6)
	var kc = k.duplicate()
	for i in n:
		if hole[i]:
			var cx = i % W
			var cy = i / W
			var sum = [0.0, 0.0, 0.0]
			var c = 0
			for yy in range(maxi(0, cy - 6), mini(W, cy + 7)):
				for xx in range(maxi(0, cx - 6), mini(W, cx + 7)):
					var q = yy * W + xx
					if not hole[q] and cov[q]:
						sum[0] += k[q * 3]
						sum[1] += k[q * 3 + 1]
						sum[2] += k[q * 3 + 2]
						c += 1
			if c > 0:
				for ch in 3:
					kc[i * 3 + ch] = int(sum[ch] / c)
	# Deckkraft: Maske ohne behaltene Schrift (nur wo die Sicherung reicht); im Cintura-Kasten nur die getönten Pixel
	var alpha = PackedFloat32Array()
	alpha.resize(n)
	M = _dilate(M, 1)
	for i in n:
		var on = (T[i] != 0) if outc[i] else (M[i] != 0 and cov[i] != 0 and not keep[i])
		alpha[i] = 1.0 if on else 0.0
	alpha = _blur(alpha, 1, 3)
	var lum_ref = 0.3 * TINT[0] + 0.59 * TINT[1] + 0.11 * TINT[2]
	var out = b.duplicate()
	for i in n:
		var al = alpha[i]
		if al <= 0.0:
			continue
		var j = i * 3
		for ch in 3:
			var src: float
			if cov[i]:
				src = kc[j + ch]
			else:
				var f = clampf((0.3 * b[j] + 0.59 * b[j + 1] + 0.11 * b[j + 2]) / lum_ref, 0.55, 1.5)
				src = minf(255.0, LAND[ch] * f)
			out[j + ch] = clampi(roundi(src * al + b[j + ch] * (1.0 - al)), 0, 255)
	var img = Image.create_from_data(W, W, false, Image.FORMAT_RGB8, out)
	var small = img.get_region(Rect2i(SMALL_OFF, SMALL_OFF, SMALL, SMALL))
	_patch(out, full_map.get_data(), PATCHES_FULL, PATCHES_FULL_RED)
	img = Image.create_from_data(W, W, false, Image.FORMAT_RGB8, out)
	var err = _save(img, "worldmap_%s_1024" % lang, path_full(lang))
	W = SMALL
	var s: PackedByteArray = small.get_data()
	_patch(s, frame.get_data(), PATCHES)
	W = FULL
	var err2 = _save(Image.create_from_data(SMALL, SMALL, false, Image.FORMAT_RGB8, s), "worldmap_%s" % lang, path_for(lang))
	log_lines.append("%s: %s + Sicherung + %s / %s -> %s, %s (%d ms)" % [lang, bname.get_file(), FULL_MAP.get_file(),
		FRAME.get_file(), path_full(lang), path_for(lang), Time.get_ticks_msec() - t0])
	return err if err != "" else err2

# Kästen (patches) ganz aus der Weltkarte f des Clients übernehmen, mit weichem Rand (dort liegt kein Gebiet der Sturmlegion; am
# Rand der Kästen stimmen beide Bilder überein); Bilder W x W; red_out[i] false: auch grell rote Pixel übernehmen
func _patch(out: PackedByteArray, f: PackedByteArray, patches: Array, red_out: Array = []) -> void:
	var alpha = PackedFloat32Array()
	alpha.resize(W * W)
	for pi in patches.size():
		var r: Rect2i = patches[pi]
		var skip_red: bool = red_out[pi] if pi < red_out.size() else true
		for y in range(r.position.y + 6, mini(W, r.end.y - 6)):
			for x in range(maxi(0, r.position.x + 6), mini(W, r.end.x - 6)):
				var j = (y * W + x) * 3
				# grell roter Leuchtrand der Weltkarte (z.B. über dem Sanktuarium) bleibt draußen
				if not skip_red or not (f[j] > 150 and f[j] > 2.0 * f[j + 1]):
					alpha[y * W + x] = 1.0
	alpha = _blur(alpha, 3, 3)
	for i in W * W:
		var al = alpha[i]
		if al > 0.0:
			for ch in 3:
				out[i * 3 + ch] = clampi(roundi(f[i * 3 + ch] * al + out[i * 3 + ch] * (1.0 - al)), 0, 255)

# Grundbild-Pixel = Ersatz-Pixel zu TINT_ALPHA mit TINT überblendet (und deutlich anders als der Ersatz)?
static func _tinted(R: int, Gg: int, B: int, r: int, g: int, bb: int) -> bool:
	var a = TINT_ALPHA
	var err = maxf(absf(R - ((1 - a) * r + a * TINT[0])), maxf(absf(Gg - ((1 - a) * g + a * TINT[1])), absf(B - ((1 - a) * bb + a * TINT[2]))))
	return err < 26.0 and maxi(absi(R - r), maxi(absi(Gg - g), absi(B - bb))) > 28

# roter Leuchtrand: kräftig rot und viel röter als der Ersatz
static func _glow(R: int, Gg: int, r: int, g: int) -> bool:
	return R > 120 and R > 1.5 * Gg and (R - Gg) - (r - g) > 40

func _image(files, lang: String, rel: String) -> Image:
	var p = files.resolve(lang + "/surfaces/" + rel)
	if p == "":
		p = files.resolve("resources/" + lang + "/surfaces/" + rel)
	var img: Image = files.load_image(p) if p != "" else null
	if img == null:
		return null
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGB8)
	return img

func _save(img: Image, preview: String, path: String) -> String:
	DirAccess.make_dir_recursive_absolute(PREVIEW_DIR)
	if not FileAccess.file_exists(PREVIEW_DIR.path_join(".gdignore")):
		FileAccess.open(PREVIEW_DIR.path_join(".gdignore"), FileAccess.WRITE).close()
	img.save_png(PREVIEW_DIR.path_join(preview + ".png"))
	var tex = PortableCompressedTexture2D.new()
	tex.keep_compressed_buffer = true # außerhalb des Editors sonst leer gespeichert
	tex.create_from_image(img, PortableCompressedTexture2D.COMPRESSION_MODE_LOSSLESS)
	var err = ResourceSaver.save(tex, path)
	return "" if err == OK else "%s nicht gespeichert (%s)" % [path, error_string(err)]


# ====================================================
# MASKEN (PackedByteArray 0 / 1, W x W)
# ====================================================
func _mask() -> PackedByteArray:
	var m = PackedByteArray()
	m.resize(W * W)
	return m

func _and(a: PackedByteArray, b: PackedByteArray) -> PackedByteArray:
	var out = _mask()
	for i in a.size():
		if a[i] and b[i]:
			out[i] = 1
	return out

func _threshold(v: PackedFloat32Array, t: float) -> PackedByteArray:
	var out = _mask()
	for i in v.size():
		if v[i] > t:
			out[i] = 1
	return out

# Weiten um r (Quadrat 2r + 1): getrennt nach Zeilen und Spalten mit gleitender Zählung
func _dilate(m: PackedByteArray, r: int) -> PackedByteArray:
	return _pass(_pass(m, r, true, false), r, false, false)

# Schrumpfen um r (am Rand zählt nur, was im Bild liegt)
func _erode(m: PackedByteArray, r: int) -> PackedByteArray:
	return _pass(_pass(m, r, true, true), r, false, true)

func _pass(m: PackedByteArray, r: int, rows: bool, all: bool) -> PackedByteArray:
	var out = _mask()
	for line in W:
		var cnt = 0
		var base = line * W if rows else line
		var step = 1 if rows else W
		for d in range(0, mini(r, W - 1) + 1):
			cnt += m[base + d * step]
		for p in W:
			var lo = maxi(0, p - r)
			var hi = mini(W - 1, p + r)
			var on = cnt == hi - lo + 1 if all else cnt > 0
			if on:
				out[base + p * step] = 1
			if p + r + 1 < W:
				cnt += m[base + (p + r + 1) * step]
			if p - r >= 0:
				cnt -= m[base + (p - r) * step]
	return out

# Mittel im Fenster (2r + 1)², Rand wiederholt (wie PIL BoxBlur)
func _box_mean(m: PackedByteArray, r: int) -> PackedFloat32Array:
	var v = PackedFloat32Array()
	v.resize(W * W)
	for i in m.size():
		v[i] = m[i]
	return _blur(v, r, 1)

# times-mal Kastenfilter mit Radius r (dreimal ~ Gauß), getrennt nach Zeilen und Spalten
func _blur(v: PackedFloat32Array, r: int, times: int) -> PackedFloat32Array:
	var cur = v
	var k = 1.0 / (2 * r + 1)
	for _t in times:
		for rows in [true, false]:
			var out = PackedFloat32Array()
			out.resize(W * W)
			for line in W:
				var base = line * W if rows else line
				var step = 1 if rows else W
				var s = 0.0
				for d in range(-r, r + 1):
					s += cur[base + clampi(d, 0, W - 1) * step]
				for p in W:
					out[base + p * step] = s * k
					s += cur[base + mini(W - 1, p + r + 1) * step] - cur[base + maxi(0, p - r) * step]
			cur = out
	return cur

# Schrift: heller Kern neben dunklem Rand (Grenzen und Berge haben keinen hellen Kern)
func _text(light: PackedByteArray, dark: PackedByteArray) -> PackedByteArray:
	var lt = _and(light, _dilate(dark, 2))
	var near = _dilate(lt, 2)
	var out = lt.duplicate()
	for i in out.size():
		if dark[i] and near[i]:
			out[i] = 1
	return out

# Wörter: Schrift um 3 geweitet, zusammenhängend (4er-Nachbarschaft); nur die, die touch berühren -> [[Pixel], Anteil im Kern]
func _words(tx: PackedByteArray, touch: PackedByteArray, core: PackedByteArray) -> Array:
	var blob = _dilate(tx, 3)
	var seen = _mask()
	var out = []
	var queue = PackedInt32Array()
	for start in blob.size():
		if not blob[start] or seen[start]:
			continue
		queue.clear()
		queue.append(start)
		seen[start] = 1
		var head = 0
		var ins = 0
		var tch = 0
		while head < queue.size():
			var i = queue[head]
			head += 1
			ins += core[i]
			tch += touch[i]
			var x = i % W
			for q in [i - 1 if x > 0 else -1, i + 1 if x < W - 1 else -1, i - W, i + W]:
				if q >= 0 and q < blob.size() and blob[q] and not seen[q]:
					seen[q] = 1
					queue.append(q)
		if tch > 0 and queue.size() >= 15:
			out.append([queue.duplicate(), float(ins) / queue.size()])
	return out
