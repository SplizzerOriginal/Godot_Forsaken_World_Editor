// ====================================================
// Wasser einer Angelica-Map (A3DWaterArea, angelica_world.gd) wie das "teure" Wasser des Originals (ps\water_expensive.txt,
// A3DTerrainWaterRender::BlendToScreenPS): der Fresnel-Wert (1 - cos)^5 mischt Brechung (der Grund unter dem Wasser, um die
// Normalen verschoben, mal 0,95, durch den Nebel unter Wasser) und Spiegelung, mindestens 0,11 - 0,23 Spiegelung je nach Höhe
// der Kamera über dem Wasser;
// am Ufer wird es weich durchsichtig (Rand-Alpha), dazu ein Glanzlicht der Sonne.
// Das Original rendert die Szene gespiegelt in ein eigenes Bild; hier spiegelt sich die Farbe von Himmel / Nebel der Gegend
// (sky_color, setzt der Client mit dem Nebel für Tag und Nacht, world_screen.gd) - so wird das Wasser nachts dunkel wie die
// Umgebung, statt in festen Farben zu leuchten (B11, vorher wie ps\water_simple.txt: festes Türkis).
// Von unten (Kamera unter dem Wasserspiegel, Schwimmen) zeichnet das Original das Wasser ohne Spiegelung wie das einfache
// Wasser (A3DTerrainWaterRender: vecCamPos.y < GetWaterHeight -> wie m_bSimpleWater; ps\water_simple.txt): Fresnel (1 - cos)^4
// mischt Tiefe und Oberfläche, Alpha (1 - cos)^5 von 0,8 bis 1 - eine türkise Decke statt eines unsichtbaren Spiegels.
// Die Normalen kommen aus der Normalmap des Spiels (r = x, g = oben, b = z), zwei Lagen gegeneinander verschoben.
// Farben der Daten sind Gamma-Werte (to_output); die Bildschirm-Textur ist schon in der Ausgabe (Forward+ linear,
// Compatibility unverändert).
// ====================================================
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix;

uniform sampler2D normal_map : filter_linear_mipmap, repeat_enable;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
// Spiegelung: Himmel / Nebel der Gegend (Gamma)
uniform vec3 sky_color = vec3(0.45, 0.62, 0.72);
// kleinste Spiegelung (c0.a = Höhe * 0,23 / Nebelende unter Wasser, auf 0,11 - 0,23 begrenzt)
uniform float reflect_min_low = 0.11;
uniform float reflect_min_high = 0.23;
uniform float reflect_height = 30.0;
// Brechung: Farbe des Grundes mal (c4), Verschiebung um die Normalen (c1.y, mal Rand-Alpha²); das Original zeichnet den
// Grund mit dem Nebel unter Wasser (Start / Ende in m auf dem Weg durch das Wasser, Gamma-Farbe; setzt der Client - fest wie das
// Original: CECScnBoxArea nimmt ab .ecbsd-Version 6 immer 1 - 50 m / nachts 1 - 40 m in RGB(24, 62, 54), fog.gd UW_CAMERA)
uniform float refract_tint = 0.95;
uniform vec3 uw_color = vec3(0.1, 0.45, 0.5);
uniform float uw_start = 0.0;
uniform float uw_end = 20.0;
uniform float refract_shift = -0.15;
// Wassertiefe (m), ab der das Wasser ganz deckt (Rand-Alpha)
uniform float edge_depth = 0.8;
// Wiederholungen der Normalmap je Meter, Lage 2 mal ripple_scale2
uniform float ripple_scale = 0.04;
uniform float ripple_scale2 = 1.7;
// Verschiebung der beiden Lagen in UV je Sekunde
uniform vec4 ripple_speed = vec4(0.012, 0.007, -0.009, 0.011);
// 0 = glatt, 1 = Normalmap voll
uniform float ripple_strength = 0.6;
// Richtung, in die das Sonnenlicht fällt, und seine Farbe (setzt der Client aus der Sonne der Map)
uniform vec3 sun_direction = vec3(-0.4, -0.8, -0.45);
uniform vec3 specular_color = vec3(1.0, 0.95, 0.85);
uniform float specular_power = 96.0;
uniform float specular_strength = 0.8;
uniform float brightness = 1.0;
// von unten (ps\water_simple.txt): Tiefe, Oberfläche, Alpha frontal / flach
uniform vec3 deep_color = vec3(0.0, 0.25, 0.35);
uniform vec3 surface_color = vec3(0.2, 0.65, 0.65);
uniform float alpha_facing = 0.8;
uniform float alpha_grazing = 1.0;

varying vec3 v_world;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

// Gamma-Werte -> Ausgabe: Forward+ / Mobile erwarten linear, Compatibility nimmt ALBEDO unverändert
vec3 to_output(vec3 c) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	return c;
#else
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045)));
#endif
}

// Abstand (m, vor der Kamera) des Undurchsichtigen an dieser Bildstelle
float scene_depth(vec2 uv, mat4 inv_proj) {
	float z = texture(depth_tex, uv).r;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(uv, z) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(uv * 2.0 - 1.0, z);
#endif
	vec4 v = inv_proj * vec4(ndc, 1.0);
	return -v.z / v.w;
}

void fragment() {
	vec2 uv = v_world.xz * ripple_scale;
	vec3 n1 = texture(normal_map, uv + TIME * ripple_speed.xy).rgb * 2.0 - 1.0;
	vec3 n2 = texture(normal_map, uv * ripple_scale2 + TIME * ripple_speed.zw).rgb * 2.0 - 1.0;
	vec3 n = normalize(mix(vec3(0.0, 1.0, 0.0), normalize(n1 + n2), ripple_strength));
	vec3 view = normalize(CAMERA_POSITION_WORLD - v_world);
	if (view.y < 0.0) {
		n.y = -n.y; // von unten
	}
	float c = clamp(dot(view, n), 0.0, 1.0);
	float f5 = pow(1.0 - c, 5.0);
	vec3 r = reflect(-view, n);
	float spec = pow(max(dot(r, -normalize(sun_direction)), 0.0), specular_power) * specular_strength;

	if (view.y < 0.0) {
		// von unten: wie das einfache Wasser (in Gamma gerechnet, am Ende umgerechnet)
		vec3 simple = mix(deep_color, surface_color, pow(1.0 - c, 4.0)) + specular_color * spec;
		ALBEDO = to_output(clamp(simple * brightness, 0.0, 1.0));
		ALPHA = mix(alpha_facing, alpha_grazing, f5);
	} else {
		// Rand-Alpha: Wassertiefe an dieser Stelle (Abstand des Grundes hinter der Oberfläche)
		float here = -VERTEX.z;
		float edge = clamp((scene_depth(SCREEN_UV, INV_PROJECTION_MATRIX) - here) / edge_depth, 0.0, 1.0);

		// Brechung: Grund um die Normalen verschoben, nicht von Dingen vor dem Wasser
		vec2 ruv = SCREEN_UV + n.xz * refract_shift * edge * edge;
		if (scene_depth(ruv, INV_PROJECTION_MATRIX) < here) {
			ruv = SCREEN_UV;
		}
		vec3 refr = textureLod(screen_tex, ruv, 0.0).rgb * refract_tint;
		// Nebel unter Wasser auf dem Weg von der Oberfläche zum Grund (Tiefenunterschied entlang des Blickstrahls)
		float path = max(scene_depth(ruv, INV_PROJECTION_MATRIX) - here, 0.0) * length(VERTEX) / max(here, 0.001);
		refr = mix(refr, to_output(uw_color), clamp((path - uw_start) / max(uw_end - uw_start, 0.1), 0.0, 1.0));

		// Spiegelung: mindestens reflect_min_* je nach Höhe über dem Wasser, flach hin bis ganz
		float dh = abs(CAMERA_POSITION_WORLD.y - v_world.y);
		float rmin = clamp(dh * reflect_min_high / reflect_height, reflect_min_low, reflect_min_high);
		vec3 col = mix(refr, to_output(sky_color * brightness), mix(rmin, 1.0, f5));
		col += to_output(specular_color) * spec;
		ALBEDO = col;
		ALPHA = edge;
	}
}
