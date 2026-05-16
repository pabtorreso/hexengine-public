// Editor-side ECS world.
//
// We keep a single global flecs world for the editor. All scene entities
// (cubes, lights, cameras…) are stored here, and the serializer reads/writes
// it to .scene.json.

const std = @import("std");
const ecs = @import("zflecs");
const components = @import("components.zig");

pub const Transform = components.Transform;
pub const Mesh = components.Mesh;
pub const MeshKind = components.MeshKind;
pub const Light = components.Light;
pub const Camera = components.Camera;
pub const Name = components.Name;
pub const MeshAsset = components.MeshAsset;
pub const Material = components.Material;
pub const PathBuf = components.PathBuf;

pub const Entity = ecs.entity_t;

/// The shared ECS world. Initialized in `init()` and torn down in `deinit()`.
pub var world: ?*ecs.world_t = null;

/// Returns the world or panics if not initialized. Callers that hot-path
/// through queries should grab this once and reuse.
pub fn get() *ecs.world_t {
    return world.?;
}

pub fn isInitialized() bool {
    return world != null;
}

pub fn init() void {
    if (world != null) return;
    const w = ecs.init();
    world = w;

    ecs.COMPONENT(w, Transform);
    ecs.COMPONENT(w, Mesh);
    ecs.COMPONENT(w, Light);
    ecs.COMPONENT(w, Camera);
    ecs.COMPONENT(w, Name);
    ecs.COMPONENT(w, MeshAsset);
    ecs.COMPONENT(w, Material);
}

pub fn deinit() void {
    const w = world orelse return;
    _ = ecs.fini(w);
    world = null;
}

/// Wipe every user-created entity but keep the world (and component
/// registrations) intact.  Used when loading a scene over the current one.
pub fn clearScene() void {
    const w = world orelse return;
    var to_delete: [1024]Entity = undefined;
    var n: usize = 0;
    var it = ecs.each(w, Transform);
    while (ecs.each_next(&it)) {
        const ents = it.entities();
        for (ents) |e| {
            if (n >= to_delete.len) break;
            to_delete[n] = e;
            n += 1;
        }
    }
    for (to_delete[0..n]) |e| {
        if (ecs.is_alive(w, e)) ecs.delete(w, e);
    }
}

/// Create a new entity with the given name + transform + mesh.  Returns the
/// flecs entity_t.
pub fn createMesh(name: []const u8, kind: MeshKind, position: [3]f32) Entity {
    const w = get();
    const e = ecs.new_id(w);
    _ = ecs.set(w, e, Transform, .{ .position = position });
    _ = ecs.set(w, e, Mesh, .{ .kind = kind, .color = defaultColorFor(kind) });
    _ = ecs.set(w, e, Name, Name.fromSlice(name));
    return e;
}

pub fn createLight(name: []const u8, position: [3]f32, kind: u8) Entity {
    const w = get();
    const e = ecs.new_id(w);
    _ = ecs.set(w, e, Transform, .{ .position = position });
    _ = ecs.set(w, e, Light, .{ .kind = kind });
    _ = ecs.set(w, e, Name, Name.fromSlice(name));
    return e;
}

/// Create an entity backed by an external mesh asset (e.g. a `.glb` file).
/// `rel_path` is the asset path relative to the project root.
pub fn createMeshAsset(name: []const u8, rel_path: []const u8, position: [3]f32) Entity {
    const w = get();
    const e = ecs.new_id(w);
    _ = ecs.set(w, e, Transform, .{ .position = position });
    _ = ecs.set(w, e, MeshAsset, .{ .path = PathBuf.fromSlice(rel_path) });
    _ = ecs.set(w, e, Material, .{});
    _ = ecs.set(w, e, Name, Name.fromSlice(name));
    return e;
}

pub fn getMeshAsset(e: Entity) ?*const MeshAsset {
    const w = world orelse return null;
    return ecs.get(w, e, MeshAsset);
}

pub fn getMaterial(e: Entity) ?*const Material {
    const w = world orelse return null;
    return ecs.get(w, e, Material);
}

pub fn getMaterialMut(e: Entity) ?*Material {
    const w = world orelse return null;
    return ecs.get_mut(w, e, Material);
}

/// Apply (or replace) a material texture on `e`.  If the entity has no
/// `Material` yet, one is created with default tint.  Returns false when the
/// world is not initialized.
pub fn setMaterialTexture(e: Entity, rel_path: []const u8) bool {
    const w = world orelse return false;
    if (!ecs.is_alive(w, e)) return false;
    var mat: Material = if (ecs.get(w, e, Material)) |m| m.* else .{};
    mat.texture_path = PathBuf.fromSlice(rel_path);
    _ = ecs.set(w, e, Material, mat);
    return true;
}

/// Attach an empty default `Material` to `e` if it doesn't have one.  Used
/// by the inspector's "Add Material" button.
pub fn ensureMaterial(e: Entity) void {
    const w = world orelse return;
    if (!ecs.is_alive(w, e)) return;
    if (ecs.get(w, e, Material) != null) return;
    _ = ecs.set(w, e, Material, .{});
}

/// Replace the `Material` component on `e` with `mat`.  Used by the undo
/// stack to restore a captured material state.
pub fn setMaterial(e: Entity, mat: Material) void {
    const w = world orelse return;
    if (!ecs.is_alive(w, e)) return;
    _ = ecs.set(w, e, Material, mat);
}

/// Remove the `Material` component (texture override + tint) from `e`.
/// Used by the inspector's "Remove Material" button.
pub fn removeMaterial(e: Entity) void {
    const w = world orelse return;
    if (!ecs.is_alive(w, e)) return;
    _ = ecs.remove(w, e, Material);
}

pub fn getLight(e: Entity) ?*const Light {
    const w = world orelse return null;
    return ecs.get(w, e, Light);
}

pub fn getLightMut(e: Entity) ?*Light {
    const w = world orelse return null;
    return ecs.get_mut(w, e, Light);
}

pub fn getCamera(e: Entity) ?*const Camera {
    const w = world orelse return null;
    return ecs.get(w, e, Camera);
}

pub fn getCameraMut(e: Entity) ?*Camera {
    const w = world orelse return null;
    return ecs.get_mut(w, e, Camera);
}

pub fn createCamera(name: []const u8, position: [3]f32) Entity {
    const w = get();
    const e = ecs.new_id(w);
    _ = ecs.set(w, e, Transform, .{ .position = position });
    _ = ecs.set(w, e, Camera, .{});
    _ = ecs.set(w, e, Name, Name.fromSlice(name));
    return e;
}

/// Clone an entity's components (Transform / Mesh / Light / Camera / Name)
/// into a brand new entity.  The new entity gets `offset` added to its
/// position so it's visible right next to the original.
pub fn duplicate(src: Entity, offset: [3]f32) ?Entity {
    const w = get();
    if (!ecs.is_alive(w, src)) return null;

    const dst = ecs.new_id(w);
    var name_buf: [80]u8 = undefined;

    if (ecs.get(w, src, Name)) |n| {
        const orig = n.slice();
        const out = std.fmt.bufPrint(&name_buf, "{s}_copy", .{orig}) catch orig;
        _ = ecs.set(w, dst, Name, Name.fromSlice(out));
    }

    if (ecs.get(w, src, Transform)) |t| {
        var copy = t.*;
        copy.position[0] += offset[0];
        copy.position[1] += offset[1];
        copy.position[2] += offset[2];
        _ = ecs.set(w, dst, Transform, copy);
    } else {
        _ = ecs.set(w, dst, Transform, .{ .position = offset });
    }
    if (ecs.get(w, src, Mesh)) |m| {
        _ = ecs.set(w, dst, Mesh, m.*);
    }
    if (ecs.get(w, src, Light)) |l| {
        _ = ecs.set(w, dst, Light, l.*);
    }
    if (ecs.get(w, src, Camera)) |c| {
        _ = ecs.set(w, dst, Camera, c.*);
    }
    if (ecs.get(w, src, MeshAsset)) |ma| {
        _ = ecs.set(w, dst, MeshAsset, ma.*);
    }
    if (ecs.get(w, src, Material)) |mat| {
        _ = ecs.set(w, dst, Material, mat.*);
    }
    return dst;
}

pub fn delete(e: Entity) void {
    const w = get();
    if (ecs.is_alive(w, e)) ecs.delete(w, e);
}

pub fn isAlive(e: Entity) bool {
    const w = world orelse return false;
    return ecs.is_alive(w, e);
}

pub fn getTransform(e: Entity) ?*const Transform {
    const w = world orelse return null;
    return ecs.get(w, e, Transform);
}

pub fn getTransformMut(e: Entity) ?*Transform {
    const w = world orelse return null;
    return ecs.get_mut(w, e, Transform);
}

pub fn getMesh(e: Entity) ?*const Mesh {
    const w = world orelse return null;
    return ecs.get(w, e, Mesh);
}

pub fn getMeshMut(e: Entity) ?*Mesh {
    const w = world orelse return null;
    return ecs.get_mut(w, e, Mesh);
}

pub fn getName(e: Entity) []const u8 {
    const w = world orelse return "";
    if (ecs.get(w, e, Name)) |n| return n.slice();
    return "";
}

pub fn renameEntity(e: Entity, new_name: []const u8) void {
    const w = world orelse return;
    _ = ecs.set(w, e, Name, Name.fromSlice(new_name));
}

/// Iterator helper: collect every entity that has a Transform component.
/// Caller passes a fixed-size buffer; returns the populated slice.
pub fn collectTransformed(buf: []Entity) []Entity {
    const w = world orelse return buf[0..0];
    var n: usize = 0;
    var it = ecs.each(w, Transform);
    while (ecs.each_next(&it)) {
        const ents = it.entities();
        for (ents) |e| {
            if (n >= buf.len) break;
            buf[n] = e;
            n += 1;
        }
        if (n >= buf.len) break;
    }
    return buf[0..n];
}

fn defaultColorFor(kind: MeshKind) [4]f32 {
    return switch (kind) {
        .cube => .{ 0.161, 0.475, 1.0, 1.0 },
        .sphere => .{ 0.95, 0.55, 0.35, 1.0 },
        .cylinder => .{ 0.55, 0.85, 0.45, 1.0 },
        .plane => .{ 0.5, 0.5, 0.55, 1.0 },
        .cone => .{ 0.85, 0.45, 0.85, 1.0 },
        .torus => .{ 0.45, 0.85, 0.85, 1.0 },
    };
}

/// Set up the cube + camera + light seed scene used at editor startup
/// before any user scene is loaded.
pub fn populateDefaultScene() void {
    if (!isInitialized()) return;
    _ = createLight("Directional Light", .{ 0, 5, 5 }, 0);
    _ = createMesh("Default Cube", .cube, .{ 0, 1, 0 });
    _ = createCamera("Main Camera", .{ 0, 5, 10 });
}
