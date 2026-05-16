// Scene I/O — save / load / auto-save wrapper.
//
// Sits between the editor and `scene/serialize.zig`, adding project-path
// awareness, the "Save As…" flow, and timed auto-save.

const std = @import("std");
const serialize = @import("../scene/serialize.zig");
const world_mod = @import("../scene/world.zig");
const editor_state = @import("state.zig");
const selection = @import("selection.zig");
const commands = @import("commands.zig");

fn cStrLen(buf: []const u8) usize {
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) : (n += 1) {}
    return n;
}

fn cStrSlice(buf: []const u8) []const u8 {
    return buf[0..cStrLen(buf)];
}

/// Reset the world to an empty default scene (cube + light + camera) and
/// drop selection / undo history.  Used by the Scene → New menu.
pub fn newScene() void {
    world_mod.clearScene();
    selection.clear();
    commands.clearAll();

    const s = &editor_state.current;
    @memset(&s.current_scene_path, 0);
    s.scene_dirty = false;
    s.auto_save_timer = 0;

    world_mod.populateDefaultScene();
    std.log.info("scene_io: new scene", .{});
}

/// Save the active scene.  If no path has been set yet, opens the
/// "Save Scene As…" modal instead.
pub fn saveActive(allocator: std.mem.Allocator) void {
    const s = &editor_state.current;
    const path = cStrSlice(&s.current_scene_path);
    if (path.len == 0) {
        s.show_save_as_modal = true;
        return;
    }
    serialize.saveToFile(allocator, path) catch |err| {
        std.log.err("scene_io: save failed: {}", .{err});
        return;
    };
    s.scene_dirty = false;
    s.auto_save_timer = 0;
    std.log.info("scene_io: saved to {s}", .{path});
}

/// Save with an explicit name.  Builds `<project>/scenes/<name>.scene.json`.
pub fn saveAs(allocator: std.mem.Allocator, name: []const u8) void {
    const s = &editor_state.current;
    const proj = cStrSlice(&s.project_path);
    if (proj.len == 0 or name.len == 0) return;

    var buf: [1024]u8 = undefined;
    const sep = std.fs.path.sep;
    const path = std.fmt.bufPrint(&buf, "{s}{c}scenes{c}{s}.scene.json", .{ proj, sep, sep, name }) catch return;

    // Ensure scenes/ directory exists.
    var dir_buf: [1024]u8 = undefined;
    const dir = std.fmt.bufPrint(&dir_buf, "{s}{c}scenes", .{ proj, sep }) catch return;
    std.fs.makeDirAbsolute(dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => {
            std.log.err("scene_io: mkdir failed: {}", .{err});
            return;
        },
    };

    serialize.saveToFile(allocator, path) catch |err| {
        std.log.err("scene_io: saveAs failed: {}", .{err});
        return;
    };

    // Store the path for future Ctrl+S.
    @memset(&s.current_scene_path, 0);
    const copy_len = @min(path.len, s.current_scene_path.len - 1);
    @memcpy(s.current_scene_path[0..copy_len], path[0..copy_len]);

    s.scene_dirty = false;
    s.auto_save_timer = 0;
    std.log.info("scene_io: saved as {s}", .{path});
}

/// Load a scene from an absolute path, replacing the current world.
pub fn load(allocator: std.mem.Allocator, abs_path: []const u8) void {
    serialize.loadFromFile(allocator, abs_path) catch |err| {
        std.log.err("scene_io: load failed: {}", .{err});
        return;
    };
    selection.clear();
    commands.clearAll();

    const s = &editor_state.current;
    @memset(&s.current_scene_path, 0);
    const copy_len = @min(abs_path.len, s.current_scene_path.len - 1);
    @memcpy(s.current_scene_path[0..copy_len], abs_path[0..copy_len]);
    s.scene_dirty = false;
    s.auto_save_timer = 0;
    std.log.info("scene_io: loaded {s}", .{abs_path});
}

/// Called every frame.  When auto-save is enabled and the scene is dirty,
/// accumulates `dt` until the interval elapses, then writes to disk.
pub fn tickAutoSave(allocator: std.mem.Allocator, dt: f32) void {
    const s = &editor_state.current;
    if (!s.auto_save or !s.scene_dirty) {
        s.auto_save_timer = 0;
        return;
    }
    // Don't auto-save if we have no path yet.
    if (cStrLen(&s.current_scene_path) == 0) return;

    s.auto_save_timer += dt;
    if (s.auto_save_timer >= s.auto_save_interval) {
        saveActive(allocator);
    }
}
