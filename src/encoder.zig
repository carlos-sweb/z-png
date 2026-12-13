//! Full ISO/IEC 15948 PNG encoder supporting all 5 color types, bit depths 1/2/4/8/16,
//! adaptive filtering (auto + fixed), Adam7 interlacing, PLTE/tRNS/gAMA/pHYs, and
//! pure-Zig zlib/DEFLATE compression.

const std = @import("std");
const types = @import("types.zig");
const chunk_mod = @import("chunk.zig");
const zlib = @import("zlib.zig");
const filter = @import("filter.zig");
const adam7 = @import("adam7.zig");

/// Encode raw image pixel data into a complete ISO/IEC 15948 PNG byte stream.
pub fn encode(
    allocator: std.mem.Allocator,
    input: types.EncodeInput,
    opts: types.EncodeOptions,
) types.Error![]u8 {
    // 1. Validate dimensions, color type, bit depth, and buffer length
    if (input.width == 0 or input.height == 0) return error.InvalidArgument;
    if (input.width > types.max_spec_dimension or input.height > types.max_spec_dimension) {
        return error.InvalidArgument;
    }
    if (!input.color_type.isValidBitDepth(input.bit_depth)) return error.InvalidArgument;

    const header: types.Header = .{
        .width = input.width,
        .height = input.height,
        .bit_depth = input.bit_depth,
        .color_type = input.color_type,
        .interlace = opts.interlace,
    };

    const full_row_bytes = try header.scanlineBytes(header.width);
    const expected_pixels = std.math.mul(usize, full_row_bytes, header.height) catch
        return error.LimitExceeded;
    if (input.pixels.len < expected_pixels) return error.InvalidArgument;

    // Validate PLTE if indexed or provided
    if (input.color_type == .indexed) {
        const plte = opts.palette orelse return error.MissingPlte;
        if (plte.len == 0 or plte.len > 768 or (plte.len % 3) != 0) return error.InvalidPlte;
        const max_entries = @as(usize, 1) << @intCast(input.bit_depth);
        if (plte.len / 3 > max_entries) return error.InvalidPlte;
    } else if (opts.palette) |plte| {
        if (input.color_type == .grayscale or input.color_type == .grayscale_alpha) {
            return error.InvalidPlte;
        }
        if (plte.len == 0 or plte.len > 768 or (plte.len % 3) != 0) return error.InvalidPlte;
    }

    // Validate tRNS if provided
    if (opts.trns) |trns| {
        switch (input.color_type) {
            .grayscale => if (trns.len != 2) return error.InvalidTrns,
            .rgb => if (trns.len != 6) return error.InvalidTrns,
            .indexed => {
                const plte = opts.palette orelse return error.MissingPlte;
                if (trns.len == 0 or trns.len > plte.len / 3) return error.InvalidTrns;
            },
            .grayscale_alpha, .rgba => return error.InvalidTrns,
        }
    }

    // 2. Build filtered scanline stream (standard or Adam7)
    const filtered_size = try adam7.expectedDecompressedSize(header);
    const filtered = allocator.alloc(u8, filtered_size) catch return error.OutOfMemory;
    defer allocator.free(filtered);

    const bpp = header.filterBytesPerPixel();
    const scratch = allocator.alloc(u8, full_row_bytes) catch return error.OutOfMemory;
    defer allocator.free(scratch);

    switch (opts.interlace) {
        .none => {
            var out_pos: usize = 0;
            var y: u32 = 0;
            while (y < header.height) : (y += 1) {
                const raw_row = input.pixels[@as(usize, y) * full_row_bytes ..][0..full_row_bytes];
                const prev_row: ?[]const u8 = if (y == 0)
                    null
                else
                    input.pixels[@as(usize, y - 1) * full_row_bytes ..][0..full_row_bytes];
                const ft = filter.chooseBestFilter(
                    opts.filter,
                    raw_row,
                    prev_row,
                    bpp,
                    filtered[out_pos + 1 ..][0..full_row_bytes],
                    scratch,
                );
                filtered[out_pos] = @backingInt(ft);
                out_pos += 1 + full_row_bytes;
            }
        },
        .adam7 => {
            const bpp_bits = header.bitsPerPixel();
            const cur_row = allocator.alloc(u8, full_row_bytes) catch return error.OutOfMemory;
            defer allocator.free(cur_row);
            const prev_row_buf = allocator.alloc(u8, full_row_bytes) catch return error.OutOfMemory;
            defer allocator.free(prev_row_buf);

            var out_pos: usize = 0;
            for (adam7.passes) |pass| {
                const pw = pass.width(header.width);
                const ph = pass.height(header.height);
                if (pw == 0 or ph == 0) continue;

                const pass_row_bytes = try header.scanlineBytes(pw);
                var py: u32 = 0;
                while (py < ph) : (py += 1) {
                    const row_slice = cur_row[0..pass_row_bytes];
                    adam7.gatherRow(pass, py, pw, input.pixels, full_row_bytes, row_slice, bpp_bits);

                    const prev_opt: ?[]const u8 = if (py == 0) null else prev_row_buf[0..pass_row_bytes];
                    const ft = filter.chooseBestFilter(
                        opts.filter,
                        row_slice,
                        prev_opt,
                        bpp,
                        filtered[out_pos + 1 ..][0..pass_row_bytes],
                        scratch[0..pass_row_bytes],
                    );
                    filtered[out_pos] = @backingInt(ft);
                    out_pos += 1 + pass_row_bytes;
                    @memcpy(prev_row_buf[0..pass_row_bytes], row_slice);
                }
            }
        },
    }

    // 3. Compress filtered scanlines into a zlib stream
    const compressed = try zlib.compress(allocator, filtered, opts.compression);
    defer allocator.free(compressed);

    // 4. Assemble PNG chunks in strict ISO/IEC 15948 order
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    out.appendSlice(allocator, &types.png_signature) catch return error.OutOfMemory;

    const ihdr = chunk_mod.encodeIhdrPayload(header);
    try chunk_mod.appendChunk(&out, allocator, "IHDR".*, &ihdr);

    if (opts.gamma != 0) {
        var g_buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &g_buf, opts.gamma, .big);
        try chunk_mod.appendChunk(&out, allocator, "gAMA".*, &g_buf);
    }

    if (opts.phys) |p| {
        var p_buf: [9]u8 = undefined;
        std.mem.writeInt(u32, p_buf[0..4], p.pixels_per_x, .big);
        std.mem.writeInt(u32, p_buf[4..8], p.pixels_per_y, .big);
        p_buf[8] = p.unit;
        try chunk_mod.appendChunk(&out, allocator, "pHYs".*, &p_buf);
    }

    if (opts.palette) |plte| {
        try chunk_mod.appendChunk(&out, allocator, "PLTE".*, plte);
    }

    if (opts.trns) |trns| {
        try chunk_mod.appendChunk(&out, allocator, "tRNS".*, trns);
    }

    // Split IDAT into 64 KiB chunks (idiomatic, friendly to streaming decoders)
    const idat_chunk_size: usize = 65536;
    if (compressed.len == 0) {
        try chunk_mod.appendChunk(&out, allocator, "IDAT".*, &.{});
    } else {
        var offset: usize = 0;
        while (offset < compressed.len) {
            const take = @min(idat_chunk_size, compressed.len - offset);
            try chunk_mod.appendChunk(&out, allocator, "IDAT".*, compressed[offset..][0..take]);
            offset += take;
        }
    }

    try chunk_mod.appendChunk(&out, allocator, "IEND".*, &.{});

    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}
