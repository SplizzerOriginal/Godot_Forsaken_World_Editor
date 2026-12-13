// Kompilat einer GFX (Performance-Fahrplan 3, N2 Durchstich; endgültiges Format in X1): feste Zahlenblöcke statt Text, die
// Laufzeit liest sie einmal ein. Little-Endian, alle Felder 4 Byte:
//   "FWGX", Formatversion, Anzahl Texturen, Anzahl Elemente,
//   Kopf: GlobalLoopTime (ms), PlaySpeed, DefaultAlpha, DedaultScale, Kopf-Bits (HEAD_*),
//   Texturen: je Länge + UTF-8 (auf 4 Byte aufgefüllt),
//   Elemente: je Art (100 / 101 / 102), Zeichenrang, Textur (-1 = keine), Bits (EL_*), 28 Zahlen (Zeiten, Größe, Bildfolge, Keypoint 0, Versatz),
//             Anzahl Controller, Anzahl Bahnen, Controller (CTRL_WORDS Wörter), Bahnen (ORBIT_WORDS Wörter)
// Eine unbekannte Formatversion lehnt die Laufzeit ab (kein Umbau zur Laufzeit).

pub const MAGIC: &[u8; 4] = b"FWGX";
pub const VERSION: u32 = 1;

pub const HEAD_2D_RENDER: u32 = 1; // 2DRender: ohne Tiefentest

pub const EL_BLEND_ADD: u32 = 1;
pub const EL_SRC_ONE: u32 = 2;
pub const EL_ENDLESS: u32 = 4;
pub const EL_HAS_W: u32 = 8;
pub const EL_HAS_H: u32 = 16;
pub const EL_ROT_FROM_VIEW: u32 = 32;
pub const EL_NO_SCALE_1: u32 = 64;
pub const EL_NO_SCALE_2: u32 = 128;
pub const EL_TILE: u32 = 256;
pub const EL_U_REV: u32 = 512;
pub const EL_V_REV: u32 = 1024;
pub const EL_UV_EXCHG: u32 = 2048;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct CtrlEntry {
    pub ty: u32,
    pub blocked: bool, // 100 / 104: ein Pfad (110) im selben Keypoint
    pub start: f32,    // s
    pub end: f32,      // s, -1 = offen
    pub base: f32,     // Beginn des Keypoints in s
    pub dur: f32,      // Dauer des Keypoints in s, -1 = endlos
    pub vel: f32,
    pub acc: f32,
    pub a: [f32; 4],
    pub b: [f32; 4],
    pub stages: [[f32; 4]; 6], // 108 Farben / 111 Scale (x)
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct OrbitEntry {
    pub ty: u32, // 102 (dreht auch die Fläche) / 103
    pub start: f32,
    pub end: f32,
    pub base: f32,
    pub dur: f32,
    pub vel: f32,
    pub acc: f32,
    pub pos: [f32; 3],
    pub axis: [f32; 3],
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Decal {
    pub kind: u32,
    pub priority: i32,
    pub tex: i32,
    pub flags: u32,
    pub start: f32, // ms
    pub total: f32, // ms
    pub repeat: f32,
    pub delay: f32,
    pub width: f32,
    pub height: f32,
    pub org1: f32,
    pub org2: f32,
    pub tex_row: f32,
    pub tex_col: f32,
    pub tex_interval: f32,
    pub speed1: f32,
    pub speed2: f32,
    pub kp0_color: [f32; 4],
    pub kp0_dir: [f32; 4],
    pub kp0_pos: [f32; 3],
    pub kp0_scale: f32,
    pub shift: [f32; 3], // Versatz der Fläche (Knoten-Aufbau: Elementnummer * 1 mm entlang der Blickrichtung)
    pub ctrls: Vec<CtrlEntry>,
    pub orbits: Vec<OrbitEntry>,
}

impl Decal {
    pub fn has(&self, bit: u32) -> bool {
        self.flags & bit != 0
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Program {
    pub global_loop: f32,
    pub play_speed: f32,
    pub default_alpha: f32,
    pub default_scale: f32,
    pub head_flags: u32,
    pub textures: Vec<String>,
    pub decals: Vec<Decal>,
}

impl Program {
    // Ende eines Durchlaufs in GFX-ms (spätestes Ende der nicht endlosen Elemente, sonst GlobalLoopTime)
    pub fn length_ms(&self) -> f32 {
        let mut end = 0.0f32;
        for d in &self.decals {
            if !d.has(EL_ENDLESS) {
                end = end.max(d.total);
            }
        }
        if end > 0.0 {
            end
        } else {
            self.global_loop
        }
    }
}

const EL_MIN_WORDS: usize = 4 + 28 + 2; // Kopf, Zahlen, zwei Anzahlen
const CTRL_WORDS: usize = 8 + 4 + 4 + 24;
const ORBIT_WORDS: usize = 7 + 3 + 3;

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
}

pub fn write(p: &Program) -> Vec<u8> {
    let mut w = W(Vec::with_capacity(1024));
    w.0.extend_from_slice(MAGIC);
    w.u(VERSION);
    w.u(p.textures.len() as u32);
    w.u(p.decals.len() as u32);
    w.fs(&[p.global_loop, p.play_speed, p.default_alpha, p.default_scale]);
    w.u(p.head_flags);
    for t in &p.textures {
        let b = t.as_bytes();
        w.u(b.len() as u32);
        w.0.extend_from_slice(b);
        while w.0.len() % 4 != 0 {
            w.0.push(0);
        }
    }
    for d in &p.decals {
        w.u(d.kind);
        w.i(d.priority);
        w.i(d.tex);
        w.u(d.flags);
        w.fs(&[d.start, d.total, d.repeat, d.delay, d.width, d.height, d.org1, d.org2, d.tex_row, d.tex_col,
            d.tex_interval, d.speed1, d.speed2]);
        w.fs(&d.kp0_color);
        w.fs(&d.kp0_dir);
        w.fs(&d.kp0_pos);
        w.f(d.kp0_scale);
        w.fs(&d.shift);
        w.u(d.ctrls.len() as u32);
        w.u(d.orbits.len() as u32);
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
    }
    w.0
}

struct R<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> R<'a> {
    fn word(&mut self) -> Result<[u8; 4], String> {
        if self.at + 4 > self.b.len() {
            return Err(format!("Kompilat zu kurz (Byte {})", self.at));
        }
        let mut x = [0u8; 4];
        x.copy_from_slice(&self.b[self.at..self.at + 4]);
        self.at += 4;
        Ok(x)
    }
    fn u(&mut self) -> Result<u32, String> {
        Ok(u32::from_le_bytes(self.word()?))
    }
    fn i(&mut self) -> Result<i32, String> {
        Ok(i32::from_le_bytes(self.word()?))
    }
    fn f(&mut self) -> Result<f32, String> {
        Ok(f32::from_le_bytes(self.word()?))
    }
    fn fa<const N: usize>(&mut self) -> Result<[f32; N], String> {
        let mut a = [0.0f32; N];
        for x in a.iter_mut() {
            *x = self.f()?;
        }
        Ok(a)
    }
    fn count(&mut self, words_each: usize) -> Result<usize, String> {
        let n = self.u()? as usize;
        if n.saturating_mul(words_each * 4) > self.b.len() {
            return Err(format!("unsinnige Anzahl {} im Kompilat", n));
        }
        Ok(n)
    }
}

pub fn read(b: &[u8]) -> Result<Program, String> {
    if b.len() < 8 || &b[0..4] != MAGIC {
        return Err("kein GFX-Kompilat (Kennung FWGX fehlt)".to_string());
    }
    let mut r = R { b, at: 4 };
    let ver = r.u()?;
    if ver != VERSION {
        return Err(format!("Formatversion {} unbekannt (Laufzeit kennt {}) - GFX neu exportieren", ver, VERSION));
    }
    let tex_n = r.count(1)?;
    let el_n = r.count(EL_MIN_WORDS)?;
    let mut p = Program {
        global_loop: r.f()?,
        play_speed: r.f()?,
        default_alpha: r.f()?,
        default_scale: r.f()?,
        head_flags: r.u()?,
        ..Default::default()
    };
    for _ in 0..tex_n {
        let len = r.u()? as usize;
        if r.at + len > b.len() {
            return Err("Texturname reicht über das Ende".to_string());
        }
        p.textures.push(String::from_utf8_lossy(&b[r.at..r.at + len]).into_owned());
        r.at += (len + 3) / 4 * 4;
    }
    for _ in 0..el_n {
        let mut d = Decal {
            kind: r.u()?,
            priority: r.i()?,
            tex: r.i()?,
            flags: r.u()?,
            ..Default::default()
        };
        let f: [f32; 13] = r.fa()?;
        d.start = f[0];
        d.total = f[1];
        d.repeat = f[2];
        d.delay = f[3];
        d.width = f[4];
        d.height = f[5];
        d.org1 = f[6];
        d.org2 = f[7];
        d.tex_row = f[8];
        d.tex_col = f[9];
        d.tex_interval = f[10];
        d.speed1 = f[11];
        d.speed2 = f[12];
        d.kp0_color = r.fa()?;
        d.kp0_dir = r.fa()?;
        d.kp0_pos = r.fa()?;
        d.kp0_scale = r.f()?;
        d.shift = r.fa()?;
        let nc = r.count(CTRL_WORDS)?;
        let no = r.count(ORBIT_WORDS)?;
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
    if r.at != b.len() {
        return Err(format!("{} Byte zu viel im Kompilat", b.len() - r.at));
    }
    Ok(p)
}
