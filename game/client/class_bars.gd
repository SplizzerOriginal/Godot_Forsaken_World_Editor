extends RefCounted

# ====================================================
# Klassenleisten (GUI-Fahrplan G9) wie CECHostPlayer nach jedem Effekt-Update und die Dialoge des Originals:
#   Win_Warrior   (Warrior.xml, nur Skin 1 / ohne Ziffer; CDlgWarrior) Haltungen: Zustand 197 狂暴姿态 (Rasend), 198 战斗姿态,
#                 199 血怒姿态 mit Stufe 1 - 3 -> Buff_19x_<Stufe>; sichtbar, solange eine Haltung wirkt; Lage unter dem
#                 Schloss Chk_AutoLock des Kopfes (x - 30 * Breite / 1024, höchstens 30; y + Höhe + 3, CDlgWarrior::OnTick)
#   Win_Assassin  (CDlgAssassin) Kugeln der Qual 133 痛 / Explosion 134 封: je Stapel Buff_13x_1..4; sichtbar mit einem davon
#   Win_Bullet    (CDlgBullet) Kugeln = Stapel des Effekts 86 (nBulletCount), Bullet_01..20, Zahl Img_Num1 / Img_Num2
#                 (Bilder 0 - 9), Nachladen Skill_2093 (SKILL_ID_RELOAD, Klick setzt es ein); sichtbar ab Stufe 5 als Zwerg
#                 (die Schützen) oder mit Kugeln
#   Win_MusicBox2 (CDlgMusicMelody) Melodien: die gelernten der Fertigkeiten MELODY_SKILLS nebeneinander, darunter der Effekt
#                 der Melodie (Restzeit als Füllung und "(s)"); sichtbar, sobald eine Melodie gelernt ist
#   Win_MusicBox1 (MusicBox1.xml, nur Skin 1; CDlgMusicSingle) Noten 803 / 804 / 805 mit Restzeit, Pause 821
# Tooltips: Beschreibung des Effekts (Plugin Data/angelica_buffs.gd) bzw. der Fertigkeit; die GFX der Dialoge bleiben aus
# (hud.gd HIDE_RE).
# ====================================================

const WARRIOR = "Warrior"
const ASSASSIN = "Assassin"
const BULLET = "Bullet"
const MELODY = "MusicBox2"
const NOTES = "MusicBox1"
const DIALOGS = [WARRIOR, ASSASSIN, BULLET, MELODY, NOTES]
const STANCES = [197, 198, 199]
const STANCE_LEVELS = 3
const PAIN = 133
const SEAL = 134
const ORBS = 4 # ASS_BUFF_MAXCOUNT
const BULLET_BUFF = 86
const BULLETS = 20 # MAX_BULLET_NUM
const RELOAD = 2093 # SKILL_ID_RELOAD
const BULLET_LEVEL = 5
const RACE_DWARF = 3
const MELODY_SKILLS = [1777, 1779, 1781, 1784, 1788, 1792, 1752, 1729, 5231, 1774]
const MELODY_BUFFS = [1131, 1132, 1133, 1134, 1135, 1136, 1282, 1283, 3161, 1284]
const MELODY_GAP = 3 # s_cnStartInterval
const NOTE_BUFFS = [803, 804, 805]
const NOTE_PAUSE = 821
const REFRESH = 0.5 # s (m_UpdatePageCnt / m_counter 500 ms)

var hud # hud.gd
var _t = 0.0
var _hover = null # Steuerelement unter der Maus (Tooltip läuft mit)


func _init(p_hud) -> void:
	hud = p_hud
	for short in DIALOGS:
		var d = hud.dlg(short)
		if d == null:
			continue
		for n in d._items:
			var c = d._items[n]
			if c is Control and (n.begins_with("Buff_") or n.begins_with("Img_1") or n.begins_with("Img_5") or n.begins_with("Prgs_")
					or n.begins_with("Img_Clef") or n.begins_with("Img_Letter") or n == "Skill_2093"):
				c.mouse_filter = Control.MOUSE_FILTER_STOP
				c.tooltip_text = ""
				c.mouse_entered.connect(_on_hover.bind(c))
				c.mouse_exited.connect(_on_exit.bind(c))
		var reload = d.item("Skill_2093")
		if reload is Control:
			reload.gui_input.connect(func(e):
				if e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT and has_skill(RELOAD):
					hud.skill_use_requested.emit(RELOAD))
	var bullet = hud.dlg(BULLET)
	var icon = bullet.item("Skill_2093") if bullet != null else null
	if icon is TextureRect and hud.skills != null:
		icon.texture = hud.skills.icon(RELOAD)

func tick(delta: float) -> void:
	_t += delta
	if _t >= REFRESH:
		_t = 0.0
		refresh()

# Effekte: [ID, Stapel, Ende ms, Dauer ms, light] (hud.my_buffs)
func _buff(id: int) -> Variant:
	for e in hud.my_buffs:
		if int(e[0]) == id:
			return e
	return null

func has_skill(id: int) -> bool:
	return int(hud.skill_state.get("skills", {}).get(id, 0)) > 0

func _show(short: String, on: bool) -> void:
	var d = hud.dlg(short)
	if d == null:
		return
	if on and not d.visible:
		hud.aui.show_dialog(d)
	elif not on and d.visible:
		hud.aui.hide_dialog(d)

func refresh() -> void:
	_warrior()
	_assassin()
	_bullet()
	_melody()
	_notes()
	if _hover != null and is_instance_valid(_hover) and _hover.is_visible_in_tree():
		_on_hover(_hover)

func _warrior() -> void:
	var d = hud.dlg(WARRIOR)
	if d == null:
		return
	var any = false
	for id in STANCES:
		var e = _buff(id)
		var lv = clampi(int(e[1]), 1, STANCE_LEVELS) if e != null else 0
		any = any or e != null
		for k in STANCE_LEVELS:
			d.show_item("Buff_%d_%d" % [id, k + 1], lv == k + 1)
			if d.item("Buff_%d_%d" % [id, k + 1]) != null:
				d.item("Buff_%d_%d" % [id, k + 1]).set_meta("buff", id)
	_show(WARRIOR, any)
	var head = hud.dlg("CharHead")
	var lock = head.item("Chk_AutoLock") if head != null else null
	if any and lock is Control:
		var at: Vector2 = head.position + lock.position
		var off = clampf(30.0 * hud.aui.size.x / 1024.0, 0.0, 30.0)
		d.position = Vector2(at.x - off, at.y + lock.size.y + 3.0).round()

func _assassin() -> void:
	var d = hud.dlg(ASSASSIN)
	if d == null:
		return
	var any = false
	for id in [PAIN, SEAL]:
		var e = _buff(id)
		var n = clampi(int(e[1]), 1, ORBS) if e != null else 0
		any = any or e != null
		for k in ORBS:
			d.show_item("Buff_%d_%d" % [id, k + 1], k < n)
			if d.item("Buff_%d_%d" % [id, k + 1]) != null:
				d.item("Buff_%d_%d" % [id, k + 1]).set_meta("buff", id)
	_show(ASSASSIN, any)

func bullet_count() -> int:
	var e = _buff(BULLET_BUFF)
	return clampi(int(e[1]), 1, BULLETS) if e != null else 0

func _bullet() -> void:
	var d = hud.dlg(BULLET)
	if d == null:
		return
	var n = bullet_count()
	for i in BULLETS:
		d.show_item("Bullet_%02d" % (i + 1), i < n)
	d.set_frame("Img_Num2", n % 10)
	d.set_frame("Img_Num1", n / 10)
	d.show_item("Skill_2093", has_skill(RELOAD))
	if d.item("Skill_2093") != null:
		d.item("Skill_2093").set_meta("skill", RELOAD)
	var lv = int(hud.stats.get("level", 1))
	var race = int(hud.me.get("race", 0))
	_show(BULLET, n > 0 or (lv >= BULLET_LEVEL and race == RACE_DWARF) or (d.visible and n == 0 and has_skill(RELOAD)))

func _melody() -> void:
	var d = hud.dlg(MELODY)
	if d == null:
		return
	var clef = d.item("Img_Clefg")
	var x = (clef.position.x + clef.size.x + MELODY_GAP) if clef is Control else 34.0
	var any = false
	for i in MELODY_SKILLS.size():
		var sk = MELODY_SKILLS[i]
		var bid = MELODY_BUFFS[i]
		var learned = has_skill(sk)
		var img = d.item("Img_%d" % sk)
		if not learned:
			for n in ["Img_%d" % sk, "Prgs_%d" % bid, "Lab_%d" % bid, "Txt_%d" % bid]:
				d.show_item(n, false)
			continue
		any = true
		var w = img.size.x if img is Control else 50.0
		for n in ["Img_%d" % sk, "Prgs_%d" % bid, "Lab_%d" % bid, "Txt_%d" % bid]:
			var c = d.item(n)
			if c is Control:
				c.position.x = x
		if img is Control:
			img.set_meta("skill", sk)
			if img is TextureRect and hud.skills != null and img.texture == null:
				img.texture = hud.skills.icon(sk)
		d.show_item("Img_%d" % sk, true)
		x += w
		var e = _buff(bid)
		for n in ["Prgs_%d" % bid, "Lab_%d" % bid, "Txt_%d" % bid]:
			d.show_item(n, e != null)
		if e != null:
			var left = maxi(0, ceili((int(e[2]) - Time.get_ticks_msec()) / 1000.0)) if int(e[2]) > 0 else 0
			var dur = maxi(1, int(e[3]))
			var f = 100.0 if bid == MELODY_BUFFS[-1] else (100.0 * left * 1000.0 / dur if int(e[2]) > 0 else 0.0)
			d.set_progress("Prgs_%d" % bid, clampf(f, 0.0, 100.0))
			d.set_text("Txt_%d" % bid, "(%d)" % left)
			d.show_item("Txt_%d" % bid, bid != 1284)
			if d.item("Prgs_%d" % bid) != null:
				d.item("Prgs_%d" % bid).set_meta("buff", bid)
	var back = d.item("Edt_ClefBack")
	if back is Control:
		back.size.x = x
	_show(MELODY, any)

func _notes() -> void:
	var d = hud.dlg(NOTES)
	if d == null:
		return
	var idx = 0
	var pause = _buff(NOTE_PAUSE)
	d.show_item("Prgs_P", pause != null)
	if pause != null:
		d.set_progress("Prgs_P", _left_f(pause))
		d.item("Prgs_P").set_meta("buff", NOTE_PAUSE)
	for e in hud.my_buffs:
		var k = NOTE_BUFFS.find(int(e[0]))
		if k < 0 or idx >= NOTE_BUFFS.size():
			continue
		d.set_progress("Prgs_Clef%d" % (idx + 1), _left_f(e))
		d.set_frame("Img_Letter%d" % (idx + 1), k)
		d.set_frame("Img_Clef%d" % (idx + 1), k)
		for n in ["Img_Clef%d", "Img_Letter%d", "Prgs_Clef%d"]:
			d.show_item(n % (idx + 1), true)
			if d.item(n % (idx + 1)) != null:
				d.item(n % (idx + 1)).set_meta("buff", int(e[0]))
		idx += 1
	var notes = idx
	while idx < NOTE_BUFFS.size():
		for n in ["Img_Clef%d", "Img_Letter%d", "Prgs_Clef%d"]:
			d.show_item(n % (idx + 1), false)
		idx += 1
	_show(NOTES, notes > 0 or pause != null)

func _left_f(e) -> float:
	if int(e[2]) <= 0 or int(e[3]) <= 0:
		return 0.0
	return clampf(100.0 * (int(e[2]) - Time.get_ticks_msec()) / int(e[3]), 0.0, 100.0)

func _on_hover(c: Control) -> void:
	_hover = c
	var text = ""
	if c.has_meta("buff") and hud.buffs != null:
		var d = hud.buffs.desc(int(c.get_meta("buff")))
		text = hud.buffs.bbcode(d) if d != "" else hud.buffs.title(int(c.get_meta("buff")))
	elif c.has_meta("skill") and hud.skills != null:
		var sk = int(c.get_meta("skill"))
		text = hud.Hud_bbcode(hud.skills.desc(sk, maxi(1, int(hud.skill_state.get("skills", {}).get(sk, 1)))))
	if text == "":
		hud.hide_tooltip()
	else:
		hud.show_tooltip(text)

func _on_exit(c: Control) -> void:
	if _hover == c:
		_hover = null
	hud.hide_tooltip()
