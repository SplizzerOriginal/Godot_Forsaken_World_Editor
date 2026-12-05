// ====================================================
// Spieler-Skins (angelica_player.gd), gemeinsamer Teil von angelica_body.gdshader (einseitig) und
// angelica_body_2s.gdshader (2Sided). Wie shaders\body.sdr mit ps\bodyrender.txt, das das Original allen Skins einer
// Spielerfigur außer den Haaren für die erste Textur gibt (glb_ReplaceShaderBody):
//   Farbe = lerp(Textur, Textur * Hautfarbe, Textur.a) * Licht, Alpha = Material (deckend)
// Das Alpha der Textur ist also die Maske der Hautfarbe, keine Durchsichtigkeit: die Köpfe haben ihre Augäpfel in einem
// Feld mit Alpha 0 (bleiben ungefärbt; als Alpha-Test waren sie weg und die Augenhöhlen leer, Bug-Liste B9).
// Licht wie Fixed Function (angelica_model_light.gdshaderinc, Licht-Fahrplan L1): Leuchten (Material + Zusatz 0,22 der
// Spielerfigur, setzt angelica_model_builder.gd extra_emissive) + Material * (Umgebung + Sonne), mal Farbe. Material-Farbe
// und Leuchten als Gamma-Werte (ohne source_color).
// ====================================================

uniform vec4 albedo = vec4(1.0);
uniform vec4 skin_color = vec4(1.0); // Gamma-Wert wie der TFactor des Originals
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 emission = vec3(0.0);

#include "res://addons/PWE-Manager/ECM/angelica_model_light.gdshaderinc"

void fragment() {
	vec4 t = texture(texture_albedo, UV);
	vec3 t0 = out_tex_srgb(t.rgb);
	vec3 ts = mix(t0, t0 * skin_color.rgb, t.a); // lerp(t0, t0 * Hautfarbe, t0.a) in Gamma-Werten wie bodyrender.txt
	ALBEDO = out_albedo(ts);
	v_ff_tex = ts;
	v_ff_lin = out_albedo_linear(ts);
	v_ff_diffuse = albedo.rgb;
	v_ff_base = ff_base(albedo.rgb, emission);
	EMISSION = ff_emission(ts, v_ff_base);
#if defined(SNEAK_ALPHA)
	ALPHA = sneak_alpha; // getarnt (game/client/sneak_fade.gd)
#endif
#if defined(SNEAK_DEPTH)
	ALPHA = 0.0; // Tiefen-Durchgang der Tarnung: nur Tiefe, keine Farbe (sneak_fade.gd)
#endif
}
