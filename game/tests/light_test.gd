extends SceneTree

# ====================================================
# Test des Lichts (Licht-Fahrplan L1 - L4), ohne Server:
#   godot [--headless | --rendering-driver vulkan | --rendering-method gl_compatibility] --path <Projekt> \
#         -s res://game/tests/light_test.gd
# Ohne Fenster: Tag-Nacht-Faktor wie CECSunMoon zu festen Tageszeiten, Tageszeit aus Server-Uhr und Zeitzone (4-Stunden-Tag),
# Mondlicht-Gebiete (s11, s31, Düsterwald in s2), Licht und Nebel der Gegend nach dem Faktor gemischt (fog.gd), Umstellen
# älterer Figuren-Materialien (angelica_model_light.gd prepare: Skin-Shader, Zusatz-Leuchten einmal, Effekte bleiben),
# Tooltip-Text der Minikarte (printf-Platzhalter).
# Mit Fenster (Vulkan / GL) zusätzlich Pixel: Figuren-Licht wie Fixed Function in Gamma-Werten (weiß und mit Textur, Wrap),
# echte Schatten der Sonne auf einer Figur (nur Umgebung + Leuchten) und auf einem Gebäude (gebackene Sonne herausgerechnet,
# echte dazu: Licht 0,4 = Umgebung 0,2 + gebackene Sonne -> im Licht 0,2 + 0,55 * Sonne, im Schatten 0,2).
# Ende: "LICHT-TEST OK" (Exit 0) oder "LICHT-TEST FEHLER" (Exit 1).
# ====================================================

const DayNight = preload("../client/day_night.gd")
const Server = preload("../server/server.gd")
const Fog = preload("../client/fog.gd")
const ML = preload("res://addons/PWE-Manager/ECM/angelica_model_light.gd")
const LITMODEL = preload("res://addons/PWE-Manager/ECM/angelica_litmodel.gdshader")
const HUD = "res://game/client/hud.gd"
const GFX_SCRIPT = "res://addons/PWE-Manager/GFX/gfx_data_node.gd"
const PIXEL_TOLERANCE = 3

var checks = 0
var failures = 0


func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	ML.ensure_globals()
	_day_night()
	_sun_path()
	_fog_light()
	_prepare()
	_tooltip()
	if DisplayServer.get_name() != "headless":
		await _pixels()
	_end()

# Tag-Nacht-Faktor und Tageszeit (EC_SunMoon, CECGame::SetServerTime)
func _day_night() -> void:
	var want = {0.0: 1.0, 3.0: 1.0, 5.0: 0.5, 7.0: 0.0, 12.0: 0.0, 18.0: 0.0, 19.5: 0.5, 21.0: 1.0, 23.0: 1.0}
	var bad = []
	for h in want:
		var f = DayNight.factor(h / 24.0)
		if absf(f - float(want[h])) > 0.001:
			bad.append("%.1f h: %.3f statt %.1f" % [h, f, want[h]])
	_check("Tag-Nacht-Faktor zu festen Spielzeiten (Nacht bis 3, Tag 7 - 18, Nacht ab 21)%s" % (": " + ", ".join(bad) if not bad.is_empty() else ""), bad.is_empty())
	# 1700000000 = 14.11.2023 22:13:20 UTC; Zone +1 h -> 23:13:20 -> 83600 s, Rest im 4-Stunden-Tag 11600 s -> 0,8056
	var d = DayNight.new()
	d.set_server_time(1700000000.0, 3600)
	var t = d.time_of_day()
	var local = d.server_local()
	_check("Tageszeit aus Server-Uhr: %.4f (Ortszeit %02d:%02d, erwartet ~0,8056 / 23:13)" % [t, int(local["hour"]), int(local["minute"])],
		absf(t - 11600.0 / 14400.0) < 0.002 and int(local["hour"]) == 23 and int(local["minute"]) == 13)
	var zones = [["s11", -1, true], ["s31", 7, true], ["s2", 2673, true], ["s2", 1, false], ["s9", -1, false], ["s1", 2673, false]]
	bad = []
	for z in zones:
		if DayNight.moon_zone(z[0], z[1]) != z[2]:
			bad.append("%s/%d" % [z[0], z[1]])
	_check("Mondlicht-Gebiete: s11, s31, Düsterwald (s2 Bereich 2673)%s" % (" - falsch: " + ", ".join(bad) if not bad.is_empty() else ""), bad.is_empty())
	d.moon = -1.0
	d.fixed_time = 12.0 / 24.0
	var dn_day = d.update(0.0, false)
	var dn_moon = d.update(0.0, true)
	var l = d.moon_light({"ambient": Color(0.25, 0.25, 0.25), "sun": Color(0.6, 0.66, 0.8)})
	_check("Mittag außerhalb Faktor %.2f, im Mondlicht-Gebiet %.2f; Mondlicht Umgebung %s (mind. %s), Helligkeit %.2f" % [dn_day, dn_moon,
		(l["ambient"] as Color).to_html(false), DayNight.MOON_AMBIENT.to_html(false), d.brightness()],
		dn_day == 0.0 and dn_moon == 1.0 and (l["ambient"] as Color).r >= DayNight.MOON_AMBIENT.r - 0.001 and d.brightness() > 1.0)

# Wandernde Sonne (L5): mittags die gebackene Richtung, morgens tiefer und seitlich, nie unter MIN_PITCH; Mond nachts;
# Server-Einstellung tageszeit
func _sun_path() -> void:
	var d = DayNight.new()
	var baked = Vector3(0.47, -0.79, -0.40).normalized()
	d.fixed_time = (DayNight.DAWN + DayNight.SUN_SET) / 2.0
	var noon = d.sun_direction(baked)
	d.fixed_time = 8.0 / 24.0
	var morning = d.sun_direction(baked)
	d.fixed_time = 3.6 / 24.0
	var dawn = d.sun_direction(baked)
	d.fixed_time = 0.0
	var midnight = d.sun_direction(baked)
	var pitch = func(v: Vector3) -> float: return rad_to_deg(asin(-v.y))
	_check("Sonnenbahn: mittags %.2f° von der gebackenen Richtung, 8 Uhr %.0f° hoch / %.0f° seitlich, Aufgang %.0f° (mind. %.0f°), Mitternacht Mond %.0f°" % [
		rad_to_deg(noon.angle_to(baked)), pitch.call(morning), rad_to_deg(Vector2(morning.x, morning.z).angle_to(Vector2(baked.x, baked.z))),
		pitch.call(dawn), rad_to_deg(DayNight.MIN_PITCH), pitch.call(midnight)],
		noon.angle_to(baked) < 0.001 and pitch.call(morning) < pitch.call(noon) - 5.0 and absf(pitch.call(dawn) - rad_to_deg(DayNight.MIN_PITCH)) < 0.5
		and pitch.call(midnight) > rad_to_deg(DayNight.MIN_PITCH) - 0.1)
	var cases = [["22:00", 22.0 / 24.0], ["7:30", 7.5 / 24.0], ["", -1.0], ["25:00", -1.0], ["abc", -1.0]]
	var bad = cases.filter(func(c): return absf(Server.parse_time_of_day(c[0]) - c[1]) > 0.0001)
	_check("Server-Einstellung tageszeit: 22:00, 7:30, leer, 25:00, abc%s" % (" - falsch: " + str(bad) if not bad.is_empty() else ""), bad.is_empty())
	# nachgebildete Nacht (fog.gd): Daten Nacht = Tag -> eigene Nachtwerte; Mondlicht-Gebiet (synth_night aus) nicht
	var a = {"id": 1, "default": true, "priority": 1, "xform": Transform3D.IDENTITY, "ext": Vector3(1000, 1000, 1000),
		"day": [10.0, 100.0, Color(0.4, 0.7, 0.8)], "night": [10.0, 100.0, Color(0.4, 0.7, 0.8)], "uw": [1.0, 10.0, Color(0, 0.5, 0.5)],
		"uw_night": [1.0, 10.0, Color(0, 0.5, 0.5)], "trans_ms": 0,
		"light": {"ambient": Color(0.43, 0.43, 0.43), "sun": Color(1, 0.8, 0.7), "ambient_n": Color(0.43, 0.43, 0.43), "sun_n": Color(1, 0.8, 0.7)}}
	var b = a.duplicate(true)
	var f1 = Fog.new()
	f1.setup([a], true)
	f1.update(Environment.new(), 0.1, Vector3.ZERO, 1.0)
	var f2 = Fog.new()
	f2.setup([b], false)
	f2.update(Environment.new(), 0.1, Vector3.ZERO, 1.0)
	_check("Nachgebildete Nacht: Umgebung %s, Mond %s, Nebel %s (nachgebildet %s); Mondlicht-Gebiet bleibt %s" % [
		(f1.light()["ambient"] as Color).to_html(false), (f1.light()["sun"] as Color).to_html(false), (f1.current()[2] as Color).to_html(false),
		str(f1.synthetic), (f2.light()["ambient"] as Color).to_html(false)],
		f1.synthetic and (f1.light()["ambient"] as Color).r < 0.3 and (f1.light()["sun"] as Color).is_equal_approx(Fog.SYNTH_MOON)
		and not f2.synthetic and (f2.light()["ambient"] as Color).is_equal_approx(Color(0.43, 0.43, 0.43)))

# Licht und Nebel der Gegend nach dem Faktor (fog.gd), Übergang zu einem anderen Bereich
func _fog_light() -> void:
	var a1 = {"id": 1, "default": true, "priority": 1, "xform": Transform3D.IDENTITY, "ext": Vector3(1000, 1000, 1000),
		"day": [10.0, 100.0, Color(1, 0, 0)], "night": [5.0, 50.0, Color(0, 0, 1)], "uw": [1.0, 10.0, Color(0, 1, 0)],
		"uw_night": [1.0, 10.0, Color(0, 1, 0)], "trans_ms": 2000,
		"light": {"ambient": Color(0.4, 0.4, 0.4), "sun": Color(1.0, 0.8, 0.6), "ambient_n": Color(0.2, 0.2, 0.3), "sun_n": Color(0.5, 0.6, 0.8)}}
	var a2 = a1.duplicate(true)
	a2["id"] = 2
	a2["default"] = false
	a2["priority"] = 2
	a2["ext"] = Vector3(10, 10, 10)
	a2["light"]["ambient"] = Color(0.8, 0.8, 0.8)
	var fog = Fog.new()
	fog.fog_times = 1.0
	fog.setup([a1, a2])
	var env = Environment.new()
	fog.update(env, 0.1, Vector3(500, 0, 0), 0.5)
	var l = fog.light()
	_check("Gegend: Umgebung %s, Sonne %s, Nebelende %.0f bei Faktor 0,5 (erwartet 4d4d59 / bfb3b3 / 75)" % [(l["ambient"] as Color).to_html(false),
		(l["sun"] as Color).to_html(false), env.fog_depth_end], (l["ambient"] as Color).is_equal_approx(Color(0.3, 0.3, 0.35))
		and (l["sun"] as Color).is_equal_approx(Color(0.75, 0.7, 0.7)) and absf(env.fog_depth_end - 75.0) < 0.01)
	fog.update(env, 1.0, Vector3.ZERO, 0.0) # in Bereich 2: halbe Übergangszeit
	var half = (fog.light()["ambient"] as Color).r
	fog.update(env, 1.5, Vector3.ZERO, 0.0)
	var full = (fog.light()["ambient"] as Color).r
	_check("Übergang zu Bereich 2 über dwTransTime: Umgebung nach 1 s %.2f (erwartet 0,6), nach 2,5 s %.2f (0,8); Bereich %d" % [half, full, fog.area_id],
		absf(half - 0.6) < 0.01 and absf(full - 0.8) < 0.01 and fog.area_id == 2)

# Ältere Figuren-Materialien umstellen (prepare)
func _prepare() -> void:
	var img = Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
	var tex = ImageTexture.create_from_image(img)
	var old = StandardMaterial3D.new()
	old.albedo_texture = tex
	old.emission_enabled = true
	old.emission = Color(0.1, 0.1, 0.1)
	old.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	old.cull_mode = BaseMaterial3D.CULL_DISABLED
	var root_node = Node3D.new()
	var mi = _quad_mesh(old)
	root_node.add_child(mi)
	var gfx = Node3D.new()
	if ResourceLoader.exists(GFX_SCRIPT):
		gfx.set_script(load(GFX_SCRIPT))
	root_node.add_child(gfx)
	var gfx_mesh = _quad_mesh(StandardMaterial3D.new())
	gfx.add_child(gfx_mesh)
	var n1 = ML.prepare(root_node, ML.EXTRA_EMISSIVE)
	var m = mi.mesh.surface_get_material(0)
	var e = m.get_shader_parameter("emission") if m is ShaderMaterial else null
	var ok = m is ShaderMaterial and m.shader.resource_path.ends_with("angelica_skin_scissor_2s.gdshader") and e is Vector3 \
		and absf(e.x - 0.32) < 0.001 and is_equal_approx(float(m.get_meta(ML.META)), ML.EXTRA_EMISSIVE)
	var n2 = ML.prepare(root_node, ML.EXTRA_EMISSIVE)
	var e2 = m.get_shader_parameter("emission") if m is ShaderMaterial else null
	_check("Älteres Material -> %s, Leuchten %s (0,1 + 0,22), zweites Mal unverändert (%d / %d Flächen), Effekt bleibt %s" % [
		m.shader.resource_path.get_file() if m is ShaderMaterial else m.get_class(), str(e), n1, n2,
		gfx_mesh.mesh.surface_get_material(0).get_class()], ok and n1 == 1 and n2 == 0 and e2 == e
		and gfx_mesh.mesh.surface_get_material(0) is StandardMaterial3D)
	var skin = ML.skin_material(Color(1, 1, 1, 0.5), Color.BLACK, null, false, false, 0.0)
	var refl = ML.reflect_material(Color.WHITE, Color.BLACK, null, null, true, 0.0)
	_check("Varianten: Material-Alpha < 1 -> %s, Reflexion zweiseitig -> %s" % [skin.shader.resource_path.get_file(), refl.shader.resource_path.get_file()],
		skin.shader.resource_path.ends_with("angelica_skin_alpha.gdshader") and refl.shader.resource_path.ends_with("angelica_reflect_2s.gdshader"))
	root_node.free()

# Tooltip der Minikarte: printf-Platzhalter der Spieldaten
func _tooltip() -> void:
	var hud = load(HUD)
	var s: String = hud._c_format("%s %s\rRealm: %s\rPing: %d ms\rZeit: %s", ["Dunkelmond", "12, 34", "1", 25, "23:13"])
	var short: String = hud._c_format("%s / %s", ["a"])
	_check("Tooltip-Text: %s | zu wenig Werte: '%s'" % [s.replace("\r", " | "), short],
		s == "Dunkelmond 12, 34\rRealm: 1\rPing: 25 ms\rZeit: 23:13" and short == "a / ")

# ====================================================
# PIXEL (mit Fenster)
# ====================================================
func _pixels() -> void:
	var node = Node3D.new()
	root.add_child(node)
	var env = WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.background_mode = Environment.BG_COLOR
	env.environment.background_color = Color.BLACK
	node.add_child(env)
	var cam = Camera3D.new()
	cam.position = Vector3(0, 6, 0)
	node.add_child(cam)
	cam.look_at(Vector3.ZERO, Vector3.FORWARD) # senkrecht nach unten
	cam.current = true
	var sun = DirectionalLight3D.new()
	sun.light_color = Color(0.4, 0.4, 0.4)
	sun.rotation_degrees = Vector3(-90, 0, 0) # nach unten
	node.add_child(sun)
	ML.set_ambient(Color(0.2, 0.2, 0.2))
	ML.set_light(0.0, 0.0, 1.0)
	ML.set_sun(Vector3.DOWN, Color(0.4, 0.4, 0.4)) # gebacken wie die echte Sonne: senkrecht, Farbe 0,4
	# links: Figuren-Skin (weiß), rechts: Gebäude (Vertexfarbe 0,4)
	var skin = _quad_mesh(ML.skin_material(Color.WHITE, Color.BLACK, null, false, false, 0.0), Vector3(-1.2, 0, 0), true)
	node.add_child(skin)
	var lit = ShaderMaterial.new()
	lit.shader = LITMODEL
	var bld = _quad_mesh(lit, Vector3(1.2, 0, 0), true, Color(0.4, 0.4, 0.4))
	node.add_child(bld)
	await _frames(6)
	var p = await _probe(cam)
	_check("Ohne Schatten: Skin %d (erwartet 153 = 0,2 + 0,4), Gebäude %d (214 = (0,2 + 0,55 x 0,4) x 2)" % [p[0], p[1]], _near(p[0], 153) and _near(p[1], 214))
	# Schattenwerfer über beiden (nur Schatten, für die Kamera unsichtbar)
	var caster = MeshInstance3D.new()
	caster.mesh = BoxMesh.new()
	caster.mesh.size = Vector3(6, 0.2, 3)
	caster.position = Vector3(0, 2, 0)
	caster.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	caster.layers |= ML.SHADOW_LAYER
	node.add_child(caster)
	sun.shadow_enabled = true
	sun.shadow_caster_mask = ML.SHADOW_LAYER
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 20.0
	ML.set_light(0.0, 0.0, 1.0, ML.sun_pass(true)) # wie der Client (world_screen.gd _apply_light)
	await _frames(6)
	p = await _probe(cam)
	_check("Im Schatten: Skin %d (erwartet 51 = nur Umgebung 0,2), Gebäude %d (102 = ohne Sonne 0,2 x 2)" % [p[0], p[1]],
		_near(p[0], 51) and _near(p[1], 102))
	caster.layers = 1 # ohne Ebene der Schattenwerfer: kein Schatten (Effekte, Gelände)
	await _frames(6)
	p = await _probe(cam)
	_check("Ohne Schattenwerfer-Ebene kein Schatten: Skin %d, Gebäude %d" % [p[0], p[1]], _near(p[0], 153) and _near(p[1], 214))
	# Wrap: Sonne quer zur Fläche -> Anteil (0 + w) / (1 + w)
	caster.queue_free()
	sun.shadow_enabled = false
	ML.set_light(0.0, 0.0, 1.0, ML.sun_pass(false))
	sun.rotation_degrees = Vector3(0, 90, 0)
	ML.set_light(0.0, 0.5, 1.0)
	await _frames(6)
	p = await _probe(cam)
	_check("Wrap 0,5, Sonne quer: Skin %d (erwartet 85 = 0,2 + 0,4 / 3)" % p[0], _near(p[0], 85))
	ML.set_light(0.0, ML.DEFAULT_WRAP, 1.0)
	node.queue_free()
	await _frames(2)

# Waagerechtes Quadrat (Normale +Y) mit Material, optional Vertexfarbe (Gebäude)
func _quad_mesh(mat: Material, at: Vector3 = Vector3.ZERO, flat: bool = false, color: Color = Color.WHITE) -> MeshInstance3D:
	var arrays = []
	arrays.resize(Mesh.ARRAY_MAX)
	var h = 1.0
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3(-h, 0, -h), Vector3(h, 0, -h), Vector3(h, 0, h), Vector3(-h, 0, h)]) if flat \
		else PackedVector3Array([Vector3(-h, -h, 0), Vector3(h, -h, 0), Vector3(h, h, 0), Vector3(-h, h, 0)])
	var n = Vector3.UP if flat else Vector3.BACK
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([n, n, n, n])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	arrays[Mesh.ARRAY_COLOR] = PackedColorArray([color, color, color, color])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3]) if flat else PackedInt32Array([0, 2, 1, 0, 3, 2])
	var mesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, mat)
	var mi = MeshInstance3D.new()
	mi.mesh = mesh
	mi.position = at
	return mi

# Rot-Werte (0 - 255) der Bildpunkte über dem linken und dem rechten Quadrat
func _probe(cam: Camera3D) -> Array:
	await RenderingServer.frame_post_draw
	var img = root.get_texture().get_image()
	var out = []
	for x in [-1.2, 1.2]:
		var s = cam.unproject_position(Vector3(x, 0, 0))
		out.append(roundi(img.get_pixelv(Vector2i(s)).r * 255.0))
	return out

func _near(v: int, want: int) -> bool:
	return absi(v - want) <= PIXEL_TOLERANCE

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _check(what: String, ok: bool) -> void:
	checks += 1
	if not ok:
		failures += 1
	print("LICHT-TEST: ", "ok      " if ok else "FEHLER  ", what)

func _end() -> void:
	print("LICHT-TEST: Renderer ", RenderingServer.get_current_rendering_method(), ", ", DisplayServer.get_name())
	print("LICHT-TEST %s (%d Prüfungen)" % ["OK" if failures == 0 else "FEHLER", checks])
	quit(0 if failures == 0 else 1)
