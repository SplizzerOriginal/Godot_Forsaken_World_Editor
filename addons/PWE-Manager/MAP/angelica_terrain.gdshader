// ====================================================
// Terrain einer Angelica-Map (A3DTerrain2, angelica_terrain.gd), je Maskenbereich ein Material.
// Wie ps\t2_3layer_batch_14.txt: Ebene 0 voll, jede weitere mit ihrer Maske darübergeblendet
// (lrp), dann mal Lightmap x 2 (mul_x2). Gerechnet wie in D3D mit den gespeicherten (Gamma-)
// Werten, erst am Ende für Godot umgerechnet (angelica_output.gdshaderinc). Die Lightmap enthält das Licht: es kommt als EMISSION, Godots
// Licht nur für den Schatten der Sonne (Licht-Fahrplan L4): im Schatten höchstens so hell wie ein gebackener Schatten -
// der liegt in der Lightmap fast genau beim Umgebungslicht der Gegend (gemessen s9 0,45 / 0,43, s31 0,32 / 0,30, s1 0,44 /
// 0,47, auch nachts), also min(Lightmap, angelica_ambient). Gebackene und echte Gebäudeschatten (gleiche Richtung) werden
// so nicht doppelt dunkel; neu sind die Schatten der Figuren. Ohne Sonne bzw. ohne Schatten wie bisher.
// Tag / Nacht (Licht-Fahrplan L2): Lightmap .t2lm / .t2lm1 nach dem Tag-Nacht-Faktor angelica_light.x überblendet
// (A3DTerrain2::SetDNFactor), Helligkeit mal angelica_light.z (Mondlicht-Gebiete); ältere Importe nur Tag.
// Textur-Koordinaten je Ebene (A3DTerrain2Block::FillVertexBuffer, ApplyLayerTexture):
//   Achse 0: (z, y - Mindesthöhe)  1: (x, z)  2: (x, y - Mindesthöhe), mal UV-Skalierung
// Masken und Lightmap über die UVs des Maskenbereichs (0..1).
// ====================================================
shader_type spatial;
render_mode cull_back, ambient_light_disabled;

const int MAX_LAYERS = 16;

// Bodentexturen der Map, Ebene layer_index[i] im Array
uniform sampler2DArray layer_textures : filter_linear_mipmap_anisotropic, repeat_enable;
// Masken der Ebenen 1 .. layer_count - 1 dieses Bereichs
uniform sampler2DArray layer_masks : filter_linear_mipmap, repeat_disable;
uniform sampler2D lightmap : filter_linear_mipmap, repeat_disable, hint_default_white;
uniform sampler2D lightmap_night : filter_linear_mipmap, repeat_disable, hint_default_white;
uniform bool has_night = false;
global uniform vec4 angelica_light;
global uniform vec4 angelica_ambient;
uniform int layer_count = 1;
uniform int layer_index[MAX_LAYERS];
// x, y = UV-Skalierung, z = Projektionsachse
uniform vec4 layer_uv[MAX_LAYERS];
// Mindesthöhe der Teilkarte (TRN2FILESUBTRN::fMinHei)
uniform float min_height = 0.0;
uniform bool use_lightmap = true;
uniform float brightness = 1.0;

varying vec3 v_pos;
varying vec3 v_shadow_delta; // linear: Licht - Licht im Schatten
varying vec3 v_shadow_srgb; // dasselbe in sRGB-Werten (Compatibility mit Schatten, siehe light())

void vertex() {
	v_pos = VERTEX;
}

// Gamma-Werte (wie in D3D gerechnet) -> Ausgabe: Forward+ / Mobile erwarten linear,

#include "res://addons/PWE-Manager/ECM/angelica_output.gdshaderinc"

void fragment() {
	vec3 col = vec3(0.0);
	for (int i = 0; i < MAX_LAYERS; i++) {
		if (i >= layer_count) {
			break;
		}
		vec4 p = layer_uv[i];
		vec2 uv = p.z < 0.5 ? vec2(v_pos.z, v_pos.y - min_height) : (p.z < 1.5 ? v_pos.xz : vec2(v_pos.x, v_pos.y - min_height));
		vec3 c = texture(layer_textures, vec3(uv * p.xy, float(layer_index[i]))).rgb;
		float m = i == 0 ? 1.0 : texture(layer_masks, vec3(UV, float(i - 1))).r;
		col = mix(col, c, m);
	}
	vec3 lit = col;
	vec3 shade = col;
	if (use_lightmap) {
		vec3 lm = texture(lightmap, UV).rgb;
		if (has_night) {
			lm = mix(lm, texture(lightmap_night, UV).rgb, angelica_light.x);
		}
		lit = col * lm * 2.0;
		shade = col * min(lm, angelica_ambient.rgb) * 2.0;
	}
	float b = brightness * angelica_light.z;
	lit = clamp(lit * b, 0.0, 1.0);
	shade = clamp(shade * b, 0.0, 1.0);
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
