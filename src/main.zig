const std = @import("std");
const rl = @import("rl.zig").c;
const rlImGui = @cImport({
    @cDefine("NO_FONT_AWESOME", "1");
    @cInclude("rlImGui.h");
});
const zgui = @import("zgui");

const theme = @import("editor/theme.zig");
const ui = @import("editor/ui.zig");
const editor_state = @import("editor/state.zig");
const launcher = @import("editor/launcher.zig");
const engine = @import("engine/renderer.zig");
const ViewportState = @import("editor/viewport_state.zig").ViewportState;
const InputManager = @import("core/input_manager.zig").InputManager;
const viewport_interaction = @import("editor/viewport_interaction.zig");
const world_mod = @import("scene/world.zig");
const selection = @import("editor/selection.zig");
const commands = @import("editor/commands.zig");
const scene_io = @import("editor/scene_io.zig");
const asset_drop = @import("editor/asset_drop.zig");
const assets = @import("engine/assets.zig");

// ═══════════════════════════════════════════════════════════════
// Main
// ═══════════════════════════════════════════════════════════════
pub fn main() !void {
    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_WINDOW_HIGHDPI);
    // Start small: the launcher is the first thing the user sees and it
    // doesn't need a maximized window. We maximize on the launcher → editor
    // transition below.
    rl.InitWindow(1024, 640, "Zig Engine — Project Manager");
    defer rl.CloseWindow();
    rl.SetWindowMinSize(800, 600);
    rl.SetTargetFPS(144);

    // Prevent ESC from closing the window — we handle it ourselves.
    rl.SetExitKey(0);

    // Center the launcher window on the current monitor.
    {
        const mon = rl.GetCurrentMonitor();
        const mw = rl.GetMonitorWidth(mon);
        const mh = rl.GetMonitorHeight(mon);
        const ww = rl.GetScreenWidth();
        const wh = rl.GetScreenHeight();
        rl.SetWindowPosition(@divTrunc(mw - ww, 2), @divTrunc(mh - wh, 2));
    }

    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa_state.deinit();
    const gpa = gpa_state.allocator();

    zgui.init(gpa);
    defer zgui.deinit();

    rlImGui.rlImGuiSetup(true);
    defer rlImGui.rlImGuiShutdown();

    zgui.io.setConfigFlags(.{ .dock_enable = true });

    const scale_dpi = rl.GetWindowScaleDPI();
    const scale_factor = @max(scale_dpi.x, scale_dpi.y);
    zgui.getStyle().scaleAllSizes(scale_factor);
    theme.applyTheme();

    std.log.info("Zig Engine initialized — Raylib", .{});

    launcher.init(gpa);
    defer launcher.deinit();

    // ECS + selection + undo/redo
    world_mod.init();
    defer world_mod.deinit();
    world_mod.populateDefaultScene();

    selection.init(gpa);
    defer selection.deinit();

    commands.init(gpa);
    defer commands.deinit();

    assets.init(gpa);
    defer assets.deinit();

    var renderer = engine.Renderer.init(800, 600);
    defer renderer.deinit();

    // Editor viewport state (camera, gizmo state, etc.)
    var viewport = ViewportState{};
    var input = InputManager.initDefaults();

    var prev_screen: editor_state.Screen = .launcher;

    while (!rl.WindowShouldClose()) {
        const dt = rl.GetFrameTime();

        const s = &editor_state.current;

        // ── ESC key handling ────────────────────────────────────────
        if (rl.IsKeyPressed(rl.KEY_ESCAPE)) {
            if (s.current_screen == .editor) {
                if (viewport.is_looking) {
                    rl.ShowCursor();
                    rl.EnableCursor();
                    viewport.is_looking = false;
                } else if (viewport.is_orbiting) {
                    rl.ShowCursor();
                    rl.EnableCursor();
                    viewport.is_orbiting = false;
                } else if (asset_drop.isArmed()) {
                    asset_drop.cancel();
                } else if (viewport.is_ortho) {
                    viewport.is_ortho = false;
                } else if (!selection.isEmpty()) {
                    selection.clear();
                }
                // ESC never closes the editor; it deselects / escapes focus.
            }
            // On the launcher, ESC also does nothing (no window close).
        }

        // React to screen transitions: maximize when entering the editor,
        // restore to a launcher-sized window when going back.
        if (s.current_screen != prev_screen) {
            switch (s.current_screen) {
                .editor => {
                    rl.SetWindowTitle("Zig Engine");
                    rl.SetWindowSize(1280, 720);
                    const mon = rl.GetCurrentMonitor();
                    const mw = rl.GetMonitorWidth(mon);
                    const mh = rl.GetMonitorHeight(mon);
                    rl.SetWindowPosition(@divTrunc(mw - 1280, 2), @divTrunc(mh - 720, 2));
                    rl.MaximizeWindow();
                },
                .launcher => {
                    rl.SetWindowTitle("Zig Engine — Project Manager");
                    rl.RestoreWindow();
                    rl.SetWindowSize(1024, 640);
                    const mon = rl.GetCurrentMonitor();
                    const mw = rl.GetMonitorWidth(mon);
                    const mh = rl.GetMonitorHeight(mon);
                    rl.SetWindowPosition(@divTrunc(mw - 1024, 2), @divTrunc(mh - 640, 2));
                },
            }
            prev_screen = s.current_screen;
        }

        // The 3D viewport is only meaningful inside the editor; skip the
        // expensive offscreen pass while the launcher is up.
        if (s.current_screen == .editor) {
            // Only process camera when the viewport is hovered (not typing in ImGui)
            if (s.viewport_hovered) {
                viewport.handleCamera(dt, input);
            } else {
                // Make sure cursor is unlocked when leaving the viewport
                if (viewport.is_looking) {
                    rl.ShowCursor();
                    rl.EnableCursor();
                    viewport.is_looking = false;
                }
            }

            // Tool hotkeys (only when the viewport is hovered and the camera
            // free-look is not active — otherwise W collides with move_forward).
            if (s.viewport_hovered and !viewport.is_looking and !viewport.is_orbiting) {
                if (rl.IsKeyPressed(rl.KEY_Q)) s.tool = 0; // Select
                if (rl.IsKeyPressed(rl.KEY_W)) s.tool = 1; // Move
                if (rl.IsKeyPressed(rl.KEY_E)) s.tool = 2; // Rotate
                if (rl.IsKeyPressed(rl.KEY_R)) s.tool = 3; // Scale
            }

            // ── Global editor hotkeys ──────────────────────────────────
            if (!viewport.is_looking) {
                if (input.isActionPressed(.undo)) commands.undo();
                if (input.isActionPressed(.redo)) commands.redo();
                if (input.isActionPressed(.save)) scene_io.saveActive(gpa);
                if (input.isActionPressed(.duplicate)) {
                    if (selection.primaryEntity()) |pe| {
                        if (world_mod.duplicate(pe, .{ 1, 0, 0 })) |cloned| {
                            commands.recordCreate(cloned);
                            selection.selectOnly(cloned);
                            s.scene_dirty = true;
                        }
                    }
                }
                if (input.isActionPressed(.delete)) {
                    const sel_items = selection.items();
                    var del_buf: [128]world_mod.Entity = undefined;
                    const del_count = @min(sel_items.len, del_buf.len);
                    @memcpy(del_buf[0..del_count], sel_items[0..del_count]);
                    for (del_buf[0..del_count]) |e| {
                        commands.deleteAndRecord(e);
                        s.scene_dirty = true;
                    }
                }
            }

            // Object selection + gizmo drag.
            viewport_interaction.update(&viewport);

            // Auto-save tick
            scene_io.tickAutoSave(gpa, dt);

            const vp_w: i32 = @intFromFloat(@max(1.0, viewport.size.x));
            const vp_h: i32 = @intFromFloat(@max(1.0, viewport.size.y));
            renderer.processFrame(&viewport, vp_w, vp_h);
        }

        rl.BeginDrawing();
        rl.ClearBackground(rl.BLACK);

        rlImGui.rlImGuiBegin();

        switch (s.current_screen) {
            .launcher => {
                launcher.draw();
                ui.drawFolderBrowser();
            },
            .editor => {
                const bgra_tex_id = renderer.getTextureId();
                const viewport_tex_id: zgui.TextureRef = .{
                    .tex_id = @as(zgui.TextureIdent, @enumFromInt(bgra_tex_id)),
                    .tex_data = null,
                };
                ui.drawEditor(viewport_tex_id, &viewport, gpa);
            },
        }

        rlImGui.rlImGuiEnd();
        rl.EndDrawing();

        // Suppress unused variable warning
        _ = &input;
    }
}
