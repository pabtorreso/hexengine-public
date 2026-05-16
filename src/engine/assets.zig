// Asset cache.
//
// Maps absolute paths → loaded raylib resources.  Owners (the renderer,
// inspector, etc.) request a model or texture by path; subsequent requests
// hit the cache.  All resources are unloaded on `deinit` so we don't leak
// GPU memory across editor sessions.
//
// Paths stored on ECS components are *relative* to the project root.  Use
// `resolveAbs` to join the active project path with a relative asset path
// before talking to the cache.

const std = @import("std");
const rl = @import("../rl.zig").c;
const editor_state = @import("../editor/state.zig");
const components = @import("../scene/components.zig");

/// We cache the model's original diffuse texture next to the model so that
/// per-entity texture overrides can be installed before each draw and then
/// reset to the loaded default — otherwise sharing the same model between
/// entities with different `Material` overrides would leak the last-bound
/// texture into the next draw.
pub const ModelEntry = struct {
    model: rl.Model,
    original_diffuse: rl.Texture2D,
};

const ModelMap = std.StringHashMap(ModelEntry);
const TextureMap = std.StringHashMap(rl.Texture2D);

var g_alloc: std.mem.Allocator = undefined;
var g_initialized: bool = false;
var g_models: ModelMap = undefined;
var g_textures: TextureMap = undefined;

/// Procedural primitive models, lazily generated the first time a textured
/// primitive of that kind is rendered.  Keyed by `MeshKind` ordinal so we
/// can both reuse them across entities and tear them down cleanly.
const PRIMITIVE_KIND_COUNT: usize = 6;
var g_primitives: [PRIMITIVE_KIND_COUNT]?ModelEntry = .{ null, null, null, null, null, null };

pub fn init(allocator: std.mem.Allocator) void {
    if (g_initialized) return;
    g_alloc = allocator;
    g_models = ModelMap.init(allocator);
    g_textures = TextureMap.init(allocator);
    g_initialized = true;
}

pub fn deinit() void {
    if (!g_initialized) return;
    var mit = g_models.iterator();
    while (mit.next()) |e| {
        rl.UnloadModel(e.value_ptr.model);
        g_alloc.free(e.key_ptr.*);
    }
    g_models.deinit();

    var tit = g_textures.iterator();
    while (tit.next()) |e| {
        rl.UnloadTexture(e.value_ptr.*);
        g_alloc.free(e.key_ptr.*);
    }
    g_textures.deinit();

    var pi: usize = 0;
    while (pi < g_primitives.len) : (pi += 1) {
        if (g_primitives[pi]) |entry| {
            rl.UnloadModel(entry.model);
            g_primitives[pi] = null;
        }
    }
    g_initialized = false;
}

/// Drop every cached resource (used on project switch / scene clear).
pub fn clear() void {
    if (!g_initialized) return;
    var mit = g_models.iterator();
    while (mit.next()) |e| {
        rl.UnloadModel(e.value_ptr.model);
        g_alloc.free(e.key_ptr.*);
    }
    g_models.clearRetainingCapacity();

    var tit = g_textures.iterator();
    while (tit.next()) |e| {
        rl.UnloadTexture(e.value_ptr.*);
        g_alloc.free(e.key_ptr.*);
    }
    g_textures.clearRetainingCapacity();
}

// ── Path helpers ────────────────────────────────────────────────────────────

/// Returns the active project's absolute path, or null if no project is open.
fn projectPath() ?[]const u8 {
    const buf = &editor_state.current.project_path;
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) : (n += 1) {}
    if (n == 0) return null;
    return buf[0..n];
}

/// Join the current project root with `rel_path` into `out_buf` and return
/// a NUL-terminated slice that is safe to hand to raylib's C entry points.
/// Returns null when no project is open or the path doesn't fit.
pub fn resolveAbs(rel_path: []const u8, out_buf: []u8) ?[:0]u8 {
    const root = projectPath() orelse return null;
    const sep = std.fs.path.sep;
    return std.fmt.bufPrintZ(out_buf, "{s}{c}{s}", .{ root, sep, rel_path }) catch null;
}

// ── Model cache ─────────────────────────────────────────────────────────────

/// Get a previously-loaded model by relative project path.  Returns null
/// when not yet loaded — call `getOrLoadModel` when you want to force a load.
pub fn getModel(rel_path: []const u8) ?*ModelEntry {
    if (!g_initialized) return null;
    return g_models.getPtr(rel_path);
}

pub fn getOrLoadModel(rel_path: []const u8) ?*ModelEntry {
    if (!g_initialized or rel_path.len == 0) return null;

    if (g_models.getPtr(rel_path)) |m| return m;

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = resolveAbs(rel_path, &abs_buf) orelse return null;

    const model = rl.LoadModel(abs.ptr);
    if (model.meshCount == 0) {
        std.log.warn("assets: failed to load model '{s}'", .{rel_path});
        return null;
    }

    // Snapshot the diffuse texture from the model's first material so we can
    // restore it when an entity-level material override is undone.
    var original_diffuse: rl.Texture2D = .{ .id = 0, .width = 0, .height = 0, .mipmaps = 0, .format = 0 };
    if (model.materialCount > 0 and model.materials != null) {
        const m0 = model.materials[0];
        if (m0.maps != null) {
            original_diffuse = m0.maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture;
        }
    }

    const key_owned = g_alloc.dupe(u8, rel_path) catch {
        rl.UnloadModel(model);
        return null;
    };
    g_models.put(key_owned, .{ .model = model, .original_diffuse = original_diffuse }) catch {
        rl.UnloadModel(model);
        g_alloc.free(key_owned);
        return null;
    };
    std.log.info("assets: loaded model '{s}' ({d} meshes)", .{ rel_path, model.meshCount });
    return g_models.getPtr(rel_path);
}

// ── Custom primitive meshes ────────────────────────────────────────────────
// raylib's GenMeshCube / GenMeshPlane have per-face UVs with inconsistent
// orientation (top vs side faces get flipped V on the cube; the plane reads
// upside-down vs raylib's image coords).  We build these two primitives by
// hand with a single consistent mapping so dropped textures always appear
// the same way up.  The other primitives (sphere/cylinder/cone/torus) look
// fine through `GenMesh*` so we leave those alone.

/// Build a unit cube (1×1×1, centered at origin) with consistent face UVs:
/// every face has UV (0,0) at its bottom-left and (1,1) at its top-right
/// when viewed from outside.  Mesh memory is allocated through `rl.MemAlloc`
/// so `rl.UnloadModel` can free it correctly.
fn genFixedCube() rl.Mesh {
    var m: rl.Mesh = std.mem.zeroes(rl.Mesh);
    m.vertexCount = 24;
    m.triangleCount = 12;

    const vsz: c_uint = @sizeOf(f32) * 3 * 24;
    const tsz: c_uint = @sizeOf(f32) * 2 * 24;
    const nsz: c_uint = @sizeOf(f32) * 3 * 24;
    const isz: c_uint = @sizeOf(c_ushort) * 36;

    m.vertices = @ptrCast(@alignCast(rl.MemAlloc(vsz)));
    m.texcoords = @ptrCast(@alignCast(rl.MemAlloc(tsz)));
    m.normals = @ptrCast(@alignCast(rl.MemAlloc(nsz)));
    m.indices = @ptrCast(@alignCast(rl.MemAlloc(isz)));

    const Face = struct { v: [4][3]f32, n: [3]f32 };
    // Vertex order per face is CCW when viewed from outside (positive normal).
    // Each (v1-v0) × (v2-v0) gives the listed normal — verified by hand.
    const faces = [_]Face{
        // +Z front
        .{ .v = .{ .{ -0.5, -0.5, 0.5 }, .{ 0.5, -0.5, 0.5 }, .{ 0.5, 0.5, 0.5 }, .{ -0.5, 0.5, 0.5 } }, .n = .{ 0, 0, 1 } },
        // -Z back
        .{ .v = .{ .{ 0.5, -0.5, -0.5 }, .{ -0.5, -0.5, -0.5 }, .{ -0.5, 0.5, -0.5 }, .{ 0.5, 0.5, -0.5 } }, .n = .{ 0, 0, -1 } },
        // +X right
        .{ .v = .{ .{ 0.5, -0.5, 0.5 }, .{ 0.5, -0.5, -0.5 }, .{ 0.5, 0.5, -0.5 }, .{ 0.5, 0.5, 0.5 } }, .n = .{ 1, 0, 0 } },
        // -X left
        .{ .v = .{ .{ -0.5, -0.5, -0.5 }, .{ -0.5, -0.5, 0.5 }, .{ -0.5, 0.5, 0.5 }, .{ -0.5, 0.5, -0.5 } }, .n = .{ -1, 0, 0 } },
        // +Y top
        .{ .v = .{ .{ -0.5, 0.5, 0.5 }, .{ 0.5, 0.5, 0.5 }, .{ 0.5, 0.5, -0.5 }, .{ -0.5, 0.5, -0.5 } }, .n = .{ 0, 1, 0 } },
        // -Y bottom
        .{ .v = .{ .{ -0.5, -0.5, 0.5 }, .{ -0.5, -0.5, -0.5 }, .{ 0.5, -0.5, -0.5 }, .{ 0.5, -0.5, 0.5 } }, .n = .{ 0, -1, 0 } },
    };
    // UV order matching the BL→BR→TR→TL vertex order.  V is flipped (1
    // at the bottom, 0 at the top) because raylib loads images with the
    // origin at the top-left — i.e. image row 0 is texcoord V=0 — so a
    // texture drawn with V=0 at the geometric bottom would appear upside
    // down.  This single layout makes every cube face read right-side up.
    const uvs = [4][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };

    var f: usize = 0;
    while (f < 6) : (f += 1) {
        const face = faces[f];
        var vi: usize = 0;
        while (vi < 4) : (vi += 1) {
            const slot = f * 4 + vi;
            m.vertices[slot * 3 + 0] = face.v[vi][0];
            m.vertices[slot * 3 + 1] = face.v[vi][1];
            m.vertices[slot * 3 + 2] = face.v[vi][2];
            m.texcoords[slot * 2 + 0] = uvs[vi][0];
            m.texcoords[slot * 2 + 1] = uvs[vi][1];
            m.normals[slot * 3 + 0] = face.n[0];
            m.normals[slot * 3 + 1] = face.n[1];
            m.normals[slot * 3 + 2] = face.n[2];
        }
        const ib = f * 6;
        const base: c_ushort = @intCast(f * 4);
        m.indices[ib + 0] = base + 0;
        m.indices[ib + 1] = base + 1;
        m.indices[ib + 2] = base + 2;
        m.indices[ib + 3] = base + 0;
        m.indices[ib + 4] = base + 2;
        m.indices[ib + 5] = base + 3;
    }

    rl.UploadMesh(&m, false);
    return m;
}

/// Build a 1×1 plane in the XZ plane, normal +Y, with a single full
/// (0,0)→(1,1) UV mapping.
fn genFixedPlane() rl.Mesh {
    var m: rl.Mesh = std.mem.zeroes(rl.Mesh);
    m.vertexCount = 4;
    m.triangleCount = 2;

    m.vertices = @ptrCast(@alignCast(rl.MemAlloc(@sizeOf(f32) * 3 * 4)));
    m.texcoords = @ptrCast(@alignCast(rl.MemAlloc(@sizeOf(f32) * 2 * 4)));
    m.normals = @ptrCast(@alignCast(rl.MemAlloc(@sizeOf(f32) * 3 * 4)));
    m.indices = @ptrCast(@alignCast(rl.MemAlloc(@sizeOf(c_ushort) * 6)));

    const verts = [4][3]f32{
        .{ -0.5, 0, 0.5 },
        .{ 0.5, 0, 0.5 },
        .{ 0.5, 0, -0.5 },
        .{ -0.5, 0, -0.5 },
    };
    // V is flipped — see the comment in `genFixedCube` for the reason.
    const uvs = [4][2]f32{ .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 }, .{ 0, 0 } };

    var i: usize = 0;
    while (i < 4) : (i += 1) {
        m.vertices[i * 3 + 0] = verts[i][0];
        m.vertices[i * 3 + 1] = verts[i][1];
        m.vertices[i * 3 + 2] = verts[i][2];
        m.texcoords[i * 2 + 0] = uvs[i][0];
        m.texcoords[i * 2 + 1] = uvs[i][1];
        m.normals[i * 3 + 0] = 0;
        m.normals[i * 3 + 1] = 1;
        m.normals[i * 3 + 2] = 0;
    }
    m.indices[0] = 0;
    m.indices[1] = 1;
    m.indices[2] = 2;
    m.indices[3] = 0;
    m.indices[4] = 2;
    m.indices[5] = 3;

    rl.UploadMesh(&m, false);
    return m;
}

/// Bind `texture` (or the model's original diffuse if `texture == null`)
/// onto the model's first material.  Call before `DrawModelEx` to apply a
/// per-entity material override without leaking it into other entities.
pub fn applyDiffuseToModel(entry: *ModelEntry, texture: ?*const rl.Texture2D) void {
    if (entry.model.materialCount == 0 or entry.model.materials == null) return;
    const mat0 = &entry.model.materials[0];
    if (mat0.maps == null) return;
    mat0.maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture = if (texture) |t| t.* else entry.original_diffuse;
}

// ── Procedural primitives (cube, sphere, …) ────────────────────────────────

/// Lazily generate a raylib `Model` for the given primitive kind and cache
/// it.  Used so primitives can carry a `Material` with a real texture —
/// raylib's `DrawCube`/`DrawSphere` paint a flat colour, but `DrawModelEx`
/// on a generated mesh respects the material's diffuse map.
pub fn getPrimitiveModel(kind: components.MeshKind) ?*ModelEntry {
    const idx: usize = @intFromEnum(kind);
    if (idx >= g_primitives.len) return null;

    if (g_primitives[idx] == null) {
        const mesh = switch (kind) {
            .cube => genFixedCube(),
            .sphere => rl.GenMeshSphere(0.5, 24, 24),
            .cylinder => rl.GenMeshCylinder(0.5, 1, 24),
            .plane => genFixedPlane(),
            .cone => rl.GenMeshCone(0.5, 1, 24),
            .torus => rl.GenMeshTorus(0.2, 0.5, 12, 24),
        };
        const model = rl.LoadModelFromMesh(mesh);

        var original_diffuse: rl.Texture2D = .{ .id = 0, .width = 0, .height = 0, .mipmaps = 0, .format = 0 };
        if (model.materialCount > 0 and model.materials != null) {
            const m0 = model.materials[0];
            if (m0.maps != null) {
                original_diffuse = m0.maps[@intCast(rl.MATERIAL_MAP_ALBEDO)].texture;
            }
        }
        g_primitives[idx] = .{ .model = model, .original_diffuse = original_diffuse };
    }

    return if (g_primitives[idx]) |*p| p else null;
}

// ── Texture cache ───────────────────────────────────────────────────────────

pub fn getTexture(rel_path: []const u8) ?*rl.Texture2D {
    if (!g_initialized) return null;
    return g_textures.getPtr(rel_path);
}

pub fn getOrLoadTexture(rel_path: []const u8) ?*rl.Texture2D {
    if (!g_initialized or rel_path.len == 0) return null;

    if (g_textures.getPtr(rel_path)) |t| return t;

    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
    const abs = resolveAbs(rel_path, &abs_buf) orelse return null;

    const tex = rl.LoadTexture(abs.ptr);
    if (tex.id == 0) {
        std.log.warn("assets: failed to load texture '{s}'", .{rel_path});
        return null;
    }

    const key_owned = g_alloc.dupe(u8, rel_path) catch {
        rl.UnloadTexture(tex);
        return null;
    };
    g_textures.put(key_owned, tex) catch {
        rl.UnloadTexture(tex);
        g_alloc.free(key_owned);
        return null;
    };
    std.log.info("assets: loaded texture '{s}' ({d}x{d})", .{ rel_path, tex.width, tex.height });
    return g_textures.getPtr(rel_path);
}

// ── Recognized extensions ──────────────────────────────────────────────────

pub fn isMeshExt(ext: []const u8) bool {
    return std.ascii.eqlIgnoreCase(ext, ".glb") or
        std.ascii.eqlIgnoreCase(ext, ".gltf") or
        std.ascii.eqlIgnoreCase(ext, ".obj") or
        std.ascii.eqlIgnoreCase(ext, ".iqm") or
        std.ascii.eqlIgnoreCase(ext, ".m3d") or
        std.ascii.eqlIgnoreCase(ext, ".vox");
}

pub fn isTextureExt(ext: []const u8) bool {
    return std.ascii.eqlIgnoreCase(ext, ".png") or
        std.ascii.eqlIgnoreCase(ext, ".jpg") or
        std.ascii.eqlIgnoreCase(ext, ".jpeg") or
        std.ascii.eqlIgnoreCase(ext, ".bmp") or
        std.ascii.eqlIgnoreCase(ext, ".tga") or
        std.ascii.eqlIgnoreCase(ext, ".gif");
}

pub fn isSceneExt(ext: []const u8) bool {
    // Match `.scene.json`. We can't easily check compound extensions through
    // std.fs.path.extension (returns just `.json`), so callers should pass
    // the file *name* and check `endsWithIgnoreCase` themselves; this helper
    // exists for symmetry.
    return std.ascii.eqlIgnoreCase(ext, ".json");
}
