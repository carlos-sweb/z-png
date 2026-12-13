//! PNG chunk framing, serialization, and ISO/IEC 15948 chunk-ordering validator.

const std = @import("std");
const types = @import("types.zig");
const crc32 = @import("crc32.zig");

pub const Chunk = struct {
    type: [4]u8,
    data: []const u8,

    pub fn isCritical(self: Chunk) bool {
        return (self.type[0] & 0x20) == 0;
    }

    pub fn isPublic(self: Chunk) bool {
        return (self.type[1] & 0x20) == 0;
    }

    pub fn isSafeToCopy(self: Chunk) bool {
        return (self.type[3] & 0x20) != 0;
    }

    pub fn eqlType(self: Chunk, expected: *const [4]u8) bool {
        return std.mem.eql(u8, &self.type, expected);
    }
};

/// Zero-copy sequential PNG chunk iterator with strict CRC-32 validation.
pub const ChunkReader = struct {
    bytes: []const u8,
    pos: usize,
    ignore_ancillary_crc: bool,

    pub fn init(bytes: []const u8, ignore_ancillary_crc: bool) types.Error!ChunkReader {
        if (bytes.len < types.png_signature.len or
            !std.mem.eql(u8, bytes[0..8], &types.png_signature))
        {
            return error.InvalidSignature;
        }
        return .{
            .bytes = bytes,
            .pos = 8,
            .ignore_ancillary_crc = ignore_ancillary_crc,
        };
    }

    pub fn next(self: *ChunkReader) types.Error!?Chunk {
        if (self.pos >= self.bytes.len) return null;
        if (self.bytes.len - self.pos < 12) return error.CorruptChunk;

        const length = std.mem.readInt(u32, self.bytes[self.pos..][0..4], .big);
        // ISO/IEC 15948 §5.3: chunk data length must not exceed 2^31 - 1.
        if (length > types.max_spec_dimension) return error.CorruptChunk;

        const chunk_type: [4]u8 = self.bytes[self.pos + 4 ..][0..4].*;
        const data_start = self.pos + 8;
        const data_end = std.math.add(usize, data_start, length) catch return error.CorruptChunk;
        const crc_end = std.math.add(usize, data_end, 4) catch return error.CorruptChunk;
        if (crc_end > self.bytes.len) return error.CorruptChunk;

        const data = self.bytes[data_start..data_end];
        const stored_crc = std.mem.readInt(u32, self.bytes[data_end..][0..4], .big);
        const chunk: Chunk = .{ .type = chunk_type, .data = data };

        const computed_crc = crc32.chunkCrc(chunk_type, data);
        if (stored_crc != computed_crc) {
            if (chunk.isCritical() or !self.ignore_ancillary_crc) {
                return error.CrcMismatch;
            }
        }

        self.pos = crc_end;
        return chunk;
    }
};

/// Parse and validate a 13-byte `IHDR` chunk payload per ISO/IEC 15948 §11.2.2.
pub fn parseIhdr(data: []const u8) types.Error!types.Header {
    if (data.len != 13) return error.InvalidIhdr;

    const width = std.mem.readInt(u32, data[0..4], .big);
    const height = std.mem.readInt(u32, data[4..8], .big);
    if (width == 0 or height == 0) return error.InvalidIhdr;
    if (width > types.max_spec_dimension or height > types.max_spec_dimension) {
        return error.InvalidIhdr;
    }

    const bit_depth = data[8];
    const color_type = types.ColorType.fromByte(data[9]) orelse return error.InvalidIhdr;
    if (!color_type.isValidBitDepth(bit_depth)) return error.InvalidIhdr;

    const compression = data[10];
    const filter = data[11];
    if (compression != 0 or filter != 0) return error.InvalidIhdr;

    const interlace = types.InterlaceMethod.fromByte(data[12]) orelse return error.InvalidIhdr;

    return .{
        .width = width,
        .height = height,
        .bit_depth = bit_depth,
        .color_type = color_type,
        .interlace = interlace,
    };
}

/// Append a formatted PNG chunk (`length + type + data + crc32`) into `out`.
pub fn appendChunk(
    out: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    chunk_type: [4]u8,
    data: []const u8,
) types.Error!void {
    if (data.len > types.max_spec_dimension) return error.LimitExceeded;
    const len_u32: u32 = @intCast(data.len);

    var header_buf: [8]u8 = undefined;
    std.mem.writeInt(u32, header_buf[0..4], len_u32, .big);
    @memcpy(header_buf[4..8], &chunk_type);

    try out.appendSlice(allocator, &header_buf);
    try out.appendSlice(allocator, data);

    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc32.chunkCrc(chunk_type, data), .big);
    try out.appendSlice(allocator, &crc_buf);
}

/// Serialize a 13-byte `IHDR` payload.
pub fn encodeIhdrPayload(h: types.Header) [13]u8 {
    var buf: [13]u8 = undefined;
    std.mem.writeInt(u32, buf[0..4], h.width, .big);
    std.mem.writeInt(u32, buf[4..8], h.height, .big);
    buf[8] = h.bit_depth;
    buf[9] = @backingInt(h.color_type);
    buf[10] = 0; // compression method 0 (DEFLATE)
    buf[11] = 0; // filter method 0 (adaptive 5 filters)
    buf[12] = @backingInt(h.interlace);
    return buf;
}
