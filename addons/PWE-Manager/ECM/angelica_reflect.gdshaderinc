// ====================================================
// Waffen-Texturen "r_..." (angelica_model_builder.gd REFLECT_PREFIX), gemeinsamer Teil von angelica_reflect*.gdshader:
// Shaders\armor.sdr mit ps\armorrender.txt:
//   Farbe = Textur * Licht + Glanz * Textur.a + Kugel-Map * Textur.a * Licht, Alpha = Material
// Das Alpha der Textur ist Maske für Glanz und Reflexion, keine Transparenz. Die Kugel-Map wird über die Normale im
// Kamera-Raum gelesen (TCI_CAMERASPACENORMAL, textrans 0.5 / -0.5 + 0.5). Licht wie Fixed Function
// (angelica_model_light.gdshaderinc, Licht-Fahrplan L1); der Glanz fehlt noch (Material-Glanzstärke wird nicht umgewandelt).
// Vor dem Einbinden: #define REFLECT_ALPHA für Material-Alpha < 1.
// ====================================================

uniform vec4 albedo = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D texture_reflect : source_color, filter_linear, repeat_disable;
uniform vec3 emission = vec3(0.0);

#include "res://addons/PWE-Manager/ECM/angelica_model_light.gdshaderinc"

void fragment() {
	vec4 base = texture(texture_albedo, UV);
	vec3 reflection = texture(texture_reflect, normalize(NORMAL).xy * vec2(0.5, -0.5) + 0.5).rgb;
	vec3 ts = clamp(out_tex_srgb(base.rgb) + out_tex_srgb(reflection) * base.a, 0.0, 1.0); // wie armorrender.txt in Gamma-Werten
	ALBEDO = out_albedo(ts);
	v_ff_tex = ts;
	v_ff_lin = out_albedo_linear(ts);
	v_ff_diffuse = albedo.rgb;
	v_ff_base = ff_base(albedo.rgb, emission);
	EMISSION = ff_emission(ts, v_ff_base);
#if defined(SNEAK_ALPHA)
	ALPHA = sneak_alpha; // getarnt (game/client/sneak_fade.gd)
#if defined(REFLECT_ALPHA)
	ALPHA *= albedo.a;
#endif
#elif defined(REFLECT_ALPHA)
	ALPHA = albedo.a;
#endif
#if defined(SNEAK_DEPTH)
	ALPHA = 0.0; // Tiefen-Durchgang der Tarnung: nur Tiefe, keine Farbe (sneak_fade.gd)
#endif
}
