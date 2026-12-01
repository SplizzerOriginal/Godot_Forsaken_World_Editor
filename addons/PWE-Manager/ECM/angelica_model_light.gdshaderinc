// ====================================================
// Licht der Figuren (Licht-Fahrplan L1): Spieler, NPCs, Monster, Map-Modelle, Ausrüstung. Wie Fixed Function in D3D, mit
// dem das Original seine Modelle zeichnet - in Gamma-Werten:
//   Farbe = Textur * min(1, Leuchten + Material * (Umgebung + Sonne * N·L))
// Godot rechnet das Licht linear und addiert Umgebung und Sonne in linearen Werten: die Lichtseite war dunkler als im
// Original und kippte kurz vor der Schattenseite. Hier rechnet der Shader genau wie D3D in Gamma-Werten (Textur * Licht) und
// gibt das Ergebnis passend für den Renderer aus (angelica_output.gdshaderinc): EMISSION trägt den Anteil ohne Sonne,
// DIFFUSE_LIGHT den Zuwachs durch die Sonne, geteilt durch die lineare Albedo, mit der die Engine ihn multipliziert.
// Sonne weich ("Wrap", Wunsch des Spielers: breite Ausleuchtung statt scharfer Kante): N·L reicht über 90° hinaus bis zur
// Schattenseite, Stärke angelica_light.y (0 = wie das Original). Der Schatten der Sonne (ATTENUATION) nimmt nur ihren Anteil.
// Umgebungslicht aus dem globalen Wert angelica_ambient (Gamma, setzt der Client mit dem Licht der Gegend, Tag / Nacht);
// Godots eigenes Umgebungslicht ist aus (ambient_light_disabled). Weitere Lichter (Effekte) addieren linear wie bisher.
// Einbinden nach den Uniforms; render_mode braucht ambient_light_disabled. In fragment() (Varyings nur dort setzbar), mit
// der Texturfarbe ts als sRGB (out_tex_srgb des Samplers), Materialfarbe und Leuchten als Gamma-Werte:
//   ALBEDO = out_albedo(ts); v_ff_tex = ts; v_ff_lin = out_albedo_linear(ts); v_ff_diffuse = <Materialfarbe>;
//   v_ff_base = ff_base(<Materialfarbe>, <Leuchten>); EMISSION = ff_emission(ts, v_ff_base);
// ====================================================

#include "res://addons/PWE-Manager/ECM/angelica_output.gdshaderinc"

global uniform vec4 angelica_ambient;
global uniform vec4 angelica_light;

varying vec3 v_ff_base; // Leuchten + Material * Umgebung (Gamma)
varying vec3 v_ff_diffuse; // Materialfarbe (Gamma)
varying vec3 v_ff_tex; // Texturfarbe (sRGB)
varying vec3 v_ff_lin; // lineare Albedo, mit der die Engine DIFFUSE_LIGHT multipliziert

vec3 ff_to_linear(vec3 c) {
	return out_to_linear(c);
}

vec3 ff_to_srgb(vec3 c) {
	return out_to_srgb(c);
}

// Licht ohne Sonne (Gamma): Leuchten + Material * Umgebung
vec3 ff_base(vec3 diffuse, vec3 emissive) {
	return emissive + diffuse * angelica_ambient.rgb;
}

// Anteil ohne Sonne als EMISSION: Textur * Licht in Gamma-Werten, für den Renderer ausgegeben
vec3 ff_emission(vec3 ts, vec3 base) {
	return out_emission(out_to_linear(ts * clamp(base, 0.0, 1.0)));
}

void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		float w = max(angelica_light.y, 0.0);
		float f = clamp((dot(NORMAL, LIGHT) + w) / (1.0 + w), 0.0, 1.0) * ATTENUATION;
		vec3 sun = ff_to_srgb(LIGHT_COLOR / PI);
		vec3 with_sun = v_ff_tex * clamp(v_ff_base + v_ff_diffuse * sun * f, 0.0, 1.0);
		vec3 without = v_ff_tex * clamp(v_ff_base, 0.0, 1.0);
		vec3 add = out_to_linear(with_sun) - out_to_linear(without);
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		// Sonne mit Schatten: Compatibility zeichnet sie in einem eigenen Durchgang und addiert ihn in sRGB-Werten
		// (angelica_light.w = 1, setzt der Client mit den Schatten)
		if (angelica_light.w > 0.5) {
			add = out_to_linear(with_sun - without);
		}
#endif
		DIFFUSE_LIGHT += add / max(v_ff_lin, vec3(0.0001));
	} else {
		DIFFUSE_LIGHT += ff_to_linear(v_ff_diffuse) * LIGHT_COLOR / PI * max(dot(NORMAL, LIGHT), 0.0) * ATTENUATION;
	}
}
