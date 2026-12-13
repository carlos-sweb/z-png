const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const strip = optimize != .debug;

    const LinkageOpt = enum { static, dynamic, both };
    const linkage = b.option(
        LinkageOpt,
        "linkage",
        "Library linkage to build (static, dynamic, or both; default: both)",
    ) orelse .both;

    // Zig package module (`@import("zpng")`)
    const zpng_mod = b.addModule("zpng", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // C-ABI libraries: `zig build lib -Dlinkage=static|dynamic|both -Doptimize=ReleaseFast`
    const lib_step = b.step("lib", "Build libzpng (.a / .so) + install include/zpng.h");

    if (linkage == .static or linkage == .both) {
        const static_mod = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .pic = true,
        });
        const static_lib = b.addLibrary(.{
            .name = "zpng",
            .root_module = static_mod,
            .linkage = .static,
        });
        static_lib.installHeader(b.path("include/zpng.h"), "zpng.h");
        const install_static = b.addInstallArtifact(static_lib, .{});
        lib_step.dependOn(&install_static.step);
        b.getInstallStep().dependOn(&install_static.step);
    }

    if (linkage == .dynamic or linkage == .both) {
        const shared_mod = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .pic = true,
            .link_libc = true,
        });
        const shared_lib = b.addLibrary(.{
            .name = "zpng",
            .root_module = shared_mod,
            .linkage = .dynamic,
            .version = .{ .major = 0, .minor = 1, .patch = 0 },
        });
        shared_lib.installHeader(b.path("include/zpng.h"), "zpng.h");
        const install_shared = b.addInstallArtifact(shared_lib, .{});
        lib_step.dependOn(&install_shared.step);
        b.getInstallStep().dependOn(&install_shared.step);
    }

    // Tests: unit, roundtrip matrix, security, and official 176-file PngSuite certification
    const test_step = b.step("test", "Run all z-png tests including official PngSuite certification");
    const test_files = [_][]const u8{
        "tests/unit_test.zig",
        "tests/roundtrip_test.zig",
        "tests/security_test.zig",
        "tests/pngsuite_test.zig",
    };

    inline for (test_files) |tf| {
        const t = b.addTest(.{
            .root_module = b.createModule(.{
                .root_source_file = b.path(tf),
                .target = target,
                .optimize = optimize,
            }),
        });
        t.root_module.addImport("zpng", zpng_mod);
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }

    // Real C-ABI linkage test (`zig build test-c`)
    const test_c_step = b.step("test-c", "Compile and run tests/c_abi_test.c against libzpng.a");
    {
        const static_for_c = b.addLibrary(.{
            .name = "zpng",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/c_api.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
            }),
            .linkage = .static,
        });
        const c_exe = b.addExecutable(.{
            .name = "zpng_c_abi_test",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        c_exe.root_module.addCSourceFile(.{
            .file = b.path("tests/c_abi_test.c"),
            .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
        });
        c_exe.root_module.addIncludePath(b.path("include"));
        c_exe.root_module.linkLibrary(static_for_c);
        const run_c = b.addRunArtifact(c_exe);
        test_c_step.dependOn(&run_c.step);
        test_step.dependOn(&run_c.step);
    }
}
