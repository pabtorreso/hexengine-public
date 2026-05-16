const math = @import("math.zig");

/// A ray in 3D space.
pub const Ray = struct {
    origin: math.Vec3,
    direction: math.Vec3,
};

/// Intersect a ray with an axis-aligned bounding box (min/max corners).
/// Returns the distance along the ray to the nearest intersection, or null.
pub fn intersectRayBox(ray: Ray, box_min: math.Vec3, box_max: math.Vec3) ?f32 {
    var tmin: f32 = -1e30;
    var tmax: f32 = 1e30;

    inline for (.{ "x", "y", "z" }) |axis| {
        const origin = @field(ray.origin, axis);
        const dir = @field(ray.direction, axis);
        const bmin = @field(box_min, axis);
        const bmax = @field(box_max, axis);

        if (@abs(dir) < 1e-8) {
            if (origin < bmin or origin > bmax) return null;
        } else {
            var t1 = (bmin - origin) / dir;
            var t2 = (bmax - origin) / dir;
            if (t1 > t2) {
                const tmp = t1;
                t1 = t2;
                t2 = tmp;
            }
            if (t1 > tmin) tmin = t1;
            if (t2 < tmax) tmax = t2;
            if (tmin > tmax) return null;
        }
    }

    if (tmax < 0) return null;
    return if (tmin >= 0) tmin else tmax;
}

/// Intersect a ray with an infinite plane defined by a point and normal.
/// Returns the parametric t value, or null if parallel.
pub fn intersectRayPlane(ray: Ray, plane_point: math.Vec3, plane_normal: math.Vec3) ?f32 {
    const denom = math.vec3Dot(ray.direction, plane_normal);
    if (@abs(denom) < 1e-6) return null;
    const diff = math.vec3Sub(plane_point, ray.origin);
    return math.vec3Dot(diff, plane_normal) / denom;
}

/// Get the actual 3D intersection point of a ray with a plane.
pub fn getRayPlaneIntersectionPoint(ray: Ray, plane_point: math.Vec3, plane_normal: math.Vec3) ?math.Vec3 {
    const t = intersectRayPlane(ray, plane_point, plane_normal) orelse return null;
    if (t < 0) return null;
    return math.vec3Add(ray.origin, math.vec3Scale(ray.direction, t));
}
