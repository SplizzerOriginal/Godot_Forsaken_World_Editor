// FwGfxPlayer: spielt ein GFX-Kompilat (program.rs) nativ ab (Performance-Fahrplan 3, N2 Durchstich).
// Ein MeshInstance3D mit einem eigenen ArrayMesh: je Decal eine Fläche (Surface, 4 Ecken, beim Kreuz 102 8) mit eigenem
// Material (setzt die Anbindung in GDScript: fester Shader, Textur, Mischmodus, Zeichenrang). Je Bild rechnet eval.rs die
// Ecken, Bildkoordinaten und Farbe auf der CPU und schreibt sie in die vorhandenen Puffer der Flächen
// (RenderingServer.mesh_surface_update_*_region) - keine Knoten je Element, kein Shader je Element, keine Speicher-
// Anforderung beim Abspielen.
// Farbe: COLOR (RGBA8, 0..1) mal UV2.x (Helligkeit über 1, z.B. CtrlType 105 / 107), damit nichts abgeschnitten wird.
// GFX-Alpha (DefaultAlpha * alpha) steckt im Alpha der Vertex-Farbe (wie ALPHA *= GFX_Alpha der Knoten-Shader); bis 0,05
// zeichnet die GFX gar nicht (A3DGFXEx::Render, gfx_parser.gd HIDE_ALPHA). So teilen sich alle Kopien einer GFX die
// Materialien (Runtime/fw_gfx.gd).
// Zeit: time_ms ist GFX-Zeit (mit PlaySpeed der Datei); playing lässt sie mit PlaySpeed * play_speed laufen, looping hält sie
// innerhalb eines Durchlaufs (Player im Editor).

use godot::classes::mesh::{ArrayType, PrimitiveType};
use godot::classes::rendering_server::ArrayFormat as RsFormat;
use godot::classes::{ArrayMesh, Camera3D, IMeshInstance3D, Material, MeshInstance3D, RenderingServer};
use godot::obj::EngineBitfield;
use godot::prelude::*;

use crate::eval::{self, Quad};
use crate::pack;
use crate::program::{Program, HEAD_2D_RENDER, EL_BLEND_ADD, EL_SRC_ONE};
use crate::FwGfxPack;

const HIDE_ALPHA: f32 = 0.05;

#[derive(Clone, Default)]
struct Layout {
    corners: usize,
    v_stride: usize,
    v_off: usize,
    a_stride: usize,
    color_off: usize,
    uv_off: usize,
    uv2_off: usize,
    shown: bool,
    ok: bool, // Aufbau wie erwartet (Position f32 x 3, Farbe RGBA8, UV / UV2 f32 x 2), sonst wird die Fläche nicht beschrieben
}

#[derive(GodotClass)]
#[class(tool, init, base = MeshInstance3D)]
pub struct FwGfxPlayer {
    base: Base<MeshInstance3D>,
    /// GFX-Zeit in ms (mit PlaySpeed der Datei)
    #[var]
    time_ms: f64,
    /// Zeit läuft selbst
    #[var]
    #[init(val = true)]
    playing: bool,
    /// Zeit nach einem Durchlauf wieder bei 0 (Player)
    #[var]
    looping: bool,
    /// SetPlaySpeed des Spiels (zusätzlich zu PlaySpeed der Datei)
    #[var]
    #[init(val = 1.0)]
    play_speed: f64,
    /// SetAlpha des Spiels (zusätzlich zu DefaultAlpha der Datei)
    #[var]
    #[init(val = 1.0)]
    alpha: f64,
    /// Kamera für die Billboards; leer = Kamera des Viewports
    #[var]
    camera: Option<Gd<Camera3D>>,
    prog: Option<Program>,
    mesh: Option<Gd<ArrayMesh>>,
    layouts: Vec<Layout>,
    quad: Quad,
    vbuf: Vec<u8>,
    abuf: Vec<u8>,
    last_usec: i64,
    error: GString,
}

#[godot_api]
impl IMeshInstance3D for FwGfxPlayer {
    fn process(&mut self, delta: f64) {
        if self.prog.is_none() {
            return;
        }
        if self.playing {
            let file_speed = self.prog.as_ref().map(|p| p.play_speed as f64).unwrap_or(1.0);
            self.time_ms += delta * 1000.0 * file_speed * self.play_speed;
            if self.looping {
                let len = self.length_ms();
                if len > 0.0 && self.time_ms >= len {
                    self.time_ms %= len;
                }
            }
        }
        self.refresh();
    }
}

#[godot_api]
impl FwGfxPlayer {
    /// GFX eines geöffneten Pakets (FwGfxPack) laden; baut die Flächen. false: error()
    #[func]
    fn load_from_pack(&mut self, mut pack: Gd<FwGfxPack>, path: GString) -> bool {
        let r = pack.bind_mut().program_of(&path.to_string());
        match r {
            Ok(p) => {
                self.error = GString::new();
                self.build(p);
                true
            }
            Err(e) => {
                self.error = GString::from(&e);
                self.prog = None;
                false
            }
        }
    }

    /// Einzelne übersetzte GFX laden (Bytes von FwGfxRuntime.compile_gfx: Paket mit einem Eintrag); baut die Flächen.
    /// false: error()
    #[func]
    fn load_program(&mut self, data: PackedByteArray) -> bool {
        match pack::read_single(data.as_slice()) {
            Ok(p) => {
                self.error = GString::new();
                self.build(p);
                true
            }
            Err(e) => {
                self.error = GString::from(&e);
                self.prog = None;
                false
            }
        }
    }

    #[func]
    fn error(&self) -> GString {
        self.error.clone()
    }

    #[func]
    fn element_count(&self) -> i32 {
        self.prog.as_ref().map(|p| p.decals.len() as i32).unwrap_or(0)
    }

    /// Ende eines Durchlaufs in GFX-ms
    #[func]
    fn length_ms(&self) -> f64 {
        self.prog.as_ref().map(|p| p.length_ms() as f64).unwrap_or(0.0)
    }

    #[func]
    fn default_alpha(&self) -> f64 {
        self.prog.as_ref().map(|p| p.default_alpha as f64).unwrap_or(1.0)
    }

    #[func]
    fn default_scale(&self) -> f64 {
        self.prog.as_ref().map(|p| p.default_scale as f64).unwrap_or(1.0)
    }

    /// Was die Anbindung für das Material eines Elements braucht
    #[func]
    fn element_info(&self, i: i32) -> VarDictionary {
        let mut d = VarDictionary::new();
        if let Some(p) = &self.prog {
            if let Some(e) = p.decals.get(i as usize) {
                let tex = if e.tex >= 0 { p.textures.get(e.tex as usize).cloned().unwrap_or_default() } else { String::new() };
                put(&mut d, "kind", e.kind as i64);
                put(&mut d, "texture", GString::from(&tex));
                put(&mut d, "blend_add", e.has(EL_BLEND_ADD));
                put(&mut d, "src_one", e.has(EL_SRC_ONE));
                put(&mut d, "z_off", p.head_flags & HEAD_2D_RENDER != 0);
                put(&mut d, "priority", e.priority as i64);
            }
        }
        d
    }

    #[func]
    fn set_element_material(&mut self, i: i32, material: Option<Gd<Material>>) {
        if (i as usize) < self.layouts.len() {
            self.base_mut().set_surface_override_material(i, material.as_ref());
        }
    }

    /// Flächen jetzt für time_ms rechnen (ohne die Zeit weiterzuschalten), z.B. nach dem Setzen der Zeit
    #[func]
    fn update_now(&mut self) {
        self.refresh();
    }

    /// Dauer der letzten Aktualisierung (Rechnen + Puffer schreiben) in µs
    #[func]
    fn last_update_usec(&self) -> i64 {
        self.last_usec
    }

    /// Ecken eines Elements zur aktuellen Zeit (für Tests): leer = unsichtbar
    #[func]
    fn element_corners(&mut self, i: i32) -> PackedVector3Array {
        let mut out = PackedVector3Array::new();
        let cam = self.camera_local();
        if let Some(p) = &self.prog {
            if let Some(d) = p.decals.get(i as usize) {
                let mut q = Quad::default();
                eval::evaluate(d, self.time_ms as f32, p.global_loop, cam, &mut q);
                if q.visible {
                    for k in 0..q.corners {
                        out.push(Vector3::new(q.pos[k][0], q.pos[k][1], q.pos[k][2]));
                    }
                }
            }
        }
        out
    }
}

pub fn put(d: &mut VarDictionary, key: &str, v: impl ToGodot) {
    d.set(&key.to_variant(), &v.to_variant());
}

impl FwGfxPlayer {
    fn build(&mut self, p: Program) {
        let mut mesh = ArrayMesh::new_gd();
        let mut layouts = Vec::with_capacity(p.decals.len());
        let rs = RenderingServer::singleton();
        for d in &p.decals {
            let corners = if d.kind == 102 { 8 } else { 4 };
            let mut verts = PackedVector3Array::new();
            let mut uvs = PackedVector2Array::new();
            let mut cols = PackedColorArray::new();
            let mut idx = PackedInt32Array::new();
            for _ in 0..corners {
                verts.push(Vector3::ZERO);
                uvs.push(Vector2::ZERO);
                cols.push(Color::WHITE);
            }
            for q in 0..corners / 4 {
                let b = (q * 4) as i32;
                for k in [0, 1, 2, 0, 2, 3] {
                    idx.push(b + k);
                }
            }
            let mut arrays = VarArray::new();
            arrays.resize(ArrayType::MAX.ord() as usize, &Variant::nil());
            arrays.set(ArrayType::VERTEX.ord() as usize, &verts.to_variant());
            arrays.set(ArrayType::TEX_UV.ord() as usize, &uvs.to_variant());
            arrays.set(ArrayType::TEX_UV2.ord() as usize, &uvs.to_variant());
            arrays.set(ArrayType::COLOR.ord() as usize, &cols.to_variant());
            arrays.set(ArrayType::INDEX.ord() as usize, &idx.to_variant());
            mesh.add_surface_from_arrays_ex(PrimitiveType::TRIANGLES, &arrays)
                .flags(godot::classes::mesh::ArrayFormat::FLAG_USE_DYNAMIC_UPDATE)
                .done();
            let s = mesh.get_surface_count() - 1;
            let fmt = RsFormat::from_ord(mesh.surface_get_format(s).ord());
            let n = corners as i32;
            let mut l = Layout {
                corners,
                v_stride: rs.mesh_surface_get_format_vertex_stride(fmt, n) as usize,
                v_off: rs.mesh_surface_get_format_offset(fmt, n, ArrayType::VERTEX.ord()) as usize,
                a_stride: rs.mesh_surface_get_format_attribute_stride(fmt, n) as usize,
                color_off: rs.mesh_surface_get_format_offset(fmt, n, ArrayType::COLOR.ord()) as usize,
                uv_off: rs.mesh_surface_get_format_offset(fmt, n, ArrayType::TEX_UV.ord()) as usize,
                uv2_off: rs.mesh_surface_get_format_offset(fmt, n, ArrayType::TEX_UV2.ord()) as usize,
                shown: true,
                ok: false,
            };
            l.ok = l.v_off + 12 <= l.v_stride
                && l.uv_off == l.color_off + 4 // Farbe als RGBA8
                && l.color_off + 4 <= l.a_stride
                && l.uv_off + 8 <= l.a_stride
                && l.uv2_off + 4 <= l.a_stride;
            if !l.ok && self.error.is_empty() {
                self.error = GString::from(&format!("unerwarteter Aufbau der Fläche (Vertex {} / {}, Attribute {} / {} / {} / {})",
                    l.v_off, l.v_stride, l.color_off, l.uv_off, l.uv2_off, l.a_stride));
                godot_warn!("FwGfxPlayer: {}", self.error);
            }
            layouts.push(l);
        }
        self.layouts = layouts;
        self.base_mut().set_mesh(&mesh);
        self.base_mut().set_cast_shadows_setting(godot::classes::geometry_instance_3d::ShadowCastingSetting::OFF);
        self.mesh = Some(mesh);
        self.prog = Some(p);
        self.refresh();
    }

    fn camera_local(&self) -> [f32; 3] {
        let cam = match &self.camera {
            Some(c) if c.is_instance_valid() => Some(c.clone()),
            _ => self.base().get_viewport().and_then(|v| v.get_camera_3d()),
        };
        let Some(cam) = cam else {
            return [0.0, 0.0, 10.0];
        };
        if !self.base().is_inside_tree() || !cam.is_inside_tree() {
            return [0.0, 0.0, 10.0];
        }
        let local = self.base().get_global_transform().affine_inverse() * cam.get_global_position();
        [local.x, local.y, local.z]
    }

    fn refresh(&mut self) {
        let t0 = std::time::Instant::now();
        let Some(p) = self.prog.take() else {
            return;
        };
        let Some(mesh) = self.mesh.clone() else {
            self.prog = Some(p);
            return;
        };
        let rid = mesh.get_rid();
        let cam = self.camera_local();
        let mut rs = RenderingServer::singleton();
        let mut lo = [f32::MAX; 3];
        let mut hi = [f32::MIN; 3];
        let active = self.time_ms as f32;
        let gfx_alpha = (self.alpha * p.default_alpha as f64) as f32;
        let hidden = gfx_alpha <= HIDE_ALPHA;
        for (i, d) in p.decals.iter().enumerate() {
            let l = self.layouts[i].clone();
            if !l.ok {
                continue;
            }
            if hidden {
                self.quad.visible = false;
            } else {
                eval::evaluate(d, active, p.global_loop, cam, &mut self.quad);
                self.quad.color[3] *= gfx_alpha;
            }
            let q = &self.quad;
            if !q.visible && !l.shown {
                continue; // schon leer
            }
            self.vbuf.clear();
            self.vbuf.resize(l.v_stride * l.corners, 0);
            self.abuf.clear();
            self.abuf.resize(l.a_stride * l.corners, 0);
            if q.visible {
                let c = q.color;
                let bright = c[0].max(c[1]).max(c[2]).max(1.0);
                let rgba = [c[0] / bright, c[1] / bright, c[2] / bright, c[3]]
                    .map(|v| (v.clamp(0.0, 1.0) * 255.0).round() as u8);
                for k in 0..l.corners {
                    let v = q.pos[k];
                    for a in 0..3 {
                        lo[a] = lo[a].min(v[a]);
                        hi[a] = hi[a].max(v[a]);
                    }
                    let vo = k * l.v_stride + l.v_off;
                    for a in 0..3 {
                        self.vbuf[vo + a * 4..vo + a * 4 + 4].copy_from_slice(&v[a].to_le_bytes());
                    }
                    let ao = k * l.a_stride;
                    self.abuf[ao + l.color_off..ao + l.color_off + 4].copy_from_slice(&rgba);
                    let uv = q.uv[k % 4];
                    self.abuf[ao + l.uv_off..ao + l.uv_off + 4].copy_from_slice(&uv[0].to_le_bytes());
                    self.abuf[ao + l.uv_off + 4..ao + l.uv_off + 8].copy_from_slice(&uv[1].to_le_bytes());
                    self.abuf[ao + l.uv2_off..ao + l.uv2_off + 4].copy_from_slice(&bright.to_le_bytes());
                }
            }
            // unsichtbar: alle Ecken auf 0 -> Dreiecke ohne Fläche
            rs.mesh_surface_update_vertex_region(rid, i as i32, 0, &PackedByteArray::from(self.vbuf.as_slice()));
            rs.mesh_surface_update_attribute_region(rid, i as i32, 0, &PackedByteArray::from(self.abuf.as_slice()));
            self.layouts[i].shown = q.visible;
        }
        let aabb = if lo[0] <= hi[0] {
            Aabb::new(Vector3::new(lo[0], lo[1], lo[2]), Vector3::new(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]))
        } else {
            Aabb::new(Vector3::ZERO, Vector3::new(0.001, 0.001, 0.001))
        };
        self.prog = Some(p);
        self.base_mut().set_custom_aabb(aabb.grow(0.01));
        self.last_usec = t0.elapsed().as_micros() as i64;
    }
}
