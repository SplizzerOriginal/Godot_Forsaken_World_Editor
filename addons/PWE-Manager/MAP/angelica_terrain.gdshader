// ====================================================
// Terrain einer Angelica-Map (A3DTerrain2, angelica_terrain.gd), je Maskenbereich ein Material.
// Wie ps\t2_3layer_batch_14.txt: Ebene 0 voll, jede weitere mit ihrer Maske darübergeblendet
// (lrp), dann mal Lightmap x 2 (mul_x2). Gerechnet wie in D3D mit den gespeicherten (Gamma-) Werten, erst am Ende für Godot
// umgerechnet (angelica_output.gdshaderinc). Die Sonne wandert (Licht-Fahrplan L5, angelica_baked_sun.gdshaderinc): die
// gebackene Sonne samt ihren Schatten wird aus der Lightmap herausgerechnet, die echte Sonne mit Echtzeit-Schatten dazugezählt.
// Normalen aus dem Netz (has_normals), bei älteren Importen aus den Bildschirm-Ableitungen.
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
uniform bool has_normals = false;
uniform int layer_count = 1;
uniform int layer_index[MAX_LAYERS];
// x, y = UV-Skalierung, z = Projektionsachse
uniform vec4 layer_uv[MAX_LAYERS];
// Mindesthöhe der Teilkarte (TRN2FILESUBTRN::fMinHei)
uniform float min_height = 0.0;
uniform bool use_lightmap = true;
uniform float brightness = 1.0;

varying vec3 v_pos;
varying vec3 v_world;

#define BS_WRAP 0.0
#include "res://addons/PWE-Manager/ECM/angelica_baked_sun.gdshaderinc"

void vertex() {
	v_pos = VERTEX;
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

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
	vec3 lm = vec3(0.5); // ohne Lightmap: Licht 1 (x 2)
	if (use_lightmap) {
		lm = texture(lightmap, UV).rgb;
		if (has_night) {
			lm = mix(lm, texture(lightmap_night, UV).rgb, angelica_light.x);
		}
	}
	vec3 nw = has_normals ? normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz) : normalize(cross(dFdy(v_world), dFdx(v_world)));
	if (nw.y < 0.0) {
		nw = -nw;
	}
	float b = 2.0 * brightness * angelica_light.z;
	v_bs_nonsun = clamp(col * bs_nonsun(lm, nw) * b, 0.0, 1.0);
	v_bs_col = col * b;
	v_bs_nv = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	ALBEDO = vec3(1.0);
	EMISSION = out_emission(out_to_linear(v_bs_nonsun)); // Compatibility nimmt EMISSION als sRGB-Wert (angelica_output.gdshaderinc)
}
