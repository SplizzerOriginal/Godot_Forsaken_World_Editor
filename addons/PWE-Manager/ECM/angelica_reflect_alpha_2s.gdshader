// Reflexion (armor.sdr), durchsichtig, zweiseitig (siehe angelica_reflect.gdshaderinc)
shader_type spatial;
render_mode cull_disabled, ambient_light_disabled;

#define REFLECT_ALPHA
#include "res://addons/PWE-Manager/ECM/angelica_reflect.gdshaderinc"
