// ====================================================
// Gebäude einer Map (A3DLitModel, angelica_buildings.gd), gemeinsamer Teil von
// angelica_litmodel.gdshader (einseitig) und angelica_litmodel_2s.gdshader (2Sided).
// Wie ps\litmodelrender.txt: Farbe = Vertexfarbe (Tag, vorberechnetes Licht) x Textur x 2,
// Alpha = Textur-Alpha; Texturen mit Alpha mit Alpha-Test (84 / 255). Gerechnet mit den
// gespeicherten (Gamma-)Werten wie in D3D, erst am Ende für Godot umgerechnet (angelica_output.gdshaderinc).
// Tag / Nacht (Licht-Fahrplan L2): Nachtfarben in CUSTOM0 (has_night), nach dem Tag-Nacht-Faktor angelica_light.x
// überblendet (A3DLitModelRender::SetDNFactor); Helligkeit mal angelica_light.z (Mondlicht-Gebiete). Ältere Importe: Tag.
// Seit dem Himmel-Fahrplan (night_packed) als Bitmuster eines Floats (angelica_buildings.gd NIGHT_FORMAT: GL las RGBA8 nur rot).
// Die Sonne wandert (Licht-Fahrplan L5, angelica_baked_sun.gdshaderinc): gebackene Sonne samt Schatten aus den Vertexfarben
// herausgerechnet, echte Sonne mit Echtzeit-Schatten dazu, weich wie die Figuren (Wrap); render_mode ambient_light_disabled.
// ====================================================

uniform sampler2D texture_albedo : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform float alpha_ref = 0.3294;
uniform float brightness = 1.0;
uniform bool has_night = false;
uniform bool night_packed = false; // CUSTOM0.x = Bytes R, G, B als Float-Bitmuster (sonst RGBA8 wie bis 02.12.)

varying vec3 v_light;

#define BS_WRAP angelica_light.y
#include "res://addons/PWE-Manager/ECM/angelica_baked_sun.gdshaderinc"

vec3 night_color(vec4 c0) {
	if (night_packed) {
		uint u = floatBitsToUint(c0.x);
		return vec3(float(u & 255u), float((u >> 8u) & 255u), float((u >> 16u) & 255u)) / 255.0;
	}
	return c0.rgb;
}

void vertex() {
	v_light = has_night ? mix(COLOR.rgb, night_color(CUSTOM0), angelica_light.x) : COLOR.rgb;
}

void fragment() {
	vec4 t = texture(texture_albedo, UV);
	float b = 2.0 * brightness * angelica_light.z;
	vec3 nw = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_bs_nonsun = clamp(t.rgb * bs_nonsun(v_light, nw) * b, 0.0, 1.0);
	v_bs_col = t.rgb * b;
	v_bs_nv = normalize(NORMAL);
	ALBEDO = vec3(1.0);
	EMISSION = out_emission(out_to_linear(v_bs_nonsun)); // Compatibility nimmt EMISSION als sRGB-Wert (angelica_output.gdshaderinc)
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_ref;
}
