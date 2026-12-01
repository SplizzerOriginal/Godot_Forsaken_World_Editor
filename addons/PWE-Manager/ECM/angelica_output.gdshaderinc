// ====================================================
// Farbräume für beleuchtete Angelica-Shader (Figuren, Gelände, Gebäude; Licht-Fahrplan L1 / L4):
//   out_to_linear / out_to_srgb   genaue sRGB-Umrechnung
//   out_emission(lin)             EMISSION für einen linearen Wert. Forward+ / Mobile nehmen EMISSION linear. Compatibility
//                                 rechnet EMISSION als sRGB-Wert mit der Näherung e * (e * (e * 0.3053 + 0.6822) + 0.0125)
//                                 nach linear (gemessen: 0,05 -> 8 statt 13, 0,3 -> 77, 0,9 -> 229 - alles genau diese
//                                 Kurve) - hier umgekehrt (Newton), damit auch dunkle Töne stimmen. DIFFUSE_LIGHT * ALBEDO
//                                 ist in beiden linear.
//   out_tex_srgb(t)               Wert eines source_color-Samplers als sRGB: Forward+ liefert ihn linear, Compatibility roh
//                                 (gemessen: EMISSION = Textur 0,5 zeigt in beiden 127, ALBEDO wird dort erst nach dem
//                                 Shader-Code umgerechnet)
//   out_albedo(srgb)              Wert für ALBEDO zu einer sRGB-Farbe; out_albedo_linear: die lineare Albedo, mit der die
//                                 Engine DIFFUSE_LIGHT multipliziert (Compatibility: dieselbe Näherung wie bei EMISSION)
// ====================================================
#ifndef ANGELICA_OUTPUT
#define ANGELICA_OUTPUT

vec3 out_to_linear(vec3 c) {
	c = clamp(c, 0.0, 1.0);
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThan(c, vec3(0.04045)));
}

vec3 out_to_srgb(vec3 c) {
	c = max(c, vec3(0.0));
	return mix(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, lessThan(c, vec3(0.0031308)));
}

vec3 out_poly(vec3 e) {
	return e * (e * (e * 0.305306011 + 0.682171111) + 0.012522878);
}

vec3 out_tex_srgb(vec3 t) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	return t;
#else
	return out_to_srgb(t);
#endif
}

vec3 out_albedo(vec3 srgb) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	return srgb;
#else
	return out_to_linear(srgb);
#endif
}

vec3 out_albedo_linear(vec3 srgb) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	return out_poly(clamp(srgb, 0.0, 1.0));
#else
	return out_to_linear(srgb);
#endif
}

vec3 out_emission(vec3 lin) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 e = clamp(out_to_srgb(lin), 0.0, 1.0);
	for (int i = 0; i < 3; i++) {
		vec3 p = out_poly(e);
		vec3 d = e * (e * 0.915918033 + 1.364342222) + 0.012522878;
		e = clamp(e - (p - lin) / d, 0.0, 1.0);
	}
	return e;
#else
	return lin;
#endif
}

#endif
