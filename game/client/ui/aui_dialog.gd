extends Control

# ====================================================
# Ein Dialog der Spiel-Oberfläche zur Laufzeit (wie AUIDialog): Hülle um die vom Plugin gebaute
# Szene (angelica_ui_builder.gd build_dialog). Name wie im Spiel (Win_Login), Steuerelemente über
# ihren Namen (item("Btn_Login"), set_text, show_item, enable_item, check_item ...).
# Befehle (Signal command, AUIDialog::OnCommand):
#   Knopf -> sein Command, ohne Command sein Name; CHECK bei jedem Klick, RADIO beim Auswählen,
#   SLIDER bei jeder Änderung durch den Spieler (set_level löst nichts aus)
#   Enter in einem Eingabefeld -> sein Command; ohne Command weiter zum nächsten leeren Feld,
#   sonst "IDOK"
#   Esc -> "IDCANCEL" (nur mit CanEscClose oder als Meldungsfenster), Enter außerhalb von
#   Eingabefeldern -> "IDOK" (beides verteilt aui_manager.gd an den obersten Dialog)
# Tab / Umschalt+Tab springt zwischen den sichtbaren Eingabefeldern in Dialog-Reihenfolge
# (TabStop); beim Zeigen bekommt ein Feld mit "DEFAULT_" im Namen den Fokus.
# Verschieben wie AUIDialog (m_bCanMove, Vorgabe an; CanMove="false" im XML schaltet es ab): linke Maustaste auf den Dialog
# selbst (Rahmen oder ein Steuerelement, das den Klick nicht selbst nimmt, z.B. das Kreuz Img_Move der rechten
# Schnellleiste) und ziehen; Treffer wie AUIManager (_has_point: ohne Rahmen nur über sichtbaren Steuerelementen,
# Anomaly nach der Deckkraft des Rahmens); ohne CanOutOfWindow bleibt er ganz im Fenster. below: Dialog oder
# Steuerelement eines Dialogs, unter dem aui_manager.gd diesen beim Zeigen anordnet (z.B. "Konto anlegen" unter dem
# Login-Kasten). fill_screen: füllt die ganze Oberfläche wie CDlgLoading::OnShowDialog (fit); fill_width: nur die Breite
# (fit_width, obere Leiste und EXP-Balken).
# ====================================================

signal command(cmd: String)

var dlg_name = ""
var file = ""
var can_esc_close = false
var background = false # BackgroundDialog: liegt unter den anderen
var message_box = false
var layout_pos = Vector2i(-1, -1) # aus der .dcf: -1 mittig, < -1 rechts / unten bündig
var can_move = true # CanMove
var can_out_of_window = false # CanOutOfWindow
var below: Control = null # beim Zeigen unter diesem Dialog / Steuerelement anordnen (aui_manager.gd _place)
var fill_screen = false # ganze Oberfläche (Ladebildschirm, B8): aui_manager.gd _place ruft fit
var fill_width = false # ganze Breite, Höhe aus dem XML (CDlgWinTop / CDlgExpBar / CDlgExpGrid::Resize; GUI-Fahrplan G1): fit_width
var _base_size = Vector2.ZERO # Größe aus dem XML (für fit)
var _base_rects = {} # Steuerelement -> Lage und Größe aus dem XML (für fit)
var _drag_from = Vector2.ZERO # Maus relativ zum Dialog beim Greifen
var _dragging = false
var content: Control
var anomaly = false # Anomaly: mit Rahmen fangen nur dessen deckende Pixel die Maus (AUIDialog::IsInHitArea)
var _frame: Control # Rahmen des Dialogs (Kind "Frame" des Inhalts) oder null
var _frame_img: Image # Bild des Rahmens für Anomaly (erst beim ersten Treffertest gelesen)
var builder # angelica_ui_builder.gd (Farbcodes -> BBCode), setzt aui_manager.gd
var _items = {} # Name -> Steuerelement
var _edits: Array = [] # LineEdit in Dialog-Reihenfolge


func setup(p_content: Control) -> void:
	content = p_content
	dlg_name = String(content.name)
	name = dlg_name
	file = str(content.get_meta("aui_file", ""))
	can_esc_close = content.get_meta("can_esc_close", false)
	background = content.get_meta("background_dialog", false)
	can_move = bool(content.get_meta("can_move", true))
	can_out_of_window = bool(content.get_meta("can_out_of_window", false))
	anomaly = bool(content.get_meta("anomaly", false))
	_frame = content.get_node_or_null("Frame") as Control
	size = content.size
	# Treffer wie AUIManager: die Steuerelemente zuerst, sonst der Dialog selbst nach _has_point (Rahmen bzw. sichtbares
	# Steuerelement); der Inhalt fängt nichts mehr über seine ganze Fläche (sonst schluckte z.B. die leere Fläche von
	# Win_Main3 die Klicks auf die rechte Schnellleiste darunter, GUI-Fahrplan G12)
	mouse_filter = MOUSE_FILTER_STOP
	content.mouse_filter = MOUSE_FILTER_IGNORE
	visible = false
	add_child(content)
	_collect(content)
	content.gui_input.connect(_on_frame_input)

func _gui_input(event: InputEvent) -> void:
	_on_frame_input(event)

# Trifft der Punkt p (Pixel des Dialogs) den Dialog? Wie AUIManager::OnMouseMsg / AUIDialog::IsInHitArea: mit Rahmen die
# ganze Fläche (Anomaly: nur deckende Pixel des Rahmens), ohne Rahmen (oder daneben) nur ein sichtbares Steuerelement
func _has_point(p: Vector2) -> bool:
	if _frame != null and _frame.visible and Rect2(Vector2.ZERO, size).has_point(p):
		if not anomaly or _frame_alpha(p) > 0.0:
			return true
	for c in content.get_children():
		if c is Control and c != _frame and c.visible and Rect2(c.position, c.size).has_point(p):
			return true
	return false

# Punkt im Fenster (Koordinaten der Leinwand, z.B. Mausposition) -> trifft er den sichtbaren Dialog?
func hit(at: Vector2) -> bool:
	return visible and is_visible_in_tree() and _has_point(get_global_transform_with_canvas().affine_inverse() * at)

func _frame_alpha(p: Vector2) -> float:
	var tex: Texture2D = _frame.get("texture")
	if tex == null:
		return 1.0
	if _frame_img == null:
		_frame_img = tex.get_image()
		if _frame_img == null:
			return 1.0
		if _frame_img.is_compressed():
			_frame_img.decompress()
	var q = (p - _frame.position) / _frame.size.max(Vector2.ONE) * Vector2(_frame_img.get_size())
	var x = clampi(int(q.x), 0, _frame_img.get_width() - 1)
	var y = clampi(int(q.y), 0, _frame_img.get_height() - 1)
	return _frame_img.get_pixel(x, y).a

func open() -> void:
	visible = true
	_link_tabs()
	for e in _edits:
		if String(e.name).begins_with("DEFAULT_") and e.visible and e.editable:
			e.grab_focus.call_deferred()
			break

func close() -> void:
	visible = false
	_dragging = false

# Auf room strecken wie CDlgLoading::OnShowDialog: der Dialog bekommt die Größe room, jedes Steuerelement Lage und Größe mal
# room / Größe aus dem XML (Bilder strecken sich mit, Schrift nicht); Img_Center (der runde Teil in der Mitte des Balkens)
# behält seine Größe, nur seine Mitte wandert mit - die beiden Fortschrittsbalken wachsen dafür zu ihm hin
func fit(room: Vector2) -> void:
	if _base_size == Vector2.ZERO:
		_base_size = content.size
	if _base_size.x <= 0.0 or _base_size.y <= 0.0:
		return
	var f = room / _base_size
	size = room
	content.size = room
	for c in content.get_children():
		if not c is Control:
			continue
		if not _base_rects.has(c):
			_base_rects[c] = Rect2(c.position, c.size)
		var r: Rect2 = _base_rects[c]
		if String(c.name) == "Img_Center":
			c.position = (r.position + r.size / 2.0) * f - r.size / 2.0
		else:
			c.position = r.position * f
			c.size = r.size * f
	var center = item("Img_Center")
	var right = item("Prgs_Loading1")
	var left = item("Prgs_loading2")
	if center != null and right != null and left != null:
		var grow = roundf(_base_rects[center].size.x / 2.0 * (f.x - 1.0))
		left.size.x += grow
		right.size.x += grow
		right.position.x -= grow

# Auf die Breite w strecken, Höhe wie im XML (Win_Main1 / Win_ExpBar / Win_ExpGird: das Original setzt die Breite des Dialogs
# auf die des Fensters und streckt die Balken mit Breite / Breite im XML)
func fit_width(w: float) -> void:
	if _base_size == Vector2.ZERO:
		_base_size = content.size
	fit(Vector2(w, _base_size.y))

# an die Stelle p (Koordinaten der Ebene) schieben; ohne CanOutOfWindow ganz im Fenster
func move_to(p: Vector2) -> void:
	var room = get_parent().size if get_parent() is Control else get_viewport_rect().size
	if not can_out_of_window:
		p = Vector2(clampf(p.x, 0.0, maxf(0.0, room.x - size.x)), clampf(p.y, 0.0, maxf(0.0, room.y - size.y)))
	position = p.round()

# Maus auf dem Dialog selbst (die Steuerelemente nehmen ihre Klicks vorher): greifen, ziehen, loslassen
func _on_frame_input(event: InputEvent) -> void:
	var me = event as InputEventMouse
	if me == null:
		return
	var at = (get_parent() as CanvasItem).make_canvas_position_local(me.global_position) # Maus in der Ebene (skaliert)
	var mb = event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
		_dragging = mb.pressed and can_move
		if _dragging:
			_drag_from = at - position
		return
	if event is InputEventMouseMotion and _dragging:
		move_to(at - _drag_from)


# ====================================================
# STEUERELEMENTE
# ====================================================
func item(item_name: String) -> Control:
	return _items.get(item_name)

func get_text(item_name: String) -> String:
	var c = item(item_name)
	if c is RichTextLabel:
		return c.get_parsed_text()
	if c is LineEdit or c is TextEdit or c is Label or c is Button:
		return c.text
	return ""

# Text setzen; Beschriftungen ohne feste Breite bleiben an ihrem Bezugspunkt (links / Mitte / rechts)
func set_text(item_name: String, s: String) -> void:
	var c = item(item_name)
	s = s.replace("\r\n", "\n").replace("\r", "\n")
	if c is Label and c.autowrap_mode == TextServer.AUTOWRAP_OFF:
		var anchor = c.position.x
		if c.horizontal_alignment == HORIZONTAL_ALIGNMENT_CENTER:
			anchor += c.size.x / 2.0
		elif c.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
			anchor += c.size.x
		c.text = s
		c.reset_size()
		if c.horizontal_alignment == HORIZONTAL_ALIGNMENT_CENTER:
			c.position.x = roundf(anchor - c.size.x / 2.0)
		elif c.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
			c.position.x = anchor - c.size.x
	elif c is RichTextLabel:
		c.text = builder._bbcode(s, 0) if builder != null else s.replace("[", "[lb]")
	elif c is LineEdit or c is TextEdit or c is Label or c is Button:
		c.text = s

func show_item(item_name: String, on: bool) -> void:
	var c = item(item_name)
	if c != null:
		c.visible = on

func enable_item(item_name: String, on: bool) -> void:
	var c = item(item_name)
	if c is BaseButton:
		c.disabled = not on
	elif c is LineEdit or c is TextEdit:
		c.editable = on
	elif c is Range: # SLIDER: gesperrt und blasser (AUI zeichnet gesperrte Regler grau)
		c.editable = on
		c.modulate.a = 1.0 if on else 0.5

func check_item(item_name: String, on: bool) -> void:
	var c = item(item_name)
	if c is BaseButton:
		c.set_pressed_no_signal(on)

func is_checked(item_name: String) -> bool:
	var c = item(item_name)
	return c is BaseButton and c.button_pressed

func is_shown(item_name: String) -> bool:
	var c = item(item_name)
	return c != null and c.visible

# SLIDER: Stufen 0 .. total - 1 (AUISlider: TotalLevels)
func set_total(item_name: String, total: int) -> void:
	var c = item(item_name)
	if c is Range:
		c.max_value = maxi(1, total - 1)
		c.editable = total > 1

func set_level(item_name: String, level: int) -> void:
	var c = item(item_name)
	if c is Range:
		c.set_value_no_signal(level)

func get_level(item_name: String) -> int:
	var c = item(item_name)
	return int(c.value) if c is Range else 0

# IMAGEPICTURE mit Frames (Streifen untereinander): Bild Nr. index zeigen
func set_frame(item_name: String, index: int) -> void:
	var c = item(item_name)
	if not c is TextureRect or not c.texture is AtlasTexture:
		return
	var at: AtlasTexture = c.texture.duplicate()
	var frames = int(c.get_meta("frames", 1))
	at.region.position.y = clampi(index, 0, frames - 1) * at.region.size.y
	c.texture = at

func set_image(item_name: String, tex: Texture2D) -> void:
	var c = item(item_name)
	if c is TextureRect:
		c.texture = tex

# PROGRESS: Füllstand 0 - 100
func set_progress(item_name: String, value: float) -> void:
	var c = item(item_name)
	if c is Range:
		c.value = value

# Färbt das Element (AUI SetItemColor)
func set_color(item_name: String, color: Color) -> void:
	var c = item(item_name)
	if c != null:
		c.self_modulate = color

func edits() -> Array:
	return _edits

func send(cmd: String) -> void:
	if visible:
		command.emit(cmd)


# ====================================================
# INNERES
# ====================================================
# Steuerelemente (Meta aui_type) samt eingebetteter Unterdialoge einsammeln und verbinden
func _collect(node: Node) -> void:
	for c in node.get_children():
		if c.has_meta("aui_type"):
			var n = String(c.name)
			if not _items.has(n):
				_items[n] = c
			_connect(c)
		_collect(c)

func _connect(c: Control) -> void:
	var cmd = str(c.get_meta("command", c.name))
	var type = str(c.get_meta("aui_type"))
	if c is LineEdit:
		_edits.append(c)
		c.text_submitted.connect(_on_submit.bind(c))
		c.gui_input.connect(_on_edit_input.bind(c))
	elif c is Range and type == "SLIDER":
		c.value_changed.connect(_on_slider.bind(cmd))
	elif c is BaseButton:
		if type == "RADIO":
			c.toggled.connect(_on_radio.bind(cmd))
		elif type == "CHECK":
			c.toggled.connect(_on_check.bind(cmd))
		else:
			c.pressed.connect(send.bind(cmd))

func _on_submit(_text: String, edit: LineEdit) -> void:
	if edit.has_meta("command"):
		send(str(edit.get_meta("command")))
		return
	var i = _edits.find(edit)
	for j in range(i + 1, _edits.size()):
		var e: LineEdit = _edits[j]
		if e.is_visible_in_tree() and e.editable and e.text == "":
			e.grab_focus()
			return
	send("IDOK")

# Esc im Eingabefeld: das LineEdit beendet sonst nur die Eingabe und der Dialog bliebe offen
func _on_edit_input(event: InputEvent, edit: LineEdit) -> void:
	var k = event as InputEventKey
	if k != null and k.pressed and not k.echo and k.keycode == KEY_ESCAPE and (can_esc_close or message_box):
		edit.accept_event()
		send("IDCANCEL")

func _on_slider(_value: float, cmd: String) -> void:
	send(cmd)

func _on_radio(on: bool, cmd: String) -> void:
	if on:
		send(cmd)

func _on_check(_on: bool, cmd: String) -> void:
	send(cmd)

# Tab-Reihenfolge der sichtbaren, bearbeitbaren Eingabefelder (ringförmig)
func _link_tabs() -> void:
	var list = []
	for e in _edits:
		if e.is_visible_in_tree() and e.editable:
			list.append(e)
	for i in list.size():
		var e: LineEdit = list[i]
		e.focus_next = e.get_path_to(list[(i + 1) % list.size()])
		e.focus_previous = e.get_path_to(list[(i - 1 + list.size()) % list.size()])
