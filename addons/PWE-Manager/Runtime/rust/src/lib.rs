// =====================================================================================================================
// Native Laufzeit des PWE-Managers (Performance-Fahrplan 3, Teil N). Rust mit godot-rust/gdext, als GDExtension
// geladen über ../../fw_gfx.gdextension. Später: Übersetzer .gfx -> Kompilat (X2) und Effekt-Manager (C1).
// N1 (Grundlage): die Klasse FwGfxRuntime mit
//   version()                   Name und Version der Bibliothek (zeigt, dass sie geladen ist)
//   sum_f32(Werte)              Summe eines PackedFloat32Array (Datenübergabe Godot -> Rust)
//   bench_particles(Anzahl, Schritte)
//                               Vergleichsrechnung für den Test: einfache Partikel (Bewegung, Schwerkraft, Abprallen am
//                               Boden) in f64 - dieselbe Rechnung in GDScript ergibt dieselbe Prüfsumme
// Alle Funktionen sind statisch; die Klasse läuft auch im Editor (tool), damit die GFX-Werkbank (E3) sie nutzen kann.
// =====================================================================================================================

use godot::prelude::*;

struct FwGfx;

#[gdextension]
unsafe impl ExtensionLibrary for FwGfx {}

#[derive(GodotClass)]
#[class(tool, init, base = RefCounted)]
pub struct FwGfxRuntime {
    base: Base<RefCounted>,
}

#[godot_api]
impl FwGfxRuntime {
    /// Name und Version der nativen Laufzeit
    #[func]
    fn version() -> GString {
        GString::from(concat!("fw_gfx ", env!("CARGO_PKG_VERSION"), " (gdext 0.5.6)"))
    }

    /// Summe aller Werte (in f64 gerechnet)
    #[func]
    fn sum_f32(values: PackedFloat32Array) -> f64 {
        values.as_slice().iter().map(|v| *v as f64).sum()
    }

    /// Vergleichsrechnung: count Partikel, steps Schritte zu 1/60 s -> Prüfsumme (Summe aller Endpositionen)
    #[func]
    fn bench_particles(count: i64, steps: i64) -> f64 {
        let n = count.max(0) as usize;
        let dt = 1.0 / 60.0;
        let mut px = vec![0.0f64; n];
        let mut py = vec![0.0f64; n];
        let mut vx = vec![0.0f64; n];
        let mut vy = vec![0.0f64; n];
        for i in 0..n {
            let f = i as f64;
            py[i] = 1.0 + (f % 7.0);
            vx[i] = (f % 5.0) - 2.0;
            vy[i] = (f % 3.0) * 2.0;
        }
        for _ in 0..steps.max(0) {
            for i in 0..n {
                vy[i] -= 9.81 * dt;
                px[i] += vx[i] * dt;
                py[i] += vy[i] * dt;
                if py[i] < 0.0 {
                    py[i] = -py[i] * 0.5;
                    vy[i] = -vy[i] * 0.5;
                }
            }
        }
        let mut sum = 0.0;
        for i in 0..n {
            sum += px[i] + py[i];
        }
        sum
    }
}
