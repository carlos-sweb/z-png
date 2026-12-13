//! CRC-32 (IEEE 802.3) and Adler-32 checksums for PNG chunks and zlib streams.

const std = @import("std");

/// Compute PNG chunk CRC-32 over `[chunk_type(4)] || chunk_data`.
pub fn chunkCrc(chunk_type: [4]u8, data: []const u8) u32 {
    var hasher = std.hash.Crc32.init();
    hasher.update(&chunk_type);
    hasher.update(data);
    return hasher.final();
}

/// Compute Adler-32 checksum per RFC 1950 §9.
pub fn adler32(data: []const u8) u32 {
    return std.hash.Adler32.hash(data);
}
