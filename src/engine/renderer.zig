const rl = @import("../rl.zig").c;

const std = @import("std");
const game_state = @import("game_state.zig");
const ViewportState = @import("../editor/viewport_state.zig").ViewportState;
const viewport_renderer = @import("../editor/viewport_renderer.zig");
const world_mod = @import("../scene/world.zig");
const assets = @import("assets.zig");

pub const Renderer = struct {
    viewport_tex: rl.RenderTexture2D,
    width: i32,
    height: i32,

    pub fn init(initial_width: i32, initial_height: i32) Renderer {
        return .{
            .viewport_tex = rl.LoadRenderTexture(initial_width, initial_height),
            .width = initial_width,
            .height = initial_height,
        };
    }

    pub fn deinit(self: *Renderer) void {
        rl.UnloadRenderTexture(self.viewport_tex);
    }

    pub fn resizeTarget(self: *Renderer, new_width: i32, new_height: i32) void {
        const w = @max(1, new_width);
        const h = @max(1, new_height);

        if (w != self.width or h != self.height) {
            rl.UnloadRenderTexture(self.viewport_tex);
            self.viewport_tex = rl.LoadRenderTexture(w, h);
            self.width = w;
            self.height = h;
        }
    }

    /// Render the 3D scene into the offscreen texture using the editor viewport.
    pub fn processFrame(self: *Renderer, viewport: *ViewportState, vp_width: i32, vp_height: i32) void {
        // Resize if the ImGui panel changed size
        self.resizeTarget(vp_width, vp_height);

        // Update viewport size for the view gizmo positioning
        viewport.size = .{
            .x = @floatFromInt(@max(1, vp_width)),
            .y = @floatFromInt(@max(1, vp_height)),
        };

        // Render 3D scene offscreen
        rl.BeginTextureMode(self.viewport_tex);
        rl.ClearBackground(rl.Color{ .r = 13, .g = 13, .b = 13, .a = 255 });

        // All viewport rendering (grid, axes, scene, gizmos, view gizmo, overlays)
        viewport_renderer.renderViewport(viewport);

        rl.EndTextureMode();
    }

    /// Render the 3D scene for standalone game mode (no editor viewport).
    /// Iterates every entity that has a `Transform + Mesh` in the ECS world,
    /// orbits a fixed camera around the origin, and draws each primitive.
    pub fn processGameFrame(self: *Renderer, time: f32, vp_width: i32, vp_height: i32) void {
        const s = &game_state.current;

        self.resizeTarget(vp_width, vp_height);

        rl.BeginTextureMode(self.viewport_tex);
        rl.ClearBackground(rl.Color{ .r = 13, .g = 13, .b = 13, .a = 255 });

        const cam_x = @sin(time) * 5.0;
        const cam_z = @cos(time) * 5.0;

        const camera = rl.Camera3D{
            .position = .{ .x = cam_x, .y = 2.0, .z = cam_z },
            .target = .{ .x = 0, .y = 0, .z = 0 },
            .up = .{ .x = 0, .y = 1, .z = 0 },
            .fovy = s.cam_fov,
            .projection = rl.CAMERA_PERSPECTIVE,
        };

        rl.BeginMode3D(camera);

        if (world_mod.isInitialized()) {
            var buf: [1024]world_mod.Entity = undefined;
            const ents = world_mod.collectTransformed(&buf);
            for (ents) |e| {
                const t = world_mod.getTransform(e) orelse continue;
                if (world_mod.getMeshAsset(e)) |ma| {
                    drawAssetEntity(t.*, ma.*, world_mod.getMaterial(e));
                } else if (world_mod.getMesh(e)) |m| {
                    drawPrimitiveEntity(t.*, m.*, world_mod.getMaterial(e));
                }
            }
        }

        rl.EndMode3D();
        rl.EndTextureMode();
    }

    pub fn getTextureId(self: *Renderer) u32 {
        return self.viewport_tex.texture.id;
    }

    pub fn drawToScreen(self: *Renderer, win_w: i32, win_h: i32) void {
        const tex = self.viewport_tex.texture;
        const source_rect = rl.Rectangle{ .x = 0, .y = 0, .width = @floatFromInt(tex.width), .height = -@as(f32, @floatFromInt(tex.height)) };
        const dest_rect = rl.Rectangle{ .x = 0, .y = 0, .width = @floatFromInt(win_w), .height = @floatFromInt(win_h) };

        rl.DrawTexturePro(tex, source_rect, dest_rect, .{ .x = 0, .y = 0 }, 0.0, rl.WHITE);
    }
};

fn drawPrimitiveEntity(t: world_mod.Transform, m: world_mod.Mesh, maybe_mat: ?*const world_mod.Material) void {
    const entry = assets.getPrimitiveModel(m.kind) orelse return;

    var maybe_tex: ?*const rl.Texture2D = null;
    if (maybe_mat) |mat| {
        const tex_rel = mat.texture_path.slice();
        if (tex_rel.len > 0) maybe_tex = assets.getOrLoadTexture(tex_rel);
    }
    assets.applyDiffuseToModel(entry, maybe_tex);

    const tint = blk: {
        if (maybe_tex != null) {
            if (maybe_mat) |mat| break :blk colorFromF32(mat.tint);
        }
        break :blk colorFromF32(m.color);
    };

    const y_off: f32 = switch (m.kind) {
        .cylinder, .cone => -0.5,
        else => 0,
    };

    rl.rlPushMatrix();
    rl.rlTranslatef(t.position[0], t.position[1], t.position[2]);
    rl.rlRotatef(t.rotation[1], 0, 1, 0);
    rl.rlRotatef(t.rotation[0], 1, 0, 0);
    rl.rlRotatef(t.rotation[2], 0, 0, 1);
    rl.rlTranslatef(0, y_off * t.scale[1], 0);
    rl.DrawModelEx(
        entry.model,
        .{ .x = 0, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
        0,
        .{ .x = t.scale[0], .y = t.scale[1], .z = t.scale[2] },
        tint,
    );
    if (m.kind == .cube) {
        rl.DrawCubeWires(.{ .x = 0, .y = 0, .z = 0 }, t.scale[0], t.scale[1], t.scale[2], rl.BLACK);
    }
    rl.rlPopMatrix();
}

fn colorFromF32(c: [4]f32) rl.Color {
    return .{
        .r = @intFromFloat(std.math.clamp(c[0], 0, 1) * 255),
        .g = @intFromFloat(std.math.clamp(c[1], 0, 1) * 255),
        .b = @intFromFloat(std.math.clamp(c[2], 0, 1) * 255),
        .a = @intFromFloat(std.math.clamp(c[3], 0, 1) * 255),
    };
}

fn drawAssetEntity(t: world_mod.Transform, ma: world_mod.MeshAsset, maybe_mat: ?*const world_mod.Material) void {
    const rel = ma.path.slice();
    if (rel.len == 0) return;

    const entry = assets.getOrLoadModel(rel) orelse {
        rl.DrawCube(.{ .x = t.position[0], .y = t.position[1], .z = t.position[2] }, t.scale[0], t.scale[1], t.scale[2], rl.MAGENTA);
        return;
    };

    var tint = rl.WHITE;
    var maybe_tex: ?*const rl.Texture2D = null;
    if (maybe_mat) |mat| {
        tint = .{
            .r = @intFromFloat(std.math.clamp(mat.tint[0], 0, 1) * 255),
            .g = @intFromFloat(std.math.clamp(mat.tint[1], 0, 1) * 255),
            .b = @intFromFloat(std.math.clamp(mat.tint[2], 0, 1) * 255),
            .a = @intFromFloat(std.math.clamp(mat.tint[3], 0, 1) * 255),
        };
        const tex_rel = mat.texture_path.slice();
        if (tex_rel.len > 0) maybe_tex = assets.getOrLoadTexture(tex_rel);
    }

    assets.applyDiffuseToModel(entry, maybe_tex);

    rl.rlPushMatrix();
    rl.rlTranslatef(t.position[0], t.position[1], t.position[2]);
    rl.rlRotatef(t.rotation[1], 0, 1, 0);
    rl.rlRotatef(t.rotation[0], 1, 0, 0);
    rl.rlRotatef(t.rotation[2], 0, 0, 1);
    rl.DrawModelEx(
        entry.model,
        .{ .x = 0, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
        0,
        .{ .x = t.scale[0], .y = t.scale[1], .z = t.scale[2] },
        tint,
    );
    rl.rlPopMatrix();
}
