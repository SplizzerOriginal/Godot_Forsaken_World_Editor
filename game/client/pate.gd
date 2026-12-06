extends RefCounted

# ====================================================
# Kopf-Texte (Namen und Titel über NPCs, Monstern und Figuren) wie im Original: CECPateText zeichnet sie mit der Schrift
# AUIManager::GetPateFont - "方正细黑一简体" (font\fzxh1jw.ttf), 12 Punkt * Oberflächen-Maßstab, normal, mit schwarzem
# Schatten - in fester Bildschirmgröße am Kopfpunkt (2D, in der Tiefe des Kopfpunkts). Hier als Label3D mit fixed_size: die
# Schriftpixel werden so groß, dass ein Schriftpixel ein Bildschirmpixel ist (pixel_size = 2 * tan(fov / 2) / Bildhöhe,
# update() bei geänderter Kamera oder Fenstergröße); der Schatten als dünner dunkler Umriss. Quest-Symbole (Sprite3D) ebenso
# in Bildschirmpixeln über dem Text (place_icon).
# ====================================================

const FACE = "方正细黑一简体"
const POINTS = 12.0 # _pate_font_size
const POINT_TO_PIXEL = 96.0 / 72.0
const OUTLINE = 2 # Schriftpixel, je Seite 1 (Schatten des Originals: 1 Pixel)
const SHADOW = Color(0, 0, 0, 0.85)
const ICON_GAP = 2 # Bildschirmpixel zwischen Text und Quest-Symbol
const GROUP = "pate_text"
const ICON_GROUP = "pate_icon"

static var font: Font = null # Spielschrift (world_screen.gd setzt sie aus der Oberfläche), null = Standardschrift
static var px = 16 # Schriftgröße in Bildschirmpixeln
static var pixel = 0.002 # Label3D / Sprite3D pixel_size (fixed_size): ein Schriftpixel = ein Bildschirmpixel


static func setup_label(l: Label3D) -> void:
	l.fixed_size = true
	l.pixel_size = pixel
	l.font_size = px
	if font != null:
		l.font = font
	l.outline_size = OUTLINE
	l.outline_modulate = SHADOW
	l.add_to_group(GROUP)

static func setup_icon(s: Sprite3D) -> void:
	s.fixed_size = true
	s.pixel_size = pixel
	s.add_to_group(ICON_GROUP)

# Quest-Symbol am selben Kopfpunkt wie der Text, darüber (Bildschirmpixel)
static func place_icon(icon: Sprite3D, label: Label3D) -> void:
	if icon == null or label == null or icon.texture == null:
		return
	icon.position = label.position
	var lines = label.text.count("\n") + 1
	var line_h = font.get_height(px) if font != null else px * 1.2
	icon.offset = Vector2(0, lines * line_h + ICON_GAP + icon.texture.get_height() / 2.0)

# Pixelgröße aus der Kamera (senkrechtes Blickfeld) und der Bildhöhe, Schriftgröße aus dem Oberflächen-Maßstab; bei einer
# Änderung an alle Kopf-Texte
static func update(tree: SceneTree, cam: Camera3D, view_h: float, ui_scale: float) -> void:
	if cam == null or view_h <= 0.0 or tree == null:
		return
	var p = 2.0 * tan(deg_to_rad(cam.fov) / 2.0) / view_h
	var size = maxi(8, roundi(POINTS * POINT_TO_PIXEL * ui_scale))
	if is_equal_approx(p, pixel) and size == px:
		return
	pixel = p
	px = size
	for n in tree.get_nodes_in_group(GROUP):
		n.pixel_size = pixel
		n.font_size = px
	for n in tree.get_nodes_in_group(ICON_GROUP):
		n.pixel_size = pixel
		var l = n.get_parent().get("label") if n.get_parent() != null else null
		if l is Label3D:
			place_icon(n, l)
