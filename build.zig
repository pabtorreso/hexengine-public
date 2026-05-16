const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const is_export = b.option(bool, "export", "Only build the exported game runtime") orelse false;
    const exe_name = b.option([]const u8, "name", "The name of the exported executable") orelse "zig-game";

    // ─────────────────────────────────────────────────────────────
    // COMMON DEPENDENCIES
    // ─────────────────────────────────────────────────────────────
    const zmath = b.dependency("zmath", .{ .target = target });
    const zmesh = b.dependency("zmesh", .{ .target = target });
    const zflecs = b.dependency("zflecs", .{ .target = target });
    const zjobs = b.dependency("zjobs", .{ .target = target });
    const zphysics = b.dependency("zphysics", .{ .target = target });
    const ztracy = b.dependency("ztracy", .{ .target = target });
    
    // ZGUI (Only for Editor)
    const zgui = b.dependency("zgui", .{
        .target = target,
        .backend = .no_backend,
    });

    // ─────────────────────────────────────────────────────────────
    // 1. EDITOR EXECUTABLE (Only if not exporting)
    // ─────────────────────────────────────────────────────────────
    if (!is_export) {
        const editor = b.addExecutable(.{
            .name = "zig-engine",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // Raylib
    editor.addIncludePath(b.path("vendor/raylib/include"));
    editor.addObjectFile(b.path("vendor/raylib/lib/libraylib.a"));
    editor.linkSystemLibrary("opengl32");
    editor.linkSystemLibrary("gdi32");
    editor.linkSystemLibrary("winmm");
    editor.linkSystemLibrary("user32");
    editor.linkSystemLibrary("shell32");
    editor.linkLibC();

    // Editor UI (ZGUI + rlImGui)
    editor.root_module.addImport("zgui", zgui.module("root"));
    editor.linkLibrary(zgui.artifact("imgui"));
    editor.addCSourceFile(.{
        .file = b.path("vendor/rlImGui/rlImGui.cpp"),
        .flags = &[_][]const u8{"-std=c++11", "-DNO_FONT_AWESOME"},
    });
    editor.addIncludePath(zgui.path("libs/imgui"));
    editor.addIncludePath(b.path("vendor/rlImGui"));
    editor.addIncludePath(b.path("src"));

    // Other libs
    editor.root_module.addImport("zmath", zmath.module("root"));
    editor.root_module.addImport("zmesh", zmesh.module("root"));
    editor.linkLibrary(zmesh.artifact("zmesh"));
    editor.root_module.addImport("zflecs", zflecs.module("root"));
    editor.linkLibrary(zflecs.artifact("flecs"));
    editor.root_module.addImport("zjobs", zjobs.module("root"));
    editor.root_module.addImport("zphysics", zphysics.module("root"));
    editor.linkLibrary(zphysics.artifact("joltc"));
    editor.root_module.addImport("ztracy", ztracy.module("root"));
    editor.linkLibrary(ztracy.artifact("tracy"));

        b.installArtifact(editor);

        const run_editor_cmd = b.addRunArtifact(editor);
        run_editor_cmd.step.dependOn(b.getInstallStep());
        if (b.args) |args| run_editor_cmd.addArgs(args);
        const run_step = b.step("run", "Run the engine editor");
        run_step.dependOn(&run_editor_cmd.step);
    }

    // ─────────────────────────────────────────────────────────────
    // 2. GAME EXECUTABLE (Standalone Player)
    // ─────────────────────────────────────────────────────────────
    const game = b.addExecutable(.{
        .name = exe_name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/game.zig"),
            .target = target,
            .optimize = optimize,
            // When exporting a distributable build, strip debug info so we
            // don't drop a .pdb next to the exported executable.
            .strip = if (is_export) true else null,
        }),
    });

    // Raylib
    game.addIncludePath(b.path("vendor/raylib/include"));
    game.addObjectFile(b.path("vendor/raylib/lib/libraylib.a"));
    game.linkSystemLibrary("opengl32");
    game.linkSystemLibrary("gdi32");
    game.linkSystemLibrary("winmm");
    game.linkSystemLibrary("user32");
    game.linkSystemLibrary("shell32");
    game.linkLibC();

    game.addIncludePath(b.path("src"));

    // Other libs
    game.root_module.addImport("zmath", zmath.module("root"));
    game.root_module.addImport("zmesh", zmesh.module("root"));
    game.linkLibrary(zmesh.artifact("zmesh"));
    game.root_module.addImport("zflecs", zflecs.module("root"));
    game.linkLibrary(zflecs.artifact("flecs"));
    game.root_module.addImport("zjobs", zjobs.module("root"));
    game.root_module.addImport("zphysics", zphysics.module("root"));
    game.linkLibrary(zphysics.artifact("joltc"));
    game.root_module.addImport("ztracy", ztracy.module("root"));
    game.linkLibrary(ztracy.artifact("tracy"));

    b.installArtifact(game);

    const run_game_cmd = b.addRunArtifact(game);
    run_game_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_game_cmd.addArgs(args);
    const run_game_step = b.step("run-game", "Run the compiled standalone game");
    run_game_step.dependOn(&run_game_cmd.step);
}
