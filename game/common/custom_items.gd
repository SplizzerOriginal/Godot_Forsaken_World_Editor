extends RefCounted

# ====================================================
# Eigene Gegenstände (nicht im Original; Wunsch des Spielers 02.12.) - gemeinsam für Server (inventory.gd, server.gd
# free_item) und Client (item_data.gd, hud.gd). Ihre IDs liegen weit über denen der elements.data. Symbol und Leiste
# ("Trinken") leihen sie von einem Gegenstand der Spieldaten (icon_of); Name, Beschreibung und Preis-Text stehen hier je
# Sprache.
#   Trank der Vollendung (MAX_LEVEL_POTION): Rechtsklick, 2 s "Trinken" wie die EXP-Cocktails, danach steht die Figur auf
#   der Höchststufe der EXP-Tabelle (Server stats.gd max_level: 80) - wie ein Aufstieg mit vollen HP / MP, Fertigkeiten bis
#   Stufe 20 und den Geschenken der Stufe. free: gratis im Reiter "Gratis EXP" von Shylias Markt (Anfrage free_item).
#   Trank der Überlieferung (QUEST_SKILLS_POTION, Wunsch des Spielers 07.12.): lehrt alle Fertigkeiten, die die Figur sonst
#   aus Hauptquests bekommt (server/quests.gd main_quest_skills: Rassen-Fertigkeiten, Klassen-Fertigkeiten der Ketten wie
#   Vampir (Vampirgestalt), Seelenfang I ...).
#   Trank des Wissens (TOME_SKILLS_POTION): lehrt alle Fertigkeiten der Fertigkeitsbücher, die es sonst über EXP-Schriftrollen
#   gibt, auf der höchsten Buch-Stufe, unabhängig von der Figurenstufe (server/skills.gd tome_list). Beide: SKILLS_KNOWN,
#   wenn die Figur schon alle kennt.
# Gratis-Tränke (Wunsch des Spielers 07.12.): Lebens- und Manatränke der Spieldaten (MEDICINE_ESSENCE, Zeit-Tränke Art 3 / 4:
# sofort eine Gabe, dann drei weitere alle 3 s; server/inventory.gd drink) im Reiter "Erhalten" von Shylias Markt, je Klick
# FREE_POTION_COUNT Stück, die Stufe passend zur Figur (potion_for: der stärkste, dessen require_level erreicht ist).
# ====================================================

const MAX_LEVEL_POTION = 900001
const QUEST_SKILLS_POTION = 900002
const TOME_SKILLS_POTION = 900003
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
	QUEST_SKILLS_POTION: {
		"icon_of": 9058, # Blauer EXP-Cocktail
		"quality": 5, "pile": 10, "use_time": 2, "effect": "quest_skills", "free": true,
		"name": {"Deu": "Trank der Überlieferung", "Eng": "Potion of Legacy", "Franz": "Potion de l'héritage"},
		"desc": {
			"Deu": "Lehrt alle Fertigkeiten, die man sonst durch die Hauptquests bekommt (Rasse und Klasse).\nRechtsklick: trinken.",
			"Eng": "Teaches every skill normally earned through the main quests (race and class).\nRight-click: drink.",
			"Franz": "Enseigne toutes les compétences obtenues d'habitude par les quêtes principales (race et classe).\nClic droit : boire."},
		"price": {"Deu": "Gratis", "Eng": "Free", "Franz": "Gratuit"},
		"count": {"Deu": "Anzahl: 1", "Eng": "Quantity: 1", "Franz": "Quantité : 1"},
		"limit": {"Deu": "unbegrenzt", "Eng": "unlimited", "Franz": "illimité"},
	},
	TOME_SKILLS_POTION: {
		"icon_of": 9059, # Grüner EXP-Cocktail
		"quality": 5, "pile": 10, "use_time": 2, "effect": "tome_skills", "free": true,
		"name": {"Deu": "Trank des Wissens", "Eng": "Potion of Knowledge", "Franz": "Potion du savoir"},
		"desc": {
			"Deu": "Entsiegelt alle Fertigkeiten der Klasse, die man sonst über EXP-Schriftrollen erhält, auf ihrer höchsten Stufe.\nRechtsklick: trinken.",
			"Eng": "Unseals every class skill normally gained from EXP scrolls, at its highest level.\nRight-click: drink.",
			"Franz": "Descelle toutes les compétences de classe obtenues d'habitude par les parchemins d'EXP, à leur niveau maximal.\nClic droit : boire."},
		"price": {"Deu": "Gratis", "Eng": "Free", "Franz": "Gratuit"},
		"count": {"Deu": "Anzahl: 1", "Eng": "Quantity: 1", "Franz": "Quantité : 1"},
		"limit": {"Deu": "unbegrenzt", "Eng": "unlimited", "Franz": "illimité"},
	},
}

const FREE_POTION_COUNT = 100
const FREE_POTION_TAB = 8 # Shylias Markt "Erhalten"
# [require_level, Gegenstand] je Art, aufsteigend (Einfacher ... Ultimativer Lebens- / Manatrank)
const FREE_POTIONS = {
	"hp": [[1, 4534], [10, 4535], [20, 4536], [30, 4537], [40, 4538], [50, 4539], [60, 8561], [70, 8562], [80, 8563], [90, 8566],
		[100, 9375], [110, 9376]],
	"mp": [[1, 4540], [10, 4541], [20, 4542], [30, 4543], [40, 4544], [50, 4545], [60, 8548], [70, 8550], [80, 8551], [90, 8552],
		[100, 9371], [110, 9372]],
}
const FREE_POTION_TEXT = {
	"price": {"Deu": "Gratis", "Eng": "Free", "Franz": "Gratuit"},
	"count": {"Deu": "Anzahl: %d", "Eng": "Quantity: %d", "Franz": "Quantité : %d"},
	"limit": {"Deu": "unbegrenzt", "Eng": "unlimited", "Franz": "illimité"},
}

# Gratis-Trank der Art kind ("hp" / "mp") für eine Figur der Stufe level
static func potion_for(kind: String, level: int) -> int:
	var best = 0
	for e in FREE_POTIONS.get(kind, []):
		if int(e[0]) <= level:
			best = int(e[1])
	return best

static func free_potion_ids() -> Array:
	var out = []
	for kind in FREE_POTIONS:
		for e in FREE_POTIONS[kind]:
			out.append(int(e[1]))
	return out

static func potion_text(key: String, language: String) -> String:
	var t: Dictionary = FREE_POTION_TEXT.get(key, {})
	return str(t.get(language, t.get("Eng", "")))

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
