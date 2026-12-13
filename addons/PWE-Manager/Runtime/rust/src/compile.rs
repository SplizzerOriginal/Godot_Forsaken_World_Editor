// Übersetzer .gfx-Text -> Kompilat (Performance-Fahrplan 3, N2 Durchstich: nur Decals 100 / 101 / 102).
// Rechnet die Werte genau so aus den Daten wie der Knoten-Aufbau create_id_100.gd / create_id_101.gd mit dem Universal-
// Shader (gfx_universal_decal.gd _pack): Zeiten des Elements, GlobalLoopTime des Kopfs, Keypoint 0 als Grundzustand, die
// CtrlMethods aller Keypoints mit Beginn und Dauer ihres Keypoints, die Bahnen 102 / 103 getrennt.
// Was die native Laufzeit noch nicht kann, steht in problems - die GFX bleibt dann Knoten-Szene (Fahrplan C2). notes nennt,
// was wie bei den Knoten bewusst nicht zählt.

use crate::program::*;
use crate::text::{self, Block, Ctrl, Element, GfxText};

pub struct Compiled {
    pub program: Program,
    pub problems: Vec<String>,
    pub notes: Vec<String>,
}

const CTRL_TYPES: [i32; 10] = [100, 101, 104, 105, 106, 107, 108, 109, 110, 111]; // Liste in create_id_100.gd
const LAYER_RANK: [(i32, i32); 9] = [(0, 0), (1, -1), (2, 1), (3, -2), (4, 2), (5, -3), (6, 3), (7, -4), (8, 4)];
const ORDER_STEP: i32 = 25;
const PRIORITY_MIN: i32 = -128; // Material.RENDER_PRIORITY_MIN (Warp)
const PRIORITY_MAX: i32 = 127;

fn f(b: &Block, key: &str, def: f32) -> f32 {
    b.get(key).map(text::to_float).unwrap_or(def)
}

fn bit(cond: bool, b: u32) -> u32 {
    if cond {
        b
    } else {
        0
    }
}

// Zeiten eines Elements wie _create_sprite_with_shader / _get_max_time_for_header: (Start, Ende ohne Ersatz, endlos)
fn element_times(e: &Element) -> (f32, f32, bool) {
    let start = f(&e.data, "StartTime", 0.0);
    let mut total = start;
    let mut endless = false;
    for kp in &e.keypoints {
        if let Some(ts) = kp.data.get("TimeSpan") {
            let ts = text::to_float(ts);
            if ts == -1.0 {
                endless = true;
            } else if ts > 0.0 {
                total += ts;
            }
        }
    }
    (start, total, endless)
}

pub fn compile(src: &str) -> Compiled {
    let gfx = text::parse(src);
    compile_parsed(&gfx)
}

pub fn compile_parsed(gfx: &GfxText) -> Compiled {
    let mut problems: Vec<String> = Vec::new();
    let mut notes: Vec<String> = Vec::new();
    let h = &gfx.header;
    let mut p = Program {
        play_speed: f(h, "PlaySpeed", 1.0),
        default_alpha: f(h, "DefaultAlpha", 1.0),
        default_scale: f(h, "DedaultScale", 1.0),
        head_flags: bit(h.get("2DRender").map(text::to_bool).unwrap_or(false), HEAD_2D_RENDER),
        ..Default::default()
    };
    for (key, what) in [("FaceToViewer", "zur Kamera drehen"), ("FadeByDist", "Ausblenden nach Abstand"),
        ("ShakeCam", "Kamerawackeln"), ("NoChangeDir", "feste Richtung")] {
        if h.get(key).map(|v| text::to_int(v) != 0).unwrap_or(false) {
            problems.push(format!("Kopf: {} ({}) noch nicht nativ", key, what));
        }
    }
    if gfx.elements.is_empty() {
        problems.push("keine Elemente".to_string());
    }

    // GlobalLoopTime: längstes nicht endloses Element aller Elemente der Datei
    let mut loop_ms = 0.0f32;
    for e in &gfx.elements {
        let (_, total, endless) = element_times(e);
        if !endless && total > loop_ms {
            loop_ms = total;
        }
    }
    p.global_loop = if loop_ms <= 0.0 { 3000.0 } else { loop_ms };

    for (idx, e) in gfx.elements.iter().enumerate() {
        let name = e.data.get("Name").unwrap_or("").to_string();
        let label = format!("Element {} ({}, {})", idx + 1, e.id, name);
        if !(100..=102).contains(&e.id) {
            problems.push(format!("{}: Element-Art {} noch nicht nativ", label, e.id));
            continue;
        }
        match compile_decal(e, idx, &mut p, &label, &mut problems, &mut notes) {
            Some(d) => p.decals.push(d),
            None => {}
        }
    }
    Compiled { program: p, problems, notes }
}

fn compile_decal(e: &Element, idx: usize, p: &mut Program, label: &str, problems: &mut Vec<String>,
    notes: &mut Vec<String>) -> Option<Decal> {
    let d0 = &e.data;
    let n_before = problems.len();
    let truthy = |k: &str| d0.get(k).map(text::to_bool).unwrap_or(false);
    if truthy("Warp") {
        problems.push(format!("{}: Warp (Hitzeflimmern) noch nicht nativ", label));
    }
    if truthy("MatchSurface") {
        problems.push(format!("{}: MatchSurface (auf dem Boden) noch nicht nativ", label));
    }
    if d0.get("BindEle").map(|v| !v.is_empty()).unwrap_or(false) {
        problems.push(format!("{}: BindEle (Zeit eines anderen Elements) noch nicht nativ", label));
    }
    if d0.get("ShaderFile").map(|v| !v.is_empty()).unwrap_or(false) || !e.ps_consts.is_empty() {
        problems.push(format!("{}: Pixel-Shader (ShaderFile / PSConst) noch nicht nativ", label));
    }
    if !d0.has("Width") || !d0.has("Height") {
        problems.push(format!("{}: ohne Width / Height (Größe aus der Textur) noch nicht nativ", label));
    }
    if !e.affectors.is_empty() || !e.loose_ctrls.is_empty() {
        problems.push(format!("{}: Affektoren / CtrlMethods ohne Keypoint noch nicht nativ", label));
    }
    if truthy("IsDummy") {
        // Dummy-Elemente zeichnet Angelica nur als Kopien an Partikeln (create_id_200.gd build_elements blendet sie aus)
        notes.push(format!("{}: IsDummy - nicht gezeichnet", label));
        return None;
    }
    let ctrls: Vec<&Ctrl> = e.all_ctrls();
    for c in &ctrls {
        if c.ctype == 110 {
            problems.push(format!("{}: CtrlType 110 (Pfad) noch nicht nativ", label));
        } else if !CTRL_TYPES.contains(&c.ctype) && c.ctype != 102 && c.ctype != 103 {
            notes.push(format!("{}: CtrlType {} wird wie bei den Knoten nicht ausgewertet", label, c.ctype));
        }
    }
    if e.keypoints.len() > 1 {
        notes.push(format!("{}: {} Keypoints - wie bei den Knoten zählt Keypoint 0 als Grundzustand, die übrigen nur mit ihren CtrlMethods",
            label, e.keypoints.len()));
    }
    if problems.len() > n_before {
        return None;
    }

    let (start, total0, endless) = element_times(e);
    let total = if total0 <= start && !endless { start + 3000.0 } else { total0 };

    // Mischen: DestBlend 2 / 4 = additiv, SrcBlend 2 (ONE) zählt Alpha nicht (gfx_parser.gd apply_src_blend)
    let dest = d0.get("DestBlend").unwrap_or("");
    let blend_add = dest == "2" || dest == "4";
    let src_one = d0.get("SrcBlend").unwrap_or("5").trim() == "2";

    // Zeichenrang wie gfx_parser.gd element_priority: Ebene * 25 + Platz in der Datei
    let layer = d0.get("RenderLayer").map(|v| text::to_int(v) as i32).unwrap_or(0);
    let rank = LAYER_RANK.iter().find(|(l, _)| *l == layer).map(|(_, r)| *r).unwrap_or(0);
    let priority = (rank * ORDER_STEP + (idx as i32).clamp(0, ORDER_STEP - 1)).clamp(PRIORITY_MIN + 1, PRIORITY_MAX);

    let tex = match d0.get("TexFile") {
        Some(t) if !t.is_empty() => {
            let t = t.to_string();
            match p.textures.iter().position(|x| *x == t) {
                Some(i) => i as i32,
                None => {
                    p.textures.push(t);
                    (p.textures.len() - 1) as i32
                }
            }
        }
        _ => -1,
    };

    let mut d = Decal {
        kind: e.id as u32,
        priority,
        tex,
        flags: bit(blend_add, EL_BLEND_ADD)
            | bit(src_one, EL_SRC_ONE)
            | bit(endless, EL_ENDLESS)
            | bit(d0.has("Width"), EL_HAS_W)
            | bit(d0.has("Height"), EL_HAS_H)
            | bit(truthy("RotFromView"), EL_ROT_FROM_VIEW)
            | bit(d0.nth("NoScale", 0).map(text::to_bool).unwrap_or(false), EL_NO_SCALE_1)
            | bit(d0.nth("NoScale", 1).map(text::to_bool).unwrap_or(false), EL_NO_SCALE_2)
            | bit(truthy("TileMode"), EL_TILE)
            | bit(truthy("UReverse"), EL_U_REV)
            | bit(truthy("VReverse"), EL_V_REV)
            | bit(truthy("UVExchg"), EL_UV_EXCHG)
            | bit(d0.has("CanDoFadeOut") && !truthy("CanDoFadeOut"), EL_NO_FADE)
            | bit(total0 <= start && !endless, EL_ZERO_SPAN),
        start,
        total,
        // fehlende Hauptparameter: GLSL-Standard 0 (Universal-Shader ohne Ersatzwert)
        repeat: d0.get("RepeatCount").map(|v| text::to_int(v) as f32).unwrap_or(0.0),
        delay: d0.get("RepeatDelay").map(|v| text::to_int(v) as f32).unwrap_or(0.0),
        width: f(d0, "Width", 0.0),
        height: f(d0, "Height", 0.0),
        org1: d0.nth("OrgPt", 0).map(text::to_float).unwrap_or(0.5),
        org2: d0.nth("OrgPt", 1).map(text::to_float).unwrap_or(0.5),
        tex_row: d0.get("TexRow").map(|v| text::to_int(v) as f32).unwrap_or(0.0),
        tex_col: d0.get("TexCol").map(|v| text::to_int(v) as f32).unwrap_or(0.0),
        tex_interval: d0.get("TexInterval").map(|v| text::to_int(v) as f32).unwrap_or(50.0),
        speed1: d0.nth("TexSpeed", 0).map(text::to_float).unwrap_or(0.0),
        speed2: d0.nth("TexSpeed", 1).map(text::to_float).unwrap_or(0.0),
        kp0_color: [1.0, 1.0, 1.0, 1.0],
        kp0_dir: [0.0, 0.0, 0.0, 1.0],
        kp0_pos: [0.0; 3],
        kp0_scale: 1.0,
        ..Default::default()
    };
    if let Some(kp0) = e.keypoints.first() {
        let k = &kp0.data;
        if let Some(v) = k.get("Color") {
            d.kp0_color = text::argb_int(v);
        }
        if let Some(v) = k.get("Direction") {
            d.kp0_dir = text::to_vec::<4>(v);
        }
        if let Some(v) = k.get("Position") {
            d.kp0_pos = text::to_vec::<3>(v);
        }
        if let Some(v) = k.get("Scale") {
            d.kp0_scale = text::to_float(v);
        }
    }

    // Versatz wie create_id_100.gd am Ende: jede Fläche um Elementnummer * 0,001 entlang ihrer Blickrichtung (Richtung von
    // Keypoint 0 auf +Z; gegen Flimmern gleich liegender Flächen), auch die zweite Fläche des Kreuzes
    let q = d.kp0_dir;
    let len2 = q.iter().map(|v| v * v).sum::<f32>();
    let face = if e.keypoints.first().map(|k| k.data.has("Direction")).unwrap_or(false) && (len2 - 1.0).abs() <= 0.00001 {
        crate::eval::qrot_pub(q, [0.0, 0.0, 1.0])
    } else {
        [0.0, 0.0, 1.0]
    };
    let fl = (face[0] * face[0] + face[1] * face[1] + face[2] * face[2]).sqrt();
    let n = (idx + 1) as f32 * 0.001;
    if fl > 0.0 {
        d.shift = [face[0] / fl * n, face[1] / fl * n, face[2] / fl * n];
    }

    // Beginn / Dauer des Keypoints je CtrlMethod (Zählung über CtrlMethodCount wie create_id_100.gd)
    let mut kp_of: Vec<(f32, f32)> = Vec::new();
    let mut cur = 0.0f32;
    for kp in &e.keypoints {
        let ts = kp.data.get("TimeSpan").map(text::to_float).unwrap_or(0.0);
        let ts_sec = if ts != -1.0 { ts * 0.001 } else { -1.0 };
        let n = kp.data.get("CtrlMethodCount").map(text::to_int).unwrap_or(0).max(0);
        for _ in 0..n {
            kp_of.push((cur, ts_sec));
        }
        if ts > 0.0 {
            cur += ts_sec;
        }
    }
    let path_bases: Vec<f32> = ctrls.iter().enumerate().filter(|(_, c)| c.ctype == 110)
        .map(|(i, _)| kp_of.get(i).map(|x| x.0).unwrap_or(0.0)).collect();

    for (i, c) in ctrls.iter().enumerate() {
        let (base, dur) = kp_of.get(i).copied().unwrap_or((0.0, -1.0));
        let b = &c.data;
        let g = |k: &str| f(b, k, 0.0);
        if c.ctype == 102 || c.ctype == 103 {
            d.orbits.push(OrbitEntry {
                ty: c.ctype as u32,
                start: g("StartTime"),
                end: g("EndTime"),
                base,
                dur,
                vel: g("Vel"),
                acc: g("Acc"),
                pos: b.get("Pos").map(text::to_vec::<3>).unwrap_or([0.0; 3]),
                axis: b.get("Axis").map(text::to_vec::<3>).unwrap_or([0.0; 3]),
            });
            continue;
        }
        if !CTRL_TYPES.contains(&c.ctype) {
            continue;
        }
        let mut en = CtrlEntry {
            ty: c.ctype as u32,
            blocked: path_bases.contains(&base),
            start: g("StartTime"),
            end: g("EndTime"),
            base,
            dur,
            vel: g("Vel"),
            acc: g("Acc"),
            ..Default::default()
        };
        let v3 = |k: &str| {
            let v = b.get(k).map(text::to_vec::<3>).unwrap_or([0.0; 3]);
            [v[0], v[1], v[2], 0.0]
        };
        let color = |k: &str| b.get(k).map(text::argb_int).unwrap_or([0.0, 0.0, 0.0, 1.0]);
        match c.ctype {
            100 => en.a = v3("Dir"),
            104 => en.a = v3("Pos"),
            105 => {
                // ColorDelta "A, R, G, B" -> Color(r, g, b, a) (gfx_ctrl_105.gd), der Shader liest vec4(r, g, a, b)
                let parts: Vec<f32> = b.get("ColorDelta").unwrap_or("").split(',').map(text::to_float).collect();
                let c4 = if parts.len() >= 4 {
                    [parts[1] / 255.0, parts[2] / 255.0, parts[3] / 255.0, parts[0] / 255.0]
                } else {
                    [0.0, 0.0, 0.0, 1.0]
                };
                en.a = c4;
            }
            106 => en.a = v3("ScaleChage"),
            107 => {
                en.a = color("BaseColor");
                en.b = [g("Amplitude"), g("WaveLen"), g("Persistence"), b.get("OctaveNum").map(|v| text::to_int(v) as f32).unwrap_or(0.0)];
            }
            109 => {
                en.b = [g("Amplitude"), g("WaveLen"), g("Persistence"), b.get("OctaveNum").map(|v| text::to_int(v) as f32).unwrap_or(0.0)];
            }
            108 | 111 => {
                en.a = [b.nth("TimeSpan", 0), b.nth("TimeSpan", 1), b.nth("TimeSpan", 2), b.nth("TimeSpan", 3)]
                    .map(|v| v.map(text::to_float).unwrap_or(0.0));
                en.b = [b.nth("TimeSpan", 4).map(text::to_float).unwrap_or(0.0),
                    b.get("Count").map(|v| text::to_int(v) as f32).unwrap_or(0.0), 0.0, 0.0];
                let key = if c.ctype == 108 { "Color" } else { "Scale" };
                for s in 0..6 {
                    en.stages[s] = match b.nth(key, s) {
                        Some(v) if c.ctype == 108 => text::argb_int(v),
                        Some(v) => [text::to_float(v), 0.0, 0.0, 0.0],
                        None if c.ctype == 108 => [0.0, 0.0, 0.0, 1.0],
                        None => [0.0; 4],
                    };
                }
            }
            _ => {}
        }
        d.ctrls.push(en);
    }
    Some(d)
}
