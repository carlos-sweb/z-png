# z-png

Pure-Zig **ISO/IEC 15948 (PNG 1.2)** decoder & encoder with **zero C dependencies** and a stable **C-ABI v1** (`include/zpng.h`, `libzpng.a`, `libzpng.so`).

## Features

- **100% Pure Zig 0.17.0** — no `libpng`, no `zlib`, no `libc` required for static `.a` builds.
- **Full ISO/IEC 15948 coverage:**
  - All 5 color types: Grayscale (`0`), RGB (`2`), Indexed (`3`), Grayscale+Alpha (`4`), RGBA (`6`).
  - All valid bit depths: `1`, `2`, `4`, `8`, `16` bits.
  - All 5 scanline filters (`None`, `Sub`, `Up`, `Average`, `Paeth`) + `auto` heuristic encoder.
  - Full **Adam7** interlacing (decode & encode).
  - Critical & ancillary chunks: `IHDR`, `PLTE`, `IDAT`, `IEND`, `tRNS`, `gAMA`, `sRGB`, `pHYs`, `cHRM`.
  - Pure-Zig zlib/DEFLATE compression levels (`none`, `fast`, `default`, `best`).
- **Certified with official PngSuite:** 162/162 valid reference PNGs decoded & roundtripped + 14/14 corrupted `x*.png` files cleanly rejected, zero memory leaks.
- **Security built-in:** `max_width`, `max_height`, `max_memory_bytes` zip-bomb guards, overflow checks, strict CRC-32 & Adler-32 validation.
- **Unified multi-target release (`libzpng-vX.Y.Z.tar.gz`):**
  - 9 static targets (`.a` / `.lib`): `x86_64/aarch64/riscv64-linux-musl`, `x86_64/aarch64-macos`, `x86_64/aarch64-freebsd`, `x86_64/aarch64-windows-gnu`.
  - 5 dynamic targets (`.so` / `.dll`): `x86_64/aarch64/riscv64-linux-gnu`, `x86_64/aarch64-windows-gnu`.

## Quickstart (Zig)

```zig
const zpng = @import("zpng");

const png = try zpng.encode(allocator, .{
    .width = w,
    .height = h,
    .color_type = .rgba,
    .bit_depth = 8,
    .pixels = rgba_bytes,
}, .{});
defer allocator.free(png);

var img = try zpng.decode(allocator, png, .{ .target_format = .rgba8 });
defer img.deinit(allocator);
```

## Quickstart (C)

```c
#include "zpng.h"

uint8_t *png = NULL;
size_t png_len = 0;
if (zpng_encode(rgba, w * h * 4, w, h, ZPNG_COLOR_RGBA, 8, NULL, &png, &png_len) == ZPNG_OK) {
    /* use png[0..png_len] */
    zpng_free(png, png_len);
}
```

## Build & Test

```bash
zig build test                                 # unit + roundtrip + security + 176 PngSuite + C-ABI test
zig build lib -Dlinkage=both -Doptimize=ReleaseFast
bash scripts/build-release.sh                  # unified 7 .a + 3 .so tarball
```

## License

MIT — PngSuite test fixtures © Willem van Schaik (permissive test license).
