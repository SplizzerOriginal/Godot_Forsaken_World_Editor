// FwGfxManager: nativer Effekt-Manager einer Welt (Performance-Fahrplan 3, C1; wie A3DGFXExMan des Originals).
// Vorlagen = unveränderliche Kompilate aus den Paketen (FwGfxPack, X1 / X2), je Pfad einmal gelesen, mit den Materialien der
// Anbindung (Runtime/fw_gfx.gd prepare). Instanzen = Zeit, Tempo, Alpha, Bindung, Ende - in festen Plätzen, angesprochen über
// eine Griffnummer (Platz + Generation: ein alter Griff trifft nie eine neue Instanz). Abspielen = Platz nehmen: kein
// instantiate, keine Knoten, kein Netz je GFX. Gezeichnet wird gebündelt (C3, draw.rs Batch): je Material (Shader-Variante,
// Textur, SrcBlend ONE, Zeichenrang - fw_gfx.gd teilt gleiche Materialien über alle GFX) ein dynamisches Netz mit einer
// RenderingServer-Instanz im Szenario der Welt; alle laufenden GFX schreiben ihre Flächen je Bild in Weltkoordinaten hinein,
// zwei Puffer-Aufrufe je Material statt je Element - wie die Render-Slots des Originals. Flächen rechnet eval.rs wie bei
// FwGfxPlayer (gleiche Pixel). Platz in den Bündeln sichert start(); reserve() legt ihn vorab an (Ladebildschirm), sonst
// wächst ein Bündel beim Abspielen (die einzige Speicher-Anforderung).
// Bindung (GFX_BINDING): an die Welt (fester Ort, place() z.B. für Geschosse), an einen Node3D oder an einen Knochen
// eines Skeleton3D, jeweils mit eigener Lage dazu; ist der Knoten weg, endet die GFX (wie ein Kind-Knoten mit seinem Vater),
// ist er unsichtbar (is_visible_in_tree, z.B. eine ausgeblendete Figur), wird sie nicht gezeichnet, läuft aber weiter.
// Ende: einmal abgespielt (set_once: alle Elemente nach ihrer RepeatCount fertig, A3DGFXEx::TickAnimation -> Stop),
// Lebensdauer (set_life: danach Ausblenden), Ausblenden (fade_out: löst die Bindung, die GFX bleibt stehen, läuft weiter und
// wird über ms linear durchsichtig, Elemente mit CanDoFadeOut 0 sind sofort weg - QueueFadeOutGfx) oder stop().
// Je Bild (process, Priorität PROCESS_PRIORITY: nach Figuren und Animationen) rechnet advance() alle Instanzen.
// Lichter 130 (G8a): je Licht-Element und Instanz ein RenderingServer-Licht (Vorrat je Lichtart, kein Knoten), Ort, Richtung,
// Farbe und Energie je Bild aus den Keypoints (kpeval.rs, wie gfx_light_130.gd); gesetzt wird nur, was sich ändert, und nur
// für Lichter, deren Reichweite das Bild berührt (außerhalb wirkt ein Licht auf kein sichtbares Pixel; beim Wiedereintritt
// stimmt es sofort, der Zustand hängt nur an der Uhr). Ein unsichtbarer gebundener Knoten schaltet seine Lichter aus.
// Sichtbarkeit je Instanz (G2, mit G8a nötig: Port Kalaires hat ~390 native Karten-Effekte, die meisten außerhalb des Bildes):
// je Vorlage lernt der Manager, wie weit ihre Flächen höchstens vom Ursprung der GFX reichen (radius, Raum der GFX). Liegt die
// Kugel darum (mal CULL_GROW, plus CULL_MARGIN) außerhalb des Kamera-Kegels, wird die Instanz nicht gerechnet - Flächen und
// Partikel hängen nur an der Uhr, beim Wiedereintritt stimmen sie sofort. Gelernt wird, bis eine Vorlage einen Durchlauf lang
// gerechnet wurde (vorher keine Auslassung); ausgelassene Instanzen rechnen alle CULL_REFRESH s trotzdem einmal (lernt weiter).
// Lage-Geschichte (G7): hat eine Vorlage ungebundene Partikel (IsBind 0), merkt sich jede ihrer Instanzen ihre Lage in der Welt
// (höchstens peval::TRAIL_N Proben über die längste Lebensdauer dieser Partikel, Abstand nach GFX-Zeit); die Partikel nehmen
// die Lage zu ihrer Emission und bleiben so beim Laufen einer Figur oder dem Flug eines Geschosses in der Welt zurück, wie im
// Original (IsParticlePosAbs). Auch ausgelassene Instanzen führen sie weiter.

use std::collections::HashMap;

use godot::classes::rendering_server::{LightBakeMode, LightParam};
use godot::classes::{Camera3D, INode3D, Material, Node3D, RenderingServer, Skeleton3D};
use godot::prelude::*;

use crate::draw::{Batch, HIDE_ALPHA};
use crate::eval::{self, Quad};
use crate::kpeval::{self, LightState};
use crate::ring;
use crate::peval::{self, Cam, Trail, TRAIL_N};
use crate::pack;
use crate::player::element_info;
use crate::program::{Light, Program, EL_NO_FADE, LI_DIRECTIONAL, LI_SPOT, NO_LOOP_MS};
use crate::FwGfxPack;

const PROCESS_PRIORITY: i32 = 100;
const NONE: i64 = -1;
const CULL_REFRESH: f64 = 0.5; // s: ausgelassene Instanz rechnet trotzdem einmal (Reichweite weiter lernen)
const CULL_GROW: f32 = 1.25;
const CULL_MARGIN: f32 = 1.0; // m
const CULL_LEARN_MIN_MS: f64 = 1000.0;
const TRAIL_STEP_MIN_MS: f64 = 8.0; // G7: kürzester Abstand zweier Proben der Lage-Geschichte
const TRAIL_STEP_MAX_MS: f64 = 250.0;

struct Template {
    path: String,
    prog: Program,
    end_ms: f32,
    materials: Option<Vec<Option<Gd<Material>>>>,
    elem_batch: Vec<Option<usize>>, // Element -> Bündel (nach den Materialien; leer = noch nicht zugeordnet)
    batch_quads: Vec<(usize, usize)>, // (Bündel, Vierecke einer Instanz darin)
    in_use: usize,
    radius: f32,      // G2: weiteste Ecke vom Ursprung der GFX bisher (Raum der GFX), 0 = noch nichts gesehen
    learned_ms: f64,  // längste GFX-Zeit einer Instanz, die bis dahin jedes Bild gerechnet wurde
    learn_need: f64,  // so lange lernen, bevor ausgelassen wird (ein Durchlauf, mindestens CULL_LEARN_MIN_MS)
    trail_step_ms: f64, // G7: Abstand der Proben der Lage-Geschichte, 0 = keine ungebundenen Partikel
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
    lights: Vec<LightSlot>,
    check_in: f64, // G2: s bis zum nächsten Rechnen trotz Auslassung
    hist: Vec<(f64, Transform3D)>, // G7: Lage in der Welt zur GFX-Zeit (ms), neueste zuerst
}

// RenderingServer-Licht einer Instanz (G8a) mit dem zuletzt gesetzten Zustand
struct LightSlot {
    kind: u32,
    light: Rid,
    inst: Rid,
    state: LightState,
    xform: Transform3D, // zuletzt gesetzte Lage in der Welt
    visible: bool,
    fresh: bool, // noch nie gesetzt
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
    batches: Vec<Batch>,
    by_material: HashMap<i64, usize>, // Instanz-ID des Materials -> Bündel
    warm_pending: Vec<(usize, Transform3D)>, // warm(): je Bündel ein Viereck im nächsten advance()
    quad: Quad,
    created: i64,
    finished: i64,
    last_usec: i64,
    last_draws: i64,
    light_pool: Vec<LightSlot>, // freie RenderingServer-Lichter (Lichtart im Slot)
    lights_set: i64,            // im letzten advance() gesetzte Lichter
    lights_made: i64,           // je angelegte RenderingServer-Lichter
    last_culled: i64,           // G2: im letzten advance() ausgelassene Instanzen (außerhalb des Bildes)
    last_drawn: i64,            // ... gerechnete
    trail: Trail,               // G7: Lage-Geschichte der gerade gerechneten Instanz im Raum von jetzt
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
            for i in 0..p.decals.len() + p.particles.len() + p.rings.len() {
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
        // laufende Instanzen ziehen mit in die neuen Bündel
        let live = self.templates[t].in_use;
        self.add_demand(t, live, false);
        let tpl = &mut self.templates[t];
        tpl.materials = Some(mats);
        tpl.elem_batch.clear();
        tpl.batch_quads.clear();
        if live > 0 && self.ensure_batches(t) {
            self.add_demand(t, live, true);
        }
        true
    }

    /// Platz in den Bündeln für count weitere Instanzen der Vorlage (zu den laufenden) -> Anzahl neu angelegter Netze
    #[func]
    fn reserve(&mut self, path: GString, count: i32) -> i32 {
        let Some(t) = self.template(&path.to_string()) else {
            return 0;
        };
        if !self.ensure_batches(t) {
            return 0;
        }
        let mut made = 0;
        for k in 0..self.templates[t].batch_quads.len() {
            let (b, q) = self.templates[t].batch_quads[k];
            let want = self.batches[b].demand + q * count.max(0) as usize;
            if self.batches[b].grow(want) {
                self.created += 1;
                made += 1;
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
        let pcam = Cam::from(self.camera_transform());
        let mut rs = RenderingServer::singleton();
        let mut ended: Vec<usize> = Vec::new();
        let frustum = self.frustum();
        let mut lights_set = 0;
        let mut culled = 0;
        let mut drawn = 0;
        for b in self.batches.iter_mut() {
            b.begin();
        }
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
            if tpl.trail_step_ms > 0.0 {
                record(&mut inst.hist, inst.time_ms, inst.world, tpl.trail_step_ms);
            }
            if !inst.lights.is_empty() {
                let global_loop = if inst.once { NO_LOOP_MS } else { tpl.prog.global_loop } as f64;
                lights_set += update_lights(&tpl.prog.lights, &mut inst.lights, inst.shown, inst.time_ms, global_loop,
                    &inst.world, &frustum, &mut rs);
            }
            if !inst.shown {
                continue;
            }
            // G2: außerhalb des Bildes nicht rechnen (Kugel um den Ursprung mit der gelernten Reichweite der Vorlage)
            let scale = max_scale(&inst.world);
            if !frustum.is_empty() && tpl.radius > 0.0 && tpl.learned_ms >= tpl.learn_need {
                let r = tpl.radius * CULL_GROW * scale + CULL_MARGIN;
                let c = inst.world.origin;
                if frustum.iter().any(|p| p.distance_to(c) > r) {
                    inst.check_in -= delta;
                    if inst.check_in > 0.0 {
                        culled += 1;
                        continue;
                    }
                    inst.check_in = CULL_REFRESH;
                }
            }
            drawn += 1;
            let trail = if tpl.trail_step_ms > 0.0 {
                relative_trail(&inst.hist, inst.time_ms, &inst.world, &mut self.trail);
                Some(&self.trail)
            } else {
                None
            };
            let ext = fill(tpl, &mut self.batches, &mut self.quad, inst.time_ms, inst.once, inst.alpha * fade,
                inst.fading.is_some(), inst.world, cam, &pcam, scale, trail);
            let (t, now) = (inst.tpl, inst.time_ms);
            let tm = &mut self.templates[t];
            tm.radius = tm.radius.max(ext);
            tm.learned_ms = tm.learned_ms.max(now); // bis hier lief eine Instanz ohne Auslassung (vorher wird nie ausgelassen)
        }
        for i in ended {
            self.finished += 1;
            self.stop_slot(i);
        }
        if !self.warm_pending.is_empty() {
            let mut q = Quad::default();
            q.visible = true;
            q.corners = 4;
            q.pos[0] = [-0.05, -0.05, 0.0];
            q.pos[1] = [0.05, -0.05, 0.0];
            q.pos[2] = [0.05, 0.05, 0.0];
            q.pos[3] = [-0.05, 0.05, 0.0];
            for (b, xf) in std::mem::take(&mut self.warm_pending) {
                self.batches[b].push(&q, &xf);
            }
        }
        let mut draws = 0;
        for b in self.batches.iter_mut() {
            draws += b.flush(&mut rs);
        }
        self.last_draws = draws;
        self.lights_set = lights_set;
        self.last_culled = culled;
        self.last_drawn = drawn;
        self.last_usec = t0.elapsed().as_micros() as i64;
    }

    /// Feste Shader-Menge vorwärmen (C3, Ladebildschirm): je Material (fw_gfx.gd warm_materials, eins je Shader-Variante)
    /// beim nächsten advance() ein kleines Viereck an xform - über ein eigenes Bündel, also mit demselben Netz-Aufbau und
    /// Shader wie jede native GFX: die Grafikkarte übersetzt ihre Pipelines dann jetzt statt beim ersten Zaubern -> Anzahl
    #[func]
    fn warm(&mut self, materials: VarArray, xform: Transform3D) -> i32 {
        let Some(scenario) = self.scenario() else {
            return 0;
        };
        let mut n = 0;
        for v in materials.iter_shared() {
            let Ok(m) = v.try_to::<Gd<Material>>() else {
                continue;
            };
            let b = self.batch_of(&m, scenario);
            self.warm_pending.push((b, xform));
            n += 1;
        }
        n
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
        for l in std::mem::take(&mut self.light_pool) {
            rs.free_rid(l.inst);
            rs.free_rid(l.light);
        }
        for b in self.batches.iter_mut() {
            b.free();
        }
        self.batches.clear();
        self.by_material.clear();
        self.warm_pending.clear();
        self.templates.clear();
        self.by_hash.clear();
        self.insts.clear();
        self.free_slots.clear();
    }

    /// Lichter (G8a) laufender Instanzen: [an (gezeigt), alle]
    #[func]
    fn light_count(&self) -> PackedInt64Array {
        let mut on = 0;
        let mut all = 0;
        for i in self.insts.iter().filter(|i| i.live) {
            for l in &i.lights {
                all += 1;
                on += (l.visible && l.state.on) as i64;
            }
        }
        PackedInt64Array::from(&[on, all])
    }

    /// Im letzten advance() gesetzte Lichter (Reichweite berührt das Bild, Zustand geändert) und je angelegte
    #[func]
    fn light_stats(&self) -> PackedInt64Array {
        PackedInt64Array::from(&[self.lights_set, self.lights_made, self.light_pool.len() as i64])
    }

    /// Zuletzt gesetzter Zustand eines Lichts der Instanz (Tests): {on, transform (Welt), color, energy}; leer = keins
    #[func]
    fn light_info(&self, h: i64, index: i32) -> VarDictionary {
        let mut d = VarDictionary::new();
        let Some(i) = self.slot(h) else {
            return d;
        };
        let inst = &self.insts[i];
        let Some(l) = inst.lights.get(index.max(0) as usize) else {
            return d;
        };
        let st = &l.state;
        d.set("on", st.on && l.visible);
        d.set("transform", inst.world * local_xform(st));
        d.set("color", Color::from_rgb(st.color[0] as f32, st.color[1] as f32, st.color[2] as f32));
        d.set("energy", st.energy);
        d.set("fresh", l.fresh);
        d
    }

    /// Licht-Zustand einer Vorlage zu einer Zeit ohne Instanz (Tests): {on, transform (Raum der GFX), color, energy}
    #[func]
    fn light_probe(&mut self, path: GString, index: i32, time_ms: f64) -> VarDictionary {
        let mut d = VarDictionary::new();
        let Some(t) = self.template(&path.to_string()) else {
            return d;
        };
        let prog = &self.templates[t].prog;
        let Some(l) = prog.lights.get(index.max(0) as usize) else {
            return d;
        };
        let st = kpeval::light_state(l, time_ms, prog.global_loop as f64);
        d.set("on", st.on);
        d.set("transform", local_xform(&st));
        d.set("color", Color::from_rgb(st.color[0] as f32, st.color[1] as f32, st.color[2] as f32));
        d.set("energy", st.energy);
        d
    }

    /// Mitten der Partikel-Vierecke einer Instanz in der Welt zu ihrer jetzigen Zeit, mit ihrer Lage-Geschichte (Tests, G7)
    #[func]
    fn instance_points(&mut self, h: i64) -> PackedVector3Array {
        let mut out = PackedVector3Array::new();
        let Some(i) = self.slot(h) else {
            return out;
        };
        let pcam = Cam::from(self.camera_transform());
        let inst = &self.insts[i];
        let tpl = &self.templates[inst.tpl];
        let has_trail = tpl.trail_step_ms > 0.0;
        if has_trail {
            relative_trail(&inst.hist, inst.time_ms, &inst.world, &mut self.trail);
        }
        let global_loop = if inst.once { NO_LOOP_MS } else { tpl.prog.global_loop };
        let mut q = Quad::default();
        for part in &tpl.prog.particles {
            peval::particle_quads(part, inst.time_ms as f32, global_loop, &inst.world, &pcam, 1.0,
                if has_trail { Some(&self.trail) } else { None }, &mut q, &mut |qd: &Quad| {
                    let mut c = [0.0f32; 3];
                    for k in 0..4 {
                        for a in 0..3 {
                            c[a] += qd.pos[k][a] * 0.25;
                        }
                    }
                    out.push(Vector3::new(c[0], c[1], c[2]));
                });
        }
        out
    }

    /// Proben der Lage-Geschichte einer Instanz (G7; 0 = ohne ungebundene Partikel)
    #[func]
    fn trail_samples(&self, h: i64) -> i64 {
        self.slot(h).map(|i| self.insts[i].hist.len() as i64).unwrap_or(0)
    }

    /// G2: im letzten advance() außerhalb des Bildes ausgelassene und gerechnete Instanzen
    #[func]
    fn cull_stats(&self) -> PackedInt64Array {
        PackedInt64Array::from(&[self.last_culled, self.last_drawn])
    }

    /// G2: gelernte Reichweite einer Vorlage (Raum der GFX) und ob schon ausgelassen werden darf
    #[func]
    fn template_reach(&mut self, path: GString) -> VarDictionary {
        let mut d = VarDictionary::new();
        if let Some(t) = self.template(&path.to_string()) {
            let tp = &self.templates[t];
            d.set("radius", tp.radius);
            d.set("learned", tp.learned_ms >= tp.learn_need);
        }
        d
    }

    /// Laufende Instanzen
    #[func]
    fn live_count(&self) -> i64 {
        self.insts.iter().filter(|i| i.live).count() as i64
    }

    /// Bisher angelegte Netze der Bündel (neu oder vergrößert; Test: Abspielen im Rahmen des Vorrats legt keine an)
    #[func]
    fn meshes_created(&self) -> i64 {
        self.created
    }

    /// Platz in allen Bündeln (Vierecke)
    #[func]
    fn pooled_count(&self) -> i64 {
        self.batches.iter().map(|b| b.cap as i64).sum()
    }

    /// Bündel (je Material eins)
    #[func]
    fn batch_count(&self) -> i64 {
        self.batches.len() as i64
    }

    /// Im letzten advance() gezeichnete Bündel (= Zeichenaufrufe der nativen GFX)
    #[func]
    fn last_draw_count(&self) -> i64 {
        self.last_draws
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
        let learn_need = (prog.length_ms() as f64).max(CULL_LEARN_MIN_MS);
        let ttl = prog.particles.iter().filter(|q| !q.pa(crate::program::PA_BIND)).map(|q| q.ttl).fold(0.0f32, f32::max);
        let trail_step_ms = if ttl > 0.0 {
            (ttl as f64 * 1000.0 / (TRAIL_N - 1) as f64).clamp(TRAIL_STEP_MIN_MS, TRAIL_STEP_MAX_MS)
        } else {
            0.0
        };
        self.templates.push(Template {
            path: path.to_string(), prog, end_ms, materials: None, elem_batch: Vec::new(), batch_quads: Vec::new(), in_use: 0,
            radius: 0.0, learned_ms: 0.0, learn_need, trail_step_ms,
        });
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

    // Elemente der Vorlage ihren Bündeln zuordnen (Bündel je Material, neu im Szenario der Welt) -> false ohne Materialien /
    // außerhalb des Baums
    fn ensure_batches(&mut self, t: usize) -> bool {
        let prog = &self.templates[t].prog;
        if !self.templates[t].elem_batch.is_empty() || (prog.decals.is_empty() && prog.particles.is_empty() && prog.rings.is_empty()) {
            return !self.templates[t].elem_batch.is_empty();
        }
        let Some(scenario) = self.scenario() else {
            return false;
        };
        let Some(mats) = self.templates[t].materials.clone() else {
            return false;
        };
        let mut elem_batch = Vec::new();
        let mut quads: Vec<(usize, usize)> = Vec::new();
        // Vierecke je Element und Instanz: Decal 1 (Kreuz 102: 2), Partikel ihr Pool, Ring seine Segmente
        let per: Vec<usize> = self.templates[t].prog.decals.iter().map(|d| if d.kind == 102 { 2 } else { 1 })
            .chain(self.templates[t].prog.particles.iter().map(|q| q.pool as usize))
            .chain(self.templates[t].prog.rings.iter().map(|r| if r.sects == 0 { ring::DEFAULT_SECTS } else { r.sects } as usize))
            .collect();
        for (i, q) in per.into_iter().enumerate() {
            let Some(Some(m)) = mats.get(i) else {
                elem_batch.push(None);
                continue;
            };
            let b = self.batch_of(m, scenario);
            if !self.batches[b].layout_ok() {
                godot_warn!("FwGfxManager {}: unerwarteter Aufbau des Bündel-Netzes, Element {} wird nicht gezeichnet",
                    self.templates[t].path, i + 1);
            }
            elem_batch.push(Some(b));
            match quads.iter_mut().find(|e| e.0 == b) {
                Some(e) => e.1 += q,
                None => quads.push((b, q)),
            }
        }
        let tpl = &mut self.templates[t];
        tpl.elem_batch = elem_batch;
        tpl.batch_quads = quads;
        true
    }

    // Bündel eines Materials (neu im Szenario der Welt, wenn es noch keins gibt)
    fn batch_of(&mut self, m: &Gd<Material>, scenario: Rid) -> usize {
        let key = m.instance_id().to_i64();
        if let Some(b) = self.by_material.get(&key) {
            return *b;
        }
        self.batches.push(Batch::new(m.clone(), scenario));
        self.created += 1;
        self.by_material.insert(key, self.batches.len() - 1);
        self.batches.len() - 1
    }

    // Platz für n Instanzen der Vorlage dazu (add) bzw. weg; wächst ein Bündel, zählt das als neues Netz
    fn add_demand(&mut self, t: usize, n: usize, add: bool) {
        for k in 0..self.templates[t].batch_quads.len() {
            let (b, q) = self.templates[t].batch_quads[k];
            let batch = &mut self.batches[b];
            if add {
                batch.demand += q * n;
                if batch.grow(batch.demand) {
                    self.created += 1;
                }
            } else {
                batch.demand = batch.demand.saturating_sub(q * n);
            }
        }
    }

    fn start(&mut self, path: &str, bind: Bind, world: Transform3D) -> i64 {
        let Some(t) = self.template(path) else {
            return NONE;
        };
        if self.scenario().is_none() {
            return NONE;
        }
        self.ensure_batches(t); // ohne Materialien (nicht vorbereitet) läuft die Instanz, zeichnet aber nichts
        self.add_demand(t, 1, true);
        self.templates[t].in_use += 1;
        let i = match self.free_slots.pop() {
            Some(i) => i,
            None => {
                self.insts.push(Inst {
                    gen: 0, live: false, tpl: 0, time_ms: 0.0, speed: 1.0, alpha: 1.0, once: false, life: -1.0,
                    life_fade: 0.0, fading: None, bind: Bind::World, world: Transform3D::IDENTITY, shown: false,
                    lights: Vec::new(), check_in: 0.0, hist: Vec::new(),
                });
                self.insts.len() - 1
            }
        };
        let gen = self.insts[i].gen.wrapping_add(1);
        let shown = bound_visible(&bind);
        let scenario = self.scenario().unwrap_or(Rid::Invalid);
        let defs = self.templates[t].prog.lights.clone();
        let lights: Vec<LightSlot> = defs.iter().map(|l| self.take_light(l, scenario)).collect();
        self.insts[i] = Inst {
            gen, live: true, tpl: t, time_ms: 0.0, speed: 1.0, alpha: 1.0, once: false, life: -1.0,
            life_fade: 0.0, fading: None, bind, world, shown, lights,
            check_in: (i % 30) as f64 * CULL_REFRESH / 30.0, // Nachrechnen ausgelassener Instanzen über die Bilder verteilt
            hist: std::mem::take(&mut self.insts[i].hist), // Speicher wiederverwenden
        };
        self.insts[i].hist.clear();
        // gezeichnet wird mit dem nächsten advance() (Priorität PROCESS_PRIORITY: noch in diesem Bild)
        ((gen as i64) << 32) | i as i64
    }

    fn stop_slot(&mut self, i: usize) {
        let inst = &mut self.insts[i];
        if !inst.live {
            return;
        }
        inst.live = false;
        inst.bind = Bind::World;
        let lights = std::mem::take(&mut inst.lights);
        let t = inst.tpl;
        if !lights.is_empty() {
            let mut rs = RenderingServer::singleton();
            for mut l in lights {
                rs.instance_set_visible(l.inst, false);
                l.visible = false;
                self.light_pool.push(l);
            }
        }
        self.add_demand(t, 1, false);
        self.templates[t].in_use -= 1;
        self.free_slots.push(i);
    }

    // RenderingServer-Licht für ein Licht-Element (aus dem Vorrat derselben Lichtart oder neu), Werte wie create_id_130.gd
    fn take_light(&mut self, l: &Light, scenario: Rid) -> LightSlot {
        let mut rs = RenderingServer::singleton();
        let slot = match self.light_pool.iter().position(|s| s.kind == l.kind) {
            Some(k) => self.light_pool.swap_remove(k),
            None => {
                let light = match l.kind {
                    LI_SPOT => rs.spot_light_create(),
                    LI_DIRECTIONAL => rs.directional_light_create(),
                    _ => rs.omni_light_create(),
                };
                rs.light_set_shadow(light, false);
                rs.light_set_bake_mode(light, LightBakeMode::DISABLED);
                let inst = rs.instance_create2(light, scenario);
                self.lights_made += 1;
                LightSlot { kind: l.kind, light, inst, state: LightState::default(), xform: Transform3D::IDENTITY, visible: true,
                    fresh: true }
            }
        };
        if l.kind != LI_DIRECTIONAL {
            rs.light_set_param(slot.light, LightParam::RANGE, l.range);
            rs.light_set_param(slot.light, LightParam::ATTENUATION, l.decay);
        }
        if l.kind == LI_SPOT {
            rs.light_set_param(slot.light, LightParam::SPOT_ANGLE, l.spot_angle);
            rs.light_set_param(slot.light, LightParam::SPOT_ATTENUATION, l.spot_att);
        }
        rs.light_set_param(slot.light, LightParam::SPECULAR, l.specular);
        rs.instance_set_visible(slot.inst, false);
        LightSlot { visible: false, fresh: true, state: LightState::default(), ..slot }
    }

    // Ebenen des Kamera-Kegels (Normalen nach außen), leer ohne Kamera
    fn frustum(&self) -> Vec<Plane> {
        let cam = match &self.camera {
            Some(c) if c.is_instance_valid() => Some(c.clone()),
            _ => self.base().get_viewport().and_then(|v| v.get_camera_3d()),
        };
        match cam.filter(|c| c.is_inside_tree()) {
            Some(c) => c.get_frustum().iter_shared().collect(),
            None => Vec::new(),
        }
    }

    fn camera_transform(&self) -> Option<Transform3D> {
        let cam = match &self.camera {
            Some(c) if c.is_instance_valid() => Some(c.clone()),
            _ => self.base().get_viewport().and_then(|v| v.get_camera_3d()),
        };
        cam.filter(|c| c.is_inside_tree()).map(|c| c.get_global_transform())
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

// Flächen einer Instanz in ihre Bündel schreiben (Ecken in Weltkoordinaten)
#[allow(clippy::too_many_arguments)]
// -> weiteste gezeichnete Ecke vom Ursprung der GFX (Raum der GFX; G2)
fn fill(tpl: &Template, batches: &mut [Batch], quad: &mut Quad, time_ms: f64, once: bool, alpha: f64, fading: bool,
        world: Transform3D, cam: Option<Vector3>, pcam: &Cam, scale: f32, trail: Option<&Trail>) -> f32 {
    let mut ext = 0.0f32;
    if tpl.elem_batch.is_empty() {
        return ext;
    }
    let gfx_alpha = (alpha * tpl.prog.default_alpha as f64) as f32;
    if gfx_alpha <= HIDE_ALPHA {
        return ext; // A3DGFXEx::Render: so durchsichtig zeichnet die GFX gar nicht
    }
    let local = |p: &[f32; 3]| (p[0] * p[0] + p[1] * p[1] + p[2] * p[2]).sqrt();
    let origin = world.origin;
    let inv_scale = 1.0 / scale.max(0.000001);
    let cam_local = match cam {
        Some(c) => {
            let l = world.affine_inverse() * c;
            [l.x, l.y, l.z]
        }
        None => [0.0, 0.0, 10.0],
    };
    let global_loop = if once { NO_LOOP_MS } else { tpl.prog.global_loop };
    for (e, d) in tpl.prog.decals.iter().enumerate() {
        let Some(Some(b)) = tpl.elem_batch.get(e) else {
            continue;
        };
        if fading && d.has(EL_NO_FADE) {
            continue;
        }
        eval::evaluate(d, time_ms as f32, global_loop, cam_local, quad);
        if !quad.visible {
            continue;
        }
        quad.color[3] *= gfx_alpha;
        for k in 0..quad.corners {
            ext = ext.max(local(&quad.pos[k]));
        }
        batches[*b].push(quad, &world);
    }
    // Partikel (C2a): Vierecke schon in Weltkoordinaten
    let nd = tpl.prog.decals.len();
    for (j, part) in tpl.prog.particles.iter().enumerate() {
        let Some(Some(b)) = tpl.elem_batch.get(nd + j) else {
            continue;
        };
        if fading && part.has(EL_NO_FADE) {
            continue;
        }
        let batch = &mut batches[*b];
        peval::particle_quads(part, time_ms as f32, global_loop, &world, pcam, gfx_alpha, trail, quad, &mut |q: &Quad| {
            for k in 0..4 {
                let d = Vector3::new(q.pos[k][0], q.pos[k][1], q.pos[k][2]) - origin;
                ext = ext.max(d.length() * inv_scale);
            }
            batch.push(q, &Transform3D::IDENTITY);
        });
    }
    // Ringe 140 (G8a): Vierecke im Raum der GFX
    let nr = nd + tpl.prog.particles.len();
    for (j, r) in tpl.prog.rings.iter().enumerate() {
        let Some(Some(b)) = tpl.elem_batch.get(nr + j) else {
            continue;
        };
        if fading && r.has(EL_NO_FADE) {
            continue;
        }
        let batch = &mut batches[*b];
        ring::ring_quads(r, time_ms as f32, global_loop, gfx_alpha, quad, &mut |q: &Quad| {
            for k in 0..4 {
                ext = ext.max(local(&q.pos[k]));
            }
            batch.push(q, &world);
        });
    }
    ext
}

// G7: Lage in die Geschichte, wenn seit der neuesten Probe step_ms GFX-Zeit vergangen sind (oder die Zeit zurücksprang)
fn record(hist: &mut Vec<(f64, Transform3D)>, now: f64, world: Transform3D, step_ms: f64) {
    match hist.first() {
        Some((t, _)) if now - *t < step_ms && now >= *t => return,
        Some((t, _)) if now < *t => hist.clear(),
        _ => {}
    }
    hist.insert(0, (now, world));
    hist.truncate(TRAIL_N - 1);
}

// G7: Geschichte im Raum von jetzt (inverse(jetzt) * damals: Drehung ohne Maßstab, Versatz) wie gfx_world_trail.gd
fn relative_trail(hist: &[(f64, Transform3D)], now: f64, world: &Transform3D, out: &mut Trail) {
    out.clear();
    let inv = world.affine_inverse();
    for (t, xf) in hist {
        let age = ((now - *t) / 1000.0) as f32;
        if age <= 0.0 {
            continue;
        }
        let d = inv * *xf;
        let q = d.basis.orthonormalized().get_quaternion();
        if !out.push(age, [q.x, q.y, q.z, q.w], [d.origin.x, d.origin.y, d.origin.z]) {
            break;
        }
    }
}

// Größter Maßstab einer Lage (Länge der Achsen)
fn max_scale(xf: &Transform3D) -> f32 {
    let b = &xf.basis;
    b.col_a().length().max(b.col_b().length()).max(b.col_c().length())
}

// Lage eines Lichts im Raum der GFX
fn local_xform(st: &LightState) -> Transform3D {
    let c = |v: [f64; 3]| Vector3::new(v[0] as f32, v[1] as f32, v[2] as f32);
    Transform3D::new(Basis::from_cols(c(st.basis[0]), c(st.basis[1]), c(st.basis[2])), c(st.origin))
}

// Lichter einer Instanz rechnen und setzen (nur Änderungen; Reichweite außerhalb des Bildes: ruht) -> gesetzte
#[allow(clippy::too_many_arguments)]
fn update_lights(defs: &[Light], slots: &mut [LightSlot], shown: bool, time_ms: f64, global_loop: f64, world: &Transform3D,
                 frustum: &[Plane], rs: &mut Gd<RenderingServer>) -> i64 {
    let mut n = 0;
    for (l, s) in defs.iter().zip(slots.iter_mut()) {
        if !shown {
            if s.visible {
                rs.instance_set_visible(s.inst, false);
                s.visible = false;
            }
            continue;
        }
        let st = kpeval::light_state(l, time_ms, global_loop);
        if !st.on {
            if s.visible {
                rs.instance_set_visible(s.inst, false);
                s.visible = false;
            }
            s.state.on = false;
            continue;
        }
        let xf = *world * local_xform(&st);
        if l.kind != LI_DIRECTIONAL && !s.fresh && !frustum.is_empty() {
            let b = &world.basis;
            let sc = b.col_a().length().max(b.col_b().length()).max(b.col_c().length());
            let r = l.range * sc + 1.0;
            if frustum.iter().any(|p| p.distance_to(xf.origin) > r) {
                continue; // wirkt auf kein Pixel im Bild
            }
        }
        let old = s.state;
        if s.fresh || s.xform != xf {
            rs.instance_set_transform(s.inst, xf);
            s.xform = xf;
        }
        if s.fresh || old.color != st.color {
            rs.light_set_color(s.light, Color::from_rgb(st.color[0] as f32, st.color[1] as f32, st.color[2] as f32));
        }
        if s.fresh || old.energy != st.energy {
            rs.light_set_param(s.light, LightParam::ENERGY, st.energy as f32);
        }
        if !s.visible {
            rs.instance_set_visible(s.inst, true);
            s.visible = true;
        }
        s.state = st;
        s.fresh = false;
        n += 1;
    }
    n
}
