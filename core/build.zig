const std = @import("std");

const sqlite_c_flags: []const []const u8 = &.{
    "-DSQLITE_THREADSAFE=1",
    "-DSQLITE_ENABLE_FTS5",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_DQS=0",
    "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
    "-DSQLITE_MAX_EXPR_DEPTH=0",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_USE_ALLOCA",
    "-O2",
};

fn buildSqliteObject(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    apple_sdk: ?[]const u8,
) *std.Build.Step.Compile {
    // Compile the 276k-line SQLite amalgamation once per target with ReleaseFast
    // (no UBSan overhead, fast even in Zig Debug builds) and reuse the cached
    // object across lib, exe, tests, and optimize-mode switches.
    const sqlite_mod = b.createModule(.{
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .pic = true,
    });
    sqlite_mod.addIncludePath(b.path("vendor/sqlite"));
    if (apple_sdk) |sdk| {
        sqlite_mod.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
    }
    sqlite_mod.addCSourceFile(.{
        .file = b.path("vendor/sqlite/sqlite3.c"),
        .flags = sqlite_c_flags,
    });
    return b.addObject(.{
        .name = "sqlite3",
        .root_module = sqlite_mod,
    });
}

fn configureSqlite(
    b: *std.Build,
    mod: *std.Build.Module,
    sqlite_obj: *std.Build.Step.Compile,
    apple_sdk: ?[]const u8,
) void {
    mod.link_libc = true;
    mod.addIncludePath(b.path("vendor/sqlite"));
    mod.addIncludePath(b.path("include"));
    if (apple_sdk) |sdk| {
        mod.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
    }
    mod.addObject(sqlite_obj);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const linkage = b.option(
        std.builtin.LinkMode,
        "linkage",
        "Link mode for libthedict (static or dynamic, default: static)",
    ) orelse .static;

    const apple_sdk = b.option(
        []const u8,
        "apple-sdk",
        "Path to Apple SDK (iPhoneOS.sdk / iPhoneSimulator.sdk / MacOSX.sdk) for cross-compiling C sources",
    );

    const sqlite_obj = buildSqliteObject(b, target, apple_sdk);

    const core_mod = b.addModule("thedict", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    configureSqlite(b, core_mod, sqlite_obj, apple_sdk);

    // 1. C ABI library (`libthedict.a` or `libthedict.so` / `libthedict.dylib`)
    const c_mod = b.createModule(.{
        .root_source_file = b.path("src/c_api.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "thedict", .module = core_mod },
        },
    });
    c_mod.link_libc = true;
    c_mod.addIncludePath(b.path("include"));
    if (apple_sdk) |sdk| {
        c_mod.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sdk, "usr/include" }) });
    }

    const lib = b.addLibrary(.{
        .name = "thedict",
        .linkage = linkage,
        .root_module = c_mod,
    });
    lib.installHeader(b.path("include/thedict.h"), "thedict.h");
    lib.installHeader(b.path("include/module.modulemap"), "module.modulemap");
    const install_lib = b.addInstallArtifact(lib, .{});
    b.getInstallStep().dependOn(&install_lib.step);

    const lib_step = b.step("lib", "Install only libthedict and C headers (no CLI)");
    lib_step.dependOn(&install_lib.step);

    // 2. CLI tool (`thedict`) for importing, searching, and previewing dictionaries
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "thedict", .module = core_mod },
        },
    });
    exe_mod.link_libc = true;

    const exe = b.addExecutable(.{
        .name = "thedict",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the thedict CLI");
    run_step.dependOn(&run_cmd.step);

    // 3. Unit tests
    const core_tests = b.addTest(.{
        .root_module = core_mod,
    });
    const run_core_tests = b.addRunArtifact(core_tests);

    const c_tests = b.addTest(.{
        .root_module = c_mod,
    });
    const run_c_tests = b.addRunArtifact(c_tests);

    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&run_core_tests.step);
    test_step.dependOn(&run_c_tests.step);
}
