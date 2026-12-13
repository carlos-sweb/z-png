const std = @import("std");
const zpng = @import("zpng");

test "rejects invalid signature and empty input" {
    const allocator = std.testing.allocator;
    try std.testing.expectError(error.InvalidSignature, zpng.decode(allocator, &.{}, .{}));
    try std.testing.expectError(error.InvalidSignature, zpng.decode(allocator, "not a png", .{}));
    try std.testing.expectError(error.InvalidSignature, zpng.inspect("12345678"));
}

test "truncation at every byte offset returns clean error with zero leaks" {
    const allocator = std.testing.allocator;
    const pixels = [_]u8{
        255, 0, 0,   255, 0,   255, 0, 255,
        0,   0, 255, 255, 255, 255, 0, 255,
    };
    const valid = try zpng.encode(allocator, .{
        .width = 2,
        .height = 2,
        .color_type = .rgba,
        .bit_depth = 8,
        .pixels = &pixels,
    }, .{});
    defer allocator.free(valid);

    var cut: usize = 0;
    while (cut < valid.len) : (cut += 1) {
        const res = zpng.decode(allocator, valid[0..cut], .{});
        try std.testing.expectError(if (cut < 8) error.InvalidSignature else blk: {
            if (res) |_| {
                return error.TestUnexpectedResult;
            } else |e| {
                break :blk e;
            }
        }, res);
    }
}

test "CRC mismatch is detected and rejected" {
    const allocator = std.testing.allocator;
    const pixels = [_]u8{ 10, 20, 30, 255 };
    const png = try zpng.encode(allocator, .{
        .width = 1,
        .height = 1,
        .color_type = .rgba,
        .bit_depth = 8,
        .pixels = &pixels,
    }, .{});
    defer allocator.free(png);

    // Flip 1 bit inside IHDR data
    png[16] ^= 0x01;
    try std.testing.expectError(error.CrcMismatch, zpng.decode(allocator, png, .{}));
}

test "max_width / max_height / max_memory limits block giant headers (zip-bomb guard)" {
    const allocator = std.testing.allocator;
    var fake: std.ArrayList(u8) = .empty;
    defer fake.deinit(allocator);

    try fake.appendSlice(allocator, &zpng.types.png_signature);
    const ihdr = zpng.chunk.encodeIhdrPayload(.{
        .width = 50000,
        .height = 50000,
        .bit_depth = 8,
        .color_type = .rgba,
        .interlace = .none,
    });
    try zpng.chunk.appendChunk(&fake, allocator, "IHDR".*, &ihdr);
    try zpng.chunk.appendChunk(&fake, allocator, "IDAT".*, &.{ 0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01 });
    try zpng.chunk.appendChunk(&fake, allocator, "IEND".*, &.{});

    try std.testing.expectError(error.LimitExceeded, zpng.decode(allocator, fake.items, .{
        .max_width = 4096,
        .max_height = 4096,
    }));
}

test "unknown critical chunk is rejected while unknown ancillary chunk is ignored" {
    const allocator = std.testing.allocator;
    const pixels = [_]u8{ 42, 42, 42, 255 };
    const base = try zpng.encode(allocator, .{
        .width = 1,
        .height = 1,
        .color_type = .rgba,
        .bit_depth = 8,
        .pixels = &pixels,
    }, .{});
    defer allocator.free(base);

    // Insert an unknown chunk right before IEND (last 12 bytes)
    const before_iend = base[0 .. base.len - 12];

    // 1. Unknown critical chunk ("AbCd" -> uppercase 'A') must fail
    var bad: std.ArrayList(u8) = .empty;
    defer bad.deinit(allocator);
    try bad.appendSlice(allocator, before_iend);
    try zpng.chunk.appendChunk(&bad, allocator, "AbCd".*, "hello");
    try zpng.chunk.appendChunk(&bad, allocator, "IEND".*, &.{});
    try std.testing.expectError(error.UnknownCriticalChunk, zpng.decode(allocator, bad.items, .{}));

    // 2. Unknown ancillary chunk ("abCd" -> lowercase 'a') must succeed
    var good: std.ArrayList(u8) = .empty;
    defer good.deinit(allocator);
    try good.appendSlice(allocator, before_iend);
    try zpng.chunk.appendChunk(&good, allocator, "abCd".*, "hello");
    try zpng.chunk.appendChunk(&good, allocator, "IEND".*, &.{});
    var img = try zpng.decode(allocator, good.items, .{});
    defer img.deinit(allocator);
    try std.testing.expectEqualSlices(u8, &pixels, img.pixels);
}
