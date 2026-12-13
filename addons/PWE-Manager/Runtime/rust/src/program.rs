// Übersetzte GFX im Speicher (Performance-Fahrplan 3): was der Übersetzer (compile.rs) aus dem .gfx-Text macht und die
// Laufzeit (eval.rs, player.rs) abspielt. Auf der Platte liegt es im Paket-Format (pack.rs, X1).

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
pub const EL_NO_FADE: u32 = 4096; // CanDoFadeOut 0: beim Ausblenden sofort weg (A3DGFXEx::SetFadingOut)
pub const EL_ZERO_SPAN: u32 = 8192; // Keypoints ohne Dauer (total ist dann Start + 3000 ms Ersatz, das Ende aber der Start)
pub const EL_SURFACE: u32 = 16384; // MatchSurface: liegt auf dem Boden (Ebene XZ der GFX) statt in der Ebene der Keypoint-Richtung
pub const EL_SURFACE_PARENT_DIR: u32 = 32768; // SurfaceUseParentDir: Drehung auf dem Boden aus der Keypoint-Richtung

// GlobalLoopTime beim Einmal-Abspielen: kein Neustart (gfx_data_node.gd NO_LOOP_MS)
pub const NO_LOOP_MS: f32 = 1.0e9;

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

    // Ende beim Einmal-Abspielen in GFX-ms (A3DGFXKeyPointSet: RepeatCount Durchläufe, RepeatDelay dazwischen; wie
    // gfx_data_node.gd element_end_ms), unendlich bei endlosem Keypoint oder RepeatCount < 0
    pub fn end_ms(&self) -> f32 {
        if self.has(EL_ENDLESS) || self.repeat < 0.0 {
            return f32::INFINITY;
        }
        if self.repeat == 0.0 {
            return self.start;
        }
        let span = if self.has(EL_ZERO_SPAN) { 0.0 } else { self.total - self.start };
        self.start + self.repeat * span + (self.repeat - 1.0) * self.delay.max(0.0)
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
    // Ende beim Einmal-Abspielen: das späteste Element (gfx_data_node.gd end_ms; ohne Elemente unendlich)
    pub fn end_ms(&self) -> f32 {
        let mut end = -1.0f32;
        for d in &self.decals {
            end = end.max(d.end_ms());
        }
        if end >= 0.0 {
            end
        } else {
            f32::INFINITY
        }
    }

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
