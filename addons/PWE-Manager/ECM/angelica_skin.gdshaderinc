// ====================================================
// Skins der Figuren (angelica_model_builder.gd, Licht-Fahrplan L1), gemeinsamer Teil der Varianten angelica_skin*.gdshader:
// einseitig / zweiseitig (2Sided), deckend / Alpha-Test (Textur mit Alpha, 84 / 255) / durchsichtig (Material-Alpha < 1).
// Farbe = Textur * Licht wie Fixed Function (angelica_model_light.gdshaderinc). Material-Farbe und Leuchten sind Gamma-Werte
// wie in der .ski (ohne source_color); Leuchten samt Zusatz der Spieler und NPCs (0,22, SetExtraEmissive).
// Vor dem Einbinden: #define SKIN_SCISSOR oder SKIN_ALPHA (sonst deckend).
// ====================================================

uniform vec4 albedo = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap, repeat_enable, hint_default_white;
uniform vec3 emission = vec3(0.0);
uniform float alpha_ref = 0.3294;

#include "res://addons/PWE-Manager/ECM/angelica_model_light.gdshaderinc"

void fragment() {
	vec4 t = texture(texture_albedo, UV);
	vec3 ts = out_tex_srgb(t.rgb);
	ALBEDO = out_albedo(ts);
	v_ff_tex = ts;
	v_ff_lin = out_albedo_linear(ts);
	v_ff_diffuse = albedo.rgb;
	v_ff_base = ff_base(albedo.rgb, emission);
	EMISSION = ff_emission(ts, v_ff_base);
#if defined(SNEAK_ALPHA)
	// getarnt (game/client/sneak_fade.gd): durchsichtig nach einem eigenen Tiefen-Durchgang (SNEAK_DEPTH); die Schere wird zum discard
#if defined(SKIN_SCISSOR)
	if (t.a < alpha_ref) {
		discard;
	}
	ALPHA = sneak_alpha;
#elif defined(SKIN_ALPHA)
	ALPHA = albedo.a * t.a * sneak_alpha;
#else
	ALPHA = sneak_alpha;
#endif
#elif defined(SKIN_SCISSOR)
	ALPHA = t.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_ref;
#elif defined(SKIN_ALPHA)
	ALPHA = albedo.a * t.a;
#endif
#if defined(SNEAK_DEPTH)
	ALPHA = 0.0; // Tiefen-Durchgang der Tarnung: nur Tiefe, keine Farbe (sneak_fade.gd)
#endif
}
