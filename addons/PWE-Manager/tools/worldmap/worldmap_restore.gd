extends SceneTree

# ====================================================
# Weltkarte ohne die rote Zerstörung bauen (Export/client_worldmap.gd, Bug-Fahrplan B31b) - von Hand; der Client-Export
# (Leiste EXPORT, Oberfläche je Sprache) macht das selbst.
# Aufruf in einem Projekt mit dem Plugin unter res://addons/PWE-Manager:
#   godot --headless --path <Projekt> -s res://addons/PWE-Manager/tools/worldmap/worldmap_restore.gd
#         [-- --root=<Spieldaten, Standard res://Stock-PWE-Client> --lang=Deu,Eng,Franz]
# Ergebnis: res://ECM_Import/ui/worldmap/worldmap_<Sprache>.res, Vorschau res://ECM_Import/ui/worldmap/vorschau/*.png
# ====================================================

const Worldmap = preload("../../Export/client_worldmap.gd")
const Store = preload("../../Data/angelica_store.gd")

func _initialize() -> void:
	var args = {}
	for a in OS.get_cmdline_user_args():
		var eq = a.find("=")
		if a.begins_with("--") and eq > 0:
			args[a.substr(2, eq - 2)] = a.substr(eq + 1)
	Store.enabled = false # die Originale lesen
	var root = str(args.get("root", "res://Stock-PWE-Client"))
	var failed = false
	for lang in str(args.get("lang", "Deu,Eng,Franz")).split(",", false):
		var wm = Worldmap.new()
		var err = wm.restore(root, lang.strip_edges())
		for l in wm.log_lines:
			print(l)
		if err != "":
			print("FEHLER ", err)
			failed = true
	quit(1 if failed else 0)
