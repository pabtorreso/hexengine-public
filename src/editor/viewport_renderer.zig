const std = @import("std");
const rl = @import("../rl.zig").c;
const editor_state = @import("state.zig");
const ViewportState = @import("viewport_state.zig").ViewportState;
const gizmos = @import("gizmos.zig");
const viewport_interaction = @import("viewport_interaction.zig");
const math = @import("../core/math.zig");
const world_mod = @import("../scene/world.zig");
const selection = @import("selection.zig");
const assets = @import("../engine/assets.zig");

/// Pure rendering functions for the viewport.
pub fn renderViewport(viewport: *ViewportState) void {
    const cam = viewport.getCamera3D();

    rl.BeginMode3D(cam);

    // 1. Grid (adaptive LOD, axis-aware in ortho)
    if (viewport.is_ortho) {
        drawOrthoGrid(viewport);
    } else {
        drawAdaptiveGrid(viewport.pos.y, viewport.pos);
    }

    // 2. World Axis Lines (only in perspective — in ortho they overlap the grid)
    if (!viewport.is_ortho) {
        drawWorldAxes(viewport.pos);
    }

    // 3. Scene Objects — every entity with Transform + Mesh.
    drawSceneObjects();

    // 4. Selection outlines for ALL selected entities.
    {
        const sel_items = selection.items();
        const prim = selection.primaryEntity();
        for (sel_items) |e| {
            const t = world_mod.getTransform(e) orelse continue;
            if (world_mod.getMesh(e) == null and world_mod.getMeshAsset(e) == null) continue;
            const scale = rl.Vector3{ .x = t.scale[0], .y = t.scale[1], .z = t.scale[2] };
            const is_primary = (prim != null and prim.? == e);
            const outline_color = if (is_primary)
                gizmos.highlight_color
            else
                rl.Color{ .r = 66, .g = 190, .b = 190, .a = 220 };

            rl.rlPushMatrix();
            rl.rlTranslatef(t.position[0], t.position[1], t.position[2]);
            rl.rlRotatef(t.rotation[1], 0, 1, 0);
            rl.rlRotatef(t.rotation[0], 1, 0, 0);
            rl.rlRotatef(t.rotation[2], 0, 0, 1);
            gizmos.drawSelectionOutlineColored(.{ .x = 0, .y = 0, .z = 0 }, scale, outline_color);
            rl.rlPopMatrix();
        }
    }

    // 5. Gizmos at the selection centroid; face handles only for a single
    //    selected entity (they edit per-mesh extents).
    if (selection.getCenter()) |gizmo_pos| {
        if (selection.count() == 1) {
            if (selection.primaryEntity()) |sel| {
                if (world_mod.getTransform(sel)) |t| {
                    if (world_mod.getMesh(sel) != null) {
                        const scale = rl.Vector3{ .x = t.scale[0], .y = t.scale[1], .z = t.scale[2] };
                        rl.rlPushMatrix();
                        rl.rlTranslatef(t.position[0], t.position[1], t.position[2]);
                        rl.rlRotatef(t.rotation[1], 0, 1, 0);
                        rl.rlRotatef(t.rotation[0], 1, 0, 0);
                        rl.rlRotatef(t.rotation[2], 0, 0, 1);
                        gizmos.drawFaceScaleHandles(scale, viewport.active_face_handle);
                        rl.rlPopMatrix();
                    }
                }
            }
        }

        const active_axis: ?u8 = if (viewport.active_gizmo_axis) |a| @intCast(a) else null;
        const active_mode: ?u8 = viewport.active_gizmo_mode;
        const gs = viewport.gizmo_scale;

        if (editor_state.current.tool == 0) {
            drawGizmoForMode(gizmo_pos, .translate, active_mode, active_axis, gs);
            drawGizmoForMode(gizmo_pos, .rotate, active_mode, active_axis, gs);
            drawGizmoForMode(gizmo_pos, .scale, active_mode, active_axis, gs);
        } else if (viewport_interaction.currentGizmoMode()) |mode| {
            gizmos.drawGizmos(gizmo_pos, mode, active_axis, gs);
        }
    }

    rl.EndMode3D();

    // 5. View Gizmo (Godot-style)
    drawViewGizmo(viewport);

    // 6. Mode indicator
    if (viewport.is_ortho) {
        const label: [*c]const u8 = switch (viewport.ortho_axis) {
            0 => "ORTHO: X",
            1 => "ORTHO: TOP",
            2 => "ORTHO: Z",
            else => "ORTHO",
        };
        rl.DrawText(label, 10, 10, 18, rl.YELLOW);
    }

    if (viewport.snap_enabled) {
        rl.DrawText("SNAP ON", rl.GetScreenWidth() - 100, rl.GetScreenHeight() - 30, 16, rl.YELLOW);
    }

    // 7. Zoom indicator bar
    drawZoomIndicator(viewport);
}

// ============================================================================
// Adaptive LOD Grid — Godot-style
// ============================================================================

fn drawAdaptiveGrid(cam_height: f32, cam_pos: rl.Vector3) void {
    const abs_height = @max(@abs(cam_height), 0.5);

    var minor_spacing: f32 = 1.0;
    while (minor_spacing * 50.0 < abs_height) {
        minor_spacing *= 10.0;
    }
    const major_spacing = minor_spacing * 10.0;

    const fade_start = minor_spacing * 5.0;
    const fade_end = minor_spacing * 50.0;
    const minor_fade = 1.0 - std.math.clamp((abs_height - fade_start) / (fade_end - fade_start), 0.0, 1.0);

    const minor_alpha: u8 = @intFromFloat(std.math.clamp(minor_fade * 45.0, 0.0, 45.0));

    const extent: f32 = @min(@max(50.0, abs_height * 20.0), 500.0);

    if (minor_alpha > 2) {
        drawGridLines(minor_spacing, minor_alpha, extent, cam_pos, major_spacing);
    }
    drawGridLines(major_spacing, 55, extent, cam_pos, 0);
}

fn drawGridLines(spacing: f32, base_alpha: u8, extent: f32, cam_pos: rl.Vector3, skip_multiple: f32) void {
    if (base_alpha < 2) return;

    const fade_near = extent * 0.5;
    const fade_far = extent * 0.95;
    const base_f: f32 = @floatFromInt(base_alpha);
    const ext_sq = extent * extent;

    const half_count: i32 = @intFromFloat(@ceil(extent / spacing));
    const snap_x = @round(cam_pos.x / spacing) * spacing;
    const snap_z = @round(cam_pos.z / spacing) * spacing;

    var i: i32 = -half_count;
    while (i <= half_count) : (i += 1) {
        const offset = @as(f32, @floatFromInt(i)) * spacing;

        {
            const pos = snap_x + offset;
            if (!shouldSkipGridLine(pos, spacing, skip_multiple)) {
                const dx = @abs(pos - cam_pos.x);
                if (dx < extent) {
                    const fade = 1.0 - std.math.clamp((dx - fade_near) / (fade_far - fade_near), 0.0, 1.0);
                    const alpha: u8 = @intFromFloat(base_f * fade);
                    if (alpha >= 2) {
                        const z_reach = @sqrt(ext_sq - dx * dx);
                        rl.DrawLine3D(
                            .{ .x = pos, .y = 0, .z = cam_pos.z - z_reach },
                            .{ .x = pos, .y = 0, .z = cam_pos.z + z_reach },
                            rl.Color{ .r = 200, .g = 200, .b = 200, .a = alpha },
                        );
                    }
                }
            }
        }

        {
            const pos = snap_z + offset;
            if (!shouldSkipGridLine(pos, spacing, skip_multiple)) {
                const dz = @abs(pos - cam_pos.z);
                if (dz < extent) {
                    const fade = 1.0 - std.math.clamp((dz - fade_near) / (fade_far - fade_near), 0.0, 1.0);
                    const alpha: u8 = @intFromFloat(base_f * fade);
                    if (alpha >= 2) {
                        const x_reach = @sqrt(ext_sq - dz * dz);
                        rl.DrawLine3D(
                            .{ .x = cam_pos.x - x_reach, .y = 0, .z = pos },
                            .{ .x = cam_pos.x + x_reach, .y = 0, .z = pos },
                            rl.Color{ .r = 200, .g = 200, .b = 200, .a = alpha },
                        );
                    }
                }
            }
        }
    }
}

fn shouldSkipGridLine(pos: f32, spacing: f32, skip_multiple: f32) bool {
    if (pos > -spacing * 0.1 and pos < spacing * 0.1) return true;
    if (skip_multiple > 0) {
        const ratio = pos / skip_multiple;
        if (@abs(ratio - @round(ratio)) < 0.01) return true;
    }
    return false;
}

// ============================================================================
// Ortho Grid
// ============================================================================

fn drawOrthoGrid(viewport: *ViewportState) void {
    var spacing: f32 = 1.0;
    while (spacing * 30.0 < viewport.ortho_size) {
        spacing *= 10.0;
    }

    const count: i32 = 500;
    const color_minor = rl.Color{ .r = 200, .g = 200, .b = 200, .a = 30 };
    const color_major = rl.Color{ .r = 200, .g = 200, .b = 200, .a = 60 };
    const extent: f32 = @as(f32, @floatFromInt(count)) * spacing;

    switch (viewport.ortho_axis) {
        0 => {
            rl.DrawLine3D(.{ .x = 0, .y = 0, .z = -extent }, .{ .x = 0, .y = 0, .z = extent }, rl.Color{ .r = 60, .g = 60, .b = 200, .a = 140 });
            rl.DrawLine3D(.{ .x = 0, .y = -extent, .z = 0 }, .{ .x = 0, .y = extent, .z = 0 }, rl.Color{ .r = 60, .g = 200, .b = 60, .a = 140 });
        },
        1 => {
            rl.DrawLine3D(.{ .x = 0, .y = 0, .z = -extent }, .{ .x = 0, .y = 0, .z = extent }, rl.Color{ .r = 60, .g = 60, .b = 200, .a = 140 });
            rl.DrawLine3D(.{ .x = -extent, .y = 0, .z = 0 }, .{ .x = extent, .y = 0, .z = 0 }, rl.Color{ .r = 200, .g = 60, .b = 60, .a = 140 });
        },
        2 => {
            rl.DrawLine3D(.{ .x = 0, .y = -extent, .z = 0 }, .{ .x = 0, .y = extent, .z = 0 }, rl.Color{ .r = 60, .g = 200, .b = 60, .a = 140 });
            rl.DrawLine3D(.{ .x = -extent, .y = 0, .z = 0 }, .{ .x = extent, .y = 0, .z = 0 }, rl.Color{ .r = 200, .g = 60, .b = 60, .a = 140 });
        },
        else => {},
    }

    var i: i32 = -count;
    while (i <= count) : (i += 1) {
        if (i == 0) continue;

        const p: f32 = @as(f32, @floatFromInt(i)) * spacing;
        const is_major = (@mod(i, 10) == 0);
        const color = if (is_major) color_major else color_minor;

        switch (viewport.ortho_axis) {
            0 => {
                rl.DrawLine3D(.{ .x = 0, .y = p, .z = -extent }, .{ .x = 0, .y = p, .z = extent }, color);
                rl.DrawLine3D(.{ .x = 0, .y = -extent, .z = p }, .{ .x = 0, .y = extent, .z = p }, color);
            },
            1 => {
                rl.DrawLine3D(.{ .x = p, .y = 0, .z = -extent }, .{ .x = p, .y = 0, .z = extent }, color);
                rl.DrawLine3D(.{ .x = -extent, .y = 0, .z = p }, .{ .x = extent, .y = 0, .z = p }, color);
            },
            2 => {
                rl.DrawLine3D(.{ .x = p, .y = -extent, .z = 0 }, .{ .x = p, .y = extent, .z = 0 }, color);
                rl.DrawLine3D(.{ .x = -extent, .y = p, .z = 0 }, .{ .x = extent, .y = p, .z = 0 }, color);
            },
            else => {},
        }
    }
}

// ============================================================================
// World Axes
// ============================================================================

fn drawWorldAxes(cam_pos: rl.Vector3) void {
    const half: f32 = 5000.0;
    rl.DrawLine3D(
        .{ .x = cam_pos.x - half, .y = 0, .z = 0 },
        .{ .x = cam_pos.x + half, .y = 0, .z = 0 },
        rl.Color{ .r = 200, .g = 60, .b = 60, .a = 140 },
    );
    rl.DrawLine3D(
        .{ .x = 0, .y = cam_pos.y - half, .z = 0 },
        .{ .x = 0, .y = cam_pos.y + half, .z = 0 },
        rl.Color{ .r = 60, .g = 200, .b = 60, .a = 140 },
    );
    rl.DrawLine3D(
        .{ .x = 0, .y = 0, .z = cam_pos.z - half },
        .{ .x = 0, .y = 0, .z = cam_pos.z + half },
        rl.Color{ .r = 60, .g = 60, .b = 200, .a = 140 },
    );
}

// ============================================================================
// View Gizmo (Godot-style 3D compass)
// ============================================================================

pub fn drawViewGizmo(viewport: *ViewportState) void {
    const gizmo_radius: f32 = 45.0;
    const margin: f32 = 60.0;
    const tex_w: f32 = @max(viewport.size.x, 1.0);
    const cx: f32 = tex_w - margin;
    const cy: f32 = margin + 20.0;
    const axis_len: f32 = 32.0;
    const sphere_r: f32 = 9.0;

    const raw_mouse = rl.GetMousePosition();
    const mouse = rl.Vector2{
        .x = raw_mouse.x - viewport.screen_origin.x,
        .y = raw_mouse.y - viewport.screen_origin.y,
    };
    const dx_hover = mouse.x - cx;
    const dy_hover = mouse.y - cy;
    const hover_dist = @sqrt(dx_hover * dx_hover + dy_hover * dy_hover);
    const is_hovered = hover_dist <= gizmo_radius + 10;
    viewport.hovered_view_gizmo = is_hovered;

    if (is_hovered) {
        rl.DrawCircle(@intFromFloat(cx), @intFromFloat(cy), gizmo_radius, rl.Color{ .r = 40, .g = 40, .b = 50, .a = 140 });
        rl.DrawCircleLines(@intFromFloat(cx), @intFromFloat(cy), gizmo_radius, rl.Color{ .r = 100, .g = 100, .b = 110, .a = 200 });
    }

    const cam = viewport.getCamera3D();
    const view_mat = math.matrixLookAt(cam.position, cam.target, cam.up);

    const x_proj = math.transformDirection(view_mat, .{ .x = 1, .y = 0, .z = 0 });
    const y_proj = math.transformDirection(view_mat, .{ .x = 0, .y = 1, .z = 0 });
    const z_proj = math.transformDirection(view_mat, .{ .x = 0, .y = 0, .z = 1 });

    const x_ex = cx + x_proj.x * axis_len;
    const x_ey = cy - x_proj.y * axis_len;
    const y_ex = cx + y_proj.x * axis_len;
    const y_ey = cy - y_proj.y * axis_len;
    const z_ex = cx + z_proj.x * axis_len;
    const z_ey = cy - z_proj.y * axis_len;

    const x_depth = x_proj.z;
    const y_depth = y_proj.z;
    const z_depth = z_proj.z;

    const Axis = struct { id: u8, depth: f32, ex: f32, ey: f32, color: rl.Color, label: [*c]const u8, neg_color: rl.Color };
    var axes = [3]Axis{
        .{ .id = 0, .depth = x_depth, .ex = x_ex, .ey = x_ey, .color = rl.Color{ .r = 230, .g = 70, .b = 70, .a = 255 }, .label = "X", .neg_color = rl.Color{ .r = 130, .g = 50, .b = 50, .a = 180 } },
        .{ .id = 1, .depth = y_depth, .ex = y_ex, .ey = y_ey, .color = rl.Color{ .r = 100, .g = 220, .b = 100, .a = 255 }, .label = "Y", .neg_color = rl.Color{ .r = 50, .g = 120, .b = 50, .a = 180 } },
        .{ .id = 2, .depth = z_depth, .ex = z_ex, .ey = z_ey, .color = rl.Color{ .r = 70, .g = 120, .b = 230, .a = 255 }, .label = "Z", .neg_color = rl.Color{ .r = 40, .g = 70, .b = 130, .a = 180 } },
    };

    if (axes[0].depth < axes[1].depth) {
        const tmp = axes[0];
        axes[0] = axes[1];
        axes[1] = tmp;
    }
    if (axes[1].depth < axes[2].depth) {
        const tmp = axes[1];
        axes[1] = axes[2];
        axes[2] = tmp;
    }
    if (axes[0].depth < axes[1].depth) {
        const tmp = axes[0];
        axes[0] = axes[1];
        axes[1] = tmp;
    }

    for (axes) |a| {
        const neg_ex = cx - (a.ex - cx) * 0.5;
        const neg_ey = cy - (a.ey - cy) * 0.5;
        rl.DrawCircle(@intFromFloat(neg_ex), @intFromFloat(neg_ey), sphere_r * 0.35, a.neg_color);

        rl.DrawLine(@intFromFloat(cx), @intFromFloat(cy), @intFromFloat(a.ex), @intFromFloat(a.ey), a.color);

        rl.DrawCircle(@intFromFloat(a.ex), @intFromFloat(a.ey), sphere_r, a.color);
        rl.DrawText(a.label, @intFromFloat(a.ex - 3), @intFromFloat(a.ey - 5), 10, rl.WHITE);
    }

    rl.DrawCircle(@intFromFloat(cx), @intFromFloat(cy), 3, rl.Color{ .r = 200, .g = 200, .b = 200, .a = 255 });

    if (is_hovered and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and !viewport.is_orbiting) {
        var clicked_axis = false;
        var ai: usize = 3;
        while (ai > 0) {
            ai -= 1;
            const a = axes[ai];
            const adx = mouse.x - a.ex;
            const ady = mouse.y - a.ey;
            const dist_sq = adx * adx + ady * ady;

            if (dist_sq <= sphere_r * sphere_r * 2.5) {
                viewport.setOrthoView(a.id);
                clicked_axis = true;
                break;
            }
        }
        if (!clicked_axis) {
            viewport.is_orbiting = true;
            rl.HideCursor();
            rl.DisableCursor();
            viewport.updateDefaultFocalPoint();
        }
    }

    if (viewport.is_orbiting) {
        if (rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT)) {
            const delta = rl.GetMouseDelta();
            const drag_len = @sqrt(delta.x * delta.x + delta.y * delta.y);
            if (drag_len > 0.5) {
                viewport.orbitAroundFocalPoint(delta.x * 0.008, delta.y * 0.008);
            }
        } else {
            viewport.is_orbiting = false;
            rl.ShowCursor();
            rl.EnableCursor();
        }
    }
}

// ============================================================================
// Zoom Indicator
// ============================================================================

fn drawZoomIndicator(viewport: *ViewportState) void {
    if (viewport.zoom_show_timer <= 0) return;

    const alpha_f = std.math.clamp(viewport.zoom_show_timer / 0.5, 0.0, 1.0);
    const alpha: u8 = @intFromFloat(alpha_f * 200.0);

    const bar_x: f32 = 20;
    const tex_h: f32 = @max(viewport.size.y, 1.0);
    const bar_height: f32 = 150.0;
    const bar_width: f32 = 6.0;
    const bar_y: f32 = (tex_h - bar_height) * 0.5;

    rl.DrawRectangle(@intFromFloat(bar_x), @intFromFloat(bar_y), @intFromFloat(bar_width), @intFromFloat(bar_height), rl.Color{ .r = 50, .g = 50, .b = 50, .a = alpha });

    var fill: f32 = 0;
    if (viewport.is_ortho) {
        fill = 1.0 - std.math.clamp((viewport.ortho_size - 1.0) / 199.0, 0.0, 1.0);
    } else {
        const h = @abs(viewport.pos.y);
        fill = 1.0 - std.math.clamp(h / 100.0, 0.0, 1.0);
    }

    const fill_height = bar_height * fill;
    const fill_y = bar_y + bar_height - fill_height;

    rl.DrawRectangle(@intFromFloat(bar_x), @intFromFloat(fill_y), @intFromFloat(bar_width), @intFromFloat(fill_height), rl.Color{ .r = 120, .g = 180, .b = 255, .a = alpha });

    rl.DrawRectangle(@intFromFloat(bar_x - 3), @intFromFloat(fill_y - 2), @intFromFloat(bar_width + 6), 4, rl.Color{ .r = 200, .g = 220, .b = 255, .a = alpha });
}

fn drawGizmoForMode(pos: rl.Vector3, mode: gizmos.Mode, active_mode: ?u8, active_axis: ?u8, scale: f32) void {
    const this_mode_id: u8 = switch (mode) {
        .translate => 0,
        .rotate => 1,
        .scale => 2,
    };
    const highlight: ?u8 = if (active_mode != null and active_mode.? == this_mode_id) active_axis else null;
    gizmos.drawGizmos(pos, mode, highlight, scale);
}

// ============================================================================
// Scene Objects — iterate every entity that has a Transform component.
// ============================================================================

fn drawSceneObjects() void {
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

/// Single rendering path for primitive entities (textured or flat).  We
/// always go through the procedural raylib Model so the shape, pivot and
/// outline stay consistent whether or not the entity has a texture.
fn drawPrimitiveEntity(t: world_mod.Transform, m: world_mod.Mesh, maybe_mat: ?*const world_mod.Material) void {
    const entry = assets.getPrimitiveModel(m.kind) orelse return;

    // Texture override (if any).
    var maybe_tex: ?*const rl.Texture2D = null;
    if (maybe_mat) |mat| {
        const tex_rel = mat.texture_path.slice();
        if (tex_rel.len > 0) maybe_tex = assets.getOrLoadTexture(tex_rel);
    }
    assets.applyDiffuseToModel(entry, maybe_tex);

    // Tint: when a texture is bound use Material.tint so the texture isn't
    // double-tinted by the entity's flat colour; otherwise fall back to
    // Mesh.color so untextured entities still respect the inspector picker.
    const tint = blk: {
        if (maybe_tex != null) {
            if (maybe_mat) |mat| break :blk colorFromF32(mat.tint);
        }
        break :blk colorFromF32(m.color);
    };

    // Some procedural meshes have their pivot at the base (cylinder, cone);
    // translate down by half-height so they end up centred on the entity's
    // transform — same visual offset the legacy DrawCylinder code used.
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
    // Black wireframe overlay for cubes — matches the look of the original
    // DrawCube+DrawCubeWires path users were used to.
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
        // Asset missing on disk — draw a magenta placeholder so the user
        // can still see and reposition the entity.
        rl.DrawCube(.{ .x = t.position[0], .y = t.position[1], .z = t.position[2] }, t.scale[0], t.scale[1], t.scale[2], rl.MAGENTA);
        rl.DrawCubeWires(.{ .x = t.position[0], .y = t.position[1], .z = t.position[2] }, t.scale[0], t.scale[1], t.scale[2], rl.BLACK);
        return;
    };

    var tint = rl.WHITE;
    var maybe_tex: ?*const rl.Texture2D = null;
    if (maybe_mat) |m| {
        tint = .{
            .r = @intFromFloat(std.math.clamp(m.tint[0], 0, 1) * 255),
            .g = @intFromFloat(std.math.clamp(m.tint[1], 0, 1) * 255),
            .b = @intFromFloat(std.math.clamp(m.tint[2], 0, 1) * 255),
            .a = @intFromFloat(std.math.clamp(m.tint[3], 0, 1) * 255),
        };
        const tex_rel = m.texture_path.slice();
        if (tex_rel.len > 0) {
            maybe_tex = assets.getOrLoadTexture(tex_rel);
        }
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

