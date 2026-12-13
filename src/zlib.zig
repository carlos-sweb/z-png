//! Pure-Zig zlib (RFC 1950) + DEFLATE (RFC 1951) compression and decompression
//! with strict memory-limit enforcement against zip bombs.

const std = @import("std");
const flate = std.compress.flate;
const types = @import("types.zig");

/// Decompress a zlib-framed DEFLATE stream into a newly allocated buffer,
/// enforcing `max_output_bytes` during streaming so zip bombs fail immediately.
pub fn decompress(
    allocator: std.mem.Allocator,
    compressed: []const u8,
    max_output_bytes: usize,
) types.Error![]u8 {
    if (compressed.len < 6) return error.ZlibError;

    // Heap-allocate the 64 KiB history window to keep stack usage tiny (safe on musl threads).
    const window = allocator.alloc(u8, flate.max_window_len) catch return error.OutOfMemory;
    defer allocator.free(window);

    var input = std.Io.Reader.fixed(compressed);
    var decomp = flate.Decompress.init(&input, .zlib, window);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var chunk: [8192]u8 = undefined;
    while (true) {
        const n = decomp.reader.readSliceShort(&chunk) catch {
            if (decomp.err) |e| {
                return switch (e) {
                    error.WrongZlibChecksum => error.Adler32Mismatch,
                    else => error.ZlibError,
                };
            }
            return error.ZlibError;
        };
        if (n == 0) break;

        if (out.items.len + n > max_output_bytes) {
            return error.LimitExceeded;
        }
        out.appendSlice(allocator, chunk[0..n]) catch return error.OutOfMemory;
    }

    if (decomp.err) |e| {
        return switch (e) {
            error.WrongZlibChecksum => error.Adler32Mismatch,
            else => error.ZlibError,
        };
    }

    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

/// Compress `raw` bytes into a zlib-framed DEFLATE stream using pure-Zig flate.
pub fn compress(
    allocator: std.mem.Allocator,
    raw: []const u8,
    level: types.CompressionLevel,
) types.Error![]u8 {
    const window = allocator.alloc(u8, flate.max_window_len) catch return error.OutOfMemory;
    defer allocator.free(window);

    // Pre-allocate at least 4096 bytes so `output.buffer.len > 8` always holds.
    const init_cap = @max(@as(usize, 4096), @min(raw.len + 64, 65536));
    var out_alloc = std.Io.Writer.Allocating.initCapacity(allocator, init_cap) catch
        return error.OutOfMemory;
    errdefer out_alloc.deinit();

    switch (level) {
        .none => {
            var comp = flate.Compress.Raw.init(&out_alloc.writer, window, .zlib) catch
                return error.OutOfMemory;
            comp.writer.writeAll(raw) catch return error.OutOfMemory;
            comp.finish() catch return error.OutOfMemory;
        },
        .fast, .default, .best => {
            const opts: flate.Compress.Options = switch (level) {
                .fast => .fastest,
                .default => .default,
                .best => .best,
                .none => unreachable,
            };
            // Heap-allocate `flate.Compress` (~224 KiB struct) to avoid large stack frames.
            const comp = allocator.create(flate.Compress) catch return error.OutOfMemory;
            defer allocator.destroy(comp);

            comp.* = flate.Compress.init(&out_alloc.writer, window, .zlib, opts) catch
                return error.OutOfMemory;
            comp.writer.writeAll(raw) catch return error.OutOfMemory;
            comp.finish() catch return error.OutOfMemory;
        },
    }

    return out_alloc.toOwnedSlice() catch return error.OutOfMemory;
}
