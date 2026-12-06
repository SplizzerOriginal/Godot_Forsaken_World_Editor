Erzeugt Data/angelica_precinct_names.gd (Gebietsnamen der precinct.clt in Englisch und Französisch, dazu die 9 in s9
chinesisch gebliebenen Namen in allen drei Sprachen) aus der geprüften Tabelle area_names.tsv.

Ausgangslage: die Spieldaten (Stock-PWE-Client/maps) haben je Map eine deutsche precinct.clt, die für jede Sprache gilt.
Die zweite Spielkopie (gfx-2/.resources/maps) hat dieselben 554 Einträge in gleicher Folge (ID, Priorität, Ecken) auf
Französisch; eine englische precinct.clt gibt es nicht.

area_names.tsv (Tabulator, UTF-8): Schlüssel | Deu | Eng | Franz | Herkunft Eng
  Schlüssel  Name wie in der deutschen precinct.clt (Leerzeichen am Ende zählen), oder "Map/ID/Name" für einen Eintrag,
             der nur an diesem Ort anders heißt (IDs sind je Map nicht eindeutig)
  Deu        leer = wie in der Datei (sonst Ersatz: die chinesischen Namen, s27/507 heißt in den Daten fälschlich Nr. 3)
  Franz      aus der französischen precinct.clt (häufigster Wert je deutschem Namen)
  Herkunft   Daten = parallele Spieltexte (Script config/discovermap_def.lua, Lua-Tabellen in script_unluac, Oberflächen-
             XML / .stf je Sprache; deutscher und französischer Name als Schlüssel), Text = im englischen Text gefunden,
             eigene = eigene Übersetzung (keine englische Vorlage in den Daten)

Ablauf (Spieldaten = Ordner mit Deu/Eng/Franz und maps):
  python3 area_names.py kandidaten <Spieldaten> <gfx-2/.resources/maps> kandidaten.tsv   (einige Minuten; Vorschläge)
  -> area_names.tsv von Hand ergänzen / prüfen
  python3 area_names.py pruefen area_names.tsv <Spieldaten> <gfx-2/.resources/maps>
  python3 area_names.py erzeugen area_names.tsv ../../Data/angelica_precinct_names.gd

Die chinesischen Namen in s9 sind über ihre Lage zugeordnet: die Umrisse auf den Bereichen der Gebietskarte data\s9.dat
(Aufbau wie domain.dat, Bereich n = discovermap s9-0n; Pixel = ((x + 256) * 2, (256 - z) * 2)), z.B. 骑士团营地 zu 83 % im
Bereich Ritterlager. 碎冰河 (Fluss) und 晨曦郡北郊 (Eng "Aurora County North") haben keine Vorlage in Deutsch / Französisch.
