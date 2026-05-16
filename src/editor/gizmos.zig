const std = @import("std");
const rl = @import("../rl.zig").c;

/// Transform tool the gizmo is rendered for.
pub const Mode = enum(u8) {
    translate = 0,
    rotate = 1,
    scale = 2,
};

// ── Geometry constants (shared with viewport_interaction picking) ────────────
pub const axis_len: f32 = 1.5;
pub const axis_thick: f32 = 0.025;
pub const arrow_len: f32 = 0.4;
pub const arrow_rad: f32 = 0.09;
pub const scale_dist: f32 = 1.0;
pub const scale_size: f32 = 0.16;
pub const ring_rad: f32 = 2.0;
pub const ring_thick: f32 = 0.025;

/// Highlight color used for the hovered/active gizmo axis and the selection
/// outline. Chosen to be pure white so it stands out clearly regardless of
/// colorblindness (distinct from the R/G/B axis colors).
pub const highlight_color = rl.Color{ .r = 255, .g = 255, .b = 255, .a = 255 };

/// Face scale handle colors (Godot-style pinkish dots on bounding box faces).
pub const face_handle_color = rl.Color{ .r = 234, .g = 122, .b = 122, .a = 220 };
pub const face_handle_hover_color = rl.Color{ .r = 255, .g = 200, .b = 200, .a = 255 };
pub const face_handle_radius: f32 = 0.06;

fn axisColor(axis: u8, active_axis: ?u8) rl.Color {
    if (active_axis) |a| {
        if (a == axis) return highlight_color;
    }
    return switch (axis) {
        0 => rl.RED,
        1 => rl.GREEN,
        2 => rl.BLUE,
        else => rl.WHITE,
    };
}

/// Draw the transform gizmo for the current tool, with the given axis (if any)
/// highlighted using `highlight_color`. `scale` multiplies the base
/// dimensions so the gizmo keeps a roughly constant on-screen size.
pub fn drawGizmos(pos: rl.Vector3, mode: Mode, active_axis: ?u8, scale: f32) void {
    rl.rlDrawRenderBatchActive();
    rl.rlDisableDepthTest();
    defer {
        rl.rlDrawRenderBatchActive();
        rl.rlEnableDepthTest();
    }

    switch (mode) {
        .translate => drawTranslateGizmo(pos, active_axis, scale),
        .rotate => drawRotateGizmo(pos, active_axis, scale),
        .scale => drawScaleGizmo(pos, active_axis, scale),
    }
}

fn drawTranslateGizmo(pos: rl.Vector3, active_axis: ?u8, scale: f32) void {
    const al = axis_len * scale;
    const at = axis_thick * scale;
    const arl = arrow_len * scale;
    const arr = arrow_rad * scale;

    // Axis lines
    rl.DrawCylinderEx(pos, .{ .x = pos.x + al, .y = pos.y, .z = pos.z }, at, at, 8, axisColor(0, active_axis));
    rl.DrawCylinderEx(pos, .{ .x = pos.x, .y = pos.y + al, .z = pos.z }, at, at, 8, axisColor(1, active_axis));
    rl.DrawCylinderEx(pos, .{ .x = pos.x, .y = pos.y, .z = pos.z + al }, at, at, 8, axisColor(2, active_axis));

    // Arrow heads
    rl.DrawCylinderEx(
        .{ .x = pos.x + al, .y = pos.y, .z = pos.z },
        .{ .x = pos.x + al + arl, .y = pos.y, .z = pos.z },
        arr, 0.0, 12, axisColor(0, active_axis),
    );
    rl.DrawCylinderEx(
        .{ .x = pos.x, .y = pos.y + al, .z = pos.z },
        .{ .x = pos.x, .y = pos.y + al + arl, .z = pos.z },
        arr, 0.0, 12, axisColor(1, active_axis),
    );
    rl.DrawCylinderEx(
        .{ .x = pos.x, .y = pos.y, .z = pos.z + al },
        .{ .x = pos.x, .y = pos.y, .z = pos.z + al + arl },
        arr, 0.0, 12, axisColor(2, active_axis),
    );
}

fn drawScaleGizmo(pos: rl.Vector3, active_axis: ?u8, scale: f32) void {
    const sd = scale_dist * scale;
    const at = axis_thick * scale;
    const ss = scale_size * scale;

    // Axis lines (slightly shorter than translate so the cube end is the handle)
    rl.DrawCylinderEx(pos, .{ .x = pos.x + sd, .y = pos.y, .z = pos.z }, at, at, 8, axisColor(0, active_axis));
    rl.DrawCylinderEx(pos, .{ .x = pos.x, .y = pos.y + sd, .z = pos.z }, at, at, 8, axisColor(1, active_axis));
    rl.DrawCylinderEx(pos, .{ .x = pos.x, .y = pos.y, .z = pos.z + sd }, at, at, 8, axisColor(2, active_axis));

    // Cube handles
    rl.DrawCube(.{ .x = pos.x + sd, .y = pos.y, .z = pos.z }, ss, ss, ss, axisColor(0, active_axis));
    rl.DrawCube(.{ .x = pos.x, .y = pos.y + sd, .z = pos.z }, ss, ss, ss, axisColor(1, active_axis));
    rl.DrawCube(.{ .x = pos.x, .y = pos.y, .z = pos.z + sd }, ss, ss, ss, axisColor(2, active_axis));
}

fn drawRotateGizmo(pos: rl.Vector3, active_axis: ?u8, scale: f32) void {
    const rr = ring_rad * scale;
    const rt = ring_thick * scale;

    // X ring (rotation around X) — lies in YZ plane → rotate base ring 90° around Y
    rl.rlPushMatrix();
    rl.rlTranslatef(pos.x, pos.y, pos.z);
    rl.rlRotatef(90, 0, 1, 0);
    drawThickRing(rr, rt, axisColor(0, active_axis));
    rl.rlPopMatrix();

    // Y ring — lies in XZ plane → rotate base ring 90° around X
    rl.rlPushMatrix();
    rl.rlTranslatef(pos.x, pos.y, pos.z);
    rl.rlRotatef(90, 1, 0, 0);
    drawThickRing(rr, rt, axisColor(1, active_axis));
    rl.rlPopMatrix();

    // Z ring — lies in XY plane → base orientation
    rl.rlPushMatrix();
    rl.rlTranslatef(pos.x, pos.y, pos.z);
    drawThickRing(rr, rt, axisColor(2, active_axis));
    rl.rlPopMatrix();
}

/// Draw a wireframe selection outline around the given AABB.
pub fn drawSelectionOutline(pos: rl.Vector3, scale: rl.Vector3) void {
    drawSelectionOutlineColored(pos, scale, highlight_color);
}

/// Draw a wireframe selection outline with a specific color.
pub fn drawSelectionOutlineColored(pos: rl.Vector3, scale: rl.Vector3, color: rl.Color) void {
    const pad: f32 = 0.04;
    const sx = scale.x + pad;
    const sy = scale.y + pad;
    const sz = scale.z + pad;
    rl.DrawCubeWires(pos, sx, sy, sz, color);
}

/// Draw 6 face scale handles (small spheres) at the center of each bounding
/// box face.  Must be called inside a push/pop matrix block that has the
/// object's translation and rotation applied (local-space drawing).
pub fn drawFaceScaleHandles(scale: rl.Vector3, active_handle: ?u8) void {
    rl.rlDrawRenderBatchActive();
    rl.rlDisableDepthTest();
    defer {
        rl.rlDrawRenderBatchActive();
        rl.rlEnableDepthTest();
    }

    const hx = scale.x * 0.5;
    const hy = scale.y * 0.5;
    const hz = scale.z * 0.5;

    const centers = [6]rl.Vector3{
        .{ .x = hx, .y = 0, .z = 0 }, // 0: +X
        .{ .x = -hx, .y = 0, .z = 0 }, // 1: -X
        .{ .x = 0, .y = hy, .z = 0 }, // 2: +Y
        .{ .x = 0, .y = -hy, .z = 0 }, // 3: -Y
        .{ .x = 0, .y = 0, .z = hz }, // 4: +Z
        .{ .x = 0, .y = 0, .z = -hz }, // 5: -Z
    };

    for (centers, 0..) |c, i| {
        const color = if (active_handle) |ah|
            if (ah == @as(u8, @intCast(i))) face_handle_hover_color else face_handle_color
        else
            face_handle_color;
        rl.DrawSphere(c, face_handle_radius, color);
    }
}

fn drawThickRing(radius: f32, thickness: f32, color: rl.Color) void {
    const segments = 48;
    const thick_segments = 8;

    rl.rlBegin(rl.RL_TRIANGLES);
    rl.rlColor4ub(color.r, color.g, color.b, color.a);

    var i: usize = 0;
    while (i < segments) : (i += 1) {
        const phi1 = (@as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(segments))) * 2.0 * std.math.pi;
        const phi2 = (@as(f32, @floatFromInt(i + 1)) / @as(f32, @floatFromInt(segments))) * 2.0 * std.math.pi;

        var j: usize = 0;
        while (j < thick_segments) : (j += 1) {
            const theta1 = (@as(f32, @floatFromInt(j)) / @as(f32, @floatFromInt(thick_segments))) * 2.0 * std.math.pi;
            const theta2 = (@as(f32, @floatFromInt(j + 1)) / @as(f32, @floatFromInt(thick_segments))) * 2.0 * std.math.pi;

            const x1 = (radius + thickness * @cos(theta1)) * @cos(phi1);
            const y1 = (radius + thickness * @cos(theta1)) * @sin(phi1);
            const z1 = thickness * @sin(theta1);

            const x2 = (radius + thickness * @cos(theta2)) * @cos(phi1);
            const y2 = (radius + thickness * @cos(theta2)) * @sin(phi1);
            const z2 = thickness * @sin(theta2);

            const x3 = (radius + thickness * @cos(theta1)) * @cos(phi2);
            const y3 = (radius + thickness * @cos(theta1)) * @sin(phi2);
            const z3 = thickness * @sin(theta1);

            const x4 = (radius + thickness * @cos(theta2)) * @cos(phi2);
            const y4 = (radius + thickness * @cos(theta2)) * @sin(phi2);
            const z4 = thickness * @sin(theta2);

            // Triangle 1
            rl.rlVertex3f(x1, y1, z1);
            rl.rlVertex3f(x2, y2, z2);
            rl.rlVertex3f(x3, y3, z3);

            // Triangle 2
            rl.rlVertex3f(x2, y2, z2);
            rl.rlVertex3f(x4, y4, z4);
            rl.rlVertex3f(x3, y3, z3);
        }
    }
    rl.rlEnd();
}
