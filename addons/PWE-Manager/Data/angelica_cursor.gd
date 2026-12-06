@tool
extends RefCounted

# ====================================================
# Mauszeiger der Spieldaten (cursors\*.cur / *.ani, EC_Resource.cpp l_aCursorFiles, CECGame::ChangeCursor -> A3DCursor).
#   .cur (ICONDIR Typ 2): Einträge mit Breite / Höhe / Hotspot, Bild als PNG oder DIB (BITMAPINFOHEADER, Höhe doppelt:
#        Farbbild von unten nach oben, Zeilen auf 4 Bytes aufgefüllt, dann die 1-Bit-UND-Maske); 32 Bit mit Alpha, ohne
#        Alpha (alle 0) und 24 / 8 / 4 / 1 Bit über die Maske (gesetztes Bit = durchsichtig).
#   .ani (RIFF "ACON"): anih (Bilder, Schritte, Rate in 1/60 s, Flags), optional rate (je Schritt) und seq (Bild je
#        Schritt), LIST fram mit je einem "icon" = .cur-Datei. Einige .ani der Spieldaten sind in Wahrheit .cur - der Inhalt
#        entscheidet.
#   read(bytes) -> {frames: [Image RGBA8], hotspots: [Vector2i], steps: [Bild-Nr.], delays: [s je Schritt]} oder {}
# ====================================================

const JIFFY = 1.0 / 60.0

static func read(b: PackedByteArray) -> Dictionary:
	if b.size() >= 12 and b.slice(0, 4).get_string_from_ascii() == "RIFF" and b.slice(8, 12).get_string_from_ascii() == "ACON":
		return _ani(b)
	var c = _cur(b)
	if c.is_empty():
		return {}
	return {"frames": [c["image"]], "hotspots": [c["hotspot"]], "steps": [0], "delays": [0.0]}

static func _ani(b: PackedByteArray) -> Dictionary:
	var frames = []
	var hotspots = []
	var rates = []
	var seq = []
	var default_rate = 10
	var steps_n = 0
	var p = 12
	while p + 8 <= b.size():
		var id = b.slice(p, p + 4).get_string_from_ascii()
		var n = b.decode_u32(p + 4)
		var d = p + 8
		match id:
			"anih":
				if n >= 36:
					steps_n = b.decode_u32(d + 8)
					default_rate = maxi(1, b.decode_u32(d + 28))
			"rate":
				for i in n / 4:
					rates.append(b.decode_u32(d + i * 4))
			"seq ":
				for i in n / 4:
					seq.append(b.decode_u32(d + i * 4))
			"LIST":
				if b.slice(d, d + 4).get_string_from_ascii() == "fram":
					var q = d + 4
					while q + 8 <= d + n:
						var cid = b.slice(q, q + 4).get_string_from_ascii()
						var cn = b.decode_u32(q + 4)
						if cid == "icon":
							var c = _cur(b.slice(q + 8, q + 8 + cn))
							if not c.is_empty():
								frames.append(c["image"])
								hotspots.append(c["hotspot"])
						q += 8 + cn + (cn & 1)
		p = d + n + (n & 1)
	if frames.is_empty():
		return {}
	if seq.is_empty():
		for i in maxi(steps_n, frames.size()):
			seq.append(i % frames.size())
	var delays = []
	for i in seq.size():
		delays.append(float(rates[i] if i < rates.size() else default_rate) * JIFFY)
	seq = seq.map(func(i): return clampi(int(i), 0, frames.size() - 1))
	return {"frames": frames, "hotspots": hotspots, "steps": seq, "delays": delays}

# Eine .cur / .ico: der größte Eintrag -> {image, hotspot} oder {}
static func _cur(b: PackedByteArray) -> Dictionary:
	if b.size() < 6 or b.decode_u16(0) != 0:
		return {}
	var kind = b.decode_u16(2)
	var count = b.decode_u16(4)
	var best = -1
	var best_area = -1
	for i in count:
		var e = 6 + i * 16
		if e + 16 > b.size():
			break
		var w = b[e] if b[e] != 0 else 256
		var h = b[e + 1] if b[e + 1] != 0 else 256
		if w * h > best_area:
			best_area = w * h
			best = e
	if best < 0:
		return {}
	var hot = Vector2i(b.decode_u16(best + 4), b.decode_u16(best + 6)) if kind == 2 else Vector2i.ZERO
	var size = b.decode_u32(best + 8)
	var off = b.decode_u32(best + 12)
	if off + 8 > b.size():
		return {}
	var data = b.slice(off, mini(b.size(), off + size))
	var img: Image
	if data.size() >= 8 and data[0] == 0x89 and data.slice(1, 4).get_string_from_ascii() == "PNG":
		img = Image.new()
		if img.load_png_from_buffer(data) != OK:
			return {}
		img.convert(Image.FORMAT_RGBA8)
	else:
		img = _dib(data)
	if img == null:
		return {}
	return {"image": img, "hotspot": hot}

# DIB ohne Dateikopf (wie in .ico / .cur): Farbbild + UND-Maske -> RGBA8
static func _dib(d: PackedByteArray) -> Image:
	if d.size() < 40:
		return null
	var hs = d.decode_u32(0)
	var w = d.decode_s32(4)
	var h = absi(d.decode_s32(8)) / 2
	var bpp = d.decode_u16(14)
	var colors = d.decode_u32(32)
	if w <= 0 or h <= 0 or not bpp in [1, 4, 8, 24, 32]:
		return null
	var pal = []
	var p = hs
	if bpp <= 8:
		var n = colors if colors > 0 else 1 << bpp
		for i in n:
			pal.append(Color8(d[p + i * 4 + 2], d[p + i * 4 + 1], d[p + i * 4], 255))
		p += n * 4
	var stride = ((w * bpp + 31) / 32) * 4
	var mask_off = p + stride * h
	var mstride = ((w + 31) / 32) * 4
	var has_alpha = false
	if bpp == 32:
		for y in h:
			for x in w:
				if d[p + y * stride + x * 4 + 3] != 0:
					has_alpha = true
					break
			if has_alpha:
				break
	var out = PackedByteArray()
	out.resize(w * h * 4)
	for y in h:
		var row = p + (h - 1 - y) * stride
		var mrow = mask_off + (h - 1 - y) * mstride
		for x in w:
			var c: Color
			var a = 255
			match bpp:
				32:
					c = Color8(d[row + x * 4 + 2], d[row + x * 4 + 1], d[row + x * 4], 255)
					if has_alpha:
						a = d[row + x * 4 + 3]
				24:
					c = Color8(d[row + x * 3 + 2], d[row + x * 3 + 1], d[row + x * 3], 255)
				8:
					c = pal[mini(d[row + x], pal.size() - 1)]
				4:
					var v = d[row + x / 2]
					c = pal[mini((v >> 4) if x % 2 == 0 else (v & 15), pal.size() - 1)]
				1:
					c = pal[mini((d[row + x / 8] >> (7 - x % 8)) & 1, pal.size() - 1)]
			if not has_alpha and mrow + x / 8 < d.size() and (d[mrow + x / 8] >> (7 - x % 8)) & 1 == 1:
				a = 0
			var o = (y * w + x) * 4
			out[o] = c.r8
			out[o + 1] = c.g8
			out[o + 2] = c.b8
			out[o + 3] = a
	return Image.create_from_data(w, h, false, Image.FORMAT_RGBA8, out)
