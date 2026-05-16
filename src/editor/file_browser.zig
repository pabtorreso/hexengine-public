// File Browser panel — walks the active project's `scenes/`, `assets/` and
// `scripts/` folders and surfaces them in the editor.  Clicking entries:
//
//   * `<project>/scenes/*.scene.json` → loads the scene
//   * `<project>/assets/*.{glb,gltf,obj,iqm,m3d,vox}` → arms an asset drop
//     (mesh) so the next click in the viewport spawns an entity at the hit
//     point.
//   * `<project>/assets/*.{png,jpg,…}` → arms an asset drop (texture) so
//     the next viewport click applies the texture to the entity under the
//     cursor (or the primary selection).
//
// The directory listing is cached; a Refresh button re-walks the folders and
// the cache is also invalidated when the active project path changes.

const std = @import("std");
const zgui = @import("zgui");

const editor_state = @import("state.zig");
const theme = @import("theme.zig");
const scene_io = @import("scene_io.zig");
const asset_drop = @import("asset_drop.zig");
const assets = @import("../engine/assets.zig");

/// How a row was activated by the user. `click` fires when the mouse is
/// released over the same row (used for one-shot loads like opening a
/// scene); drag is now handled by ImGui's native drag-drop API.
const Trigger = enum { click };

const MAX_ENTRIES_PER_SECTION: usize = 256;
const MAX_NAME: usize = 128;

pub const EntryKind = enum { folder, file };

pub const Entry = struct {
    name_buf: [MAX_NAME:0]u8 = [_:0]u8{0} ** MAX_NAME,
    name_len: usize = 0,
    kind: EntryKind = .file,

    fn nameSlice(self: *const Entry) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

const Section = struct {
    folder: []const u8,
    entries: [MAX_ENTRIES_PER_SECTION]Entry = undefined,
    count: usize = 0,
};

var g_scenes = Section{ .folder = "scenes" };
var g_assets = Section{ .folder = "assets" };
var g_scripts = Section{ .folder = "scripts" };

/// Tracks which project we last refreshed for, so a different project
/// triggers a re-walk automatically on next draw.
var g_last_project: [512]u8 = [_]u8{0} ** 512;
var g_last_project_len: usize = 0;
var g_initialized: bool = false;

fn cStrLen(buf: []const u8) usize {
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) : (n += 1) {}
    return n;
}

fn currentProjectPath() ?[]const u8 {
    const buf = &editor_state.current.project_path;
    const n = cStrLen(buf);
    if (n == 0) return null;
    return buf[0..n];
}

fn projectChanged(path: []const u8) bool {
    if (path.len != g_last_project_len) return true;
    return !std.mem.eql(u8, path, g_last_project[0..g_last_project_len]);
}

fn rememberProject(path: []const u8) void {
    @memset(&g_last_project, 0);
    const n = @min(path.len, g_last_project.len);
    @memcpy(g_last_project[0..n], path[0..n]);
    g_last_project_len = n;
}

fn lessEntry(_: void, a: Entry, b: Entry) bool {
    // Folders before files, alphabetic within a kind.
    if (a.kind != b.kind) return a.kind == .folder;
    return std.mem.lessThan(u8, a.nameSlice(), b.nameSlice());
}

fn refreshSection(sec: *Section, project_path: []const u8) void {
    sec.count = 0;

    // Build the section's directory path.  Use the platform separator string
    // (not just the char) so we don't double-up if `project_path` happens to
    // already end in a separator, and verify the result is absolute before
    // calling openDirAbsolute (which asserts on non-absolute input).
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const trimmed = std.mem.trimRight(u8, project_path, &.{ '/', '\\' });
    const path = std.fmt.bufPrint(&path_buf, "{s}{s}{s}", .{ trimmed, std.fs.path.sep_str, sec.folder }) catch return;

    if (!std.fs.path.isAbsolute(path)) {
        std.log.warn("file_browser: '{s}' is not absolute — skipping (project_path='{s}', len={d})", .{ path, project_path, project_path.len });
        return;
    }

    var dir = std.fs.openDirAbsolute(path, .{ .iterate = true }) catch |err| {
        switch (err) {
            error.FileNotFound => {},
            else => std.log.warn("file_browser: open '{s}' failed: {}", .{ path, err }),
        }
        return;
    };
    defer dir.close();

    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if (sec.count >= sec.entries.len) break;
        if (entry.name.len == 0 or entry.name[0] == '.') continue;

        var e = Entry{};
        // Cap at MAX_NAME-1 so the sentinel slot at MAX_NAME stays a NUL
        // and we never index past the array length.
        const n = @min(entry.name.len, MAX_NAME - 1);
        @memcpy(e.name_buf[0..n], entry.name[0..n]);
        e.name_len = n;
        e.kind = if (entry.kind == .directory) .folder else .file;
        sec.entries[sec.count] = e;
        sec.count += 1;
    }

    std.mem.sort(Entry, sec.entries[0..sec.count], {}, lessEntry);
}

pub fn refresh() void {
    const path = currentProjectPath() orelse return;
    // If the project actually changed, drop any cached models/textures from
    // the previous project — their relative paths now resolve to a totally
    // different location.
    if (projectChanged(path)) assets.clear();
    refreshSection(&g_scenes, path);
    refreshSection(&g_assets, path);
    refreshSection(&g_scripts, path);
    rememberProject(path);
    g_initialized = true;
}

// Force a refresh on the next draw (e.g. after a file was just written).
pub fn invalidate() void {
    g_initialized = false;
}

/// Read-only access to the cached scenes/ listing.  Call `refresh()` first
/// if you need it to be current.  Returned slice is valid until the next
/// `refresh()` / `invalidate()`.
pub fn scenes() []const Entry {
    return g_scenes.entries[0..g_scenes.count];
}

pub fn entryName(e: *const Entry) []const u8 {
    return e.nameSlice();
}

pub fn entryIsFile(e: *const Entry) bool {
    return e.kind == .file;
}

pub const SceneEntry = Entry;

pub fn draw(allocator: std.mem.Allocator) void {
    _ = zgui.begin("File Browser", .{});
    defer zgui.end();

    const proj_opt = currentProjectPath();
    if (proj_opt == null) {
        zgui.textColored(theme.text_secondary, "  (no project open)", .{});
        return;
    }
    const project_path = proj_opt.?;

    // Auto-refresh on project change or first show.
    if (!g_initialized or projectChanged(project_path)) refresh();

    // Toolbar
    if (zgui.button("Refresh", .{ .w = 80, .h = 22 })) refresh();
    zgui.sameLine(.{});
    if (asset_drop.isArmed()) {
        zgui.sameLine(.{});
        if (zgui.smallButton("Cancel drop")) asset_drop.cancel();
        zgui.sameLine(.{});
        zgui.textColored(theme.accent_orange, "  Drop armed — click viewport (ESC cancels)", .{});
    } else {
        zgui.textColored(theme.text_secondary, "  click an asset to arm placement", .{});
    }
    zgui.separator();

    drawSection(allocator, &g_scenes, project_path, .scenes);
    drawSection(allocator, &g_assets, project_path, .assets);
    drawSection(allocator, &g_scripts, project_path, .scripts);
}

const SectionKind = enum { scenes, assets, scripts };

fn drawSection(allocator: std.mem.Allocator, sec: *Section, project_path: []const u8, kind: SectionKind) void {
    var label_buf: [64]u8 = undefined;
    const label = std.fmt.bufPrintZ(&label_buf, "{s}/", .{sec.folder}) catch return;

    if (!zgui.treeNodeFlags(label, .{ .default_open = true })) return;
    defer zgui.treePop();

    if (sec.count == 0) {
        zgui.textColored(theme.text_secondary, "  (empty)", .{});
        return;
    }

    var i: usize = 0;
    while (i < sec.count) : (i += 1) {
        const entry = &sec.entries[i];
        var label_row: [MAX_NAME + 16]u8 = undefined;
        const prefix: []const u8 = if (entry.kind == .folder) "[D]  " else "     ";
        const row_label = std.fmt.bufPrintZ(&label_row, "{s}{s}", .{ prefix, entry.nameSlice() }) catch continue;

        const clicked = zgui.selectable(row_label, .{});

        if (entry.kind == .file and kind == .assets) {
            // Native ImGui drag-drop source.  ImGui handles the cursor
            // preview (we render texture thumbnail + path inside the
            // source block) and routes the payload to whichever target
            // accepts on release.  We still arm asset_drop on plain
            // click so a two-step click flow keeps working.
            beginAssetDragSource(sec.folder, entry.nameSlice());
        }

        if (entry.kind == .file and clicked) {
            handleFileClick(allocator, project_path, sec.folder, entry.nameSlice(), kind, .click);
        }
    }
}

/// Encodes the drag payload (1 byte kind + N bytes relative path) and shows
/// the cursor preview (texture thumbnail when applicable).  Caller is
/// expected to only invoke this on file rows inside the `assets/` section.
fn beginAssetDragSource(folder: []const u8, file_name: []const u8) void {
    const ext = std.fs.path.extension(file_name);
    const kind_byte: u8 = if (assets.isMeshExt(ext)) 0 else if (assets.isTextureExt(ext)) 1 else return;

    if (!zgui.beginDragDropSource(.{})) return;
    defer zgui.endDragDropSource();

    // Relative path "<folder>/<file_name>" for the cache key.
    var rel_buf: [MAX_NAME + 32]u8 = undefined;
    const rel = std.fmt.bufPrint(&rel_buf, "{s}/{s}", .{ folder, file_name }) catch return;

    // Payload: 1 kind byte + UTF-8 path bytes.  ImGui copies the data.
    var payload_buf: [1 + 256]u8 = undefined;
    payload_buf[0] = kind_byte;
    const path_len = @min(rel.len, payload_buf.len - 1);
    @memcpy(payload_buf[1 .. 1 + path_len], rel[0..path_len]);
    _ = zgui.setDragDropPayload("ASSET_DROP", payload_buf[0 .. 1 + path_len], .once);

    // Preview shown next to the cursor by ImGui.
    const kind_label: [:0]const u8 = if (kind_byte == 0) "MESH" else "TEX";
    zgui.textColored(theme.accent_orange, "{s}", .{kind_label});
    zgui.sameLine(.{});
    zgui.text("{s}", .{rel});

    if (kind_byte == 1) {
        if (assets.getOrLoadTexture(rel)) |tex| {
            const max_dim: f32 = 96.0;
            const w_f: f32 = @floatFromInt(tex.width);
            const h_f: f32 = @floatFromInt(tex.height);
            const scale: f32 = max_dim / @max(w_f, h_f);
            const tex_ref: zgui.TextureRef = .{
                .tex_id = @as(zgui.TextureIdent, @enumFromInt(tex.id)),
                .tex_data = null,
            };
            zgui.image(tex_ref, .{ .w = w_f * scale, .h = h_f * scale });
        }
    }
}

fn handleFileClick(
    allocator: std.mem.Allocator,
    project_path: []const u8,
    folder: []const u8,
    file_name: []const u8,
    kind: SectionKind,
    trigger: Trigger,
) void {
    // Relative path "<folder>/<file_name>" (used as the cache key for assets).
    var rel_buf: [MAX_NAME + 32]u8 = undefined;
    const rel = std.fmt.bufPrint(&rel_buf, "{s}/{s}", .{ folder, file_name }) catch return;

    switch (kind) {
        .scenes => {
            // Loading is destructive — wait for the full click (mouse up on
            // the same row) so press-then-drag-away cancels it cleanly.
            if (trigger != .click) return;
            if (std.mem.endsWith(u8, file_name, ".scene.json")) {
                var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
                const trimmed = std.mem.trimRight(u8, project_path, &.{ '/', '\\' });
                const abs = std.fmt.bufPrint(&abs_buf, "{s}{s}{s}{s}{s}", .{ trimmed, std.fs.path.sep_str, folder, std.fs.path.sep_str, file_name }) catch return;
                if (!std.fs.path.isAbsolute(abs)) {
                    std.log.warn("file_browser: scene path '{s}' is not absolute — skipping", .{abs});
                    return;
                }
                scene_io.load(allocator, abs);
            }
        },
        .assets => {
            // Arm on the first relevant event (press or click) — either way
            // produces the same `Pending` payload so re-arming on the late
            // `click` after a `press` is a no-op.
            const ext = std.fs.path.extension(file_name);
            if (assets.isMeshExt(ext)) {
                asset_drop.arm(.mesh, rel);
            } else if (assets.isTextureExt(ext)) {
                asset_drop.arm(.texture, rel);
            } else {
                std.log.info("file_browser: unrecognized asset extension '{s}'", .{ext});
            }
        },
        .scripts => {
            // Editing scripts in-engine is not implemented yet.
        },
    }
}
