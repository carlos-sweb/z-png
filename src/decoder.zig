//! Full ISO/IEC 15948 PNG decoder supporting all 5 color types, bit depths 1/2/4/8/16,
//! all 5 scanline filters, Adam7 interlacing, PLTE/tRNS, ancillary metadata, and
//! strict chunk-order & security validation.

const std = @import("std");
const types = @import("types.zig");
const chunk_mod = @import("chunk.zig");
const zlib = @import("zlib.zig");
const filter = @import("filter.zig");
const adam7 = @import("adam7.zig");

/// Inspect PNG metadata (`IHDR` + ancillary chunks before `IDAT`) without decompressing pixels.
pub fn inspect(png_bytes: []const u8) types.Error!types.Info {
    var reader = try chunk_mod.ChunkReader.init(png_bytes, false);

    const first = (try reader.next()) orelse return error.InvalidIhdr;
    if (!first.eqlType("IHDR")) return error.InvalidIhdr;
    const header = try chunk_mod.parseIhdr(first.data);

    var info: types.Info = .{ .header = header };
    while (try reader.next()) |ch| {
        if (ch.eqlType("IDAT") or ch.eqlType("IEND")) break;
        if (ch.eqlType("tRNS")) {
            info.has_trns = true;
        } else if (ch.eqlType("gAMA") and ch.data.len == 4) {
            info.gamma = std.mem.readInt(u32, ch.data[0..4], .big);
        } else if (ch.eqlType("sRGB") and ch.data.len == 1) {
            info.srgb_intent = ch.data[0];
        } else if (ch.eqlType("pHYs") and ch.data.len == 9) {
            info.phys = .{
                .pixels_per_x = std.mem.readInt(u32, ch.data[0..4], .big),
                .pixels_per_y = std.mem.readInt(u32, ch.data[4..8], .big),
                .unit = ch.data[8],
            };
        } else if (ch.eqlType("cHRM") and ch.data.len == 32) {
            info.chrm = .{
                .white_x = std.mem.readInt(u32, ch.data[0..4], .big),
                .white_y = std.mem.readInt(u32, ch.data[4..8], .big),
                .red_x = std.mem.readInt(u32, ch.data[8..12], .big),
                .red_y = std.mem.readInt(u32, ch.data[12..16], .big),
                .green_x = std.mem.readInt(u32, ch.data[16..20], .big),
                .green_y = std.mem.readInt(u32, ch.data[20..24], .big),
                .blue_x = std.mem.readInt(u32, ch.data[24..28], .big),
                .blue_y = std.mem.readInt(u32, ch.data[28..32], .big),
            };
        }
    }
    return info;
}

/// Decode a complete PNG byte stream into an owned `types.Image`.
pub fn decode(
    allocator: std.mem.Allocator,
    png_bytes: []const u8,
    opts: types.DecodeOptions,
) types.Error!types.Image {
    var reader = try chunk_mod.ChunkReader.init(png_bytes, opts.ignore_ancillary_crc);

    // 1. Mandatory first chunk: IHDR
    const first = (try reader.next()) orelse return error.InvalidIhdr;
    if (!first.eqlType("IHDR")) return error.InvalidIhdr;
    const header = try chunk_mod.parseIhdr(first.data);

    if (opts.max_width > 0 and header.width > opts.max_width) return error.LimitExceeded;
    if (opts.max_height > 0 and header.height > opts.max_height) return error.LimitExceeded;

    var info: types.Info = .{ .header = header };
    var palette_slice: ?[]const u8 = null;
    var trns_slice: ?[]const u8 = null;
    var seen_idat = false;
    var idat_finished = false;
    var seen_iend = false;

    var idat_buf: std.ArrayList(u8) = .empty;
    defer idat_buf.deinit(allocator);

    // 2. Parse chunks enforcing ISO/IEC 15948 §5.6 ordering & constraints
    while (try reader.next()) |ch| {
        if (ch.eqlType("IHDR")) {
            return error.DuplicateCriticalChunk;
        } else if (ch.eqlType("PLTE")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (palette_slice != null) return error.DuplicateCriticalChunk;
            if (header.color_type == .grayscale or header.color_type == .grayscale_alpha) {
                return error.InvalidPlte;
            }
            if (ch.data.len == 0 or ch.data.len > 768 or (ch.data.len % 3) != 0) {
                return error.InvalidPlte;
            }
            if (header.color_type == .indexed) {
                const max_entries = @as(usize, 1) << @intCast(header.bit_depth);
                if (ch.data.len / 3 > max_entries) return error.InvalidPlte;
            }
            palette_slice = ch.data;
        } else if (ch.eqlType("tRNS")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (trns_slice != null) return error.InvalidTrns;
            switch (header.color_type) {
                .grayscale => if (ch.data.len != 2) return error.InvalidTrns,
                .rgb => if (ch.data.len != 6) return error.InvalidTrns,
                .indexed => {
                    const plte = palette_slice orelse return error.InvalidChunkOrder;
                    if (ch.data.len == 0 or ch.data.len > plte.len / 3) return error.InvalidTrns;
                },
                .grayscale_alpha, .rgba => return error.InvalidTrns,
            }
            trns_slice = ch.data;
            info.has_trns = true;
        } else if (ch.eqlType("IDAT")) {
            if (idat_finished) return error.InvalidChunkOrder;
            if (header.color_type == .indexed and palette_slice == null) {
                return error.MissingPlte;
            }
            seen_idat = true;
            if (opts.max_memory_bytes > 0 and idat_buf.items.len + ch.data.len > opts.max_memory_bytes) {
                return error.LimitExceeded;
            }
            idat_buf.appendSlice(allocator, ch.data) catch return error.OutOfMemory;
        } else if (ch.eqlType("IEND")) {
            if (ch.data.len != 0) return error.CorruptChunk;
            seen_iend = true;
            break;
        } else if (ch.eqlType("gAMA")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (ch.data.len == 4) info.gamma = std.mem.readInt(u32, ch.data[0..4], .big);
        } else if (ch.eqlType("sRGB")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (ch.data.len == 1) info.srgb_intent = ch.data[0];
        } else if (ch.eqlType("pHYs")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (ch.data.len == 9) {
                info.phys = .{
                    .pixels_per_x = std.mem.readInt(u32, ch.data[0..4], .big),
                    .pixels_per_y = std.mem.readInt(u32, ch.data[4..8], .big),
                    .unit = ch.data[8],
                };
            }
        } else if (ch.eqlType("cHRM")) {
            if (seen_idat) return error.InvalidChunkOrder;
            if (ch.data.len == 32) {
                info.chrm = .{
                    .white_x = std.mem.readInt(u32, ch.data[0..4], .big),
                    .white_y = std.mem.readInt(u32, ch.data[4..8], .big),
                    .red_x = std.mem.readInt(u32, ch.data[8..12], .big),
                    .red_y = std.mem.readInt(u32, ch.data[12..16], .big),
                    .green_x = std.mem.readInt(u32, ch.data[16..20], .big),
                    .green_y = std.mem.readInt(u32, ch.data[20..24], .big),
                    .blue_x = std.mem.readInt(u32, ch.data[24..28], .big),
                    .blue_y = std.mem.readInt(u32, ch.data[28..32], .big),
                };
            }
        } else {
            if (seen_idat) idat_finished = true;
            if (ch.isCritical()) return error.UnknownCriticalChunk;
        }
        if (seen_idat and !ch.eqlType("IDAT")) idat_finished = true;
    }

    if (!seen_idat) return error.MissingIdat;
    if (!seen_iend) return error.MissingIend;
    if (header.color_type == .indexed and palette_slice == null) return error.MissingPlte;

    // 3. Validate memory limits before allocating
    const expected_raw = try adam7.expectedDecompressedSize(header);
    const full_row_bytes = try header.scanlineBytes(header.width);
    const native_size = std.math.mul(usize, full_row_bytes, header.height) catch
        return error.LimitExceeded;

    if (opts.max_memory_bytes > 0) {
        if (expected_raw > opts.max_memory_bytes or native_size > opts.max_memory_bytes) {
            return error.LimitExceeded;
        }
    }

    // 4. Decompress concatenated IDAT zlib stream
    const raw = try zlib.decompress(allocator, idat_buf.items, expected_raw);
    defer allocator.free(raw);
    if (raw.len < expected_raw) return error.IncompleteImageData;

    // 5. Unfilter + optional Adam7 de-interlace into `native_pixels`
    const native_pixels = allocator.alloc(u8, native_size) catch return error.OutOfMemory;
    errdefer allocator.free(native_pixels);

    const bpp = header.filterBytesPerPixel();
    switch (header.interlace) {
        .none => {
            var offset: usize = 0;
            var y: u32 = 0;
            while (y < header.height) : (y += 1) {
                const ft = try filter.FilterType.fromByte(raw[offset]);
                offset += 1;
                const dst_row = native_pixels[@as(usize, y) * full_row_bytes ..][0..full_row_bytes];
                @memcpy(dst_row, raw[offset..][0..full_row_bytes]);
                offset += full_row_bytes;
                const prev_row: ?[]const u8 = if (y == 0)
                    null
                else
                    native_pixels[@as(usize, y - 1) * full_row_bytes ..][0..full_row_bytes];
                filter.unfilterScanline(ft, dst_row, prev_row, bpp);
            }
        },
        .adam7 => {
            @memset(native_pixels, 0);
            const bpp_bits = header.bitsPerPixel();
            var offset: usize = 0;
            for (adam7.passes) |pass| {
                const pw = pass.width(header.width);
                const ph = pass.height(header.height);
                if (pw == 0 or ph == 0) continue;

                const pass_row_bytes = try header.scanlineBytes(pw);
                const cur_row = allocator.alloc(u8, pass_row_bytes) catch return error.OutOfMemory;
                defer allocator.free(cur_row);
                const prev_row_buf = allocator.alloc(u8, pass_row_bytes) catch return error.OutOfMemory;
                defer allocator.free(prev_row_buf);

                var py: u32 = 0;
                while (py < ph) : (py += 1) {
                    const ft = try filter.FilterType.fromByte(raw[offset]);
                    offset += 1;
                    @memcpy(cur_row, raw[offset..][0..pass_row_bytes]);
                    offset += pass_row_bytes;

                    const prev_opt: ?[]const u8 = if (py == 0) null else prev_row_buf;
                    filter.unfilterScanline(ft, cur_row, prev_opt, bpp);
                    adam7.scatterRow(pass, py, pw, cur_row, native_pixels, full_row_bytes, bpp_bits);
                    @memcpy(prev_row_buf, cur_row);
                }
            }
        },
    }

    // 6. Return native or convert to requested normalized 8-bit format
    if (opts.target_format == .native) {
        var owned_plte: ?[]u8 = null;
        errdefer if (owned_plte) |p| allocator.free(p);
        if (palette_slice) |p| {
            owned_plte = allocator.dupe(u8, p) catch return error.OutOfMemory;
        }
        var owned_trns: ?[]u8 = null;
        if (trns_slice) |t| {
            owned_trns = allocator.dupe(u8, t) catch return error.OutOfMemory;
        }
        return .{
            .width = header.width,
            .height = header.height,
            .color_type = header.color_type,
            .bit_depth = header.bit_depth,
            .pixels = native_pixels,
            .info = info,
            .palette = owned_plte,
            .trns = owned_trns,
        };
    }

    defer allocator.free(native_pixels);
    const converted = try convertToTarget(
        allocator,
        header,
        native_pixels,
        full_row_bytes,
        palette_slice,
        trns_slice,
        opts.target_format,
        opts.max_memory_bytes,
    );
    const out_color: types.ColorType = switch (opts.target_format) {
        .rgba8 => .rgba,
        .rgb8 => .rgb,
        .gray8 => .grayscale,
        .gray_alpha8 => .grayscale_alpha,
        .native => unreachable,
    };
    return .{
        .width = header.width,
        .height = header.height,
        .color_type = out_color,
        .bit_depth = 8,
        .pixels = converted,
        .info = info,
    };
}

inline fn scaleSubByteTo8(sample: u8, bit_depth: u8) u8 {
    return switch (bit_depth) {
        1 => if (sample != 0) 255 else 0,
        2 => sample * 85,
        4 => sample * 17,
        else => sample,
    };
}

inline fn extractSubByte(row: []const u8, x: u32, bit_depth: u8) u8 {
    const ppb: u32 = 8 / @as(u32, bit_depth);
    const byte = row[x / ppb];
    const shift: u3 = @intCast(8 - bit_depth - (x % ppb) * bit_depth);
    const mask: u8 = @intCast((@as(u16, 1) << @intCast(bit_depth)) - 1);
    return (byte >> shift) & mask;
}

fn convertToTarget(
    allocator: std.mem.Allocator,
    header: types.Header,
    native: []const u8,
    row_bytes: usize,
    palette: ?[]const u8,
    trns: ?[]const u8,
    target: types.TargetFormat,
    max_memory: usize,
) types.Error![]u8 {
    const out_channels: usize = switch (target) {
        .rgba8 => 4,
        .rgb8 => 3,
        .gray8 => 1,
        .gray_alpha8 => 2,
        .native => unreachable,
    };
    const pixel_count = std.math.mul(usize, header.width, header.height) catch
        return error.LimitExceeded;
    const out_len = std.math.mul(usize, pixel_count, out_channels) catch
        return error.LimitExceeded;
    if (max_memory > 0 and out_len > max_memory) return error.LimitExceeded;

    const out = allocator.alloc(u8, out_len) catch return error.OutOfMemory;
    errdefer allocator.free(out);

    var out_idx: usize = 0;
    var y: u32 = 0;
    while (y < header.height) : (y += 1) {
        const row = native[@as(usize, y) * row_bytes ..][0..row_bytes];
        var x: u32 = 0;
        while (x < header.width) : (x += 1) {
            var r: u8 = 0;
            var g: u8 = 0;
            var b: u8 = 0;
            var a: u8 = 255;

            switch (header.color_type) {
                .grayscale => {
                    if (header.bit_depth == 16) {
                        const off = @as(usize, x) * 2;
                        const v16 = std.mem.readInt(u16, row[off..][0..2], .big);
                        const v8: u8 = @intCast(v16 >> 8);
                        r = v8;
                        g = v8;
                        b = v8;
                        if (trns) |t| {
                            const key = std.mem.readInt(u16, t[0..2], .big);
                            if (v16 == key) a = 0;
                        }
                    } else if (header.bit_depth == 8) {
                        const v8 = row[x];
                        r = v8;
                        g = v8;
                        b = v8;
                        if (trns) |t| {
                            const key = std.mem.readInt(u16, t[0..2], .big);
                            if (v8 == key) a = 0;
                        }
                    } else {
                        const raw_s = extractSubByte(row, x, header.bit_depth);
                        const v8 = scaleSubByteTo8(raw_s, header.bit_depth);
                        r = v8;
                        g = v8;
                        b = v8;
                        if (trns) |t| {
                            const key = std.mem.readInt(u16, t[0..2], .big);
                            if (raw_s == key) a = 0;
                        }
                    }
                },
                .rgb => {
                    if (header.bit_depth == 16) {
                        const off = @as(usize, x) * 6;
                        const r16 = std.mem.readInt(u16, row[off..][0..2], .big);
                        const g16 = std.mem.readInt(u16, row[off + 2 ..][0..2], .big);
                        const b16 = std.mem.readInt(u16, row[off + 4 ..][0..2], .big);
                        r = @intCast(r16 >> 8);
                        g = @intCast(g16 >> 8);
                        b = @intCast(b16 >> 8);
                        if (trns) |t| {
                            const kr = std.mem.readInt(u16, t[0..2], .big);
                            const kg = std.mem.readInt(u16, t[2..4], .big);
                            const kb = std.mem.readInt(u16, t[4..6], .big);
                            if (r16 == kr and g16 == kg and b16 == kb) a = 0;
                        }
                    } else {
                        const off = @as(usize, x) * 3;
                        r = row[off];
                        g = row[off + 1];
                        b = row[off + 2];
                        if (trns) |t| {
                            const kr = std.mem.readInt(u16, t[0..2], .big);
                            const kg = std.mem.readInt(u16, t[2..4], .big);
                            const kb = std.mem.readInt(u16, t[4..6], .big);
                            if (r == kr and g == kg and b == kb) a = 0;
                        }
                    }
                },
                .indexed => {
                    const plte = palette orelse return error.MissingPlte;
                    const idx: usize = if (header.bit_depth == 8)
                        row[x]
                    else
                        extractSubByte(row, x, header.bit_depth);
                    if (idx * 3 + 2 >= plte.len) return error.CorruptChunk;
                    r = plte[idx * 3];
                    g = plte[idx * 3 + 1];
                    b = plte[idx * 3 + 2];
                    if (trns) |t| {
                        if (idx < t.len) a = t[idx];
                    }
                },
                .grayscale_alpha => {
                    if (header.bit_depth == 16) {
                        const off = @as(usize, x) * 4;
                        const v8 = row[off];
                        r = v8;
                        g = v8;
                        b = v8;
                        a = row[off + 2];
                    } else {
                        const off = @as(usize, x) * 2;
                        const v8 = row[off];
                        r = v8;
                        g = v8;
                        b = v8;
                        a = row[off + 1];
                    }
                },
                .rgba => {
                    if (header.bit_depth == 16) {
                        const off = @as(usize, x) * 8;
                        r = row[off];
                        g = row[off + 2];
                        b = row[off + 4];
                        a = row[off + 6];
                    } else {
                        const off = @as(usize, x) * 4;
                        r = row[off];
                        g = row[off + 1];
                        b = row[off + 2];
                        a = row[off + 3];
                    }
                },
            }

            switch (target) {
                .rgba8 => {
                    out[out_idx] = r;
                    out[out_idx + 1] = g;
                    out[out_idx + 2] = b;
                    out[out_idx + 3] = a;
                    out_idx += 4;
                },
                .rgb8 => {
                    out[out_idx] = r;
                    out[out_idx + 1] = g;
                    out[out_idx + 2] = b;
                    out_idx += 3;
                },
                .gray8 => {
                    // ITU-R BT.601 luma when source is RGB/RGBA; exact when grayscale
                    const luma: u8 = if (r == g and g == b)
                        r
                    else
                        @intCast((@as(u32, r) * 77 + @as(u32, g) * 150 + @as(u32, b) * 29 + 128) >> 8);
                    out[out_idx] = luma;
                    out_idx += 1;
                },
                .gray_alpha8 => {
                    const luma: u8 = if (r == g and g == b)
                        r
                    else
                        @intCast((@as(u32, r) * 77 + @as(u32, g) * 150 + @as(u32, b) * 29 + 128) >> 8);
                    out[out_idx] = luma;
                    out[out_idx + 1] = a;
                    out_idx += 2;
                },
                .native => unreachable,
            }
        }
    }

    return out;
}
