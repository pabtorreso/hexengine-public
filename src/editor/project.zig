// Project filesystem helpers and project registry persistence.
//
// A "project" is a folder containing a `project.json` manifest and the
// usual subfolders (scenes/, assets/, scripts/). The launcher keeps track of
// known projects in a registry file under the platform's app-data directory,
// stored as one absolute path per line.

const std = @import("std");

pub const Project = struct {
    path: []u8, // owned, absolute
    name: []u8, // owned

    pub fn deinit(self: *Project, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
        allocator.free(self.name);
    }
};

// ─── Paths ──────────────────────────────────────────────────────────────────

fn getDataDir(allocator: std.mem.Allocator) ![]u8 {
    return std.fs.getAppDataDir(allocator, "hexengine");
}

fn getRegistryPath(allocator: std.mem.Allocator) ![]u8 {
    const dir = try getDataDir(allocator);
    defer allocator.free(dir);
    return std.fs.path.join(allocator, &.{ dir, "projects.txt" });
}

fn ensureDataDir(allocator: std.mem.Allocator) !void {
    const dir = try getDataDir(allocator);
    defer allocator.free(dir);
    std.fs.makeDirAbsolute(dir) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

// ─── Manifest ───────────────────────────────────────────────────────────────

pub fn isValidProject(path: []const u8) bool {
    if (!std.fs.path.isAbsolute(path)) return false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const json_path = std.fmt.bufPrint(&buf, "{s}{c}project.json", .{ path, std.fs.path.sep }) catch return false;
    std.fs.accessAbsolute(json_path, .{}) catch return false;
    return true;
}

pub fn readProjectName(allocator: std.mem.Allocator, project_path: []const u8) ![]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const json_path = try std.fmt.bufPrint(&buf, "{s}{c}project.json", .{ project_path, std.fs.path.sep });

    const file = try std.fs.openFileAbsolute(json_path, .{});
    defer file.close();
    const data = try file.readToEndAlloc(allocator, 64 * 1024);
    defer allocator.free(data);

    const Schema = struct {
        name: []const u8,
    };
    const parsed = std.json.parseFromSlice(Schema, allocator, data, .{
        .ignore_unknown_fields = true,
    }) catch {
        // If the JSON is malformed or missing the field, fall back to the
        // folder basename so the launcher still has something to display.
        return try allocator.dupe(u8, std.fs.path.basename(project_path));
    };
    defer parsed.deinit();
    return try allocator.dupe(u8, parsed.value.name);
}

/// Creates `<parent>/<name>/` with a fresh manifest and the standard
/// subdirectories. Returns the absolute path to the new project (caller owns).
pub fn createProject(
    allocator: std.mem.Allocator,
    parent: []const u8,
    name: []const u8,
) ![]u8 {
    if (!std.fs.path.isAbsolute(parent)) return error.NotAbsolute;
    if (name.len == 0) return error.InvalidName;
    // Reject path separators in the name to keep things simple.
    for (name) |c| {
        if (c == '/' or c == '\\') return error.InvalidName;
    }

    const project_path = try std.fs.path.join(allocator, &.{ parent, name });
    errdefer allocator.free(project_path);

    std.fs.makeDirAbsolute(project_path) catch |err| switch (err) {
        error.PathAlreadyExists => return error.PathAlreadyExists,
        else => return err,
    };

    inline for (.{ "scenes", "assets", "scripts" }) |sub| {
        const sub_path = try std.fs.path.join(allocator, &.{ project_path, sub });
        defer allocator.free(sub_path);
        std.fs.makeDirAbsolute(sub_path) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    const json_path = try std.fs.path.join(allocator, &.{ project_path, "project.json" });
    defer allocator.free(json_path);

    const file = try std.fs.createFileAbsolute(json_path, .{});
    defer file.close();

    const json = try std.fmt.allocPrint(
        allocator,
        "{{\n  \"name\": \"{s}\",\n  \"version\": \"0.1.0\",\n  \"engine\": \"hexengine\"\n}}\n",
        .{name},
    );
    defer allocator.free(json);
    try file.writeAll(json);

    return project_path;
}

// ─── Registry ───────────────────────────────────────────────────────────────

pub fn loadRegistry(allocator: std.mem.Allocator) !std.ArrayList(Project) {
    var list: std.ArrayList(Project) = .{};
    errdefer {
        for (list.items) |*p| p.deinit(allocator);
        list.deinit(allocator);
    }

    const reg_path = try getRegistryPath(allocator);
    defer allocator.free(reg_path);

    const file = std.fs.openFileAbsolute(reg_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return list,
        else => return err,
    };
    defer file.close();

    const data = try file.readToEndAlloc(allocator, 1024 * 1024);
    defer allocator.free(data);

    var it = std.mem.tokenizeAny(u8, data, "\r\n");
    while (it.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t");
        if (trimmed.len == 0) continue;
        // Silently drop projects that no longer exist on disk.
        if (!isValidProject(trimmed)) continue;

        const name = readProjectName(allocator, trimmed) catch
            try allocator.dupe(u8, std.fs.path.basename(trimmed));
        const path_copy = try allocator.dupe(u8, trimmed);
        try list.append(allocator, .{ .path = path_copy, .name = name });
    }
    return list;
}

fn saveRegistry(allocator: std.mem.Allocator, projects: []const Project) !void {
    try ensureDataDir(allocator);
    const reg_path = try getRegistryPath(allocator);
    defer allocator.free(reg_path);

    const file = try std.fs.createFileAbsolute(reg_path, .{ .truncate = true });
    defer file.close();

    for (projects) |p| {
        try file.writeAll(p.path);
        try file.writeAll("\n");
    }
}

pub fn addToRegistry(allocator: std.mem.Allocator, path: []const u8) !void {
    var list = try loadRegistry(allocator);
    defer {
        for (list.items) |*p| p.deinit(allocator);
        list.deinit(allocator);
    }

    for (list.items) |p| {
        if (std.mem.eql(u8, p.path, path)) return; // already present
    }

    const name = readProjectName(allocator, path) catch
        try allocator.dupe(u8, std.fs.path.basename(path));
    const path_copy = try allocator.dupe(u8, path);
    try list.append(allocator, .{ .path = path_copy, .name = name });

    try saveRegistry(allocator, list.items);
}

pub fn removeFromRegistry(allocator: std.mem.Allocator, path: []const u8) !void {
    var list = try loadRegistry(allocator);
    defer {
        for (list.items) |*p| p.deinit(allocator);
        list.deinit(allocator);
    }

    var i: usize = 0;
    while (i < list.items.len) {
        if (std.mem.eql(u8, list.items[i].path, path)) {
            var removed = list.orderedRemove(i);
            removed.deinit(allocator);
        } else {
            i += 1;
        }
    }

    try saveRegistry(allocator, list.items);
}
