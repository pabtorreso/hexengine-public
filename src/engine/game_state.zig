/// Engine-wide settings that survive across editor and standalone-game builds.
///
/// Per-entity transforms / materials / shadows now live on the ECS world (see
/// `src/scene/components.zig` + `src/scene/world.zig`).  Only globals that
/// belong to the engine itself stay here.
pub const GameState = struct {
    cam_fov: f32 = 60,
    near_clip: f32 = 0.1,
    far_clip: f32 = 1000,

    /// Resolution explicitly targeted for game releases (used by the
    /// standalone player).
    game_resolution: [2]i32 = .{ 1280, 720 },
};

pub var current: GameState = .{};
