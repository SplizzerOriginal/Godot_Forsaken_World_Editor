// GFX-Paket = Format des Kompilats (Performance-Fahrplan 3, X1). Eine Datei hält viele übersetzte GFX (eine Gruppe, z.B.
// alle Fertigkeits-GFX); eine einzelne GFX (Editor-Vorschau, compile_gfx) ist ein Paket mit einem Eintrag.
// Little-Endian, alles in 4-Byte-Wörtern, Abschnitte und GFX-Blöcke auf 8 Byte ausgerichtet:
//   Kopf (12 Wörter)   "FWGX", Formatversion (FORMAT), Prüfsumme des Übersetzers (2 Wörter, COMPILER_ID), Anzahl GFX,
//                      Anzahl Texte, Versatz Textverzeichnis, Versatz Textdaten, Versatz Inhaltsverzeichnis, Versatz Daten,
//                      Größe Daten, Größe der Datei
//   Textverzeichnis    je Text (Versatz in den Textdaten, Länge, Art TEXT_*) - Textur-, Klang-, Modell- und GFX-Pfade nur
//                      einmal im Paket
//   Textdaten          UTF-8 hintereinander
//   Inhaltsverzeichnis je GFX (Pfad-Hash 2 Wörter, Text des Pfads, Versatz im Datenteil, Größe, 0), nach Hash sortiert ->
//                      Suche durch Halbieren; Hash = FNV-1a 64 des Pfads klein und mit "/" (Groß / klein und \ / egal)
//   Daten              je GFX: Kopf (8 Wörter: Elemente, Kopf-Bits, GlobalLoopTime, PlaySpeed, DefaultAlpha, DedaultScale,
//                      Länge eines Durchlaufs, 0), dann je Element ein Block mit gemeinsamem Kopf (EL_HEAD Wörter: Art,
//                      Länge des Blocks in Wörtern, Bits, Zeichenrang, Textur (Text oder -1), StartTime, Ende, RepeatCount,
//                      RepeatDelay, Keypoint 0 (Farbe 4, Richtung 4, Position 3, Scale), Anzahl Controller, Anzahl Bahnen),
//                      dem Block der Art (Decals 100 - 102: DECAL_BODY Wörter) und den Controllern (CTRL_WORDS) / Bahnen
//                      (ORBIT_WORDS) als Typ + Zahlen.
// Die Laufzeit liest die Datei einmal ein; open() prüft nur Kopf und Verzeichnisse (keine GFX), eine GFX wird erst beim
// ersten Abspielen aus ihrem festen Block gelesen (program(), kein Text, keine Suche). Eine andere Formatversion lehnt
// open() mit klarer Meldung ab (kein Umbau zur Laufzeit); eine andere Prüfsumme des Übersetzers lädt, meldet aber, dass
// neu exportiert werden sollte. Kaputte oder abgeschnittene Dateien ergeben Fehler, keinen Absturz (Grenzen überall geprüft).

use std::collections::HashMap;

use crate::program::*;

pub const MAGIC: &[u8; 4] = b"FWGX";
pub const FORMAT: u32 = 2; // 1 = einzelne GFX (N2), nicht mehr gelesen

pub const TEXT_PATH: u32 = 0; // Pfad eines Eintrags
pub const TEXT_TEXTURE: u32 = 1;

const HEAD_WORDS: usize = 12;
const TOC_WORDS: usize = 6;
const GFX_HEAD: usize = 8;
const EL_HEAD: usize = 23;
const DECAL_BODY: usize = 12;
const CTRL_WORDS: usize = 8 + 4 + 4 + 24;
const ORBIT_WORDS: usize = 7 + 3 + 3;

// Prüfsumme des Übersetzers: aus dem Quelltext von Leser, Übersetzer und Format beim Bau errechnet - ändert sich mit jeder
// Änderung daran von selbst
const fn fnv(mut h: u64, s: &[u8]) -> u64 {
    let mut i = 0;
    while i < s.len() {
        h ^= s[i] as u64;
        h = h.wrapping_mul(0x100000001b3);
        i += 1;
    }
    h
}
pub const COMPILER_ID: u64 = {
    let mut h = 0xcbf29ce484222325u64;
    h = fnv(h, include_bytes!("text.rs"));
    h = fnv(h, include_bytes!("compile.rs"));
    h = fnv(h, include_bytes!("program.rs"));
    h = fnv(h, include_bytes!("pack.rs"));
    h
};

pub fn norm_path(p: &str) -> String {
    p.trim().replace('\\', "/").to_lowercase()
}

pub fn path_hash(p: &str) -> u64 {
    fnv(0xcbf29ce484222325, norm_path(p).as_bytes())
}

// ---------------------------------------------------------------- Schreiben

struct W(Vec<u8>);

impl W {
    fn u(&mut self, v: u32) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    fn i(&mut self, v: i32) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    fn f(&mut self, v: f32) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    fn fs(&mut self, v: &[f32]) {
        for x in v {
            self.f(*x);
        }
    }
    fn align8(&mut self) {
        while self.0.len() % 8 != 0 {
            self.0.push(0);
        }
    }
    fn set_u(&mut self, at: usize, v: u32) {
        self.0[at..at + 4].copy_from_slice(&v.to_le_bytes());
    }
}

struct Strings {
    list: Vec<(String, u32)>,
    index: HashMap<(String, u32), u32>,
}

impl Strings {
    fn add(&mut self, s: &str, kind: u32) -> u32 {
        let key = (s.to_string(), kind);
        if let Some(i) = self.index.get(&key) {
            return *i;
        }
        let i = self.list.len() as u32;
        self.list.push(key.clone());
        self.index.insert(key, i);
        i
    }
}

fn write_gfx(w: &mut W, p: &Program, strings: &mut Strings) {
    w.u(p.decals.len() as u32);
    w.u(p.head_flags);
    w.fs(&[p.global_loop, p.play_speed, p.default_alpha, p.default_scale, p.length_ms(), 0.0]);
    for d in &p.decals {
        let start = w.0.len();
        let tex = if d.tex >= 0 {
            p.textures.get(d.tex as usize).map(|t| strings.add(t, TEXT_TEXTURE) as i32).unwrap_or(-1)
        } else {
            -1
        };
        w.u(d.kind);
        w.u(0); // Länge, unten gesetzt
        w.u(d.flags);
        w.i(d.priority);
        w.i(tex);
        w.fs(&[d.start, d.total, d.repeat, d.delay]);
        w.fs(&d.kp0_color);
        w.fs(&d.kp0_dir);
        w.fs(&d.kp0_pos);
        w.f(d.kp0_scale);
        w.u(d.ctrls.len() as u32);
        w.u(d.orbits.len() as u32);
        // Block der Art: Decal
        w.fs(&[d.width, d.height, d.org1, d.org2, d.tex_row, d.tex_col, d.tex_interval, d.speed1, d.speed2]);
        w.fs(&d.shift);
        for c in &d.ctrls {
            w.u(c.ty);
            w.u(c.blocked as u32);
            w.fs(&[c.start, c.end, c.base, c.dur, c.vel, c.acc]);
            w.fs(&c.a);
            w.fs(&c.b);
            for s in &c.stages {
                w.fs(s);
            }
        }
        for o in &d.orbits {
            w.u(o.ty);
            w.fs(&[o.start, o.end, o.base, o.dur, o.vel, o.acc]);
            w.fs(&o.pos);
            w.fs(&o.axis);
        }
        let words = (w.0.len() - start) / 4;
        w.set_u(start + 4, words as u32);
    }
}

// Paket aus (Pfad, Programm); doppelte Pfade (gleich nach norm_path): der erste zählt
pub fn write(entries: &[(&str, &Program)]) -> Vec<u8> {
    let mut strings = Strings { list: Vec::new(), index: HashMap::new() };
    let mut data = W(Vec::new());
    let mut toc: Vec<(u64, u32, u32, u32)> = Vec::new(); // Hash, Text, Versatz, Größe
    let mut seen = std::collections::HashSet::new();
    for (path, p) in entries {
        let h = path_hash(path);
        if !seen.insert(h) {
            continue;
        }
        let name = strings.add(path, TEXT_PATH);
        data.align8();
        let at = data.0.len();
        write_gfx(&mut data, p, &mut strings);
        toc.push((h, name, at as u32, (data.0.len() - at) as u32));
    }
    data.align8();
    toc.sort_by_key(|e| e.0);

    let mut w = W(Vec::with_capacity(data.0.len() + 1024));
    w.0.extend_from_slice(MAGIC);
    w.u(FORMAT);
    w.u(COMPILER_ID as u32);
    w.u((COMPILER_ID >> 32) as u32);
    w.u(toc.len() as u32);
    w.u(strings.list.len() as u32);
    for _ in 6..HEAD_WORDS {
        w.u(0); // Versätze, unten gesetzt
    }
    let text_dir = w.0.len();
    let mut blob: Vec<u8> = Vec::new();
    for (s, kind) in &strings.list {
        w.u(blob.len() as u32);
        w.u(s.len() as u32);
        w.u(*kind);
        blob.extend_from_slice(s.as_bytes());
    }
    w.align8();
    let text_data = w.0.len();
    w.0.extend_from_slice(&blob);
    w.align8();
    let toc_at = w.0.len();
    for (h, name, at, size) in &toc {
        w.u(*h as u32);
        w.u((*h >> 32) as u32);
        w.u(*name);
        w.u(*at);
        w.u(*size);
        w.u(0);
    }
    w.align8();
    let data_at = w.0.len();
    w.0.extend_from_slice(&data.0);
    let total = w.0.len();
    w.set_u(6 * 4, text_dir as u32);
    w.set_u(7 * 4, text_data as u32);
    w.set_u(8 * 4, toc_at as u32);
    w.set_u(9 * 4, data_at as u32);
    w.set_u(10 * 4, data.0.len() as u32);
    w.set_u(11 * 4, total as u32);
    w.0
}

// ---------------------------------------------------------------- Lesen

fn word(b: &[u8], at: usize) -> Result<[u8; 4], String> {
    b.get(at..at + 4).map(|s| [s[0], s[1], s[2], s[3]]).ok_or_else(|| format!("Paket zu kurz (Byte {})", at))
}
fn ru(b: &[u8], at: usize) -> Result<u32, String> {
    Ok(u32::from_le_bytes(word(b, at)?))
}

pub struct Pack {
    bytes: Vec<u8>,
    count: usize,
    text_count: usize,
    text_dir: usize,
    text_data: usize,
    toc: usize,
    data: usize,
    data_size: usize,
    pub compiler: u64,
}

impl Pack {
    pub fn open(bytes: Vec<u8>) -> Result<Pack, String> {
        let b = &bytes;
        if b.len() < 8 || &b[0..4] != MAGIC {
            return Err("kein GFX-Kompilat (Kennung FWGX fehlt)".to_string());
        }
        let ver = ru(b, 4)?;
        if ver != FORMAT {
            return Err(format!("Kompilat hat Formatversion {}, diese Laufzeit kennt nur {} - GFX in der Leiste EXPORT neu \
                übersetzen", ver, FORMAT));
        }
        if b.len() < HEAD_WORDS * 4 {
            return Err("Kopf des Kompilats abgeschnitten".to_string());
        }
        let r = |i: usize| ru(b, i * 4).map(|v| v as usize);
        let p = Pack {
            compiler: ru(b, 8)? as u64 | (ru(b, 12)? as u64) << 32,
            count: r(4)?,
            text_count: r(5)?,
            text_dir: r(6)?,
            text_data: r(7)?,
            toc: r(8)?,
            data: r(9)?,
            data_size: r(10)?,
            bytes: Vec::new(),
        };
        if r(11)? != b.len() {
            return Err(format!("Kompilat ist {} Byte groß, laut Kopf {}", b.len(), r(11)?));
        }
        let fits = |at: usize, n: usize| at.checked_add(n).map(|e| e <= b.len()).unwrap_or(false);
        if !fits(p.text_dir, p.text_count.saturating_mul(12)) || !fits(p.toc, p.count.saturating_mul(TOC_WORDS * 4))
            || !fits(p.data, p.data_size) || p.text_data > b.len() {
            return Err("Verzeichnisse des Kompilats liegen außerhalb der Datei".to_string());
        }
        for i in 0..p.text_count {
            let at = p.text_dir + i * 12;
            let (o, l) = (ru(b, at)? as usize, ru(b, at + 4)? as usize);
            if !fits(p.text_data.saturating_add(o), l) || std::str::from_utf8(&b[p.text_data + o..p.text_data + o + l]).is_err() {
                return Err(format!("Text {} des Kompilats ungültig", i));
            }
        }
        let mut last = 0u64;
        for i in 0..p.count {
            let at = p.toc + i * TOC_WORDS * 4;
            let h = ru(b, at)? as u64 | (ru(b, at + 4)? as u64) << 32;
            let (name, o, s) = (ru(b, at + 8)? as usize, ru(b, at + 12)? as usize, ru(b, at + 16)? as usize);
            if (i > 0 && h < last) || name >= p.text_count || o.checked_add(s).map(|e| e > p.data_size).unwrap_or(true)
                || o % 8 != 0 {
                return Err(format!("Inhaltsverzeichnis des Kompilats ungültig (Eintrag {})", i));
            }
            last = h;
        }
        Ok(Pack { bytes, ..p })
    }

    pub fn count(&self) -> usize {
        self.count
    }

    pub fn compiler_matches(&self) -> bool {
        self.compiler == COMPILER_ID
    }

    pub fn size(&self) -> usize {
        self.bytes.len()
    }

    // (Versatz, Länge, Art) eines Texts - in open() geprüft
    fn text(&self, i: usize) -> (&str, u32) {
        let at = self.text_dir + i * 12;
        let b = &self.bytes;
        let o = u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]]) as usize;
        let l = u32::from_le_bytes([b[at + 4], b[at + 5], b[at + 6], b[at + 7]]) as usize;
        let k = u32::from_le_bytes([b[at + 8], b[at + 9], b[at + 10], b[at + 11]]);
        (std::str::from_utf8(&b[self.text_data + o..self.text_data + o + l]).unwrap_or(""), k)
    }

    pub fn texts_of_kind(&self, kind: u32) -> Vec<String> {
        (0..self.text_count).map(|i| self.text(i)).filter(|(_, k)| *k == kind).map(|(s, _)| s.to_string()).collect()
    }

    fn toc_word(&self, i: usize, w: usize) -> u32 {
        let at = self.toc + i * TOC_WORDS * 4 + w * 4;
        u32::from_le_bytes([self.bytes[at], self.bytes[at + 1], self.bytes[at + 2], self.bytes[at + 3]])
    }

    pub fn path(&self, i: usize) -> String {
        self.text(self.toc_word(i, 2) as usize).0.to_string()
    }

    // Eintrag eines Pfads (Groß / klein und \ / egal) durch Halbieren im Inhaltsverzeichnis
    pub fn find(&self, path: &str) -> Option<usize> {
        let h = path_hash(path);
        let norm = norm_path(path);
        let (mut lo, mut hi) = (0usize, self.count);
        while lo < hi {
            let mid = (lo + hi) / 2;
            let mh = self.toc_word(mid, 0) as u64 | (self.toc_word(mid, 1) as u64) << 32;
            if mh < h {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        let mut i = lo;
        while i < self.count && (self.toc_word(i, 0) as u64 | (self.toc_word(i, 1) as u64) << 32) == h {
            if norm_path(&self.path(i)) == norm {
                return Some(i);
            }
            i += 1;
        }
        None
    }

    // Programm eines Eintrags aus seinem festen Block (Grenzen geprüft)
    pub fn program(&self, i: usize) -> Result<Program, String> {
        if i >= self.count {
            return Err(format!("Eintrag {} gibt es nicht", i));
        }
        let start = self.data + self.toc_word(i, 3) as usize;
        let end = start + self.toc_word(i, 4) as usize;
        if end - start < GFX_HEAD * 4 {
            return Err("GFX-Block zu kurz".to_string());
        }
        let mut r = R { b: &self.bytes[..end], at: start };
        let n = r.u()? as usize;
        let mut p = Program { head_flags: r.u()?, ..Default::default() };
        let h: [f32; 6] = r.fa()?;
        p.global_loop = h[0];
        p.play_speed = h[1];
        p.default_alpha = h[2];
        p.default_scale = h[3];
        let mut local: HashMap<i32, i32> = HashMap::new();
        for _ in 0..n {
            let el_start = r.at;
            let kind = r.u()?;
            let words = r.u()? as usize;
            if words < EL_HEAD || el_start + words * 4 > end {
                return Err(format!("Element-Block mit {} Wörtern passt nicht", words));
            }
            if !(100..=102).contains(&kind) {
                return Err(format!("Element-Art {} kennt diese Laufzeit nicht", kind));
            }
            let mut d = Decal { kind, flags: r.u()?, priority: r.i()?, ..Default::default() };
            let tex = r.i()?;
            if tex >= 0 {
                if tex as usize >= self.text_count {
                    return Err(format!("Textur {} gibt es nicht", tex));
                }
                let next = p.textures.len() as i32;
                let li = *local.entry(tex).or_insert(next);
                if li == next {
                    p.textures.push(self.text(tex as usize).0.to_string());
                }
                d.tex = li;
            } else {
                d.tex = -1;
            }
            let t: [f32; 4] = r.fa()?;
            d.start = t[0];
            d.total = t[1];
            d.repeat = t[2];
            d.delay = t[3];
            d.kp0_color = r.fa()?;
            d.kp0_dir = r.fa()?;
            d.kp0_pos = r.fa()?;
            d.kp0_scale = r.f()?;
            let nc = r.u()? as usize;
            let no = r.u()? as usize;
            if EL_HEAD + DECAL_BODY + nc * CTRL_WORDS + no * ORBIT_WORDS != words {
                return Err("Element-Block hat eine falsche Länge".to_string());
            }
            let body: [f32; 9] = r.fa()?;
            d.width = body[0];
            d.height = body[1];
            d.org1 = body[2];
            d.org2 = body[3];
            d.tex_row = body[4];
            d.tex_col = body[5];
            d.tex_interval = body[6];
            d.speed1 = body[7];
            d.speed2 = body[8];
            d.shift = r.fa()?;
            for _ in 0..nc {
                let mut c = CtrlEntry { ty: r.u()?, blocked: r.u()? != 0, ..Default::default() };
                let t: [f32; 6] = r.fa()?;
                c.start = t[0];
                c.end = t[1];
                c.base = t[2];
                c.dur = t[3];
                c.vel = t[4];
                c.acc = t[5];
                c.a = r.fa()?;
                c.b = r.fa()?;
                for s in c.stages.iter_mut() {
                    *s = r.fa()?;
                }
                d.ctrls.push(c);
            }
            for _ in 0..no {
                let mut o = OrbitEntry { ty: r.u()?, ..Default::default() };
                let t: [f32; 6] = r.fa()?;
                o.start = t[0];
                o.end = t[1];
                o.base = t[2];
                o.dur = t[3];
                o.vel = t[4];
                o.acc = t[5];
                o.pos = r.fa()?;
                o.axis = r.fa()?;
                d.orbits.push(o);
            }
            p.decals.push(d);
        }
        Ok(p)
    }

    pub fn program_of(&self, path: &str) -> Result<Program, String> {
        match self.find(path) {
            Some(i) => self.program(i),
            None => Err(format!("{} ist nicht im Kompilat", path)),
        }
    }
}

struct R<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> R<'a> {
    fn w(&mut self) -> Result<[u8; 4], String> {
        let x = word(self.b, self.at)?;
        self.at += 4;
        Ok(x)
    }
    fn u(&mut self) -> Result<u32, String> {
        Ok(u32::from_le_bytes(self.w()?))
    }
    fn i(&mut self) -> Result<i32, String> {
        Ok(i32::from_le_bytes(self.w()?))
    }
    fn f(&mut self) -> Result<f32, String> {
        Ok(f32::from_le_bytes(self.w()?))
    }
    fn fa<const N: usize>(&mut self) -> Result<[f32; N], String> {
        let mut a = [0.0f32; N];
        for x in a.iter_mut() {
            *x = self.f()?;
        }
        Ok(a)
    }
}

// Einzelne GFX als Paket mit einem Eintrag (Pfad "") und zurück
pub fn single(p: &Program) -> Vec<u8> {
    write(&[("", p)])
}

pub fn read_single(bytes: &[u8]) -> Result<Program, String> {
    let pack = Pack::open(bytes.to_vec())?;
    if pack.count() == 0 {
        return Err("Kompilat ist leer".to_string());
    }
    pack.program(0)
}
