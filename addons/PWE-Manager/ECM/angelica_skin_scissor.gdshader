// Skin einer Figur, Alpha-Test, einseitig (siehe angelica_skin.gdshaderinc)
shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#define SKIN_SCISSOR
#include "res://addons/PWE-Manager/ECM/angelica_skin.gdshaderinc"
