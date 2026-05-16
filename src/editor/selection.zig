// Editor selection state.
//
// Holds the *set* of currently-selected ECS entities plus a "primary" — the
// most-recently-clicked entity that drives the inspector / gizmo.  Multi
// selection is built with shift/ctrl-click; the primary is always inside the
// set when the set is non-empty.

const std = @import("std");
const rl = @import("../rl.zig").c;
const world_mod = @import("../scene/world.zig");

pub const Entity = world_mod.Entity;

var allocator: std.mem.Allocator = undefined;
var initialized: bool = false;
var entities: std.ArrayList(Entity) = .{};
var primary: ?Entity = null;

pub fn init(a: std.mem.Allocator) void {
    allocator = a;
    initialized = true;
}

pub fn deinit() void {
    if (!initialized) return;
    entities.deinit(allocator);
    entities = .{};
    primary = null;
    initialized = false;
}

pub fn count() usize {
    return entities.items.len;
}

pub fn isEmpty() bool {
    return entities.items.len == 0;
}

pub fn primaryEntity() ?Entity {
    pruneDead();
    return primary;
}

pub fn getCenter() ?rl.Vector3 {
    pruneDead();
    if (entities.items.len == 0) return null;
    var sum = rl.Vector3{ .x = 0, .y = 0, .z = 0 };
    var num_entities: f32 = 0;
    for (entities.items) |e| {
        if (world_mod.getTransform(e)) |tf| {
            sum.x += tf.position[0];
            sum.y += tf.position[1];
            sum.z += tf.position[2];
            num_entities += 1.0;
        }
    }
    if (num_entities == 0) return null;
    return .{ .x = sum.x / num_entities, .y = sum.y / num_entities, .z = sum.z / num_entities };
}

pub fn items() []const Entity {
    pruneDead();
    return entities.items;
}

pub fn contains(e: Entity) bool {
    for (entities.items) |x| {
        if (x == e) return true;
    }
    return false;
}

/// Replace the selection with a single entity.
pub fn selectOnly(e: Entity) void {
    entities.clearRetainingCapacity();
    entities.append(allocator, e) catch return;
    primary = e;
}

/// Add `e` to the selection if it isn't already there. Promotes it to primary.
pub fn add(e: Entity) void {
    if (!contains(e)) {
        entities.append(allocator, e) catch return;
    }
    primary = e;
}

/// Toggle membership for `e`. If toggled in, it becomes primary; if out, the
/// last remaining entity (if any) becomes primary.
pub fn toggle(e: Entity) void {
    var i: usize = 0;
    while (i < entities.items.len) : (i += 1) {
        if (entities.items[i] == e) {
            _ = entities.orderedRemove(i);
            if (primary != null and primary.? == e) {
                primary = if (entities.items.len > 0)
                    entities.items[entities.items.len - 1]
                else
                    null;
            }
            return;
        }
    }
    entities.append(allocator, e) catch return;
    primary = e;
}

pub fn clear() void {
    entities.clearRetainingCapacity();
    primary = null;
}

fn pruneDead() void {
    var i: usize = 0;
    while (i < entities.items.len) {
        if (!world_mod.isAlive(entities.items[i])) {
            _ = entities.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    if (primary) |p| {
        if (!world_mod.isAlive(p)) {
            primary = if (entities.items.len > 0)
                entities.items[entities.items.len - 1]
            else
                null;
        }
    }
}
