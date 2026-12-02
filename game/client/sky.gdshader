shader_type sky;

// ====================================================
// Himmel wie das Original (Himmel-Fahrplan H1 - H4); die Werte setzt sky.gd jedes Bild.
// Für jede Blickrichtung (EYEDIR; Welt = Angelica-Zahlen, das fertige Bild spiegelt mirror_view.gd) die Stelle der
// Original-Kuppel A3DSkySphere (Radius R):
//   Kappe   Kugelkappe 17,5 Grad um den Zenit, um R * cos(17,5) gesenkt (Rand auf Augenhöhe, deckt den ganzen Himmel);
//           Bild eben darüber (u = (x / r + 1) / 2, v = (z / r + 1) / 2, r = R * sin(17,5)), Wolken cap_tile-fach
//           wiederholt, ziehen um cap_uv (ANIM_PROP)
//   Rundum  Zylinder R, von 0,7854 R über bis 0,27 * 0,7854 R unter dem Auge. Vorn (z > 0) Bild 1, hinten Bild 2 (um 180 Grad
//           gedreht); je Hälfte zwei Viertel: 90 - 180 Grad die obere Bildhälfte (v 0,05 oben - 0,5 Horizont), 0 - 90 Grad
//           die untere (0,95 oben - 0,5), u je Viertel 1 -> 0; unter dem Horizont v = 0,5. Oben (0,5 - 1 der Höhe) blendet
//           es über die Kappe aus. Darunter Hintergrund = Nebelfarbe (CECWorld::Render löscht mit ihr).
//   Sätze   A Tag / B Nacht des Bereichs am Ort (night_mix), C / D die des vorigen Bereichs, bis area_mix 1 ist; tint je
//           Satz (abgedunkelte Nacht ohne eigene Bilder, Sumpf-Nacht)
// Darüber addiert wie CECSunMoon::Render (SRCALPHA, ONE) im Atlas sprites (sky.gd): Sonne sun.bmp (Viereck 20 x 20 in
// SKY_FAR = 100, unter der Richtung hängend, mal sun_scale), Abendglühen sunshine.bmp (120 x 40), Mond moon111.tga
// (40 x 40) mit Phase (beleuchtete Kugel, Halbmond als Sichel, Erdlicht auf der verdeckenden Scheibe), dazu nachts Sterne (nicht im Original).
// Bilder in Gamma-Werten (ohne source_color), gemischt wie D3D in Gamma, am Ende nach linear (to_linear).
// ====================================================

#define PI 3.14159265359
const float PITCH_RANGE = 0.305432619; // 17,5 Grad
const float SURROUND_H = 0.7854; // Höhe des Rundum / R
const float SURROUND_LOW = -0.27; // unterer Rand / Höhe
const float SKY_FAR = 100.0;
const vec2 MOON_CENTER = vec2(0.496, 0.488); // Mondscheibe in moon111.tga (gemessen)
const vec2 MOON_RADIUS = vec2(0.326, 0.307);
const vec3 EARTHSHINE = vec3(0.11, 0.13, 0.18); // dunkle Seite des Mondes (Erdlicht, bläulich), schimmert durch
const float CRESCENT = 0.35; // Sichel-Betonung: Beleuchtungswinkel - CRESCENT * sin -> Halbmond mit runder Grenze
const float MOON_COVER = 0.75; // Mondscheibe verdeckt den Himmel (Wolken, Dämmerung) zu diesem Teil, Sterne ganz

uniform sampler2D cap_a : filter_linear_mipmap, repeat_enable;
uniform sampler2D front_a : filter_linear_mipmap, repeat_disable;
uniform sampler2D back_a : filter_linear_mipmap, repeat_disable;
uniform sampler2D cap_b : filter_linear_mipmap, repeat_enable;
uniform sampler2D front_b : filter_linear_mipmap, repeat_disable;
uniform sampler2D back_b : filter_linear_mipmap, repeat_disable;
uniform sampler2D cap_c : filter_linear_mipmap, repeat_enable;
uniform sampler2D front_c : filter_linear_mipmap, repeat_disable;
uniform sampler2D back_c : filter_linear_mipmap, repeat_disable;
uniform sampler2D cap_d : filter_linear_mipmap, repeat_enable;
uniform sampler2D front_d : filter_linear_mipmap, repeat_disable;
uniform sampler2D back_d : filter_linear_mipmap, repeat_disable;
uniform vec3 tint_a = vec3(1.0);
uniform vec3 tint_b = vec3(1.0);
uniform vec3 tint_c = vec3(1.0);
uniform vec3 tint_d = vec3(1.0);
uniform float night_mix = 0.0; // A -> B (und C -> D)
uniform float area_mix = 1.0; // C / D -> A / B
uniform vec2 cap_uv = vec2(0.0); // Zug der Wolken (Wiederholungen)
uniform float cap_tile = 8.0;
uniform vec3 horizon_color = vec3(0.5); // Hintergrund (Nebelfarbe, Gamma)

uniform sampler2D sprites : filter_linear_mipmap, repeat_disable; // Mond u 0 - 0,5; Sonne u 0,5 - 0,75, v 0 - 0,5; Glühen v 0,5 - 0,75
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0); // zur Sonne
uniform vec4 sun_color = vec4(0.0); // rgb Gamma, a Sichtbarkeit
uniform float sun_scale = 1.0;
uniform vec4 shine_color = vec4(0.0);
uniform vec3 moon_dir = vec3(0.0, 1.0, 0.0);
uniform vec4 moon_color = vec4(0.0);
uniform float moon_phase = 0.5; // 0 Neumond, 0,25 zunehmender Halbmond, 0,5 Vollmond, 0,75 abnehmender Halbmond
uniform float moon_scale = 1.0;
uniform float stars = 0.0; // Sichtbarkeit der Sterne
uniform float star_time = 0.0;

// Ausgabe: Forward+ erwartet lineare Werte; Compatibility gibt den Himmel unverändert aus (gemessen: Gamma-Werte)
vec3 to_linear(vec3 c) {
	c = clamp(c, vec3(0.0), vec3(1.0));
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	return c;
#else
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045)));
#endif
}

// Ein Satz (Kappe, Rundum vorn / hinten) in Richtung d über dem Hintergrund base
vec3 sky_set(sampler2D cap_t, sampler2D front_t, sampler2D back_t, vec3 tint, vec3 base, bool on_cap, vec2 cuv,
		vec2 cgx, vec2 cgy, float sa, vec2 suv, bool back, vec2 sgx, vec2 sgy) {
	vec3 col = base;
	if (on_cap) {
		vec4 c = textureGrad(cap_t, cuv, cgx, cgy);
		col = mix(col, c.rgb * tint, c.a);
	}
	if (sa > 0.0) {
		vec4 s = back ? textureGrad(back_t, suv, sgx, sgy) : textureGrad(front_t, suv, sgx, sgy);
		col = mix(col, s.rgb * tint, s.a * sa);
	}
	return col;
}

// Blickrichtung d auf dem Viereck eines Himmelskörpers in Richtung s (SKY_FAR vor dem Auge; Achsen wie TransformMatrix:
// oben = Kreuz(s, Kreuz(Y, s)), rechts = Kreuz(oben, s)) -> Lage in Einheiten; false hinter dem Auge
bool sprite_xy(vec3 d, vec3 s, out vec2 xy) {
	xy = vec2(1e6);
	float k = dot(d, s);
	if (k <= 0.05) {
		return false;
	}
	vec3 r0 = cross(vec3(0.0, 1.0, 0.0), s);
	if (dot(r0, r0) < 1e-8) {
		r0 = vec3(1.0, 0.0, 0.0);
	}
	vec3 up = normalize(cross(s, r0));
	vec3 right = cross(up, s);
	vec3 p = d * (SKY_FAR / k);
	xy = vec2(dot(p, right), dot(p, up));
	return true;
}

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

// Sterne: je Zelle eines Gitters um das Auge höchstens einer, Größe nach der Pixelweite px (Bogenmaß)
float star_field(vec3 d, float px) {
	const float GRID = 180.0;
	vec3 c = floor(d * GRID);
	float h = hash13(c);
	if (h < 0.972) {
		return 0.0;
	}
	vec3 o = 0.25 + 0.5 * vec3(hash13(c + 1.7), hash13(c + 4.3), hash13(c + 9.1));
	vec3 sd = normalize((c + o) / GRID);
	float ang = length(d - sd);
	float big = pow(fract(h * 37.0), 4.0); // wenige große, helle
	float size = px * (0.8 + 1.6 * big);
	float b = smoothstep(size, size * 0.2, ang);
	float bright = 0.3 + 0.7 * max(big, pow(fract(h * 113.0), 3.0));
	float twinkle = 0.7 + 0.3 * sin(star_time * (1.5 + 3.0 * fract(h * 71.0)) + h * 60.0);
	return b * bright * twinkle;
}

void sky() {
	if (AT_CUBEMAP_PASS) {
		COLOR = to_linear(horizon_color);
	} else {
		vec3 d = normalize(EYEDIR);
		vec3 ddx = dFdx(d);
		vec3 ddy = dFdy(d);
		// Kappe: Strahl vom Auge auf die gesenkte Kugelkappe (für alle Richtungen gerechnet: stetige Ableitungen)
		float pc = cos(PITCH_RANGE);
		float ps = sin(PITCH_RANGE);
		float dy = max(d.y, -0.2);
		float t = -pc * dy + sqrt(pc * pc * dy * dy + ps * ps);
		vec2 cuv = (d.xz * t / ps + 1.0) * 0.5 * cap_tile + cap_uv;
		vec2 cgx = dFdx(cuv);
		vec2 cgy = dFdy(cuv);
		bool on_cap = d.y >= 0.0;
		// Rundum
		float hz = max(length(d.xz), 1e-5);
		float y = d.y / hz / SURROUND_H;
		bool back = d.z < 0.0;
		float sa = 0.0;
		vec2 suv = vec2(0.5);
		if (y <= 1.0 && y >= SURROUND_LOW) {
			sa = clamp((1.0 - y) * 2.0, 0.0, 1.0);
			vec2 p = back ? -d.xz : d.xz;
			float ang = atan(p.y, p.x);
			float yy = max(y, 0.0);
			if (ang >= PI * 0.5) {
				suv = vec2(1.0 - (ang - PI * 0.5) / (PI * 0.5), (1.0 - yy) * 0.45 + 0.05);
			} else {
				suv = vec2(1.0 - ang / (PI * 0.5), (0.5 + yy * 0.5) * 0.9 + 0.05);
			}
		}
		// Ableitungen ohne die Sprünge an den Vierteln (Mip-Stufe ohne Nähte)
		float hz2 = hz * hz;
		float dyy = 0.45 * step(0.0, y) / SURROUND_H;
		vec2 sgx = vec2((d.x * ddx.z - d.z * ddx.x) / hz2 / (PI * 0.5), dyy * (ddx.y * hz - d.y * dot(d.xz, ddx.xz) / hz) / hz2);
		vec2 sgy = vec2((d.x * ddy.z - d.z * ddy.x) / hz2 / (PI * 0.5), dyy * (ddy.y * hz - d.y * dot(d.xz, ddy.xz) / hz) / hz2);

		vec3 col = sky_set(cap_a, front_a, back_a, tint_a, horizon_color, on_cap, cuv, cgx, cgy, sa, suv, back, sgx, sgy);
		if (night_mix > 0.0) {
			vec3 n = sky_set(cap_b, front_b, back_b, tint_b, horizon_color, on_cap, cuv, cgx, cgy, sa, suv, back, sgx, sgy);
			col = mix(col, n, night_mix);
		}
		if (area_mix < 1.0) {
			vec3 prev = sky_set(cap_c, front_c, back_c, tint_c, horizon_color, on_cap, cuv, cgx, cgy, sa, suv, back, sgx, sgy);
			if (night_mix > 0.0) {
				vec3 pn = sky_set(cap_d, front_d, back_d, tint_d, horizon_color, on_cap, cuv, cgx, cgy, sa, suv, back, sgx, sgy);
				prev = mix(prev, pn, night_mix);
			}
			col = mix(prev, col, area_mix);
		}

		// Sterne, wo der Himmel dunkel ist, zum Horizont hin schwächer; erst nach dem Mond dazu, der sie ganz verdeckt
		vec3 star_col = vec3(0.0);
		if (stars > 0.0 && d.y > 0.0) {
			float lum = dot(col, vec3(0.299, 0.587, 0.114));
			float px = max(length(ddx), length(ddy));
			float s = star_field(d, px) * stars * (1.0 - smoothstep(0.1, 0.32, lum)) * smoothstep(0.0, 0.2, d.y);
			star_col = vec3(0.95, 0.97, 1.0) * s;
		}

		vec2 xy;
		// Abendglühen (120 x 40 um die Sonne) und Sonne (20 x 20 unter ihrer Richtung), beide mal sun_scale
		if ((shine_color.a > 0.0 || sun_color.a > 0.0) && sprite_xy(d, sun_dir, xy)) {
			xy /= sun_scale;
			if (shine_color.a > 0.0 && abs(xy.x) < 60.0 && xy.y < 10.0 && xy.y > -30.0) {
				vec2 uv = vec2((xy.x + 60.0) / 120.0, (10.0 - xy.y) / 40.0);
				col += textureLod(sprites, vec2(0.5 + uv.x * 0.25, 0.5 + uv.y * 0.25), 0.0).rgb * shine_color.rgb * shine_color.a;
			}
			if (sun_color.a > 0.0 && abs(xy.x) < 10.0 && xy.y < 0.0 && xy.y > -20.0) {
				vec2 uv = vec2((xy.x + 10.0) / 20.0, -xy.y / 20.0);
				col += textureLod(sprites, vec2(0.5 + uv.x * 0.25, uv.y * 0.5), 0.0).rgb * sun_color.rgb * sun_color.a;
			}
		}
		// Mond (40 x 40 unter seiner Richtung) mit Phase: Kugel, von der Sonne aus der Phase beleuchtet; zunehmend rechts hell
		if (moon_color.a > 0.0 && sprite_xy(d, moon_dir, xy)) {
			xy /= moon_scale;
			if (abs(xy.x) < 20.0 && xy.y < 0.0 && xy.y > -40.0) {
				vec2 uv = vec2((xy.x + 20.0) / 40.0, -xy.y / 40.0);
				vec4 m = textureLod(sprites, vec2(uv.x * 0.5, uv.y), 0.0);
				vec2 q = (uv - MOON_CENTER) / MOON_RADIUS;
				q.y = -q.y;
				float r2 = dot(q, q);
				// Winkel Sonne - Mond; zu den Vierteln hin etwas zur Sichel geschoben, damit der Halbmond keine gerade
				// Schnittkante hat (Neu- und Vollmond bleiben)
				float th = moon_phase * 2.0 * PI;
				th -= CRESCENT * sin(th);
				vec3 l = vec3(sin(th), 0.0, -cos(th));
				// auf der Scheibe die Kugel, daneben (Schein) der Rand in dieser Richtung - so leuchtet nur die helle Seite
				vec3 n = r2 < 1.0 ? vec3(q, sqrt(1.0 - r2)) : vec3(q / sqrt(r2), 0.0);
				float lit = smoothstep(-0.06, 0.12, dot(n, l));
				// die Scheibe verdeckt den Himmel dahinter, die dunkle Seite schimmert im Erdlicht
				float disc = (1.0 - smoothstep(0.92, 1.0, sqrt(r2))) * moon_color.a;
				col *= 1.0 - MOON_COVER * disc;
				star_col *= 1.0 - disc; // keine Sterne durch die Scheibe (auch nicht auf der dunklen Seite)
				col += m.rgb * m.a * moon_color.rgb * moon_color.a * mix(EARTHSHINE, vec3(1.0), lit);
			}
		}
		col += star_col;
		COLOR = to_linear(col);
	}
}
