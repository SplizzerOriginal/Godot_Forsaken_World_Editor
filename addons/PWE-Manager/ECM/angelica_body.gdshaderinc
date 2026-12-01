// ====================================================
// Spieler-Skins (angelica_player.gd), gemeinsamer Teil von angelica_body.gdshader (einseitig) und
// angelica_body_2s.gdshader (2Sided). Wie shaders\body.sdr mit ps\bodyrender.txt, das das Original allen Skins einer
// Spielerfigur außer den Haaren für die erste Textur gibt (glb_ReplaceShaderBody):
//   Farbe = lerp(Textur, Textur * Hautfarbe, Textur.a) * Licht, Alpha = Material (deckend)
// Das Alpha der Textur ist also die Maske der Hautfarbe, keine Durchsichtigkeit: die Köpfe haben ihre Augäpfel in einem
// Feld mit Alpha 0 (bleiben ungefärbt; als Alpha-Test waren sie weg und die Augenhöhlen leer, Bug-Liste B9).
// Licht wie Fixed Function (Licht = Leuchten + Umgebung + Lampen, mal Farbe): das Leuchten (Material + Zusatz 0,22 der
// Spielerfigur, setzt angelica_model_builder.gd player_figure) wirkt über die (gefärbte) Textur.
// ====================================================

uniform vec4 albedo : source_color = vec4(1.0);
uniform vec4 skin_color : source_color = vec4(1.0);
uniform sampler2D texture_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform float specular : hint_range(0.0, 1.0) = 0.0;
uniform vec3 emission : source_color = vec3(0.0);

void fragment() {
	vec4 t = texture(texture_albedo, UV);
	vec3 c = mix(t.rgb, t.rgb * skin_color.rgb, t.a);
	ALBEDO = albedo.rgb * c;
	ROUGHNESS = 1.0;
	SPECULAR = specular;
	EMISSION = emission * c;
}
