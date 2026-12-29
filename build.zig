const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const version = @import("build.zig.zon").version;
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);

    const zecli = b.dependency("zecli", .{});
    const cli_mod = zecli.module("cli");
    const completion_lib_mod = zecli.module("completion");

    const stash_mod = b.addModule("stash", .{
        .root_source_file = b.path("src/stash/stash.zig"),
    });

    const is_release_small = optimize == .small;
    const strip = optimize != .debug;

    const exe = b.addExecutable(.{
        .name = "stash",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .omit_frame_pointer = if (is_release_small) true else null,
            .unwind_tables = if (is_release_small) .none else null,
        }),
    });
    exe.root_module.addOptions("build_options", build_options);
    exe.root_module.addImport("cli", cli_mod);
    exe.root_module.addImport("stash", stash_mod);

    b.installArtifact(exe);

    const completion_exe = b.addExecutable(.{
        .name = "stash-completion",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/completion_main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .single_threaded = true,
            .omit_frame_pointer = if (is_release_small) true else null,
            .unwind_tables = if (is_release_small) .none else null,
        }),
    });
    completion_exe.root_module.addOptions("build_options", build_options);
    completion_exe.root_module.addImport("cli", cli_mod);
    completion_exe.root_module.addImport("completion", completion_lib_mod);
    completion_exe.root_module.addImport("stash", stash_mod);
    b.installArtifact(completion_exe);

    const bookmark_exe = b.addExecutable(.{
        .name = "stash-bookmark",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bookmark_main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = strip,
            .single_threaded = true,
            .omit_frame_pointer = if (is_release_small) true else null,
            .unwind_tables = if (is_release_small) .none else null,
        }),
    });
    bookmark_exe.root_module.addOptions("build_options", build_options);
    bookmark_exe.root_module.addImport("stash", stash_mod);
    b.installArtifact(bookmark_exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run the Zig stash binary");
    run_step.dependOn(&run_cmd.step);

    const stash_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/stash/stash.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_stash_test = b.addRunArtifact(stash_test);

    const cmd_test = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cmd.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    cmd_test.root_module.addOptions("build_options", build_options);
    cmd_test.root_module.addImport("cli", cli_mod);
    cmd_test.root_module.addImport("stash", stash_mod);
    const run_cmd_test = b.addRunArtifact(cmd_test);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_stash_test.step);
    test_step.dependOn(&run_cmd_test.step);
}
