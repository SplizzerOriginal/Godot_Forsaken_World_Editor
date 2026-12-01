// Skin einer Figur, durchsichtig, zweiseitig (siehe angelica_skin.gdshaderinc)
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled;

#define SKIN_ALPHA
#include "res://addons/PWE-Manager/ECM/angelica_skin.gdshaderinc"
