//! Official Willem van Schaik PngSuite ISO/IEC 15948 conformance certification test.
//!
//! Validates all 176 reference PNGs in `tests/fixtures/pngsuite/`:
//! - All 162 valid PNGs (all 5 color types, bit depths 1/2/4/8/16, Adam7 interlacing,
//!   odd dimensions 1x1..40x40, tRNS, bKGD, gAMA, cHRM, pHYs, tEXt/zTXt, all 5 filters,
//!   multiple 1-byte IDAT chunks, compression levels) MUST decode cleanly to RGBA8
//!   AND re-encode + re-decode pixel-identically with zero memory leaks.
//! - All 14 corrupted `x*.png` negative fixtures MUST be cleanly rejected with a typed
//!   error (zero panics, zero leaks).

const std = @import("std");
const zpng = @import("zpng");

test "Official PngSuite conformance (162 valid + 14 corrupted x*.png)" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    var dir = try std.Io.Dir.cwd().openDir(io, "tests/fixtures/pngsuite", .{ .iterate = true });
    defer dir.close(io);

    var valid_count: usize = 0;
    var invalid_rejected: usize = 0;

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;

        const bytes = try dir.readFileAlloc(io, entry.name, allocator, .limited(8 * 1024 * 1024));
        defer allocator.free(bytes);

        const expect_fail = entry.name[0] == 'x';
        if (expect_fail) {
            if (zpng.decode(allocator, bytes, .{ .target_format = .rgba8 })) |img| {
                var owned = img;
                owned.deinit(allocator);
                std.debug.print("FAIL: corrupted PngSuite file '{s}' unexpectedly decoded!\n", .{entry.name});
                return error.TestUnexpectedResult;
            } else |_| {
                invalid_rejected += 1;
            }
        } else {
            var img = zpng.decode(allocator, bytes, .{ .target_format = .rgba8 }) catch |err| {
                std.debug.print("FAIL: valid PngSuite file '{s}' failed with: {}\n", .{ entry.name, err });
                return err;
            };
            defer img.deinit(allocator);

            try std.testing.expect(img.width > 0 and img.height > 0);
            try std.testing.expectEqual(@as(usize, img.width) * @as(usize, img.height) * 4, img.pixels.len);

            // Roundtrip every single valid PngSuite image through z-png encoder + decoder
            const reencoded = try zpng.encode(allocator, .{
                .width = img.width,
                .height = img.height,
                .color_type = .rgba,
                .bit_depth = 8,
                .pixels = img.pixels,
            }, .{
                .compression = .fast,
                .filter = .auto,
            });
            defer allocator.free(reencoded);

            var redecoded = try zpng.decode(allocator, reencoded, .{ .target_format = .rgba8 });
            defer redecoded.deinit(allocator);

            try std.testing.expectEqualSlices(u8, img.pixels, redecoded.pixels);
            valid_count += 1;
        }
    }

    try std.testing.expectEqual(@as(usize, 162), valid_count);
    try std.testing.expectEqual(@as(usize, 14), invalid_rejected);
}
