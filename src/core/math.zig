const std = @import("std");
const rl = @import("../rl.zig").c;

/// Minimal 3D vector type for engine math.
pub const Vec3 = struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
};

// ── Conversions rl.Vector3 ↔ Vec3 ──────────────────────────────

pub fn fromRl(v: rl.Vector3) Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}

pub fn toRl(v: Vec3) rl.Vector3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}

// ── Vector operations ──────────────────────────────────────────

pub fn vec3Add(a: Vec3, b: Vec3) Vec3 {
    return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
}

pub fn vec3Sub(a: Vec3, b: Vec3) Vec3 {
    return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
}

pub fn vec3Scale(v: Vec3, s: f32) Vec3 {
    return .{ .x = v.x * s, .y = v.y * s, .z = v.z * s };
}

pub fn vec3Dot(a: Vec3, b: Vec3) f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

pub fn vec3Length(v: Vec3) f32 {
    return @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}

pub fn vec3Normalize(v: Vec3) Vec3 {
    const len = vec3Length(v);
    if (len < 0.0001) return .{ .x = 0, .y = 0, .z = 0 };
    return vec3Scale(v, 1.0 / len);
}

pub fn vec3Distance(a: Vec3, b: Vec3) f32 {
    return vec3Length(vec3Sub(a, b));
}

pub fn vec3Equals(a: Vec3, b: Vec3) bool {
    const eps: f32 = 0.0001;
    return @abs(a.x - b.x) < eps and @abs(a.y - b.y) < eps and @abs(a.z - b.z) < eps;
}

pub fn vec3Cross(a: Vec3, b: Vec3) Vec3 {
    return .{
        .x = a.y * b.z - a.z * b.y,
        .y = a.z * b.x - a.x * b.z,
        .z = a.x * b.y - a.y * b.x,
    };
}

// ── rl.Vector3 convenience wrappers ────────────────────────────
// These operate directly on rl.Vector3 to avoid conversion in
// hot paths like the camera update.

pub fn rlVec3Add(a: rl.Vector3, b: rl.Vector3) rl.Vector3 {
    return .{ .x = a.x + b.x, .y = a.y + b.y, .z = a.z + b.z };
}

pub fn rlVec3Sub(a: rl.Vector3, b: rl.Vector3) rl.Vector3 {
    return .{ .x = a.x - b.x, .y = a.y - b.y, .z = a.z - b.z };
}

pub fn rlVec3Scale(v: rl.Vector3, s: f32) rl.Vector3 {
    return .{ .x = v.x * s, .y = v.y * s, .z = v.z * s };
}

pub fn rlVec3Length(v: rl.Vector3) f32 {
    return @sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}

// ── Matrix operations (for view gizmo) ─────────────────────────

pub const Mat4 = struct {
    m: [16]f32,
};

/// Build a look-at view matrix (same as OpenGL gluLookAt).
pub fn matrixLookAt(eye: rl.Vector3, target: rl.Vector3, up: rl.Vector3) Mat4 {
    const f = blk: {
        const d = rl.Vector3{ .x = target.x - eye.x, .y = target.y - eye.y, .z = target.z - eye.z };
        const len = @sqrt(d.x * d.x + d.y * d.y + d.z * d.z);
        if (len < 0.0001) break :blk rl.Vector3{ .x = 0, .y = 0, .z = -1 };
        break :blk rl.Vector3{ .x = d.x / len, .y = d.y / len, .z = d.z / len };
    };

    const s = blk: {
        // cross(f, up)
        const c = rl.Vector3{
            .x = f.y * up.z - f.z * up.y,
            .y = f.z * up.x - f.x * up.z,
            .z = f.x * up.y - f.y * up.x,
        };
        const len = @sqrt(c.x * c.x + c.y * c.y + c.z * c.z);
        if (len < 0.0001) break :blk rl.Vector3{ .x = 1, .y = 0, .z = 0 };
        break :blk rl.Vector3{ .x = c.x / len, .y = c.y / len, .z = c.z / len };
    };

    // u = cross(s, f)
    const u = rl.Vector3{
        .x = s.y * f.z - s.z * f.y,
        .y = s.z * f.x - s.x * f.z,
        .z = s.x * f.y - s.y * f.x,
    };

    // Column-major layout matching raylib's Matrix
    return .{ .m = .{
        s.x,  u.x,  -f.x, 0,
        s.y,  u.y,  -f.y, 0,
        s.z,  u.z,  -f.z, 0,
        -(s.x * eye.x + s.y * eye.y + s.z * eye.z),
        -(u.x * eye.x + u.y * eye.y + u.z * eye.z),
        (f.x * eye.x + f.y * eye.y + f.z * eye.z),
        1,
    } };
}

/// Transform a direction vector by the 3x3 rotation part of a view matrix.
pub fn transformDirection(mat: Mat4, dir: rl.Vector3) rl.Vector3 {
    return .{
        .x = mat.m[0] * dir.x + mat.m[4] * dir.y + mat.m[8] * dir.z,
        .y = mat.m[1] * dir.x + mat.m[5] * dir.y + mat.m[9] * dir.z,
        .z = mat.m[2] * dir.x + mat.m[6] * dir.y + mat.m[10] * dir.z,
    };
}

// ── Euler rotation ────────────────────────────────────────────

/// Rotate a vector by YXZ Euler angles (degrees).  Matches the engine's
/// rlRotatef(ry,0,1,0) → rlRotatef(rx,1,0,0) → rlRotatef(rz,0,0,1) order,
/// i.e. the vector is first rotated by Rz, then Rx, then Ry.
pub fn rotateByEulerYXZ(v: rl.Vector3, rx_deg: f32, ry_deg: f32, rz_deg: f32) rl.Vector3 {
    const deg2rad = std.math.pi / 180.0;
    const rx = rx_deg * deg2rad;
    const ry = ry_deg * deg2rad;
    const rz = rz_deg * deg2rad;

    // Rz (innermost)
    const cz = @cos(rz);
    const sz = @sin(rz);
    const x1 = v.x * cz - v.y * sz;
    const y1 = v.x * sz + v.y * cz;
    const z1 = v.z;

    // Rx
    const cx = @cos(rx);
    const sx = @sin(rx);
    const x2 = x1;
    const y2 = y1 * cx - z1 * sx;
    const z2 = y1 * sx + z1 * cx;

    // Ry (outermost)
    const cy = @cos(ry);
    const sy = @sin(ry);
    return .{
        .x = x2 * cy + z2 * sy,
        .y = y2,
        .z = -x2 * sy + z2 * cy,
    };
}

// ── Ray / line geometry (for gizmo interaction) ────────────────

/// Intersect a ray with an infinite plane.
/// Returns the world-space hit point or null if the ray is parallel to the plane
/// or hits it behind the origin.
pub fn rayPlaneIntersect(
    ray_origin: rl.Vector3,
    ray_dir: rl.Vector3,
    plane_point: rl.Vector3,
    plane_normal: rl.Vector3,
) ?rl.Vector3 {
    const denom = plane_normal.x * ray_dir.x + plane_normal.y * ray_dir.y + plane_normal.z * ray_dir.z;
    if (@abs(denom) < 0.0001) return null;

    const diff = rl.Vector3{
        .x = plane_point.x - ray_origin.x,
        .y = plane_point.y - ray_origin.y,
        .z = plane_point.z - ray_origin.z,
    };
    const t = (diff.x * plane_normal.x + diff.y * plane_normal.y + diff.z * plane_normal.z) / denom;
    if (t < 0) return null;

    return .{
        .x = ray_origin.x + ray_dir.x * t,
        .y = ray_origin.y + ray_dir.y * t,
        .z = ray_origin.z + ray_dir.z * t,
    };
}

/// Find the parameter `t` along an infinite line that gives the point on the
/// line closest to a given ray. Used for axis-constrained gizmo dragging:
/// the line is the gizmo axis, the ray is the mouse ray.
///
/// Line is `line_origin + t * line_dir` (line_dir need not be normalized,
/// but `t` will be in units of `line_dir`'s length).
/// Returns null when the line and ray are parallel.
pub fn closestPointOnLineFromRay(
    line_origin: rl.Vector3,
    line_dir: rl.Vector3,
    ray_origin: rl.Vector3,
    ray_dir: rl.Vector3,
) ?f32 {
    // Solve for t (line param) and s (ray param) minimizing |L(t) - R(s)|^2.
    const dd = line_dir.x * line_dir.x + line_dir.y * line_dir.y + line_dir.z * line_dir.z;
    const rr = ray_dir.x * ray_dir.x + ray_dir.y * ray_dir.y + ray_dir.z * ray_dir.z;
    const dr = line_dir.x * ray_dir.x + line_dir.y * ray_dir.y + line_dir.z * ray_dir.z;

    const denom = dd * rr - dr * dr;
    if (@abs(denom) < 0.0001) return null;

    const w = rl.Vector3{
        .x = line_origin.x - ray_origin.x,
        .y = line_origin.y - ray_origin.y,
        .z = line_origin.z - ray_origin.z,
    };
    const wd = w.x * line_dir.x + w.y * line_dir.y + w.z * line_dir.z;
    const wr = w.x * ray_dir.x + w.y * ray_dir.y + w.z * ray_dir.z;

    // t = (dr * wr - rr * wd) / (dd * rr - dr * dr)
    return (dr * wr - rr * wd) / denom;
}
