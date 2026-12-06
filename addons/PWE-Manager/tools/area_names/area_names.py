# Gebietsnamen (maps/<Map>/precinct.clt) in Englisch und Französisch -> Data/angelica_precinct_names.gd
# Die Spieldaten haben je Map nur eine precinct.clt (deutsch, 9 Namen in s9 chinesisch); die französische steckt in einer
# zweiten Spielkopie (gleiche Einträge in gleicher Folge), eine englische fehlt. Siehe README.txt.
#   python3 area_names.py kandidaten <Spieldaten> <Franz-maps> <kandidaten.tsv>   englische Vorschläge aus parallelen Texten
#   python3 area_names.py pruefen <area_names.tsv> <Spieldaten> <Franz-maps>       deckt die Tabelle alle Namen ab?
#   python3 area_names.py erzeugen <area_names.tsv> <angelica_precinct_names.gd>  Tabelle -> GDScript
import collections, csv, difflib, json, os, re, struct, sys

NUM = re.compile(r'^-?\d+(\s+-?\d+)+$')
REBORN = re.compile(r'^-?\d+\s*,\s*-?\d+\s*,')
LUA_STR = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
XML_TAG = re.compile(r'<([A-Za-z_]+)((?:\s+[A-Za-z_]+="[^"]*")*)\s*/?>')
XML_ATT = re.compile(r'([A-Za-z_]+)="([^"]*)"')
STF_LINE = re.compile(r'^(\d+)\s+"(.*)"\s*$')


def text_of(path):
    b = open(path, 'rb').read()
    if b[:2] == b'\xff\xfe':
        return b[2:].decode('utf-16-le', 'replace')
    try:
        return b.decode('utf-8')
    except UnicodeDecodeError:
        return b.decode('gbk', 'replace')


# precinct.clt -> [(Name, ID, Kopfzeile)] wie angelica_precinct.gd parse (Name, Zahlenzeile, Wiederbelebungspunkte)
def precincts(path):
    lines = [l.strip() for l in text_of(path).replace('\r', '').split('\n')]
    out = []
    for i in range(len(lines) - 3):
        l = lines[i]
        if len(l) >= 2 and l[0] == '"' and l[-1] == '"' and NUM.match(lines[i + 1]) and REBORN.match(lines[i + 2]):
            nums = lines[i + 1].split()
            out.append((l[1:-1], nums[0], ' '.join(nums[:4])))
    return out


# Deutsch (Spieldaten) und Französisch (Kopie) Eintrag für Eintrag: [(Map, ID, de, fr)]
def de_fr(game, fr_maps):
    rows = []
    for m in sorted(os.listdir(os.path.join(game, 'maps'))):
        a = os.path.join(game, 'maps', m, 'precinct.clt')
        b = os.path.join(fr_maps, m, 'precinct.clt')
        if not os.path.isfile(a):
            continue
        de = precincts(a)
        fr = precincts(b) if os.path.isfile(b) else []
        if len(de) != len(fr) or any(x[2] != y[2] for x, y in zip(de, fr)):
            print('Map %s: deutsche und französische precinct.clt passen nicht zusammen' % m)
            fr = [(x[0], x[1], x[2]) for x in de]
        rows += [(m, x[1], x[0], y[0].strip()) for x, y in zip(de, fr)]
    return rows


def lua_unescape(s):
    out = bytearray()
    b = s.encode('utf-8')
    i = 0
    esc = {ord('n'): 10, ord('t'): 9, ord('r'): 13}
    while i < len(b):
        if b[i] == 92 and i + 1 < len(b):
            j = i + 1
            d = b''
            while j < len(b) and len(d) < 3 and 48 <= b[j] <= 57:
                d += bytes([b[j]])
                j += 1
            if d:
                out.append(int(d))
                i = j
                continue
            out.append(esc.get(b[i + 1], b[i + 1]))
            i += 2
            continue
        out.append(b[i])
        i += 1
    return out.decode('utf-8', 'replace')


# Paare Quelle -> Ziel aus gleich aufgebauten Dateien zweier Sprachen: Lua (Zeilen ohne Zeichenketten ausgerichtet),
# Oberflächen-XML (Steuerelement + Attribut), stf (Nummer)
def lua_lines(path):
    shapes, strs = [], []
    for l in open(path, 'rb').read().decode('utf-8', 'replace').split('\n'):
        strs.append([lua_unescape(m.group(1)).strip() for m in LUA_STR.finditer(l)])
        shapes.append(LUA_STR.sub('"S"', l).strip())
    return shapes, strs


def xml_strings(path):
    out, ctrl, cnt = {}, '', collections.Counter()
    for m in XML_TAG.finditer(text_of(path)):
        a = dict(XML_ATT.findall(m.group(2)))
        ctrl = a.get('Name', ctrl)
        for k, v in a.items():
            if k in ('String', 'Hint', 'Text', 'Title') and v.strip():
                key = (ctrl, m.group(1), k)
                out[key + (cnt[key],)] = v.strip()
                cnt[key] += 1
    return out


def stf_strings(path):
    out = {}
    for l in text_of(path).replace('\r', '').split('\n'):
        m = STF_LINE.match(l.strip())
        if m:
            out[m.group(1)] = m.group(2).strip()
    return out


def pairs(game, src, dst):
    p = collections.defaultdict(collections.Counter)
    base = os.path.join(game, src, 'script_unluac')
    for dp, _, fs in os.walk(base):
        for f in fs:
            if not f.endswith('.lua'):
                continue
            rel = os.path.relpath(os.path.join(dp, f), base)
            other = os.path.join(game, dst, 'script_unluac', rel)
            if not os.path.isfile(other):
                continue
            a_sh, a_st = lua_lines(os.path.join(dp, f))
            b_sh, b_st = lua_lines(other)
            blocks = [(0, 0, len(a_sh))] if a_sh == b_sh else difflib.SequenceMatcher(None, a_sh, b_sh).get_matching_blocks()
            for a, b, n in blocks:
                for k in range(n):
                    if len(a_st[a + k]) == len(b_st[b + k]):
                        for x, y in zip(a_st[a + k], b_st[b + k]):
                            if x and y:
                                p[x][y] += 1
    ui = os.path.join(game, src, 'interfaces')
    for f in os.listdir(ui):
        other = os.path.join(game, dst, 'interfaces', f)
        reader = xml_strings if f.lower().endswith('.xml') else stf_strings if f.lower().endswith('.stf') else None
        if reader is None or not os.path.isfile(other):
            continue
        a, b = reader(os.path.join(ui, f)), reader(other)
        for k, v in a.items():
            if k in b:
                p[v][b[k]] += 1
    # Entdeckungskarte: je Map-Bereich ein Name in jeder Sprache (Gewicht 5)
    def disc(lang):
        t = open(os.path.join(game, lang, 'script_unluac', 'config', 'discovermap_def.lua'), 'rb').read().decode('utf-8', 'replace')
        return {m.group(1): lua_unescape(n.group(1)) for m in re.finditer(r'\["([^"]+)"\]\s*=\s*\{(.*?)\}', t, re.S)
                for n in [re.search(r'note\s*=\s*"((?:[^"\\]|\\.)*)"', m.group(2))] if n}
    da, db = disc(src), disc(dst)
    for k, v in da.items():
        if k in db:
            p[v][db[k]] += 5
    return p


# "Frdh." passt auf "Friedhof": gleicher Anfang, Buchstaben in Folge
def abbr_of(name, full):
    t, u = name.split(), full.split()
    if len(t) != len(u) or not any(x.endswith('.') for x in t):
        return False
    for a, b in zip(t, u):
        if a.endswith('.'):
            a, b = a.rstrip('.').lower(), b.lower()
            j = 0
            for ch in b:
                if j < len(a) and ch == a[j]:
                    j += 1
            if not a or a[0] != b[0] or j != len(a):
                return False
        elif a.lower() != b.lower():
            return False
    return True


def kandidaten(game, fr_maps, out_path):
    rows = de_fr(game, fr_maps)
    de_en, fr_en = pairs(game, 'Deu', 'Eng'), pairs(game, 'Franz', 'Eng')
    cjk = re.compile('[一-鿿]')
    names = collections.OrderedDict()
    for m, i, de, fr in rows:
        names.setdefault(de, collections.Counter())[fr] += 1
    short_de = [k for k in de_en if len(k) < 60]
    short_fr = [k for k in fr_en if len(k) < 60]
    found = 0
    with open(out_path, 'w', newline='', encoding='utf-8') as f:
        w = csv.writer(f, delimiter='\t', lineterminator='\n')
        w.writerow(['Deu', 'Franz', 'Eng-Vorschläge (Anzahl, Quelle)'])
        for de, frs in names.items():
            c, why = collections.Counter(), collections.defaultdict(set)
            for src, d, keys in (('de', de_en, [de]), ('fr', fr_en, list(frs))):
                for k in keys:
                    for x, n in d.get(k, {}).items():
                        if x and not cjk.search(x) and len(x) < 70:
                            c[x] += n
                            why[x].add(src)
            if not c: # abgekürzte Namen über die volle Form
                for src, d, keys, pool in (('de~', de_en, [de], short_de), ('fr~', fr_en, list(frs), short_fr)):
                    for k in keys:
                        for full in pool:
                            if abbr_of(k, full):
                                for x, n in d[full].items():
                                    if x and not cjk.search(x) and len(x) < 70:
                                        c[x] += n
                                        why[x].add(src + full)
            found += 1 if c else 0
            w.writerow([de, frs.most_common(1)[0][0], ' / '.join('%s (%d, %s)' % (x, n, '+'.join(sorted(why[x])))
                                                               for x, n in c.most_common(4))])
    print('%d Namen, %d mit Vorschlag -> %s' % (len(names), found, out_path))


def read_table(path):
    with open(path, newline='', encoding='utf-8') as f:
        r = csv.reader(f, delimiter='\t')
        next(r)
        return [row for row in r if row]


def pruefen(table, game, fr_maps):
    t = {r[0]: r for r in read_table(table)}
    bad = 0
    for m, i, de, fr in de_fr(game, fr_maps):
        row = t.get('%s/%s/%s' % (m, i, de)) or t.get(de)
        if row is None or not (row[2] or t.get(de, ['', '', ''])[2]):
            print('fehlt: %s/%s %r' % (m, i, de))
            bad += 1
            continue
        want_fr = row[3] if row[3] else t.get(de, ['', '', '', ''])[3]
        if not re.search('[一-鿿]', fr) and want_fr.lower() != fr.lower(): # nur Groß-/Kleinschreibung zählt nicht
            print('Französisch anders: %s/%s %r: Tabelle %r, Datei %r' % (m, i, de, want_fr, fr))
            bad += 1
    print('OK' if bad == 0 else '%d Abweichungen' % bad)
    return bad


def gd_str(s):
    return json.dumps(s, ensure_ascii=False)


def erzeugen(table, out_path):
    names, by_id = [], []
    for key, deu, eng, fra, src in read_table(table):
        d = {k: v for k, v in (('Deu', deu), ('Eng', eng), ('Franz', fra)) if v != ''}
        (by_id if re.match(r'^[^/ ]+/\d+/', key) else names).append((key, d, src))
    def block(rows):
        return '\n'.join('\t%s: {%s}, # %s' % (gd_str(k), ', '.join('%s: %s' % (gd_str(a), gd_str(b)) for a, b in d.items()), src)
                         for k, d, src in rows)
    with open(out_path, 'w', encoding='utf-8') as f:
        f.write('extends RefCounted\n\n'
                '# ERZEUGT von tools/area_names/area_names.py aus area_names.tsv - nicht von Hand ändern (Tabelle bearbeiten, neu erzeugen).\n'
                '# Gebietsnamen der precinct.clt (deutsch) je Sprache: Name in der Datei -> {Sprache: Name}; fehlt die Sprache, bleibt der\n'
                '# Name. Kommentar = Herkunft des englischen Namens (Daten: parallele Spieltexte / Entdeckungskarte, Text: im englischen\n'
                '# Text gefunden, eigene: eigene Übersetzung). BY_ID: Einträge, die an einem Ort anders heißen\n# ("Map/ID/Name"; IDs allein sind je Map nicht eindeutig).\n'
                'const NAMES = {\n%s\n}\n\nconst BY_ID = {\n%s\n}\n' % (block(names), block(by_id)))
    print('%d Namen, %d je Ort -> %s' % (len(names), len(by_id), out_path))


if __name__ == '__main__':
    a = sys.argv[1:]
    if len(a) == 4 and a[0] == 'kandidaten':
        kandidaten(a[1], a[2], a[3])
    elif len(a) == 4 and a[0] == 'pruefen':
        sys.exit(1 if pruefen(a[1], a[2], a[3]) else 0)
    elif len(a) == 3 and a[0] == 'erzeugen':
        erzeugen(a[1], a[2])
    else:
        print(__doc__ or open(__file__, encoding='utf-8').read().split('import')[0])
        sys.exit(2)
