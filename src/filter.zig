//! PNG scanline filters (ISO/IEC 15948 §9): None, Sub, Up, Average, Paeth.

const std = @import("std");
const types = @import("types.zig");

pub const FilterType = enum(u8) {
    none = 0,
    sub = 1,
    up = 2,
    average = 3,
    paeth = 4,

    pub fn fromByte(b: u8) types.Error!FilterType {
        return switch (b) {
            0 => .none,
            1 => .sub,
            2 => .up,
            3 => .average,
            4 => .paeth,
            else => error.InvalidFilterType,
        };
    }
};

/// Exact Paeth predictor defined in ISO/IEC 15948 §9.4.
pub inline fn paethPredictor(a: u8, b: u8, c: u8) u8 {
    const ai: i32 = a;
    const bi: i32 = b;
    const ci: i32 = c;
    const p: i32 = ai + bi - ci;
    const pa: u32 = @abs(p - ai);
    const pb: u32 = @abs(p - bi);
    const pc: u32 = @abs(p - ci);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

/// Reconstruct a single filtered scanline in-place (`dst` initially holds filtered bytes,
/// `prev` is the already-reconstructed previous scanline or `null` for row 0).
pub fn unfilterScanline(
    filter_type: FilterType,
    dst: []u8,
    prev: ?[]const u8,
    bpp: usize,
) void {
    switch (filter_type) {
        .none => {},
        .sub => {
            var i: usize = bpp;
            while (i < dst.len) : (i += 1) {
                dst[i] = dst[i] +% dst[i - bpp];
            }
        },
        .up => {
            if (prev) |p| {
                for (dst, p) |*d, up| {
                    d.* = d.* +% up;
                }
            }
        },
        .average => {
            if (prev) |p| {
                const head = @min(bpp, dst.len);
                for (0..head) |i| {
                    dst[i] = dst[i] +% (p[i] >> 1);
                }
                var i: usize = bpp;
                while (i < dst.len) : (i += 1) {
                    const avg: u8 = @intCast((@as(u16, dst[i - bpp]) + @as(u16, p[i])) >> 1);
                    dst[i] = dst[i] +% avg;
                }
            } else {
                var i: usize = bpp;
                while (i < dst.len) : (i += 1) {
                    dst[i] = dst[i] +% (dst[i - bpp] >> 1);
                }
            }
        },
        .paeth => {
            if (prev) |p| {
                const head = @min(bpp, dst.len);
                for (0..head) |i| {
                    dst[i] = dst[i] +% paethPredictor(0, p[i], 0);
                }
                var i: usize = bpp;
                while (i < dst.len) : (i += 1) {
                    dst[i] = dst[i] +% paethPredictor(dst[i - bpp], p[i], p[i - bpp]);
                }
            } else {
                var i: usize = bpp;
                while (i < dst.len) : (i += 1) {
                    dst[i] = dst[i] +% paethPredictor(dst[i - bpp], 0, 0);
                }
            }
        },
    }
}

/// Apply a specific PNG filter to `raw` scanline, writing filtered bytes into `out`.
pub fn filterScanline(
    filter_type: FilterType,
    raw: []const u8,
    prev: ?[]const u8,
    bpp: usize,
    out: []u8,
) void {
    std.debug.assert(raw.len == out.len);
    switch (filter_type) {
        .none => @memcpy(out, raw),
        .sub => {
            const head = @min(bpp, raw.len);
            @memcpy(out[0..head], raw[0..head]);
            var i: usize = bpp;
            while (i < raw.len) : (i += 1) {
                out[i] = raw[i] -% raw[i - bpp];
            }
        },
        .up => {
            if (prev) |p| {
                for (raw, p, out) |r, up, *o| {
                    o.* = r -% up;
                }
            } else {
                @memcpy(out, raw);
            }
        },
        .average => {
            if (prev) |p| {
                const head = @min(bpp, raw.len);
                for (0..head) |i| {
                    out[i] = raw[i] -% (p[i] >> 1);
                }
                var i: usize = bpp;
                while (i < raw.len) : (i += 1) {
                    const avg: u8 = @intCast((@as(u16, raw[i - bpp]) + @as(u16, p[i])) >> 1);
                    out[i] = raw[i] -% avg;
                }
            } else {
                const head = @min(bpp, raw.len);
                @memcpy(out[0..head], raw[0..head]);
                var i: usize = bpp;
                while (i < raw.len) : (i += 1) {
                    out[i] = raw[i] -% (raw[i - bpp] >> 1);
                }
            }
        },
        .paeth => {
            if (prev) |p| {
                const head = @min(bpp, raw.len);
                for (0..head) |i| {
                    out[i] = raw[i] -% paethPredictor(0, p[i], 0);
                }
                var i: usize = bpp;
                while (i < raw.len) : (i += 1) {
                    out[i] = raw[i] -% paethPredictor(raw[i - bpp], p[i], p[i - bpp]);
                }
            } else {
                const head = @min(bpp, raw.len);
                @memcpy(out[0..head], raw[0..head]);
                var i: usize = bpp;
                while (i < raw.len) : (i += 1) {
                    out[i] = raw[i] -% paethPredictor(raw[i - bpp], 0, 0);
                }
            }
        },
    }
}

/// Choose the filter with the lowest sum of signed absolute residuals (PNG spec heuristic).
pub fn chooseBestFilter(
    strategy: types.FilterStrategy,
    raw: []const u8,
    prev: ?[]const u8,
    bpp: usize,
    out: []u8,
    scratch: []u8,
) FilterType {
    const fixed_filter: ?FilterType = switch (strategy) {
        .none => .none,
        .sub => .sub,
        .up => .up,
        .average => .average,
        .paeth => .paeth,
        .auto => null,
    };
    if (fixed_filter) |ft| {
        filterScanline(ft, raw, prev, bpp, out);
        return ft;
    }

    var best_type: FilterType = .none;
    var best_score: u64 = std.math.maxInt(u64);

    const candidates = [_]FilterType{ .none, .sub, .up, .average, .paeth };
    for (candidates) |ft| {
        filterScanline(ft, raw, prev, bpp, scratch);
        var score: u64 = 0;
        for (scratch) |b| {
            const signed: i8 = @bitCast(b);
            score += @abs(signed);
            if (score >= best_score) break;
        }
        if (score < best_score) {
            best_score = score;
            best_type = ft;
            @memcpy(out, scratch);
        }
    }
    return best_type;
}
