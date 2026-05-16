// Undo / redo command stack.
//
// Each user-visible action (transform a node, create / delete / duplicate)
// pushes a Command onto the undo stack. Ctrl+Z pops one and inverts it onto
// the world; Ctrl+Y replays it. The redo stack is cleared whenever a fresh
// action is recorded — standard editor semantics.

const std = @import("std");
const world_mod = @import("../scene/world.zig");
const components = @import("../scene/components.zig");
const selection = @import("selection.zig");

pub const Entity = world_mod.Entity;

pub const TransformSnapshot = components.Transform;

const Kind = enum {
    transform_change,
    create_entity,
    delete_entity,
    entity_snapshot_change,
};

const TransformChange = struct {
    entity: Entity,
    before: TransformSnapshot,
    after: TransformSnapshot,
};

/// A change to one or more components on an entity, captured as a full
/// before/after `EntitySnapshot` so it can cover any combination of edits
/// (add/edit/remove for any component) with one command shape.
const EntitySnapshotChange = struct {
    entity: Entity,
    before: EntitySnapshot,
    after: EntitySnapshot,
};

/// Snapshot of every component on an entity, used both to rebuild entities
/// on undo-of-delete and to capture before/after states for generic
/// component-edit undo entries.
pub const EntitySnapshot = struct {
    name: components.Name,
    transform: ?components.Transform,
    mesh: ?components.Mesh,
    light: ?components.Light,
    camera: ?components.Camera,
    mesh_asset: ?components.MeshAsset,
    material: ?components.Material,
};

const CreateEntity = struct {
    /// Last-known entity_t. The redo path tries to reuse it, but if flecs
    /// has reused the slot we just create a fresh one and update this id so
    /// future undos still target the right entity.
    entity: Entity,
    snapshot: EntitySnapshot,
};

const DeleteEntity = struct {
    entity: Entity,
    snapshot: EntitySnapshot,
};

const Command = union(Kind) {
    transform_change: TransformChange,
    create_entity: CreateEntity,
    delete_entity: DeleteEntity,
    entity_snapshot_change: EntitySnapshotChange,
};

const STACK_LIMIT: usize = 128;

var allocator: std.mem.Allocator = undefined;
var initialized: bool = false;
var undo_stack: std.ArrayList(Command) = .{};
var redo_stack: std.ArrayList(Command) = .{};

pub fn init(a: std.mem.Allocator) void {
    allocator = a;
    initialized = true;
}

pub fn deinit() void {
    if (!initialized) return;
    undo_stack.deinit(allocator);
    redo_stack.deinit(allocator);
    undo_stack = .{};
    redo_stack = .{};
    initialized = false;
}

pub fn clearAll() void {
    undo_stack.clearRetainingCapacity();
    redo_stack.clearRetainingCapacity();
}

pub fn canUndo() bool {
    return undo_stack.items.len > 0;
}

pub fn canRedo() bool {
    return redo_stack.items.len > 0;
}

fn push(cmd: Command) void {
    if (undo_stack.items.len >= STACK_LIMIT) {
        _ = undo_stack.orderedRemove(0);
    }
    undo_stack.append(allocator, cmd) catch return;
    redo_stack.clearRetainingCapacity();
}

// ── Transform change ─────────────────────────────────────────────────────────

/// Record a transform edit (gizmo drag end / inspector edit).
pub fn recordTransformChange(entity: Entity, before: TransformSnapshot, after: TransformSnapshot) void {
    if (!initialized) return;
    if (std.mem.eql(u8, std.mem.asBytes(&before), std.mem.asBytes(&after))) return;
    push(.{ .transform_change = .{ .entity = entity, .before = before, .after = after } });
}

// ── Create entity ────────────────────────────────────────────────────────────

/// Snapshot freshly-created entity `e` and push a create command. The user
/// has already created the entity; this is for undo support.
pub fn recordCreate(e: Entity) void {
    if (!initialized) return;
    push(.{ .create_entity = .{ .entity = e, .snapshot = snapshotEntity(e) } });
}

// ── Delete entity ────────────────────────────────────────────────────────────

/// Take a snapshot of `e`, delete it from the world, and push a delete command.
/// Removes the entity from the active selection.
pub fn deleteAndRecord(e: Entity) void {
    if (!initialized) return;
    const snap = snapshotEntity(e);
    push(.{ .delete_entity = .{ .entity = e, .snapshot = snap } });
    if (selection.contains(e)) selection.toggle(e);
    world_mod.delete(e);
}

// ── Generic entity-snapshot change ───────────────────────────────────────────

/// Record a diff between two `EntitySnapshot`s captured by the caller
/// before and after a discrete edit session (e.g. an inspector drag
/// finishing, a texture drop, a button click).  No-op when the two
/// snapshots are byte-identical.
pub fn recordEntitySnapshotChange(e: Entity, before: EntitySnapshot, after: EntitySnapshot) void {
    if (!initialized) return;
    if (entitySnapshotEq(before, after)) return;
    push(.{ .entity_snapshot_change = .{ .entity = e, .before = before, .after = after } });
}

pub fn entitySnapshotEq(a: EntitySnapshot, b: EntitySnapshot) bool {
    if (!std.mem.eql(u8, std.mem.asBytes(&a.name), std.mem.asBytes(&b.name))) return false;
    if (!optEq(components.Transform, a.transform, b.transform)) return false;
    if (!optEq(components.Mesh, a.mesh, b.mesh)) return false;
    if (!optEq(components.Light, a.light, b.light)) return false;
    if (!optEq(components.Camera, a.camera, b.camera)) return false;
    if (!optEq(components.MeshAsset, a.mesh_asset, b.mesh_asset)) return false;
    if (!optEq(components.Material, a.material, b.material)) return false;
    return true;
}

fn optEq(comptime T: type, a: ?T, b: ?T) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    return std.mem.eql(u8, std.mem.asBytes(&a.?), std.mem.asBytes(&b.?));
}

/// Overwrite `e`'s components to exactly match `snap` — sets every
/// component present and removes those that are null.  Used by undo/redo
/// of `entity_snapshot_change`.
fn applyEntitySnapshot(e: Entity, snap: EntitySnapshot) void {
    const ecs = @import("zflecs");
    const w = world_mod.world orelse return;
    if (!ecs.is_alive(w, e)) return;

    _ = ecs.set(w, e, components.Name, snap.name);

    if (snap.transform) |t| {
        _ = ecs.set(w, e, components.Transform, t);
    } else _ = ecs.remove(w, e, components.Transform);
    if (snap.mesh) |m| {
        _ = ecs.set(w, e, components.Mesh, m);
    } else _ = ecs.remove(w, e, components.Mesh);
    if (snap.light) |l| {
        _ = ecs.set(w, e, components.Light, l);
    } else _ = ecs.remove(w, e, components.Light);
    if (snap.camera) |c| {
        _ = ecs.set(w, e, components.Camera, c);
    } else _ = ecs.remove(w, e, components.Camera);
    if (snap.mesh_asset) |ma| {
        _ = ecs.set(w, e, components.MeshAsset, ma);
    } else _ = ecs.remove(w, e, components.MeshAsset);
    if (snap.material) |mat| {
        _ = ecs.set(w, e, components.Material, mat);
    } else _ = ecs.remove(w, e, components.Material);
}

// ── Undo / redo ──────────────────────────────────────────────────────────────

pub fn undo() void {
    if (!initialized) return;
    if (undo_stack.items.len == 0) return;
    var cmd = undo_stack.pop().?;
    applyInverse(&cmd);
    redo_stack.append(allocator, cmd) catch return;
}

pub fn redo() void {
    if (!initialized) return;
    if (redo_stack.items.len == 0) return;
    var cmd = redo_stack.pop().?;
    applyForward(&cmd);
    undo_stack.append(allocator, cmd) catch return;
}

// ── Implementation ───────────────────────────────────────────────────────────

fn applyForward(cmd: *Command) void {
    switch (cmd.*) {
        .transform_change => |tc| {
            if (world_mod.getTransformMut(tc.entity)) |t| t.* = tc.after;
        },
        .create_entity => |*ce| {
            const new_e = restoreEntity(ce.snapshot);
            ce.entity = new_e;
            selection.selectOnly(new_e);
        },
        .delete_entity => |de| {
            if (selection.contains(de.entity)) selection.toggle(de.entity);
            world_mod.delete(de.entity);
        },
        .entity_snapshot_change => |sc| applyEntitySnapshot(sc.entity, sc.after),
    }
}

fn applyInverse(cmd: *Command) void {
    switch (cmd.*) {
        .transform_change => |tc| {
            if (world_mod.getTransformMut(tc.entity)) |t| t.* = tc.before;
        },
        .create_entity => |ce| {
            if (selection.contains(ce.entity)) selection.toggle(ce.entity);
            world_mod.delete(ce.entity);
        },
        .delete_entity => |*de| {
            const new_e = restoreEntity(de.snapshot);
            de.entity = new_e;
            selection.selectOnly(new_e);
        },
        .entity_snapshot_change => |sc| applyEntitySnapshot(sc.entity, sc.before),
    }
}

pub fn snapshotEntity(e: Entity) EntitySnapshot {
    var snap = EntitySnapshot{
        .name = .{},
        .transform = null,
        .mesh = null,
        .light = null,
        .camera = null,
        .mesh_asset = null,
        .material = null,
    };
    if (world_mod.world) |w| {
        const ecs = @import("zflecs");
        if (ecs.get(w, e, components.Name)) |n| snap.name = n.*;
        if (ecs.get(w, e, components.Transform)) |t| snap.transform = t.*;
        if (ecs.get(w, e, components.Mesh)) |m| snap.mesh = m.*;
        if (ecs.get(w, e, components.Light)) |l| snap.light = l.*;
        if (ecs.get(w, e, components.Camera)) |c| snap.camera = c.*;
        if (ecs.get(w, e, components.MeshAsset)) |ma| snap.mesh_asset = ma.*;
        if (ecs.get(w, e, components.Material)) |mat| snap.material = mat.*;
    }
    return snap;
}

fn restoreEntity(snap: EntitySnapshot) Entity {
    const ecs = @import("zflecs");
    const w = world_mod.get();
    const e = ecs.new_id(w);

    _ = ecs.set(w, e, components.Name, snap.name);

    if (snap.transform) |t| _ = ecs.set(w, e, components.Transform, t);
    if (snap.mesh) |m| _ = ecs.set(w, e, components.Mesh, m);
    if (snap.light) |l| _ = ecs.set(w, e, components.Light, l);
    if (snap.camera) |c| _ = ecs.set(w, e, components.Camera, c);
    if (snap.mesh_asset) |ma| _ = ecs.set(w, e, components.MeshAsset, ma);
    if (snap.material) |mat| _ = ecs.set(w, e, components.Material, mat);
    return e;
}
