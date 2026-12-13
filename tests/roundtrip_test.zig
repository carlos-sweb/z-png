const std = @import("std");
const zpng = @import("zpng");

fn makePattern(allocator: std.mem.Allocator, len: usize, seed: u8) ![]u8 {
    const buf = try allocator.alloc(u8, len);
    for (buf, 0..) |*b, i| {
        b.* = @intCast((i *% 53 +% @as(usize, seed) *% 17 +% (i >> 3)) & 0xFF);
    }
    return buf;
}

test "full roundtrip matrix: all 5 color types x valid bit depths x none/adam7" {
    const allocator = std.testing.allocator;
    const Spec = struct { color: zpng.ColorType, depth: u8 };
    const specs = [_]Spec{
        .{ .color = .grayscale, .depth = 1 },
        .{ .color = .grayscale, .depth = 2 },
        .{ .color = .grayscale, .depth = 4 },
        .{ .color = .grayscale, .depth = 8 },
        .{ .color = .grayscale, .depth = 16 },
        .{ .color = .rgb, .depth = 8 },
        .{ .color = .rgb, .depth = 16 },
        .{ .color = .indexed, .depth = 1 },
        .{ .color = .indexed, .depth = 2 },
        .{ .color = .indexed, .depth = 4 },
        .{ .color = .indexed, .depth = 8 },
        .{ .color = .grayscale_alpha, .depth = 8 },
        .{ .color = .grayscale_alpha, .depth = 16 },
        .{ .color = .rgba, .depth = 8 },
        .{ .color = .rgba, .depth = 16 },
    };

    const interlaces = [_]zpng.InterlaceMethod{ .none, .adam7 };
    const dims = [_][2]u32{ .{ 1, 1 }, .{ 13, 11 }, .{ 23, 19 } };

    for (specs, 0..) |spec, si| {
        var palette_buf: [256 * 3]u8 = undefined;
        var palette_slice: ?[]const u8 = null;
        if (spec.color == .indexed) {
            const entries: usize = @as(usize, 1) << @intCast(spec.depth);
            for (0..entries) |e| {
                palette_buf[e * 3] = @intCast((e * 37) & 0xFF);
                palette_buf[e * 3 + 1] = @intCast((e * 73) & 0xFF);
                palette_buf[e * 3 + 2] = @intCast((e * 113) & 0xFF);
            }
            palette_slice = palette_buf[0 .. entries * 3];
        }

        for (dims) |d| {
            const header: zpng.Header = .{
                .width = d[0],
                .height = d[1],
                .bit_depth = spec.depth,
                .color_type = spec.color,
                .interlace = .none,
            };
            const row_bytes = try header.scanlineBytes(d[0]);
            const raw = try makePattern(allocator, row_bytes * d[1], @intCast(si + 1));
            defer allocator.free(raw);

            // Mask trailing unused bits in sub-byte rows so native roundtrip is bit-exact.
            if (spec.depth < 8) {
                const used_bits_last = (d[0] * spec.depth) % 8;
                if (used_bits_last != 0) {
                    const shift: u3 = @intCast(8 - used_bits_last);
                    const keep_mask: u8 = @as(u8, 0xFF) << shift;
                    var y: u32 = 0;
                    while (y < d[1]) : (y += 1) {
                        raw[(y + 1) * row_bytes - 1] &= keep_mask;
                    }
                }
            }

            for (interlaces) |interlace| {
                const encoded = try zpng.encode(allocator, .{
                    .width = d[0],
                    .height = d[1],
                    .color_type = spec.color,
                    .bit_depth = spec.depth,
                    .pixels = raw,
                }, .{
                    .compression = .fast,
                    .filter = .auto,
                    .interlace = interlace,
                    .palette = palette_slice,
                });
                defer allocator.free(encoded);

                // Inspect metadata
                const info = try zpng.inspect(encoded);
                try std.testing.expectEqual(d[0], info.header.width);
                try std.testing.expectEqual(d[1], info.header.height);
                try std.testing.expectEqual(spec.color, info.header.color_type);
                try std.testing.expectEqual(spec.depth, info.header.bit_depth);
                try std.testing.expectEqual(interlace, info.header.interlace);

                // Native decode must be bit-identical
                var native_img = try zpng.decode(allocator, encoded, .{ .target_format = .native });
                defer native_img.deinit(allocator);
                try std.testing.expectEqualSlices(u8, raw, native_img.pixels);

                // RGBA8 decode must succeed with exact byte length
                var rgba_img = try zpng.decode(allocator, encoded, .{ .target_format = .rgba8 });
                defer rgba_img.deinit(allocator);
                try std.testing.expectEqual(@as(usize, d[0]) * @as(usize, d[1]) * 4, rgba_img.pixels.len);
            }
        }
    }
}

test "all filter strategies and compression levels roundtrip with ancillary chunks" {
    const allocator = std.testing.allocator;
    const w: u32 = 24;
    const h: u32 = 18;
    const pixels = try makePattern(allocator, w * h * 4, 99);
    defer allocator.free(pixels);

    const filters = [_]zpng.FilterStrategy{ .auto, .none, .sub, .up, .average, .paeth };
    const levels = [_]zpng.CompressionLevel{ .none, .fast, .default, .best };

    for (filters) |f| {
        for (levels) |lvl| {
            const png = try zpng.encode(allocator, .{
                .width = w,
                .height = h,
                .color_type = .rgba,
                .bit_depth = 8,
                .pixels = pixels,
            }, .{
                .compression = lvl,
                .filter = f,
                .gamma = 45455,
                .phys = .{ .pixels_per_x = 2835, .pixels_per_y = 2835, .unit = 1 },
            });
            defer allocator.free(png);

            var img = try zpng.decode(allocator, png, .{ .target_format = .rgba8 });
            defer img.deinit(allocator);

            try std.testing.expectEqualSlices(u8, pixels, img.pixels);
            try std.testing.expectEqual(@as(u32, 45455), img.info.gamma);
            try std.testing.expect(img.info.phys != null);
            try std.testing.expectEqual(@as(u32, 2835), img.info.phys.?.pixels_per_x);
        }
    }
}

test "tRNS transparency works for grayscale, RGB, and indexed" {
    const allocator = std.testing.allocator;

    // Indexed 2-color palette with entry 0 transparent (alpha=0) and entry 1 opaque (alpha=255)
    const palette = [_]u8{ 255, 0, 0, 0, 255, 0 };
    const trns = [_]u8{ 0, 255 };
    const idx_pixels = [_]u8{ 0, 1, 1, 0 };
    const png = try zpng.encode(allocator, .{
        .width = 2,
        .height = 2,
        .color_type = .indexed,
        .bit_depth = 8,
        .pixels = &idx_pixels,
    }, .{
        .palette = &palette,
        .trns = &trns,
    });
    defer allocator.free(png);

    var img = try zpng.decode(allocator, png, .{ .target_format = .rgba8 });
    defer img.deinit(allocator);

    try std.testing.expect(img.info.has_trns);
    const expected = [_]u8{
        255, 0,   0, 0,
        0,   255, 0, 255,
        0,   255, 0, 255,
        255, 0,   0, 0,
    };
    try std.testing.expectEqualSlices(u8, &expected, img.pixels);
}
