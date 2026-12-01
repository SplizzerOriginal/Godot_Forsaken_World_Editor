// Reflexion (armor.sdr), durchsichtig, einseitig (siehe angelica_reflect.gdshaderinc)
shader_type spatial;
render_mode cull_back, ambient_light_disabled;

#define REFLECT_ALPHA
#include "res://addons/PWE-Manager/ECM/angelica_reflect.gdshaderinc"
