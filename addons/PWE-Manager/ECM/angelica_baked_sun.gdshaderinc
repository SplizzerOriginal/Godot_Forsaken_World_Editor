// ====================================================
// Gebackenes Licht mit wandernder Sonne (Licht-Fahrplan L5), gemeinsamer Teil von Gelände (angelica_terrain.gdshader) und
// Gebäuden (angelica_litmodel.gdshaderinc). Lightmap bzw. Vertexfarben enthalten Umgebungslicht, Lampen und die Sonne aus der
// festen Richtung der Map samt ihren gebackenen Schatten. Die Sonne wandert jetzt (day_night.gd sun_direction), ihre
// Schatten kommen in Echtzeit - also wird der gebackene Sonnenanteil herausgerechnet und die echte Sonne neu dazugezählt:
//   gebackene Sonne = min(max(Licht - Umgebung, 0), S * max(N · -Richtung0, 0))     S = Sonnenfarbe * angelica_sun0.w
//   ohne Sonne      = Licht - gebackene Sonne       (Umgebung + Lampen bleiben, gebackene Schatten verschwinden)
//   neu             = ohne Sonne + S_jetzt * N · L * Schatten
// angelica_sun0.xyz = gebackene Lichtrichtung (Laufrichtung, Welt), .w = Anteil der Sonne im gespeicherten Licht je N·L
// (gemessen: Lightmap im Licht ~ Umgebung + 0,55 * Sonne * N·L, s9 / s31); angelica_sun.rgb = Sonnenfarbe der Gegend (Gamma,
// ohne Mondlicht-Aufhellung, wie gebacken). Umgebung = angelica_ambient (gemessen gleich dem gebackenen Schatten).
// Ausgabe wie die Figuren (angelica_output.gdshaderinc): EMISSION = ohne Sonne, light() zählt die Sonne dazu (Forward+
// linear, Compatibility mit Schatten in sRGB-Werten, angelica_light.w).
// Vor dem Einbinden: #define BS_WRAP 0.0 (Gelände) bzw. angelica_light.y (Gebäude: weich wie die Figuren).
// In fragment() (Varyings nur dort setzbar), mit Texturfarbe col (Gamma), gespeichertem Licht lm, Welt-Normale nw, Faktor b:
//   v_bs_nonsun = clamp(col * bs_nonsun(lm, nw) * b, 0.0, 1.0); v_bs_col = col * b;
//   v_bs_nv = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz); ALBEDO = vec3(1.0); EMISSION = out_emission(out_to_linear(v_bs_nonsun));
// ====================================================

#include "res://addons/PWE-Manager/ECM/angelica_output.gdshaderinc"

global uniform vec4 angelica_light;
global uniform vec4 angelica_ambient;
global uniform vec4 angelica_sun0;
global uniform vec4 angelica_sun;

varying vec3 v_bs_nonsun; // Farbe ohne Sonne (sRGB)
varying vec3 v_bs_col; // Texturfarbe * Faktor (Gamma), für den Anteil der echten Sonne
varying vec3 v_bs_nv; // Normale im Kamera-Raum

// gespeichertes Licht ohne die gebackene Sonne
vec3 bs_nonsun(vec3 lm, vec3 nw) {
	float n0 = max(dot(nw, -angelica_sun0.xyz), 0.0);
	vec3 baked_sun = min(max(lm - angelica_ambient.rgb, vec3(0.0)), angelica_sun.rgb * angelica_sun0.w * n0);
	return lm - baked_sun;
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		float w = max(BS_WRAP, 0.0);
		float f = clamp((dot(v_bs_nv, LIGHT) + w) / (1.0 + w), 0.0, 1.0) * ATTENUATION;
		vec3 sun = out_to_srgb(LIGHT_COLOR / PI) * angelica_sun0.w;
		vec3 with_sun = clamp(v_bs_nonsun + v_bs_col * sun * f, 0.0, 1.0);
		vec3 add = out_to_linear(with_sun) - out_to_linear(v_bs_nonsun);
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		// Sonne mit Schatten: eigener Durchgang, den Godot in sRGB-Werten addiert (angelica_light.w = 1)
		if (angelica_light.w > 0.5) {
			add = out_to_linear(with_sun - v_bs_nonsun);
		}
#endif
		DIFFUSE_LIGHT += add;
	}
}
