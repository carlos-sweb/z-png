//! Stable C-ABI v1 exports for `libzpng.a` / `libzpng.so` (matches `include/zpng.h`).

const std = @import("std");
const zpng = @import("root.zig");

const gpa = std.heap.smp_allocator;

pub const ZpngStatus = enum(c_int) {
    ok = 0,
    invalid_signature = 1,
    corrupt_chunk = 2,
    crc_mismatch = 3,
    invalid_ihdr = 4,
    missing_plte = 5,
    invalid_plte = 6,
    invalid_trns = 7,
    invalid_order = 8,
    unknown_critical_chunk = 9,
    zlib_error = 10,
    adler32_mismatch = 11,
    limit_exceeded = 12,
    invalid_argument = 13,
    out_of_memory = 14,
};

pub const ZpngInfo = extern struct {
    width: u32,
    height: u32,
    bit_depth: u8,
    color_type: u8,
    interlace: u8,
    has_trns: u8,
    gamma: u32,
    pixels_per_x: u32,
    pixels_per_y: u32,
    phys_unit: u8,
};

pub const ZpngDecodeOptions = extern struct {
    target_format: u8,
    max_width: u32,
    max_height: u32,
    max_memory: usize,
};

pub const ZpngEncodeOptions = extern struct {
    compression: u8,
    filter: u8,
    interlace: u8,
    palette: ?[*]const u8,
    palette_len: u16,
    trns: ?[*]const u8,
    trns_len: u16,
    gamma: u32,
};

fn mapError(err: zpng.Error) ZpngStatus {
    return switch (err) {
        error.InvalidSignature => .invalid_signature,
        error.CorruptChunk, error.MissingIdat, error.MissingIend, error.IncompleteImageData, error.InvalidFilterType => .corrupt_chunk,
        error.CrcMismatch => .crc_mismatch,
        error.InvalidIhdr => .invalid_ihdr,
        error.MissingPlte => .missing_plte,
        error.InvalidPlte => .invalid_plte,
        error.InvalidTrns => .invalid_trns,
        error.InvalidChunkOrder, error.DuplicateCriticalChunk => .invalid_order,
        error.UnknownCriticalChunk => .unknown_critical_chunk,
        error.ZlibError => .zlib_error,
        error.Adler32Mismatch => .adler32_mismatch,
        error.LimitExceeded => .limit_exceeded,
        error.InvalidArgument => .invalid_argument,
        error.OutOfMemory => .out_of_memory,
    };
}

fn fillInfo(dst: *ZpngInfo, info: zpng.Info) void {
    dst.* = .{
        .width = info.header.width,
        .height = info.header.height,
        .bit_depth = info.header.bit_depth,
        .color_type = @backingInt(info.header.color_type),
        .interlace = @backingInt(info.header.interlace),
        .has_trns = if (info.has_trns) 1 else 0,
        .gamma = info.gamma,
        .pixels_per_x = if (info.phys) |p| p.pixels_per_x else 0,
        .pixels_per_y = if (info.phys) |p| p.pixels_per_y else 0,
        .phys_unit = if (info.phys) |p| p.unit else 0,
    };
}

export fn zpng_abi_version() u32 {
    return zpng.abi_version;
}

export fn zpng_version() [*:0]const u8 {
    return zpng.version;
}

export fn zpng_status_message(status: ZpngStatus) [*:0]const u8 {
    return switch (status) {
        .ok => "ok",
        .invalid_signature => "invalid PNG signature",
        .corrupt_chunk => "corrupt or truncated PNG chunk",
        .crc_mismatch => "PNG chunk CRC-32 mismatch",
        .invalid_ihdr => "invalid IHDR header",
        .missing_plte => "missing required PLTE chunk",
        .invalid_plte => "invalid PLTE palette chunk",
        .invalid_trns => "invalid tRNS transparency chunk",
        .invalid_order => "invalid PNG chunk order or duplicate critical chunk",
        .unknown_critical_chunk => "unknown critical PNG chunk",
        .zlib_error => "zlib/DEFLATE stream error",
        .adler32_mismatch => "zlib Adler-32 checksum mismatch",
        .limit_exceeded => "image dimension or memory limit exceeded",
        .invalid_argument => "invalid argument",
        .out_of_memory => "out of memory",
    };
}

export fn zpng_inspect(
    png_ptr: ?[*]const u8,
    png_len: usize,
    out_info: ?*ZpngInfo,
) ZpngStatus {
    const ptr = png_ptr orelse return .invalid_argument;
    const dst = out_info orelse return .invalid_argument;
    const info = zpng.inspect(ptr[0..png_len]) catch |err| return mapError(err);
    fillInfo(dst, info);
    return .ok;
}

export fn zpng_decode(
    png_ptr: ?[*]const u8,
    png_len: usize,
    opts_ptr: ?*const ZpngDecodeOptions,
    out_pixels: ?*?[*]u8,
    out_len: ?*usize,
    out_info: ?*ZpngInfo,
) ZpngStatus {
    const ptr = png_ptr orelse return .invalid_argument;
    const dst_px = out_pixels orelse return .invalid_argument;
    const dst_len = out_len orelse return .invalid_argument;

    dst_px.* = null;
    dst_len.* = 0;

    var opts: zpng.DecodeOptions = .{};
    if (opts_ptr) |o| {
        opts.target_format = zpng.TargetFormat.fromByte(o.target_format) orelse return .invalid_argument;
        if (o.max_width > 0) opts.max_width = o.max_width;
        if (o.max_height > 0) opts.max_height = o.max_height;
        if (o.max_memory > 0) opts.max_memory_bytes = o.max_memory;
    }

    const img = zpng.decode(gpa, ptr[0..png_len], opts) catch |err| return mapError(err);
    if (img.palette) |p| gpa.free(p);
    if (img.trns) |t| gpa.free(t);

    if (out_info) |info_dst| {
        fillInfo(info_dst, img.info);
        info_dst.color_type = @backingInt(img.color_type);
        info_dst.bit_depth = img.bit_depth;
    }

    dst_px.* = img.pixels.ptr;
    dst_len.* = img.pixels.len;
    return .ok;
}

export fn zpng_encode(
    pixels_ptr: ?[*]const u8,
    pixels_len: usize,
    width: u32,
    height: u32,
    color_type_byte: u8,
    bit_depth: u8,
    opts_ptr: ?*const ZpngEncodeOptions,
    out_png: ?*?[*]u8,
    out_len: ?*usize,
) ZpngStatus {
    const px = pixels_ptr orelse return .invalid_argument;
    const dst_png = out_png orelse return .invalid_argument;
    const dst_len = out_len orelse return .invalid_argument;

    dst_png.* = null;
    dst_len.* = 0;

    const color_type = zpng.ColorType.fromByte(color_type_byte) orelse return .invalid_argument;
    var opts: zpng.EncodeOptions = .{};
    if (opts_ptr) |o| {
        opts.compression = zpng.CompressionLevel.fromByte(o.compression) orelse return .invalid_argument;
        opts.filter = zpng.FilterStrategy.fromByte(o.filter) orelse return .invalid_argument;
        opts.interlace = zpng.InterlaceMethod.fromByte(o.interlace) orelse return .invalid_argument;
        if (o.palette) |p| {
            opts.palette = p[0..o.palette_len];
        }
        if (o.trns) |t| {
            opts.trns = t[0..o.trns_len];
        }
        opts.gamma = o.gamma;
    }

    const encoded = zpng.encode(gpa, .{
        .width = width,
        .height = height,
        .color_type = color_type,
        .bit_depth = bit_depth,
        .pixels = px[0..pixels_len],
    }, opts) catch |err| return mapError(err);

    dst_png.* = encoded.ptr;
    dst_len.* = encoded.len;
    return .ok;
}

export fn zpng_free(ptr: ?[*]u8, len: usize) void {
    if (ptr) |p| {
        if (len > 0) gpa.free(p[0..len]);
    }
}
