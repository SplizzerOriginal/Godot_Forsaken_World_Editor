#!/bin/bash
# =====================================================================================================================
# Baut die native Laufzeit (rust/, godot-rust/gdext) und legt sie nach bin/libfw_gfx.linux.x86_64.so
# (Performance-Fahrplan 3, N1). Gebaut wird im offiziellen Rust-Container (podman) auf Debian 11 mit glibc 2.31 - eine
# auf einem neueren System gebaute Bibliothek lädt auf älteren nicht (gesehen: sqlite3.gd braucht glibc 2.38, der Laptop
# mit Linux Mint 21.3 hat 2.35). Danach prüft das Skript die höchste benötigte glibc-Version.
#     bash bauen.sh            Release-Bau (für Editor, Tests und Export)
#     bash bauen.sh debug      Debug-Bau mit Prüfungen (zum Fehlersuchen; ersetzt die Bibliothek bis zum nächsten Release)
#     bash bauen.sh test [Ordner]   Rust-Tests (ohne Godot); mit Ordner zusätzlich alle .gfx-Texte darin (UTF-8) durch
#                              Leser, Übersetzer und Format (z.B. ausgepackte Spieldaten); baut keine Bibliothek
# Zwischenstände (target/, Cargo-Cache) liegen außerhalb des Projekts: ${XDG_CACHE_HOME:-~/.cache}/fw_gfx_bau.
# Der Editor lädt die neue Bibliothek selbst nach (reloadable in fw_gfx.gdextension).
# Braucht: podman und einmal "podman pull docker.io/library/rust:1-slim-bullseye" (~300 MB).
# =====================================================================================================================
set -e
HIER=$(cd "$(dirname "$0")" && pwd)
BAU="${XDG_CACHE_HOME:-$HOME/.cache}/fw_gfx_bau"
ABBILD="docker.io/library/rust@sha256:edaba24b1c1f5e231b76d65619b76610bf531f1aced9b31a7552b8f855f193dd" # 1.98, Debian 11
GLIBC_GRENZE="2.31"
MODUS="${1:-release}"
mkdir -p "$BAU" "$HIER/bin"

if [ "$MODUS" = test ]; then
	EXTRA=()
	if [ -n "$2" ]; then EXTRA=(-v "$(cd "$2" && pwd):/gfx:ro" -e FWGX_DUMP=/gfx); fi
	exec podman run --rm -v "$HIER/rust:/src" -v "$BAU:/bau" -e CARGO_HOME=/bau/cargo -e CARGO_TARGET_DIR=/bau/target \
		"${EXTRA[@]}" -w /src "$ABBILD" cargo test --release --locked -- --nocapture
fi

ARGS=(build)
[ "$MODUS" = release ] && ARGS+=(--release)
[ -f "$HIER/rust/Cargo.lock" ] && ARGS+=(--locked)
podman run --rm -v "$HIER/rust:/src" -v "$BAU:/bau" -e CARGO_HOME=/bau/cargo -e CARGO_TARGET_DIR=/bau/target \
	-w /src "$ABBILD" cargo "${ARGS[@]}"

ZIEL="$HIER/bin/libfw_gfx.linux.x86_64.so"
cp "$BAU/target/$MODUS/libfw_gfx.so" "$ZIEL.neu"
mv "$ZIEL.neu" "$ZIEL" # in einem Schritt: der Editor sieht nie eine halbe Datei

HOECHSTE=$(objdump -T "$ZIEL" | grep -oE 'GLIBC_[0-9.]+' | sed 's/GLIBC_//' | sort -V | tail -1)
echo "Gebaut ($MODUS): $ZIEL, $(du -h "$ZIEL" | cut -f1), braucht glibc bis $HOECHSTE"
if [ "$(printf '%s\n%s\n' "$HOECHSTE" "$GLIBC_GRENZE" | sort -V | tail -1)" != "$GLIBC_GRENZE" ]; then
	echo "FEHLER: braucht glibc $HOECHSTE, erlaubt sind höchstens $GLIBC_GRENZE" >&2
	exit 1
fi
