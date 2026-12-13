// FwGfxManager: nativer Effekt-Manager einer Welt (Performance-Fahrplan 3, C1; wie A3DGFXExMan des Originals).
// Vorlagen = unveränderliche Kompilate aus den Paketen (FwGfxPack, X1 / X2), je Pfad einmal gelesen, mit den Materialien der
// Anbindung (Runtime/fw_gfx.gd prepare). Instanzen = Zeit, Tempo, Alpha, Bindung, Ende - in festen Plätzen, angesprochen über
// eine Griffnummer (Platz + Generation: ein alter Griff trifft nie eine neue Instanz). Abspielen = Platz und gezeichnetes Netz
// aus dem Vorrat der Vorlage nehmen: kein instantiate, keine Knoten; ein Netz entsteht nur, wenn der Vorrat leer ist
// (reserve() legt ihn vorab an, z.B. im Ladebildschirm). Gezeichnet wird über den RenderingServer (eine Instanz je laufender
// GFX im Szenario der Welt), Flächen wie FwGfxPlayer (draw.rs) - gleiche Pixel. Gebündeltes Zeichnen je Material ist C3.
// Bindung (GFX_BINDING): an die Welt (fester Ort, place() z.B. für Geschosse), an einen Node3D oder an einen Knochen
// eines Skeleton3D, jeweils mit eigener Lage dazu; ist der Knoten weg, endet die GFX (wie ein Kind-Knoten mit seinem Vater),
// ist er unsichtbar (is_visible_in_tree, z.B. eine ausgeblendete Figur), wird sie nicht gezeichnet, läuft aber weiter.
// Ende: einmal abgespielt (set_once: alle Elemente nach ihrer RepeatCount fertig, A3DGFXEx::TickAnimation -> Stop),
// Lebensdauer (set_life: danach Ausblenden), Ausblenden (fade_out: löst die Bindung, die GFX bleibt stehen, läuft weiter und
// wird über ms linear durchsichtig, Elemente mit CanDoFadeOut 0 sind sofort weg - QueueFadeOutGfx) oder stop().
// Je Bild (process, Priorität PROCESS_PRIORITY: nach Figuren und Animationen) rechnet advance() alle Instanzen.

use std::collections::HashMap;

use godot::classes::rendering_server::ShadowCastingSetting;
use godot::classes::{ArrayMesh, Camera3D, INode3D, Material, Node3D, RenderingServer, Skeleton3D};
use godot::prelude::*;

use crate::draw::{self, Frame, Layout, Writer};
use crate::pack;
use crate::player::element_info;
use crate::program::{Program, NO_LOOP_MS};
use crate::FwGfxPack;

const PROCESS_PRIORITY: i32 = 100;
const NONE: i64 = -1;

struct Drawn {
    mesh: Gd<ArrayMesh>,
    inst: Rid,
    layouts: Vec<Layout>,
}

struct Template {
    path: String,
    prog: Program,
    end_ms: f32,
    materials: Option<Vec<Option<Gd<Material>>>>,
    pool: Vec<Drawn>,
    in_use: usize,
}

enum Bind {
    World,
    Node(Gd<Node3D>, Transform3D),
    Bone(Gd<Skeleton3D>, i32, Transform3D),
}

struct Inst {
    gen: u32,
    live: bool,
    tpl: usize,
    drawn: Option<Drawn>,
    time_ms: f64,
    speed: f64,
    alpha: f64,
    once: bool,
    life: f64,                  // s bis zum Ausblenden, < 0 = ohne Grenze
    life_fade: f64,             // ms Ausblenden nach der Lebensdauer
    fading: Option<(f64, f64)>, // (übrig, gesamt) in ms
    bind: Bind,
    world: Transform3D,
    shown: bool, // beim letzten Rechnen gezeichnet (nicht wegen eines unsichtbaren Knotens versteckt)
}

#[derive(GodotClass)]
#[class(tool, init, base = Node3D)]
pub struct FwGfxManager {
    base: Base<Node3D>,
    /// Kamera für die Billboards; leer = Kamera des Viewports
    #[var]
    camera: Option<Gd<Camera3D>>,
    packs: Vec<Gd<FwGfxPack>>,
    templates: Vec<Template>,
    by_hash: HashMap<u64, usize>,
    insts: Vec<Inst>,
    free_slots: Vec<usize>,
    writer: Writer,
    created: i64,
    finished: i64,
    last_usec: i64,
}

#[godot_api]
impl INode3D for FwGfxManager {
    fn ready(&mut self) {
        self.base_mut().set_process_priority(PROCESS_PRIORITY);
    }

    fn process(&mut self, delta: f64) {
        self.advance(delta);
    }

    fn exit_tree(&mut self) {
        self.release();
    }
}

#[godot_api]
impl FwGfxManager {
    /// Paket übersetzter GFX dazunehmen (Vorlagen werden erst beim ersten Gebrauch gelesen)
    #[func]
    fn add_pack(&mut self, pack: Gd<FwGfxPack>) {
        self.packs.push(pack);
    }

    /// GFX in einem der Pakete?
    #[func]
    fn has(&self, path: GString) -> bool {
        let p = path.to_string();
        self.packs.iter().any(|k| k.bind().pack.as_ref().map(|x| x.find(&p).is_some()).unwrap_or(false))
    }

    /// Vorlage hat ihre Materialien (fw_gfx.gd prepare)
    #[func]
    fn is_prepared(&mut self, path: GString) -> bool {
        self.template(&path.to_string()).map(|t| self.templates[t].materials.is_some()).unwrap_or(false)
    }

    /// Je Element, was die Anbindung für das Material braucht (wie FwGfxPlayer.element_info); leer = nicht im Paket
    #[func]
    fn element_infos(&mut self, path: GString) -> VarArray {
        let mut out = VarArray::new();
        if let Some(t) = self.template(&path.to_string()) {
            let p = &self.templates[t].prog;
            for i in 0..p.decals.len() {
                out.push(&element_info(p, i).to_variant());
            }
        }
        out
    }

    /// Materialien je Element setzen (gelten für alle Instanzen der Vorlage, auch schon gezeichnete Netze)
    #[func]
    fn set_materials(&mut self, path: GString, materials: VarArray) -> bool {
        let Some(t) = self.template(&path.to_string()) else {
            return false;
        };
        let mats: Vec<Option<Gd<Material>>> = materials.iter_shared().map(|v| v.try_to::<Gd<Material>>().ok()).collect();
        let tpl = &mut self.templates[t];
        for d in tpl.pool.iter_mut() {
            apply_materials(&mut d.mesh, &mats);
        }
        for i in self.insts.iter_mut().filter(|i| i.live && i.tpl == t) {
            if let Some(d) = i.drawn.as_mut() {
                apply_materials(&mut d.mesh, &mats);
            }
        }
        tpl.materials = Some(mats);
        true
    }

    /// Vorrat der Vorlage auf mindestens count gezeichnete Netze auffüllen (ohne laufende) -> neu angelegte
    #[func]
    fn reserve(&mut self, path: GString, count: i32) -> i32 {
        let Some(t) = self.template(&path.to_string()) else {
            return 0;
        };
        let mut made = 0;
        while (self.templates[t].pool.len() as i32) < count {
            match self.new_drawn(t) {
                Some(d) => {
                    self.templates[t].pool.push(d);
                    made += 1;
                }
                None => break,
            }
        }
        made
    }

    /// DedaultScale der Datei (die Größe rechnet der Aufrufer in die Lage, wie bei den Knoten-GFX)
    #[func]
    fn default_scale(&mut self, path: GString) -> f64 {
        self.template(&path.to_string()).map(|t| self.templates[t].prog.default_scale as f64).unwrap_or(1.0)
    }

    /// Ende beim Einmal-Abspielen in GFX-ms (vor dem Tempo), INF = endlos
    #[func]
    fn end_ms(&mut self, path: GString) -> f64 {
        self.template(&path.to_string()).map(|t| self.templates[t].end_ms as f64).unwrap_or(0.0)
    }

    /// PlaySpeed der Datei
    #[func]
    fn file_speed(&mut self, path: GString) -> f64 {
        self.template(&path.to_string()).map(|t| self.templates[t].prog.play_speed as f64).unwrap_or(1.0)
    }

    /// Länge eines Durchlaufs in ms bei Tempo 1 (GlobalLoopTime / PlaySpeed der Datei, wie gfx_data_node.gd player_length_ms)
    #[func]
    fn loop_length_ms(&mut self, path: GString) -> f64 {
        let Some(t) = self.template(&path.to_string()) else {
            return 0.0;
        };
        let p = &self.templates[t].prog;
        let lp = if p.global_loop > 0.0 { p.global_loop as f64 } else { 3000.0 };
        let speed = (p.play_speed as f64).abs();
        if speed > 0.000001 { lp / speed } else { lp }
    }

    /// GFX an einem festen Ort der Welt abspielen -> Griff, -1 = nicht im Paket / keine Welt
    #[func]
    fn play(&mut self, path: GString, xform: Transform3D) -> i64 {
        self.start(&path.to_string(), Bind::World, xform)
    }

    /// GFX an einem Knoten (folgt ihm; Lage local relativ zu ihm)
    #[func]
    fn play_on_node(&mut self, path: GString, node: Gd<Node3D>, local: Transform3D) -> i64 {
        let world = if node.is_inside_tree() { node.get_global_transform() * local } else { local };
        self.start(&path.to_string(), Bind::Node(node, local), world)
    }

    /// GFX an einem Knochen (wie BoneAttachment3D; Lage local relativ zum Knochen)
    #[func]
    fn play_on_bone(&mut self, path: GString, skeleton: Gd<Skeleton3D>, bone: i32, local: Transform3D) -> i64 {
        let world = bone_world(&skeleton, bone).map(|b| b * local).unwrap_or(local);
        self.start(&path.to_string(), Bind::Bone(skeleton, bone, local), world)
    }

    /// SetPlaySpeed (zusätzlich zu PlaySpeed der Datei)
    #[func]
    fn set_speed(&mut self, h: i64, speed: f64) {
        if let Some(i) = self.slot(h) {
            self.insts[i].speed = speed;
        }
    }

    /// SetAlpha (zusätzlich zu DefaultAlpha der Datei)
    #[func]
    fn set_alpha(&mut self, h: i64, alpha: f64) {
        if let Some(i) = self.slot(h) {
            self.insts[i].alpha = alpha;
        }
    }

    /// Einmal abspielen: fertig, wenn alle Elemente fertig sind (dann frei)
    #[func]
    fn set_once(&mut self, h: i64, once: bool) {
        if let Some(i) = self.slot(h) {
            self.insts[i].once = once;
        }
    }

    /// Nach seconds Sekunden ausblenden (fade_ms; 0 = sofort weg); seconds < 0 = ohne Grenze
    #[func]
    fn set_life(&mut self, h: i64, seconds: f64, fade_ms: f64) {
        if let Some(i) = self.slot(h) {
            self.insts[i].life = seconds;
            self.insts[i].life_fade = fade_ms;
        }
    }

    /// Fester Ort in der Welt (löst eine Bindung), z.B. je Bild für ein Geschoss
    #[func]
    fn place(&mut self, h: i64, xform: Transform3D) {
        if let Some(i) = self.slot(h) {
            self.insts[i].bind = Bind::World;
            self.insts[i].world = xform;
        }
    }

    /// Lage in der Welt beim letzten Rechnen
    #[func]
    fn placement(&self, h: i64) -> Transform3D {
        self.slot(h).map(|i| self.insts[i].world).unwrap_or(Transform3D::IDENTITY)
    }

    /// GFX-Zeit in ms (mit PlaySpeed der Datei)
    #[func]
    fn set_time(&mut self, h: i64, ms: f64) {
        if let Some(i) = self.slot(h) {
            self.insts[i].time_ms = ms;
        }
    }

    #[func]
    fn get_time(&self, h: i64) -> f64 {
        self.slot(h).map(|i| self.insts[i].time_ms).unwrap_or(-1.0)
    }

    /// Ausblenden über ms (QueueFadeOutGfx): die Bindung endet, die GFX bleibt stehen und läuft weiter; ms = 0 sofort weg,
    /// ms < 0 mit der Ausblendzeit aus set_life
    #[func]
    fn fade_out(&mut self, h: i64, ms: f64) {
        let Some(i) = self.slot(h) else {
            return;
        };
        let ms = if ms < 0.0 { self.insts[i].life_fade } else { ms };
        if ms <= 0.0 {
            self.stop_slot(i);
            return;
        }
        let inst = &mut self.insts[i];
        if inst.fading.is_none() {
            inst.bind = Bind::World;
            inst.life = -1.0;
            inst.fading = Some((ms, ms));
        }
    }

    /// Blendet die Instanz gerade aus?
    #[func]
    fn is_fading(&self, h: i64) -> bool {
        self.slot(h).map(|i| self.insts[i].fading.is_some()).unwrap_or(false)
    }

    /// Sofort beenden (Netz zurück in den Vorrat)
    #[func]
    fn stop(&mut self, h: i64) {
        if let Some(i) = self.slot(h) {
            self.stop_slot(i);
        }
    }

    /// Läuft die Instanz noch?
    #[func]
    fn alive(&self, h: i64) -> bool {
        self.slot(h).is_some()
    }

    /// Beim letzten Rechnen gezeichnet? (false: beendet oder der gebundene Knoten ist unsichtbar)
    #[func]
    fn is_shown(&self, h: i64) -> bool {
        self.slot(h).map(|i| self.insts[i].shown).unwrap_or(false)
    }

    /// Alle Instanzen um delta s weiter und zeichnen (process macht das je Bild; Tests rufen es selbst)
    #[func]
    fn advance(&mut self, delta: f64) {
        let t0 = std::time::Instant::now();
        let cam = self.camera_position();
        let mut rs = RenderingServer::singleton();
        let mut ended: Vec<usize> = Vec::new();
        for i in 0..self.insts.len() {
            let inst = &mut self.insts[i];
            if !inst.live {
                continue;
            }
            let tpl = &self.templates[inst.tpl];
            inst.time_ms += delta * 1000.0 * tpl.prog.play_speed as f64 * inst.speed;
            let mut fade = 1.0;
            if inst.life >= 0.0 {
                inst.life -= delta;
                if inst.life < 0.0 {
                    if inst.life_fade <= 0.0 {
                        ended.push(i);
                        continue;
                    }
                    inst.bind = Bind::World;
                    inst.fading = Some((inst.life_fade, inst.life_fade));
                    inst.life = -1.0;
                }
            }
            if let Some((left, total)) = inst.fading {
                let left = left - delta * 1000.0;
                if left <= 0.0 {
                    ended.push(i);
                    continue;
                }
                inst.fading = Some((left, total));
                fade = left / total;
            }
            if inst.once && inst.time_ms >= tpl.end_ms as f64 {
                ended.push(i);
                continue;
            }
            match locate(&inst.bind) {
                Some(Some(w)) => inst.world = w,
                Some(None) => {}
                None => {
                    ended.push(i); // gebundener Knoten weg
                    continue;
                }
            }
            inst.shown = bound_visible(&inst.bind);
            if !inst.shown {
                if let Some(d) = inst.drawn.as_ref() {
                    rs.instance_set_visible(d.inst, false);
                }
                continue;
            }
            if let Some(d) = inst.drawn.as_mut() {
                draw_inst(&mut rs, &mut self.writer, tpl, d, inst.time_ms, inst.once, inst.alpha * fade, inst.fading.is_some(),
                    inst.world, cam);
            }
        }
        for i in ended {
            self.finished += 1;
            self.stop_slot(i);
        }
        self.last_usec = t0.elapsed().as_micros() as i64;
    }

    /// Alle Instanzen beenden (Netze bleiben im Vorrat)
    #[func]
    fn clear(&mut self) {
        for i in 0..self.insts.len() {
            if self.insts[i].live {
                self.stop_slot(i);
            }
        }
    }

    /// Alles freigeben: Instanzen, Netze und Vorlagen (Weltwechsel, Ende; exit_tree)
    #[func]
    fn release(&mut self) {
        self.clear();
        let mut rs = RenderingServer::singleton();
        for t in self.templates.iter_mut() {
            for d in t.pool.drain(..) {
                rs.free_rid(d.inst);
            }
        }
        self.templates.clear();
        self.by_hash.clear();
        self.insts.clear();
        self.free_slots.clear();
    }

    /// Laufende Instanzen
    #[func]
    fn live_count(&self) -> i64 {
        self.insts.iter().filter(|i| i.live).count() as i64
    }

    /// Bisher angelegte Netze (Test: beim zweiten Abspielen derselben GFX keine neuen)
    #[func]
    fn meshes_created(&self) -> i64 {
        self.created
    }

    /// Netze im Vorrat (alle Vorlagen)
    #[func]
    fn pooled_count(&self) -> i64 {
        self.templates.iter().map(|t| t.pool.len() as i64).sum()
    }

    /// Von selbst beendete Instanzen (einmal abgespielt, Lebensdauer / Ausblenden um, Knoten weg)
    #[func]
    fn finished_count(&self) -> i64 {
        self.finished
    }

    #[func]
    fn template_count(&self) -> i64 {
        self.templates.len() as i64
    }

    /// Dauer des letzten advance() in µs
    #[func]
    fn last_update_usec(&self) -> i64 {
        self.last_usec
    }
}

impl FwGfxManager {
    // Vorlage eines Pfads (beim ersten Mal aus dem Paket gelesen)
    fn template(&mut self, path: &str) -> Option<usize> {
        let h = pack::path_hash(path);
        if let Some(t) = self.by_hash.get(&h) {
            return Some(*t);
        }
        let mut prog = None;
        for k in self.packs.iter_mut() {
            if let Ok(p) = k.bind_mut().program_of(path) {
                prog = Some(p);
                break;
            }
        }
        let prog = prog?;
        let end_ms = prog.end_ms();
        self.templates.push(Template { path: path.to_string(), prog, end_ms, materials: None, pool: Vec::new(), in_use: 0 });
        let t = self.templates.len() - 1;
        self.by_hash.insert(h, t);
        Some(t)
    }

    fn slot(&self, h: i64) -> Option<usize> {
        if h < 0 {
            return None;
        }
        let i = (h & 0xffff_ffff) as usize;
        let gen = (h >> 32) as u32;
        match self.insts.get(i) {
            Some(inst) if inst.live && inst.gen == gen => Some(i),
            _ => None,
        }
    }

    fn scenario(&self) -> Option<Rid> {
        if !self.base().is_inside_tree() {
            return None;
        }
        self.base().get_world_3d().map(|w| w.get_scenario())
    }

    fn new_drawn(&mut self, t: usize) -> Option<Drawn> {
        let scenario = self.scenario()?;
        let tpl = &self.templates[t];
        let (mut mesh, layouts, err) = draw::build_mesh(&tpl.prog);
        if !err.is_empty() {
            godot_warn!("FwGfxManager {}: {}", tpl.path, err);
        }
        if let Some(m) = &tpl.materials {
            apply_materials(&mut mesh, m);
        }
        let mut rs = RenderingServer::singleton();
        let inst = rs.instance_create2(mesh.get_rid(), scenario);
        rs.instance_geometry_set_cast_shadows_setting(inst, ShadowCastingSetting::OFF);
        rs.instance_set_visible(inst, false);
        self.created += 1;
        Some(Drawn { mesh, inst, layouts })
    }

    fn start(&mut self, path: &str, bind: Bind, world: Transform3D) -> i64 {
        let Some(t) = self.template(path) else {
            return NONE;
        };
        let drawn = match self.templates[t].pool.pop() {
            Some(d) => d,
            None => match self.new_drawn(t) {
                Some(d) => d,
                None => return NONE,
            },
        };
        self.templates[t].in_use += 1;
        let i = match self.free_slots.pop() {
            Some(i) => i,
            None => {
                self.insts.push(Inst {
                    gen: 0, live: false, tpl: 0, drawn: None, time_ms: 0.0, speed: 1.0, alpha: 1.0, once: false, life: -1.0,
                    life_fade: 0.0, fading: None, bind: Bind::World, world: Transform3D::IDENTITY, shown: false,
                });
                self.insts.len() - 1
            }
        };
        let gen = self.insts[i].gen.wrapping_add(1);
        self.insts[i] = Inst {
            gen, live: true, tpl: t, drawn: Some(drawn), time_ms: 0.0, speed: 1.0, alpha: 1.0, once: false, life: -1.0,
            life_fade: 0.0, fading: None, bind, world, shown: true,
        };
        // gleich zeichnen (Zeit 0), wie ein Knoten, der in diesem Bild dazukommt
        let cam = self.camera_position();
        let mut rs = RenderingServer::singleton();
        let inst = &mut self.insts[i];
        let tpl = &self.templates[t];
        if let Some(d) = inst.drawn.as_mut() {
            draw_inst(&mut rs, &mut self.writer, tpl, d, 0.0, false, 1.0, false, world, cam);
            if !bound_visible(&inst.bind) {
                rs.instance_set_visible(d.inst, false);
                inst.shown = false;
            }
        }
        ((gen as i64) << 32) | i as i64
    }

    fn stop_slot(&mut self, i: usize) {
        let inst = &mut self.insts[i];
        if !inst.live {
            return;
        }
        inst.live = false;
        inst.bind = Bind::World;
        let t = inst.tpl;
        if let Some(d) = inst.drawn.take() {
            RenderingServer::singleton().instance_set_visible(d.inst, false);
            self.templates[t].pool.push(d);
        }
        self.templates[t].in_use -= 1;
        self.free_slots.push(i);
    }

    fn camera_position(&self) -> Option<Vector3> {
        let cam = match &self.camera {
            Some(c) if c.is_instance_valid() => Some(c.clone()),
            _ => self.base().get_viewport().and_then(|v| v.get_camera_3d()),
        };
        cam.filter(|c| c.is_inside_tree()).map(|c| c.get_global_position())
    }
}

// Lage einer Bindung: Some(Some(Lage)) neu, Some(None) unverändert (Welt), None = gebundener Knoten weg
fn locate(b: &Bind) -> Option<Option<Transform3D>> {
    match b {
        Bind::World => Some(None),
        Bind::Node(n, local) => {
            if n.is_instance_valid() && n.is_inside_tree() {
                Some(Some(n.get_global_transform() * *local))
            } else {
                None
            }
        }
        Bind::Bone(sk, bone, local) => bone_world(sk, *bone).map(|w| Some(w * *local)),
    }
}

// Gebundener Knoten sichtbar (wie ein Kind-Knoten: unsichtbarer Vater -> unsichtbar)? Welt: immer
fn bound_visible(b: &Bind) -> bool {
    match b {
        Bind::World => true,
        Bind::Node(n, _) => n.is_instance_valid() && n.is_visible_in_tree(),
        Bind::Bone(sk, _, _) => sk.is_instance_valid() && sk.is_visible_in_tree(),
    }
}

fn bone_world(sk: &Gd<Skeleton3D>, bone: i32) -> Option<Transform3D> {
    if !sk.is_instance_valid() || !sk.is_inside_tree() || bone < 0 || bone >= sk.get_bone_count() {
        return None;
    }
    Some(sk.get_global_transform() * sk.get_bone_global_pose(bone))
}

fn apply_materials(mesh: &mut Gd<ArrayMesh>, mats: &[Option<Gd<Material>>]) {
    let n = mesh.get_surface_count();
    for (i, m) in mats.iter().enumerate() {
        if (i as i32) < n {
            mesh.surface_set_material(i as i32, m.as_ref());
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_inst(rs: &mut Gd<RenderingServer>, writer: &mut Writer, tpl: &Template, d: &mut Drawn, time_ms: f64, once: bool,
        alpha: f64, fading: bool, world: Transform3D, cam: Option<Vector3>) {
    let cam_local = match cam {
        Some(c) => {
            let l = world.affine_inverse() * c;
            [l.x, l.y, l.z]
        }
        None => [0.0, 0.0, 10.0],
    };
    let frame = Frame {
        active: time_ms as f32,
        global_loop: if once { NO_LOOP_MS } else { tpl.prog.global_loop },
        cam: cam_local,
        gfx_alpha: (alpha * tpl.prog.default_alpha as f64) as f32,
        fading,
    };
    let aabb = writer.write(d.mesh.get_rid(), &tpl.prog, &mut d.layouts, &frame);
    rs.instance_set_transform(d.inst, world);
    rs.instance_set_custom_aabb(d.inst, aabb);
    rs.instance_set_visible(d.inst, true);
}
