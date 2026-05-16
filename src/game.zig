const rl = @import("rl.zig").c;
const engine = @import("engine/renderer.zig");
const game_state = @import("engine/game_state.zig");
const world_mod = @import("scene/world.zig");

// ═══════════════════════════════════════════════════════════════
// Standalone Game Player
// Excludes all Editor dependencies (zgui, rlImGui, editor states)
// ═══════════════════════════════════════════════════════════════
pub fn main() !void {
    const s = &game_state.current;

    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_WINDOW_HIGHDPI);
    rl.InitWindow(s.game_resolution[0], s.game_resolution[1], "Zig Engine - Game Runtime");
    defer rl.CloseWindow();

    rl.SetTargetFPS(144);

    // Spin up the ECS world so the renderer has something to iterate.  An
    // exported game would normally load `<bundle>/scenes/main.scene.json`
    // here; for now we fall back to the default seed scene.
    world_mod.init();
    defer world_mod.deinit();
    world_mod.populateDefaultScene();

    var renderer = engine.Renderer.init(s.game_resolution[0], s.game_resolution[1]);
    defer renderer.deinit();

    var t: f32 = 0.0;

    while (!rl.WindowShouldClose()) {
        const dt = rl.GetFrameTime();
        t += dt * 0.5;

        const win_w = rl.GetScreenWidth();
        const win_h = rl.GetScreenHeight();

        renderer.processGameFrame(t, win_w, win_h);

        rl.BeginDrawing();
        rl.ClearBackground(rl.BLACK);

        renderer.drawToScreen(win_w, win_h);

        rl.EndDrawing();
    }
}
