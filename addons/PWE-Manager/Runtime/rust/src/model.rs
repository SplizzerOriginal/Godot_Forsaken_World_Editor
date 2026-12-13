// Verlustfreies GFX-Datenmodell für GDScript (Performance-Fahrplan 3, E1): text.rs -> Dictionary, wie es die Werkbank (E3)
// zeigt und bearbeitet und der Schreiber (E2) wieder zu Text macht. Aufbau (alles in der Reihenfolge der Datei):
//   {"version": MOXTVersion, "header": [Zeile...], "elements": [Element...], "refs": {...}}
//   Zeile    {"k": Schlüssel, "v": Wert}; k == "" -> Rohzeile (z.B. Gitter-Daten) in v
//   Element  {"id": GFXELEMENTID, "name": Name, "lines": [Zeile oder Block...]}
//   Block    {"block": Art, "items": [...]} direkt nach seiner Zählzeile (PSConstCount, AffectorCount, KEYPOINTCOUNT,
//            CtrlMethodCount, GridAnimationLines):
//            "keypoints"  items = [{"lines": [Zeile...] (bis einschließlich CtrlMethodCount), "ctrls": [Ctrl...]}]
//            "affectors", "ctrls" (CtrlMethods ohne Keypoint)  items = [Ctrl...]
//            "ps"         items = [{"lines": [Zeile...], "targets": [{"lines": [Zeile...]}]}]
//            "grid"       items = [Rohzeile...]
//   Ctrl     {"type": CtrlType, "lines": [Zeile...] (mit der Zeile CtrlType)}
//   refs     Dateien, auf die die GFX verweist, je Art einmal in der Reihenfolge des Vorkommens: textures (TexFile,
//            ShaderTex), shaders (ShaderFile), gfx (GfxPath, Container 200), models (ModelPath, RefModel), sounds (Path),
//            ecm (ECMPath)

use godot::prelude::*;

use crate::player::put;
use crate::text::{Block, Ctrl, Element, GfxText, Kv, Slot};

fn line(kv: &Kv) -> VarDictionary {
    let mut d = VarDictionary::new();
    put(&mut d, "k", GString::from(&kv.key));
    put(&mut d, "v", GString::from(&kv.val));
    d
}

fn lines(b: &Block) -> VarArray {
    let mut a = VarArray::new();
    for kv in &b.kv {
        a.push(&line(kv).to_variant());
    }
    a
}

fn ctrl(c: &Ctrl) -> VarDictionary {
    let mut d = VarDictionary::new();
    put(&mut d, "type", c.ctype as i64);
    put(&mut d, "lines", lines(&c.data));
    d
}

fn ctrls(list: &[Ctrl]) -> VarArray {
    let mut a = VarArray::new();
    for c in list {
        a.push(&ctrl(c).to_variant());
    }
    a
}

fn block(kind: &str, items: VarArray) -> VarDictionary {
    let mut d = VarDictionary::new();
    put(&mut d, "block", GString::from(kind));
    put(&mut d, "items", items);
    d
}

fn element(e: &Element) -> VarDictionary {
    let mut out = VarArray::new();
    for slot in &e.order {
        let v = match slot {
            Slot::Kv(i) => line(&e.data.kv[*i]),
            Slot::Ps(a, b) => {
                let mut items = VarArray::new();
                for ps in &e.ps_consts[*a..*b] {
                    let mut d = VarDictionary::new();
                    put(&mut d, "lines", lines(&ps.data));
                    let mut ts = VarArray::new();
                    for t in &ps.targets {
                        let mut td = VarDictionary::new();
                        put(&mut td, "lines", lines(&t.data));
                        ts.push(&td.to_variant());
                    }
                    put(&mut d, "targets", ts);
                    items.push(&d.to_variant());
                }
                block("ps", items)
            }
            Slot::Affectors(a, b) => block("affectors", ctrls(&e.affectors[*a..*b])),
            Slot::KeyPoints(a, b) => {
                let mut items = VarArray::new();
                for kp in &e.keypoints[*a..*b] {
                    let mut d = VarDictionary::new();
                    put(&mut d, "lines", lines(&kp.data));
                    put(&mut d, "ctrls", ctrls(&kp.ctrls));
                    items.push(&d.to_variant());
                }
                block("keypoints", items)
            }
            Slot::Ctrls(a, b) => block("ctrls", ctrls(&e.loose_ctrls[*a..*b])),
            Slot::Grid(a, b) => {
                let mut items = VarArray::new();
                for g in &e.grid_lines[*a..*b] {
                    items.push(&GString::from(g).to_variant());
                }
                block("grid", items)
            }
        };
        out.push(&v.to_variant());
    }
    let mut d = VarDictionary::new();
    put(&mut d, "id", e.id as i64);
    put(&mut d, "name", GString::from(e.data.get("Name").unwrap_or("")));
    put(&mut d, "lines", out);
    d
}

// Verweise: Schlüssel -> Art (die Endung entscheidet bei Path: nur Klänge)
const REF_KEYS: [(&str, &str); 7] = [("TexFile", "textures"), ("ShaderTex", "textures"), ("ShaderFile", "shaders"),
    ("GfxPath", "gfx"), ("ModelPath", "models"), ("RefModel", "models"), ("ECMPath", "ecm")];
const REF_KINDS: [&str; 6] = ["textures", "shaders", "gfx", "models", "sounds", "ecm"];

pub fn refs(g: &GfxText) -> Vec<(&'static str, Vec<String>)> {
    let mut out: Vec<(&'static str, Vec<String>)> = REF_KINDS.iter().map(|k| (*k, Vec::new())).collect();
    let mut add = |kind: &str, v: &str| {
        if v.is_empty() {
            return;
        }
        if let Some(slot) = out.iter_mut().find(|(k, _)| *k == kind) {
            if !slot.1.iter().any(|x| x == v) {
                slot.1.push(v.to_string());
            }
        }
    };
    let visit = |b: &Block, add: &mut dyn FnMut(&str, &str)| {
        for kv in &b.kv {
            if let Some((_, kind)) = REF_KEYS.iter().find(|(k, _)| *k == kv.key) {
                add(kind, &kv.val);
            } else if kv.key == "Path" && kv.val.to_lowercase().ends_with(".wav") {
                add("sounds", &kv.val);
            }
        }
    };
    for e in &g.elements {
        visit(&e.data, &mut add);
        for c in e.affectors.iter().chain(e.loose_ctrls.iter()) {
            visit(&c.data, &mut add);
        }
        for kp in &e.keypoints {
            visit(&kp.data, &mut add);
            for c in &kp.ctrls {
                visit(&c.data, &mut add);
            }
        }
    }
    out
}

pub fn to_dictionary(g: &GfxText) -> VarDictionary {
    let mut d = VarDictionary::new();
    put(&mut d, "version", g.header.get("MOXTVersion").map(crate::text::to_int).unwrap_or(0));
    put(&mut d, "header", lines(&g.header));
    let mut els = VarArray::new();
    for e in &g.elements {
        els.push(&element(e).to_variant());
    }
    put(&mut d, "elements", els);
    let mut r = VarDictionary::new();
    for (kind, list) in refs(g) {
        put(&mut r, kind, list.iter().map(GString::from).collect::<PackedStringArray>());
    }
    put(&mut d, "refs", r);
    d
}

// ---- Dictionary -> Modell (E2): Gegenstück zu to_dictionary, für write_gfx / compile_model ----

fn d_get(d: &VarDictionary, key: &str) -> Option<Variant> {
    d.get(&key.to_variant())
}

fn d_arr(d: &VarDictionary, key: &str, at: &str) -> Result<VarArray, String> {
    d_get(d, key).ok_or_else(|| format!("{}: \"{}\" fehlt", at, key))?.try_to::<VarArray>()
        .map_err(|_| format!("{}: \"{}\" ist keine Liste", at, key))
}

fn as_dict(v: &Variant, at: &str) -> Result<VarDictionary, String> {
    v.try_to::<VarDictionary>().map_err(|_| format!("{}: Eintrag ist kein Dictionary", at))
}

fn v_str(v: Option<Variant>) -> String {
    match v {
        Some(v) => match v.try_to::<GString>() {
            Ok(s) => s.to_string(),
            Err(_) => v.to_string(),
        },
        None => String::new(),
    }
}

fn kv_of(d: &VarDictionary) -> Kv {
    Kv { key: v_str(d_get(d, "k")), val: v_str(d_get(d, "v")) }
}

fn block_of(list: &VarArray, at: &str) -> Result<Block, String> {
    let mut b = Block::default();
    for v in list.iter_shared() {
        b.kv.push(kv_of(&as_dict(&v, at)?));
    }
    Ok(b)
}

fn ctrl_of(v: &Variant, at: &str) -> Result<Ctrl, String> {
    let d = as_dict(v, at)?;
    let data = block_of(&d_arr(&d, "lines", at)?, at)?;
    let ctype = match d_get(&d, "type") {
        Some(t) => t.try_to::<i64>().unwrap_or(0) as i32,
        None => data.get("CtrlType").map(|s| crate::text::to_int(s) as i32).unwrap_or(0),
    };
    Ok(Ctrl { ctype, data })
}

pub fn from_dictionary(m: &VarDictionary) -> Result<GfxText, String> {
    use crate::text::{KeyPoint, PsConst, PsTarget};
    let mut g = GfxText { header: block_of(&d_arr(m, "header", "Kopf")?, "Kopf")?, ..Default::default() };
    for (ei, ev) in d_arr(m, "elements", "Modell")?.iter_shared().enumerate() {
        let at = format!("Element {}", ei + 1);
        let ed = as_dict(&ev, &at)?;
        let mut e = Element { id: d_get(&ed, "id").and_then(|v| v.try_to::<i64>().ok()).unwrap_or(-1) as i32, ..Default::default() };
        for entry in d_arr(&ed, "lines", &at)?.iter_shared() {
            let x = as_dict(&entry, &at)?;
            let Some(kind) = d_get(&x, "block") else {
                e.data.kv.push(kv_of(&x));
                e.order.push(Slot::Kv(e.data.kv.len() - 1));
                continue;
            };
            let kind = v_str(Some(kind));
            let items = d_arr(&x, "items", &at)?;
            match kind.as_str() {
                "keypoints" => {
                    let from = e.keypoints.len();
                    for it in items.iter_shared() {
                        let kd = as_dict(&it, &at)?;
                        let mut kp = KeyPoint { data: block_of(&d_arr(&kd, "lines", &at)?, &at)?, ..Default::default() };
                        for c in d_arr(&kd, "ctrls", &at)?.iter_shared() {
                            kp.ctrls.push(ctrl_of(&c, &at)?);
                        }
                        e.keypoints.push(kp);
                    }
                    e.order.push(Slot::KeyPoints(from, e.keypoints.len()));
                }
                "affectors" | "ctrls" => {
                    let list: Result<Vec<Ctrl>, String> = items.iter_shared().map(|c| ctrl_of(&c, &at)).collect();
                    if kind == "affectors" {
                        let from = e.affectors.len();
                        e.affectors.extend(list?);
                        e.order.push(Slot::Affectors(from, e.affectors.len()));
                    } else {
                        let from = e.loose_ctrls.len();
                        e.loose_ctrls.extend(list?);
                        e.order.push(Slot::Ctrls(from, e.loose_ctrls.len()));
                    }
                }
                "ps" => {
                    let from = e.ps_consts.len();
                    for it in items.iter_shared() {
                        let pd = as_dict(&it, &at)?;
                        let mut ps = PsConst { data: block_of(&d_arr(&pd, "lines", &at)?, &at)?, ..Default::default() };
                        for t in d_arr(&pd, "targets", &at)?.iter_shared() {
                            let td = as_dict(&t, &at)?;
                            ps.targets.push(PsTarget { data: block_of(&d_arr(&td, "lines", &at)?, &at)? });
                        }
                        e.ps_consts.push(ps);
                    }
                    e.order.push(Slot::Ps(from, e.ps_consts.len()));
                }
                "grid" => {
                    let from = e.grid_lines.len();
                    for it in items.iter_shared() {
                        e.grid_lines.push(v_str(Some(it)));
                    }
                    e.order.push(Slot::Grid(from, e.grid_lines.len()));
                }
                other => return Err(format!("{}: unbekannter Block \"{}\"", at, other)),
            }
        }
        g.elements.push(e);
    }
    Ok(g)
}
