// ====================================================
// Figuren-Animation auf der GPU (Performance-Fahrplan 4, W5; angelica_gpu_anim.gd): der Vertex-Shader häutet selbst.
// fig_bones: je Bild eine Zeile, je Bind eines Netzes 3 Texel = die Zeilen der Matrix Knochen-Lage * Bind-Pose (wie
// Godots Skinning), vorab aus den Aktionen gebacken. fig_base: erste Bind-Spalte dieses Netzes.
// Je Figur (Instanz-Uniforms, ändern sich nur beim Wechsel der Aktion):
//   fig_a  laufende Aktion  (erste Zeile, Bilder K, Länge s, Start s)    Zeilen erste .. erste + K = Zeit 0 .. Länge
//   fig_b  vorige Aktion     (ebenso, zum Überblenden)
//   fig_c  (Durchläufe a, Durchläufe b, Start der Blende s, Dauer der Blende s); Durchläufe <= 0: endlos, sonst danach
//          das letzte Bild halten
// fig_zeit: gemeinsame Uhr aller Figuren (angelica_gpu_anim.gd tick), dieselbe Zeitbasis wie die Starts.
// Zwischen zwei gebackenen Bildern linear, beim Überblenden die Matrizen beider Aktionen gemischt.
// Nur in Shadern ohne eigenes vertex() (Skins, Reflexion, Körper der Figuren).
// ====================================================

uniform highp sampler2D fig_bones : filter_nearest, repeat_disable;
uniform int fig_base = 0;
instance uniform vec4 fig_a = vec4(0.0, 0.0, 1.0, 0.0);
instance uniform vec4 fig_b = vec4(0.0, 0.0, 1.0, 0.0);
instance uniform vec4 fig_c = vec4(0.0, 0.0, 0.0, 0.0);
global uniform float fig_zeit;

// Zeile (mit Bruchteil) der Aktion a zur Zeit fig_zeit
float fig_row(vec4 a, float loops) {
	float u = max(fig_zeit - a.w, 0.0) / max(a.z, 0.0001);
	u = (loops > 0.0 && u >= loops) ? 1.0 : fract(u);
	return a.x + u * a.y;
}

// Matrix-Zeilen eines Binds in Zeile p (zwischen den Bildern linear), gewichtet aufaddiert
void fig_add(int col, float p, float last, float w, inout vec4 m0, inout vec4 m1, inout vec4 m2) {
	float y0 = floor(p);
	float k = p - y0;
	ivec2 a = ivec2(col * 3, int(y0));
	ivec2 b = ivec2(col * 3, int(min(y0 + 1.0, last)));
	float w0 = w * (1.0 - k);
	float w1 = w * k;
	m0 += texelFetch(fig_bones, a, 0) * w0 + texelFetch(fig_bones, b, 0) * w1;
	m1 += texelFetch(fig_bones, a + ivec2(1, 0), 0) * w0 + texelFetch(fig_bones, b + ivec2(1, 0), 0) * w1;
	m2 += texelFetch(fig_bones, a + ivec2(2, 0), 0) * w0 + texelFetch(fig_bones, b + ivec2(2, 0), 0) * w1;
}

void fig_skin(float p, float last, float s, uvec4 bi, vec4 bw, inout vec4 m0, inout vec4 m1, inout vec4 m2) {
	if (bw.x > 0.0) { fig_add(fig_base + int(bi.x), p, last, bw.x * s, m0, m1, m2); }
	if (bw.y > 0.0) { fig_add(fig_base + int(bi.y), p, last, bw.y * s, m0, m1, m2); }
	if (bw.z > 0.0) { fig_add(fig_base + int(bi.z), p, last, bw.z * s, m0, m1, m2); }
	if (bw.w > 0.0) { fig_add(fig_base + int(bi.w), p, last, bw.w * s, m0, m1, m2); }
}

void vertex() {
	vec4 m0 = vec4(0.0);
	vec4 m1 = vec4(0.0);
	vec4 m2 = vec4(0.0);
	float s = 1.0;
	if (fig_c.w > 0.0 && fig_zeit < fig_c.z + fig_c.w) {
		s = clamp((fig_zeit - fig_c.z) / fig_c.w, 0.0, 1.0);
		fig_skin(fig_row(fig_b, fig_c.y), fig_b.x + fig_b.y, 1.0 - s, BONE_INDICES, BONE_WEIGHTS, m0, m1, m2);
	}
	fig_skin(fig_row(fig_a, fig_c.x), fig_a.x + fig_a.y, s, BONE_INDICES, BONE_WEIGHTS, m0, m1, m2);
	vec4 v = vec4(VERTEX, 1.0);
	VERTEX = vec3(dot(m0, v), dot(m1, v), dot(m2, v));
	NORMAL = normalize(vec3(dot(m0.xyz, NORMAL), dot(m1.xyz, NORMAL), dot(m2.xyz, NORMAL)));
}
