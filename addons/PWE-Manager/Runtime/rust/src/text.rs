// .gfx-Text (Original-Syntax "Schlüssel: Wert") -> Datenmodell, verlustfrei in der Reihenfolge der Datei.
// Zerlegt wie gfx_parser.gd (_parse_full_gfx_file_chunked / _parse_element_chunk), damit Editor und Laufzeit dieselben
// Elemente, Keypoints und CtrlMethods sehen:
//  - Zeilen getrimmt, leere fallen weg; ab "GFXELEMENTID:" beginnt ein Element, alles davor ist der Kopf
//  - "PSConstCount:" -> Blöcke PSConstIndex / PSConstValue / PSLoopCount / PSTargetCount (+ Ziele PSInterval / PSConstValue)
//  - "AffectorCount:" -> CtrlType-Blöcke bis "CtrlMethodCount:" oder dem Keypoint-Anfang (StartTime: + KEYPOINTCOUNT:)
//  - "KEYPOINTCOUNT:" -> je Keypoint Zeilen bis "CtrlMethodCount:", danach dessen CtrlType-Blöcke bis "InterpolateMode:"
//  - "CtrlMethodCount:" außerhalb der Keypoints -> CtrlMethods ohne Keypoint
//  - "GridAnimationLines:" -> so viele Zeilen roh
// Doppelte Schlüssel (TexSpeed, NoScale, OrgPt, Color der Stufen ...) bleiben als eigene Einträge in ihrer Reihenfolge;
// nth(key, n) holt den n-ten (gfx_parser.gd nennt sie key, key_2, ... bzw. key_1, key_2).

#[derive(Clone, Debug, Default)]
pub struct Kv {
    pub key: String,
    pub val: String,
}

#[derive(Clone, Debug, Default)]
pub struct Block {
    pub kv: Vec<Kv>,
}

impl Block {
    pub fn get(&self, key: &str) -> Option<&str> {
        self.nth(key, 0)
    }

    pub fn nth(&self, key: &str, n: usize) -> Option<&str> {
        self.kv.iter().filter(|e| e.key == key).nth(n).map(|e| e.val.as_str())
    }

    pub fn has(&self, key: &str) -> bool {
        self.get(key).is_some()
    }

    fn push(&mut self, line: &str) {
        match line.split_once(':') {
            Some((k, v)) => self.kv.push(Kv { key: k.trim().to_string(), val: v.trim().to_string() }),
            None => self.kv.push(Kv { key: "GridVector".to_string(), val: line.to_string() }),
        }
    }
}

#[derive(Clone, Debug, Default)]
pub struct Ctrl {
    pub ctype: i32,
    pub data: Block, // mit der Zeile CtrlType
}

#[derive(Clone, Debug, Default)]
pub struct KeyPoint {
    pub data: Block, // InterpolateMode, TimeSpan, Position, Color, Scale, Direction, Rad_2D, CtrlMethodCount
    pub ctrls: Vec<Ctrl>,
}

#[derive(Clone, Debug, Default)]
pub struct PsTarget {
    pub data: Block,
}

#[derive(Clone, Debug, Default)]
pub struct PsConst {
    pub data: Block,
    pub targets: Vec<PsTarget>,
}

#[derive(Clone, Debug, Default)]
pub struct Element {
    pub id: i32,
    pub data: Block, // Hauptparameter in Datei-Reihenfolge (mit GFXELEMENTID, StartTime, KEYPOINTCOUNT ...)
    pub keypoints: Vec<KeyPoint>,
    pub affectors: Vec<Ctrl>,
    pub loose_ctrls: Vec<Ctrl>, // CtrlMethodCount ohne Keypoints
    pub ps_consts: Vec<PsConst>,
    pub grid_lines: Vec<String>,
}

impl Element {
    // Alle CtrlMethods in der Reihenfolge, in der gfx_parser.gd sie anlegt (_ctrl_methods: erst die der Keypoints, dann die
    // ohne Keypoint)
    pub fn all_ctrls(&self) -> Vec<&Ctrl> {
        let mut v: Vec<&Ctrl> = Vec::new();
        for kp in &self.keypoints {
            v.extend(kp.ctrls.iter());
        }
        v.extend(self.loose_ctrls.iter());
        v
    }
}

#[derive(Clone, Debug, Default)]
pub struct GfxText {
    pub header: Block,
    pub elements: Vec<Element>,
}

fn val_of(line: &str) -> &str {
    line.split_once(':').map(|(_, v)| v.trim()).unwrap_or("")
}

fn int_of(s: &str) -> i64 {
    // wie String.to_int: führende Zahl, Rest egal
    let s = s.trim();
    let mut end = 0;
    for (i, c) in s.char_indices() {
        if c.is_ascii_digit() || (i == 0 && (c == '-' || c == '+')) {
            end = i + c.len_utf8();
        } else {
            break;
        }
    }
    s[..end].parse::<i64>().unwrap_or(0)
}

pub fn parse(text: &str) -> GfxText {
    let lines: Vec<&str> = text.lines().map(|l| l.trim()).filter(|l| !l.is_empty()).collect();
    let mut out = GfxText::default();
    let mut chunks: Vec<Vec<&str>> = Vec::new();
    for line in lines {
        if line.starts_with("GFXELEMENTID:") {
            chunks.push(vec![line]);
        } else if let Some(c) = chunks.last_mut() {
            c.push(line);
        } else {
            out.header.push(line);
        }
    }
    for c in chunks {
        out.elements.push(parse_element(&c));
    }
    out
}

fn is_kp_start(lines: &[&str], i: usize) -> bool {
    lines[i].starts_with("StartTime:") && i + 1 < lines.len() && lines[i + 1].starts_with("KEYPOINTCOUNT:")
}

fn parse_element(lines: &[&str]) -> Element {
    let mut e = Element::default();
    let mut i = 0;
    while i < lines.len() {
        let line = lines[i];
        if line.starts_with("GFXELEMENTID:") {
            let v = val_of(line);
            let digits: String = v.chars().take_while(|c| c.is_ascii_digit()).collect();
            e.id = digits.parse().unwrap_or(-1);
            e.data.push(line);
            i += 1;
            continue;
        }
        if line.starts_with("PSConstCount:") {
            e.data.push(line);
            let count = int_of(val_of(line)).max(0);
            i += 1;
            for _ in 0..count {
                if i >= lines.len() {
                    break;
                }
                let mut ps = PsConst::default();
                for key in ["PSConstIndex:", "PSConstValue:", "PSLoopCount:"] {
                    if i < lines.len() && lines[i].starts_with(key) {
                        ps.data.push(lines[i]);
                        i += 1;
                    }
                }
                if i < lines.len() && lines[i].starts_with("PSTargetCount:") {
                    let tc = int_of(val_of(lines[i])).max(0);
                    ps.data.push(lines[i]);
                    i += 1;
                    for _ in 0..tc {
                        if i >= lines.len() {
                            break;
                        }
                        let mut t = PsTarget::default();
                        for key in ["PSInterval:", "PSConstValue:"] {
                            if i < lines.len() && lines[i].starts_with(key) {
                                t.data.push(lines[i]);
                                i += 1;
                            }
                        }
                        ps.targets.push(t);
                    }
                }
                e.ps_consts.push(ps);
            }
            continue;
        }
        if line.starts_with("AffectorCount:") {
            e.data.push(line);
            let count = int_of(val_of(line));
            i += 1;
            if count > 0 {
                let mut cur: Option<Ctrl> = None;
                while i < lines.len() {
                    let l = lines[i];
                    if l.starts_with("CtrlMethodCount:") || is_kp_start(lines, i) {
                        break;
                    }
                    if l.starts_with("CtrlType:") {
                        if let Some(c) = cur.take() {
                            e.affectors.push(c);
                        }
                        let mut c = Ctrl { ctype: int_of(val_of(l)) as i32, ..Default::default() };
                        c.data.push(l);
                        cur = Some(c);
                    } else if let Some(c) = cur.as_mut() {
                        c.data.push(l);
                    }
                    i += 1;
                }
                if let Some(c) = cur.take() {
                    e.affectors.push(c);
                }
            }
            continue;
        }
        if line.starts_with("KEYPOINTCOUNT:") {
            e.data.push(line);
            let count = int_of(val_of(line)).max(0);
            i += 1;
            for _ in 0..count {
                if i >= lines.len() {
                    break;
                }
                let mut kp = KeyPoint::default();
                while i < lines.len() {
                    let l = lines[i];
                    if l.starts_with("CtrlMethodCount:") {
                        kp.data.push(l);
                        let cm = int_of(val_of(l));
                        i += 1;
                        if cm > 0 {
                            let mut cur: Option<Ctrl> = None;
                            while i < lines.len() {
                                let c_line = lines[i];
                                if c_line.starts_with("InterpolateMode:") {
                                    break;
                                }
                                if c_line.starts_with("CtrlType:") {
                                    if let Some(c) = cur.take() {
                                        kp.ctrls.push(c);
                                    }
                                    let mut c = Ctrl { ctype: int_of(val_of(c_line)) as i32, ..Default::default() };
                                    c.data.push(c_line);
                                    cur = Some(c);
                                } else if let Some(c) = cur.as_mut() {
                                    c.data.push(c_line);
                                }
                                i += 1;
                            }
                            if let Some(c) = cur.take() {
                                kp.ctrls.push(c);
                            }
                        }
                        break;
                    } else {
                        kp.data.push(l);
                        i += 1;
                    }
                }
                e.keypoints.push(kp);
            }
            continue;
        }
        if line.starts_with("CtrlMethodCount:") {
            e.data.push(line);
            let count = int_of(val_of(line));
            i += 1;
            if count > 0 {
                let mut cur: Option<Ctrl> = None;
                while i < lines.len() {
                    let l = lines[i];
                    if l.starts_with("AffectorCount:") || is_kp_start(lines, i) {
                        break;
                    }
                    if l.starts_with("CtrlType:") {
                        if let Some(c) = cur.take() {
                            e.loose_ctrls.push(c);
                        }
                        let mut c = Ctrl { ctype: int_of(val_of(l)) as i32, ..Default::default() };
                        c.data.push(l);
                        cur = Some(c);
                    } else if let Some(c) = cur.as_mut() {
                        c.data.push(l);
                    }
                    i += 1;
                }
                if let Some(c) = cur.take() {
                    e.loose_ctrls.push(c);
                }
            }
            continue;
        }
        if line.starts_with("GridAnimationLines:") {
            let count = int_of(val_of(line)).max(0);
            i += 1;
            for _ in 0..count {
                if i < lines.len() {
                    e.grid_lines.push(lines[i].to_string());
                    i += 1;
                }
            }
            continue;
        }
        e.data.push(line);
        i += 1;
    }
    e
}

// ---- Werte wie die GDScript-Umwandlungen (String.to_float / to_int, gfx_element_100.gd _translate_to_godot) ----

pub fn to_float(s: &str) -> f32 {
    // String.to_float: liest so weit wie möglich, sonst 0
    let s = s.trim();
    let mut end = 0;
    let mut seen_e = false;
    let b = s.as_bytes();
    for i in 0..b.len() {
        let c = b[i] as char;
        let ok = c.is_ascii_digit()
            || c == '.'
            || ((c == '-' || c == '+') && (i == 0 || matches!(b[i - 1] as char, 'e' | 'E')))
            || ((c == 'e' || c == 'E') && !seen_e && i > 0);
        if !ok {
            break;
        }
        if c == 'e' || c == 'E' {
            seen_e = true;
        }
        end = i + 1;
    }
    let mut t = &s[..end];
    while !t.is_empty() {
        if let Ok(v) = t.parse::<f32>() {
            return v;
        }
        t = &t[..t.len() - 1];
    }
    0.0
}

pub fn to_int(s: &str) -> i64 {
    int_of(s)
}

pub fn to_bool(s: &str) -> bool {
    let t = s.trim();
    t == "1" || t.eq_ignore_ascii_case("true")
}

// "x, y, z" -> Vektor; weniger Teile -> Nullvektor (wie _string_to_vector3)
pub fn to_vec<const N: usize>(s: &str) -> [f32; N] {
    let parts: Vec<&str> = s.split(',').map(|p| p.trim()).collect();
    let mut v = [0.0f32; N];
    if parts.len() >= N {
        for k in 0..N {
            v[k] = to_float(parts[k]);
        }
    }
    v
}

// ARGB-Ganzzahl (auch negativ) -> RGBA 0..1 (_int_string_to_color)
pub fn argb_int(s: &str) -> [f32; 4] {
    let u = (to_int(s) as i64 & 0xFFFF_FFFF) as u32;
    [
        ((u >> 16) & 0xFF) as f32 / 255.0,
        ((u >> 8) & 0xFF) as f32 / 255.0,
        (u & 0xFF) as f32 / 255.0,
        ((u >> 24) & 0xFF) as f32 / 255.0,
    ]
}
