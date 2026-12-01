// ====================================================
// Gebäude einer Map (A3DLitModel, angelica_buildings.gd), gemeinsamer Teil von
// angelica_litmodel.gdshader (einseitig) und angelica_litmodel_2s.gdshader (2Sided).
// Wie ps\litmodelrender.txt: Farbe = Vertexfarbe (Tag, vorberechnetes Licht) x Textur x 2,
// Alpha = Textur-Alpha; Texturen mit Alpha mit Alpha-Test (84 / 255). Gerechnet mit den
// gespeicherten (Gamma-)Werten wie in D3D, erst am Ende für Godot umgerechnet (angelica_output.gdshaderinc).
// Tag / Nacht (Licht-Fahrplan L2): Nachtfarben in CUSTOM0 (has_night), nach dem Tag-Nacht-Faktor angelica_light.x
// überblendet (A3DLitModelRender::SetDNFactor); Helligkeit mal angelica_light.z (Mondlicht-Gebiete). Ältere Importe: Tag.
// Schatten der Sonne (Licht-Fahrplan L4) wie beim Gelände (angelica_terrain.gdshader): das vorberechnete Licht kommt als
// EMISSION, im Schatten höchstens min(Vertexfarbe, angelica_ambient) - render_mode braucht ambient_light_disabled.
// ====================================================

uniform sampler2D texture_albedo : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform float alpha_ref = 0.3294;
uniform float brightness = 1.0;
uniform bool has_night = false;
global uniform vec4 angelica_light;
global uniform vec4 angelica_ambient;

varying vec3 v_light;
varying vec3 v_shadow_delta; // linear: Licht - Licht im Schatten
varying vec3 v_shadow_srgb; // dasselbe in sRGB-Werten (Compatibility mit Schatten, siehe light())


#include "res://addons/PWE-Manager/ECM/angelica_output.gdshaderinc"

void vertex() {
	v_light = has_night ? mix(COLOR.rgb, CUSTOM0.rgb, angelica_light.x) : COLOR.rgb;
}

void fragment() {
	vec4 t = texture(texture_albedo, UV);
	float b = 2.0 * brightness * angelica_light.z;
	vec3 lit = clamp(t.rgb * v_light * b, 0.0, 1.0);
	vec3 shade = clamp(t.rgb * min(v_light, angelica_ambient.rgb) * b, 0.0, 1.0);
	ALBEDO = vec3(1.0);
	vec3 lit_lin = out_to_linear(lit);
	EMISSION = out_emission(lit_lin); // Compatibility nimmt EMISSION als sRGB-Wert (angelica_output.gdshaderinc)
	v_shadow_delta = lit_lin - out_to_linear(shade);
	v_shadow_srgb = lit - shade;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	if (angelica_light.w > 0.5) {
		EMISSION = out_emission(out_to_linear(shade)); // Sonne mit Schatten: ihr Durchgang addiert das Licht (light())
	}
#endif
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_ref;
}

// Forward+: alles in einem Durchgang, im Schatten abziehen. Compatibility mit Schatten (angelica_light.w = 1): die Sonne hat
// einen eigenen Durchgang, den Godot in sRGB-Werten addiert (Abziehen ginge dort verloren) - EMISSION ist dann der
// Schatten, hier kommt das Licht dazu
void light() {
	if (LIGHT_IS_DIRECTIONAL) {
		vec3 d = -v_shadow_delta * (1.0 - ATTENUATION);
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
		if (angelica_light.w > 0.5) {
			d = out_to_linear(v_shadow_srgb * ATTENUATION);
		}
#endif
		DIFFUSE_LIGHT += d;
	}
}
