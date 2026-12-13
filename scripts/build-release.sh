#!/usr/bin/env bash
set -euo pipefail

# Cross-compile libzpng (C-ABI v1) for 7 static (.a) + 3 Linux GNU (.so) targets
# and package EVERYTHING into ONE unified archive: dist/vX.Y.Z/libzpng-vX.Y.Z.tar.gz

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

VERSION="$(grep -E '^\s*\.version\s*=' build.zig.zon | head -n1 | sed -E 's/.*"([^"]+)".*/\1/')"
DIST_DIR="$ROOT_DIR/dist/v${VERSION}"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

mkdir -p "$DIST_DIR" "$STAGE_DIR/include" "$STAGE_DIR/lib"
cp include/zpng.h "$STAGE_DIR/include/zpng.h"

STATIC_TARGETS=(
  x86_64-linux-musl
  aarch64-linux-musl
  riscv64-linux-musl
  aarch64-macos
  x86_64-macos
  x86_64-freebsd
  aarch64-freebsd
)

DYNAMIC_TARGETS=(
  x86_64-linux-gnu
  aarch64-linux-gnu
  riscv64-linux-gnu
)

WINDOWS_TARGETS=(
  x86_64-windows-gnu
  aarch64-windows-gnu
)

echo "=== Building libzpng v${VERSION} (9 static + 5 dynamic targets, ReleaseFast) ==="

for t in "${STATIC_TARGETS[@]}"; do
  echo "--> [$t] Building libzpng.a..."
  OUT_PREFIX="$STAGE_DIR/tmp-$t"
  zig build lib -Dlinkage=static -Doptimize=ReleaseFast -Dtarget="$t" --prefix "$OUT_PREFIX"
  mkdir -p "$STAGE_DIR/lib/$t"
  cp -a "$OUT_PREFIX/lib/libzpng.a" "$STAGE_DIR/lib/$t/"
  rm -rf "$OUT_PREFIX"
done

for t in "${DYNAMIC_TARGETS[@]}"; do
  echo "--> [$t] Building libzpng.so..."
  OUT_PREFIX="$STAGE_DIR/tmp-$t"
  zig build lib -Dlinkage=dynamic -Doptimize=ReleaseFast -Dtarget="$t" --prefix "$OUT_PREFIX"
  mkdir -p "$STAGE_DIR/lib/$t"
  cp -a "$OUT_PREFIX/lib/libzpng.so"* "$STAGE_DIR/lib/$t/"
  rm -rf "$OUT_PREFIX"
done

for t in "${WINDOWS_TARGETS[@]}"; do
  echo "--> [$t] Building static zpng.lib..."
  OUT_PREFIX="$STAGE_DIR/tmp-${t}-static"
  zig build lib -Dlinkage=static -Doptimize=ReleaseFast -Dtarget="$t" --prefix "$OUT_PREFIX"
  mkdir -p "$STAGE_DIR/lib/$t"
  cp -a "$OUT_PREFIX/lib/"*zpng* "$STAGE_DIR/lib/$t/"
  rm -rf "$OUT_PREFIX"

  echo "--> [$t] Building dynamic zpng.dll..."
  OUT_PREFIX="$STAGE_DIR/tmp-${t}-dyn"
  zig build lib -Dlinkage=dynamic -Doptimize=ReleaseFast -Dtarget="$t" --prefix "$OUT_PREFIX"
  mkdir -p "$STAGE_DIR/lib/${t}-shared"
  [ -d "$OUT_PREFIX/bin" ] && cp -a "$OUT_PREFIX/bin/"*zpng* "$STAGE_DIR/lib/${t}-shared/" || true
  [ -d "$OUT_PREFIX/lib" ] && cp -a "$OUT_PREFIX/lib/"*zpng* "$STAGE_DIR/lib/${t}-shared/" || true
  rm -rf "$OUT_PREFIX"
done

ARCHIVE="libzpng-v${VERSION}.tar.gz"
tar -czf "$DIST_DIR/$ARCHIVE" -C "$STAGE_DIR" include lib

echo ""
echo "=== Generating SHA256SUMS.txt ==="
(cd "$DIST_DIR" && sha256sum "$ARCHIVE" > SHA256SUMS.txt && cat SHA256SUMS.txt)
echo ""
echo "OK: dist/v${VERSION}/${ARCHIVE} ($(du -h "$DIST_DIR/$ARCHIVE" | awk '{print $1}'))"
