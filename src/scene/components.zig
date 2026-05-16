// Basic ECS components used by the editor.
//
// Components are plain Zig structs registered with flecs in `world.zig`.
// They MUST be POD-like (no allocations, no slices) so they can be copied
// freely on duplicate / save / load.

pub const Transform = struct {
    position: [3]f32 = .{ 0, 0, 0 },
    rotation: [3]f32 = .{ 0, 0, 0 },
    scale: [3]f32 = .{ 1, 1, 1 },
};

pub const MeshKind = enum(u8) {
    cube = 0,
    sphere = 1,
    cylinder = 2,
    plane = 3,
    cone = 4,
    torus = 5,
};

pub const Mesh = struct {
    kind: MeshKind = .cube,
    color: [4]f32 = .{ 0.7, 0.7, 0.75, 1.0 },
    cast_shadow: bool = true,
    recv_shadow: bool = true,
    shininess: f32 = 32.0,
};

pub const Light = struct {
    color: [3]f32 = .{ 1, 1, 1 },
    intensity: f32 = 1.0,
    /// 0 = directional, 1 = point.
    kind: u8 = 0,
};

pub const Camera = struct {
    fovy: f32 = 60.0,
    near_clip: f32 = 0.1,
    far_clip: f32 = 1000.0,
    is_main: bool = true,
};

/// Fixed-length name buffer (avoids allocations and survives copy/clone).
/// flecs has its own name table but we duplicate a copy here so serializing
/// is straightforward and so the inspector can edit it without dancing
/// around c-string lifetimes.
pub const Name = struct {
    buf: [64]u8 = [_]u8{0} ** 64,

    pub fn fromSlice(s: []const u8) Name {
        var out = Name{};
        const n = @min(s.len, out.buf.len - 1);
        @memcpy(out.buf[0..n], s[0..n]);
        return out;
    }

    pub fn slice(self: *const Name) []const u8 {
        var i: usize = 0;
        while (i < self.buf.len and self.buf[i] != 0) : (i += 1) {}
        return self.buf[0..i];
    }
};

/// Reusable fixed-length, NUL-terminated path buffer.  Path slices stored on
/// components must survive copy / clone / serialize, so we keep them inline
/// rather than as heap-allocated strings.
pub const PathBuf = struct {
    buf: [256]u8 = [_]u8{0} ** 256,

    pub fn fromSlice(s: []const u8) PathBuf {
        var out = PathBuf{};
        const n = @min(s.len, out.buf.len - 1);
        @memcpy(out.buf[0..n], s[0..n]);
        return out;
    }

    pub fn slice(self: *const PathBuf) []const u8 {
        var i: usize = 0;
        while (i < self.buf.len and self.buf[i] != 0) : (i += 1) {}
        return self.buf[0..i];
    }

    pub fn isEmpty(self: *const PathBuf) bool {
        return self.buf[0] == 0;
    }
};

/// External mesh asset (e.g. a `.glb` / `.obj` / `.gltf` dragged in from the
/// File Browser).  `path` is stored *relative* to the project root so scenes
/// stay portable.  An entity should have either `Mesh` (procedural primitive)
/// or `MeshAsset` (external file) — never both.  When both are set the
/// renderer prefers the external asset.
pub const MeshAsset = struct {
    path: PathBuf = .{},
};

/// Material override for `MeshAsset` entities.  `texture_path` is relative
/// to the project root (empty = use the model's own material).  `tint` is
/// multiplied with the diffuse texture / vertex color.
pub const Material = struct {
    texture_path: PathBuf = .{},
    tint: [4]f32 = .{ 1, 1, 1, 1 },
};
