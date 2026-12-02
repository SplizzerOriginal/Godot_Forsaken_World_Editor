extends RefCounted

# ====================================================
# Eigene Gegenstände (nicht im Original; Wunsch des Spielers 02.12.) - gemeinsam für Server (inventory.gd, server.gd
# free_item) und Client (item_data.gd, hud.gd). Ihre IDs liegen weit über denen der elements.data. Symbol und Leiste
# ("Trinken") leihen sie von einem Gegenstand der Spieldaten (icon_of); Name, Beschreibung und Preis-Text stehen hier je
# Sprache.
#   Trank der Vollendung (MAX_LEVEL_POTION): Rechtsklick, 2 s "Trinken" wie die EXP-Cocktails, danach steht die Figur auf
#   der Höchststufe der EXP-Tabelle (Server stats.gd max_level: 80) - wie ein Aufstieg mit vollen HP / MP, Fertigkeiten bis
#   Stufe 20 und den Geschenken der Stufe. free: gratis im Reiter "Gratis EXP" von Shylias Markt (Anfrage free_item).
# ====================================================

const MAX_LEVEL_POTION = 900001
const ITEMS = {
	MAX_LEVEL_POTION: {
		"icon_of": 9061, # Lila EXP-Cocktail
		"quality": 5, "pile": 10, "use_time": 2, "effect": "max_level", "free": true,
		"name": {"Deu": "Trank der Vollendung", "Eng": "Potion of Completion", "Franz": "Potion d'accomplissement"},
		"desc": {
			"Deu": "Ein Schluck, und die Figur erreicht sofort die Höchststufe.\nRechtsklick: trinken.",
			"Eng": "One sip and the character reaches the maximum level at once.\nRight-click: drink.",
			"Franz": "Une gorgée et le personnage atteint aussitôt le niveau maximal.\nClic droit : boire."},
		"price": {"Deu": "Gratis", "Eng": "Free", "Franz": "Gratuit"},
		"count": {"Deu": "Anzahl: 1", "Eng": "Quantity: 1", "Franz": "Quantité : 1"},
		"limit": {"Deu": "unbegrenzt", "Eng": "unlimited", "Franz": "illimité"},
	},
}

static func has(id: int) -> bool:
	return ITEMS.has(id)

static func item(id: int) -> Dictionary:
	return ITEMS.get(id, {})

# Text je Sprache (Deu / Eng / Franz, sonst Englisch)
static func text(id: int, key: String, language: String) -> String:
	var t: Dictionary = ITEMS.get(id, {}).get(key, {})
	return str(t.get(language, t.get("Eng", "")))

# Gratis erhältlich (Shylias Markt)
static func free_ids() -> Array:
	return ITEMS.keys().filter(func(k): return ITEMS[k].get("free", false))

# Vorlage für den Server (wie item_templates.json): pile, use_time, effect
static func server_template(id: int) -> Dictionary:
	var c: Dictionary = item(id)
	return {"pile": int(c.get("pile", 1)), "use_time": int(c.get("use_time", 0)), "effect": str(c.get("effect", "")),
		"custom": true}
