//! Adam7 interlacing / de-interlacing geometry (ISO/IEC 15948 §8.2).

const types = @import("types.zig");

pub const Pass = struct {
    x_start: u32,
    y_start: u32,
    x_step: u32,
    y_step: u32,

    pub fn width(self: Pass, full_width: u32) u32 {
        if (full_width <= self.x_start) return 0;
        return (full_width - self.x_start + self.x_step - 1) / self.x_step;
    }

    pub fn height(self: Pass, full_height: u32) u32 {
        if (full_height <= self.y_start) return 0;
        return (full_height - self.y_start + self.y_step - 1) / self.y_step;
    }
};

pub const passes: [7]Pass = .{
    .{ .x_start = 0, .y_start = 0, .x_step = 8, .y_step = 8 }, // Pass 1
    .{ .x_start = 4, .y_start = 0, .x_step = 8, .y_step = 8 }, // Pass 2
    .{ .x_start = 0, .y_start = 4, .x_step = 4, .y_step = 8 }, // Pass 3
    .{ .x_start = 2, .y_start = 0, .x_step = 4, .y_step = 4 }, // Pass 4
    .{ .x_start = 0, .y_start = 2, .x_step = 2, .y_step = 4 }, // Pass 5
    .{ .x_start = 1, .y_start = 0, .x_step = 2, .y_step = 2 }, // Pass 6
    .{ .x_start = 0, .y_start = 1, .x_step = 1, .y_step = 2 }, // Pass 7
};

/// Scatter a single reconstructed Adam7 pass scanline into the full-image raw pixel buffer.
/// Works for ALL bit depths: 1, 2, 4, 8, 16 (and all color types).
pub fn scatterRow(
    pass: Pass,
    pass_y: u32,
    pass_w: u32,
    src_row: []const u8,
    dst_full: []u8,
    full_row_bytes: usize,
    bpp_bits: u32,
) void {
    const dst_y = pass.y_start + pass_y * pass.y_step;
    const dst_row = dst_full[dst_y * full_row_bytes ..][0..full_row_bytes];

    if (bpp_bits >= 8) {
        const bytes_per_pixel: usize = bpp_bits / 8;
        var px: u32 = 0;
        while (px < pass_w) : (px += 1) {
            const dst_x = pass.x_start + px * pass.x_step;
            const s_off = @as(usize, px) * bytes_per_pixel;
            const d_off = @as(usize, dst_x) * bytes_per_pixel;
            @memcpy(dst_row[d_off..][0..bytes_per_pixel], src_row[s_off..][0..bytes_per_pixel]);
        }
    } else {
        // Sub-byte pixels: 1, 2, or 4 bits per pixel (MSB-first within each byte).
        const mask: u8 = @intCast((@as(u16, 1) << @intCast(bpp_bits)) - 1);
        const pixels_per_byte: u32 = 8 / bpp_bits;
        var px: u32 = 0;
        while (px < pass_w) : (px += 1) {
            const s_byte = src_row[px / pixels_per_byte];
            const s_shift: u3 = @intCast(8 - bpp_bits - (px % pixels_per_byte) * bpp_bits);
            const sample: u8 = (s_byte >> s_shift) & mask;

            const dst_x = pass.x_start + px * pass.x_step;
            const d_byte_idx = dst_x / pixels_per_byte;
            const d_shift: u3 = @intCast(8 - bpp_bits - (dst_x % pixels_per_byte) * bpp_bits);
            dst_row[d_byte_idx] = (dst_row[d_byte_idx] & ~(mask << d_shift)) | (sample << d_shift);
        }
    }
}

/// Gather a single Adam7 pass scanline from the full-image raw pixel buffer (used by encoder).
pub fn gatherRow(
    pass: Pass,
    pass_y: u32,
    pass_w: u32,
    src_full: []const u8,
    full_row_bytes: usize,
    dst_row: []u8,
    bpp_bits: u32,
) void {
    const src_y = pass.y_start + pass_y * pass.y_step;
    const src_row = src_full[src_y * full_row_bytes ..][0..full_row_bytes];

    if (bpp_bits >= 8) {
        const bytes_per_pixel: usize = bpp_bits / 8;
        var px: u32 = 0;
        while (px < pass_w) : (px += 1) {
            const src_x = pass.x_start + px * pass.x_step;
            const s_off = @as(usize, src_x) * bytes_per_pixel;
            const d_off = @as(usize, px) * bytes_per_pixel;
            @memcpy(dst_row[d_off..][0..bytes_per_pixel], src_row[s_off..][0..bytes_per_pixel]);
        }
    } else {
        @memset(dst_row, 0);
        const mask: u8 = @intCast((@as(u16, 1) << @intCast(bpp_bits)) - 1);
        const pixels_per_byte: u32 = 8 / bpp_bits;
        var px: u32 = 0;
        while (px < pass_w) : (px += 1) {
            const src_x = pass.x_start + px * pass.x_step;
            const s_byte = src_row[src_x / pixels_per_byte];
            const s_shift: u3 = @intCast(8 - bpp_bits - (src_x % pixels_per_byte) * bpp_bits);
            const sample: u8 = (s_byte >> s_shift) & mask;

            const d_byte_idx = px / pixels_per_byte;
            const d_shift: u3 = @intCast(8 - bpp_bits - (px % pixels_per_byte) * bpp_bits);
            dst_row[d_byte_idx] |= (sample << d_shift);
        }
    }
}

/// Compute exact expected decompressed byte count for an entire image (including filter bytes).
pub fn expectedDecompressedSize(header: types.Header) types.Error!usize {
    const std = @import("std");
    switch (header.interlace) {
        .none => {
            const row_bytes = try header.scanlineBytes(header.width);
            const stride = std.math.add(usize, row_bytes, 1) catch return error.LimitExceeded;
            return std.math.mul(usize, stride, header.height) catch return error.LimitExceeded;
        },
        .adam7 => {
            var total: usize = 0;
            for (passes) |pass| {
                const pw = pass.width(header.width);
                const ph = pass.height(header.height);
                if (pw == 0 or ph == 0) continue;
                const row_bytes = try header.scanlineBytes(pw);
                const stride = std.math.add(usize, row_bytes, 1) catch return error.LimitExceeded;
                const pass_bytes = std.math.mul(usize, stride, ph) catch return error.LimitExceeded;
                total = std.math.add(usize, total, pass_bytes) catch return error.LimitExceeded;
            }
            return total;
        },
    }
}
