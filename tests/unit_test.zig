const std = @import("std");
const zpng = @import("zpng");

test "CRC-32 IEEE 802.3 matches PNG IEND golden vector" {
    // Official ISO/IEC 15948 IEND chunk CRC is 0xAE426082.
    try std.testing.expectEqual(@as(u32, 0xAE426082), zpng.crc32.chunkCrc("IEND".*, &.{}));
}

test "Adler-32 matches RFC 1950 vector" {
    try std.testing.expectEqual(@as(u32, 0x11E60398), zpng.crc32.adler32("Wikipedia"));
}

test "zlib compress + decompress roundtrip across all 4 levels" {
    const allocator = std.testing.allocator;
    var payload: [4096]u8 = undefined;
    for (&payload, 0..) |*b, i| {
        b.* = @intCast((i * 37 + (i / 17)) & 0xFF);
    }

    const levels = [_]zpng.CompressionLevel{ .none, .fast, .default, .best };
    for (levels) |lvl| {
        const compressed = try zpng.zlib.compress(allocator, &payload, lvl);
        defer allocator.free(compressed);

        const decompressed = try zpng.zlib.decompress(allocator, compressed, payload.len + 64);
        defer allocator.free(decompressed);

        try std.testing.expectEqualSlices(u8, &payload, decompressed);
    }
}

test "all 5 PNG scanline filters roundtrip for bpp 1..8" {
    const allocator = std.testing.allocator;
    const bpps = [_]usize{ 1, 2, 3, 4, 6, 8 };
    const filters = [_]zpng.filter.FilterType{ .none, .sub, .up, .average, .paeth };

    for (bpps) |bpp| {
        const len = bpp * 31;
        const prev = try allocator.alloc(u8, len);
        defer allocator.free(prev);
        const raw = try allocator.alloc(u8, len);
        defer allocator.free(raw);
        const encoded = try allocator.alloc(u8, len);
        defer allocator.free(encoded);
        const decoded = try allocator.alloc(u8, len);
        defer allocator.free(decoded);

        for (0..len) |i| {
            prev[i] = @intCast((i * 13 + 7) & 0xFF);
            raw[i] = @intCast((i * 29 + 3) & 0xFF);
        }

        for (filters) |ft| {
            // Row 0 (prev = null)
            zpng.filter.filterScanline(ft, raw, null, bpp, encoded);
            @memcpy(decoded, encoded);
            zpng.filter.unfilterScanline(ft, decoded, null, bpp);
            try std.testing.expectEqualSlices(u8, raw, decoded);

            // Row N (prev != null)
            zpng.filter.filterScanline(ft, raw, prev, bpp, encoded);
            @memcpy(decoded, encoded);
            zpng.filter.unfilterScanline(ft, decoded, prev, bpp);
            try std.testing.expectEqualSlices(u8, raw, decoded);
        }
    }
}

test "Adam7 geometry covers every pixel exactly once on edge dimensions" {
    const allocator = std.testing.allocator;
    const dims = [_][2]u32{
        .{ 1, 1 },
        .{ 1, 7 },
        .{ 7, 1 },
        .{ 8, 8 },
        .{ 9, 13 },
        .{ 15, 17 },
        .{ 33, 29 },
    };

    for (dims) |d| {
        const w = d[0];
        const h = d[1];
        const seen = try allocator.alloc(u8, w * h);
        defer allocator.free(seen);
        @memset(seen, 0);

        for (zpng.adam7.passes) |pass| {
            const pw = pass.width(w);
            const ph = pass.height(h);
            var py: u32 = 0;
            while (py < ph) : (py += 1) {
                var px: u32 = 0;
                while (px < pw) : (px += 1) {
                    const gx = pass.x_start + px * pass.x_step;
                    const gy = pass.y_start + py * pass.y_step;
                    try std.testing.expect(gx < w and gy < h);
                    seen[gy * w + gx] += 1;
                }
            }
        }

        for (seen) |count| {
            try std.testing.expectEqual(@as(u8, 1), count);
        }
    }
}
