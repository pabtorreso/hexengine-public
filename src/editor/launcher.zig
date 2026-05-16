// Godot-style project launcher.
//
// Shown before the editor opens. Lists known projects from the registry and
// lets the user create a new one or import an existing folder. When a project
// is opened the global state switches to the editor screen.

const std = @import("std");
const builtin = @import("builtin");
const zgui = @import("zgui");

const editor_state = @import("state.zig");
const project = @import("project.zig");
const theme = @import("theme.zig");

// ─── Module-level state ─────────────────────────────────────────────────────

var g_allocator: std.mem.Allocator = undefined;
var g_initialized: bool = false;
var g_projects: std.ArrayList(project.Project) = .{};
var g_selected: i32 = -1;

pub fn init(allocator: std.mem.Allocator) void {
    g_allocator = allocator;
    g_initialized = true;
    refreshProjects();
}

pub fn deinit() void {
    if (!g_initialized) return;
    for (g_projects.items) |*p| p.deinit(g_allocator);
    g_projects.deinit(g_allocator);
    g_initialized = false;
}

pub fn refreshProjects() void {
    for (g_projects.items) |*p| p.deinit(g_allocator);
    g_projects.clearRetainingCapacity();

    if (project.loadRegistry(g_allocator)) |list| {
        // Move ownership: free the empty list and replace.
        g_projects.deinit(g_allocator);
        g_projects = list;
    } else |err| {
        std.log.warn("launcher: could not load project registry: {}", .{err});
    }

    if (g_selected >= @as(i32, @intCast(g_projects.items.len))) {
        g_selected = -1;
    }
}

// ─── Drawing ────────────────────────────────────────────────────────────────

pub fn draw() void {
    var s = &editor_state.current;
    const vp = zgui.getMainViewport();

    zgui.setNextWindowPos(.{
        .x = vp.work_pos[0],
        .y = vp.work_pos[1],
        .cond = .always,
    });
    zgui.setNextWindowSize(.{
        .w = vp.work_size[0],
        .h = vp.work_size[1],
        .cond = .always,
    });

    _ = zgui.begin("Project Launcher", .{
        .flags = .{
            .no_title_bar = true,
            .no_resize = true,
            .no_move = true,
            .no_collapse = true,
            .no_bring_to_front_on_focus = true,
            .no_nav_focus = true,
            .no_saved_settings = true,
            .no_docking = true,
        },
    });
    defer zgui.end();

    zgui.textColored(theme.accent_teal, "ZIG ENGINE", .{});
    zgui.sameLine(.{});
    zgui.textColored(theme.text_secondary, "  —  Project Manager", .{});
    zgui.separator();
    zgui.spacing();

    const avail = zgui.getContentRegionAvail();
    const right_w: f32 = 220;
    const list_w: f32 = @max(200.0, avail[0] - right_w - 16);
    const list_h: f32 = @max(120.0, avail[1] - 60);

    // ── Project list ───────────────────────────────────────────
    _ = zgui.beginChild("##project_list", .{
        .w = list_w,
        .h = list_h,
        .child_flags = .{ .border = true },
    });

    if (g_projects.items.len == 0) {
        zgui.spacing();
        zgui.textColored(theme.text_secondary, "  No projects yet.", .{});
        zgui.textColored(theme.text_secondary, "  Use 'New Project' to create one,", .{});
        zgui.textColored(theme.text_secondary, "  or 'Open Project' to import a folder that already contains a project.json.", .{});
    } else {
        for (g_projects.items, 0..) |p, i| {
            const idx: i32 = @intCast(i);
            const is_sel = (g_selected == idx);

            // Full-height selectable covering name + path so the entire
            // row is clickable, not just the title.
            const line_h = zgui.getTextLineHeightWithSpacing();
            const item_h = line_h * 2.0 + 4.0;
            const start = zgui.getCursorPos();

            var id_buf: [32]u8 = undefined;
            const sel_id = std.fmt.bufPrintZ(&id_buf, "##proj{d}", .{i}) catch continue;
            if (zgui.selectable(sel_id, .{ .selected = is_sel, .h = item_h })) {
                g_selected = idx;
            }
            const after = zgui.getCursorPos();

            // Overlay text on top of the selectable area.
            zgui.setCursorPos(.{ start[0] + 8, start[1] + 2 });
            zgui.text("  {s}", .{p.name});
            zgui.setCursorPos(.{ start[0] + 16, start[1] + line_h + 2 });
            zgui.textColored(theme.text_secondary, "{s}", .{p.path});

            zgui.setCursorPos(after);
            zgui.spacing();
        }
    }

    zgui.endChild();

    // ── Action column ──────────────────────────────────────────
    zgui.sameLine(.{});

    _ = zgui.beginChild("##actions", .{
        .w = right_w,
        .h = list_h,
        .child_flags = .{},
    });

    if (zgui.button("New Project", .{ .w = -1, .h = 36 })) {
        startNewProjectFlow();
    }
    zgui.spacing();
    if (zgui.button("Import Project...", .{ .w = -1, .h = 36 })) {
        startOpenProjectFlow();
    }

    zgui.separator();

    const has_selection = g_selected >= 0 and
        @as(usize, @intCast(g_selected)) < g_projects.items.len;

    if (!has_selection) zgui.beginDisabled(.{ .disabled = true });

    zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
    zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
    if (zgui.button("Open", .{ .w = -1, .h = 36 })) {
        openProject(g_selected);
    }
    zgui.popStyleColor(.{ .count = 2 });

    zgui.spacing();
    if (zgui.button("Refresh", .{ .w = -1, .h = 28 })) {
        if (!has_selection) zgui.endDisabled();
        refreshProjects();
        return;
    }

    if (!has_selection) zgui.endDisabled();

    zgui.separator();
    if (!has_selection) zgui.beginDisabled(.{ .disabled = true });
    if (zgui.button("Remove from List", .{ .w = -1, .h = 28 })) {
        removeProject(g_selected);
    }
    if (!has_selection) zgui.endDisabled();

    zgui.endChild();

    // ── Status line ────────────────────────────────────────────
    if (s.launcher_status[0] != 0) {
        zgui.spacing();
        zgui.separator();
        zgui.textColored(theme.accent_orange, "{s}", .{std.mem.sliceTo(&s.launcher_status, 0)});
    }

    // ── Modals ────────────────────────────────────────────────
    if (s.launcher_show_new_modal) {
        zgui.openPopup("New Project", .{});
        s.launcher_show_new_modal = false;
    }
    drawNewProjectModal();
}

// ─── New Project modal ──────────────────────────────────────────────────────

fn drawNewProjectModal() void {
    var s = &editor_state.current;
    var is_open: bool = true;
    if (zgui.beginPopupModal("New Project", .{
        .popen = &is_open,
        .flags = .{ .always_auto_resize = true },
    })) {
        defer zgui.endPopup();
        if (!is_open) zgui.closeCurrentPopup();

        zgui.textColored(theme.accent_teal, "Create a new project", .{});
        zgui.separator();

        zgui.textUnformatted("Project name:");
        zgui.setNextItemWidth(420);
        _ = zgui.inputText("##newprojname", .{ .buf = &s.launcher_new_project_name });

        zgui.spacing();
        zgui.textUnformatted("Parent directory:");
        zgui.setNextItemWidth(330);
        _ = zgui.inputText("##newprojparent", .{ .buf = &s.launcher_new_project_parent });
        zgui.sameLine(.{});
        if (zgui.button("Browse...", .{ .w = 80, .h = 0 })) {
            s.folder_browser_target = .new_project_parent;
            seedFolderBrowserFromParent();
            s.show_folder_browser = true;
            s.folder_browser_needs_refresh = true;
            // Close this modal so the folder browser is on top; the browser
            // will reopen this modal when it closes.
            zgui.closeCurrentPopup();
        }

        zgui.separator();

        if (zgui.button("Cancel", .{ .w = 110, .h = 30 })) {
            zgui.closeCurrentPopup();
        }
        zgui.sameLine(.{});
        zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
        zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        if (zgui.button("Create & Open", .{ .w = 140, .h = 30 })) {
            if (createNewProjectFromState()) {
                zgui.closeCurrentPopup();
            }
        }
        zgui.popStyleColor(.{ .count = 2 });
    }
}

// ─── Actions ────────────────────────────────────────────────────────────────

fn startNewProjectFlow() void {
    var s = &editor_state.current;
    @memset(&s.launcher_new_project_name, 0);
    if (cStrLen(&s.launcher_new_project_parent) == 0) {
        seedBufferWithHome(&s.launcher_new_project_parent);
    }
    clearStatus();
    s.launcher_show_new_modal = true;
}

fn startOpenProjectFlow() void {
    var s = &editor_state.current;
    s.folder_browser_target = .open_project;
    seedFolderBrowserHome();
    s.show_folder_browser = true;
    s.folder_browser_needs_refresh = true;
    clearStatus();
}

fn createNewProjectFromState() bool {
    var s = &editor_state.current;
    const name_len = cStrLen(&s.launcher_new_project_name);
    const parent_len = cStrLen(&s.launcher_new_project_parent);
    if (name_len == 0 or parent_len == 0) {
        setStatus("Provide both a project name and a parent directory.");
        return false;
    }
    const name = s.launcher_new_project_name[0..name_len];
    const parent = s.launcher_new_project_parent[0..parent_len];

    const path = project.createProject(g_allocator, parent, name) catch |err| {
        var buf: [256]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "Failed to create project: {s}", .{@errorName(err)}) catch "Failed to create project";
        setStatus(msg);
        return false;
    };
    defer g_allocator.free(path);

    addProjectAndOpen(path);
    return true;
}

/// Imports `path` into the registry (if valid) and switches to the editor.
/// Called both internally and by the folder browser when its target is
/// `.open_project`.
pub fn addProjectAndOpen(path: []const u8) void {
    var s = &editor_state.current;

    if (!project.isValidProject(path)) {
        setStatus("That folder does not contain a project.json.");
        return;
    }

    // Copy `path` into the editor state BEFORE refreshProjects() — the
    // caller may have handed us a slice into one of the existing project
    // entries, and refreshProjects frees them, leaving `path` dangling.
    @memset(&s.project_path, 0);
    const copy_len = @min(path.len, s.project_path.len - 1);
    @memcpy(s.project_path[0..copy_len], path[0..copy_len]);

    const name = std.fs.path.basename(path);
    @memset(&s.project_name, 0);
    const name_copy_len = @min(name.len, s.project_name.len - 1);
    @memcpy(s.project_name[0..name_copy_len], name[0..name_copy_len]);

    project.addToRegistry(g_allocator, path) catch |err| {
        std.log.warn("launcher: could not add project to registry: {}", .{err});
    };
    refreshProjects();

    clearStatus();
    s.current_screen = .editor;
    s.layout_initialized = false; // re-run dock layout for the editor
}

fn openProject(idx: i32) void {
    if (idx < 0) return;
    const ui: usize = @intCast(idx);
    if (ui >= g_projects.items.len) return;
    const p = g_projects.items[ui];
    addProjectAndOpen(p.path);
}

fn removeProject(idx: i32) void {
    if (idx < 0) return;
    const ui: usize = @intCast(idx);
    if (ui >= g_projects.items.len) return;
    const p = g_projects.items[ui];
    project.removeFromRegistry(g_allocator, p.path) catch |err| {
        std.log.warn("launcher: could not remove project from registry: {}", .{err});
    };
    refreshProjects();
    g_selected = -1;
}

// ─── Helpers ────────────────────────────────────────────────────────────────

fn cStrLen(buf: []const u8) usize {
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) : (n += 1) {}
    return n;
}

fn setStatus(msg: []const u8) void {
    var s = &editor_state.current;
    @memset(&s.launcher_status, 0);
    const n = @min(msg.len, s.launcher_status.len - 1);
    @memcpy(s.launcher_status[0..n], msg[0..n]);
}

fn clearStatus() void {
    var s = &editor_state.current;
    @memset(&s.launcher_status, 0);
}

fn seedFolderBrowserFromParent() void {
    var s = &editor_state.current;
    const cur_len = cStrLen(&s.launcher_new_project_parent);
    if (cur_len > 0) {
        @memset(&s.folder_browser_path, 0);
        const copy_len = @min(cur_len, s.folder_browser_path.len - 1);
        @memcpy(s.folder_browser_path[0..copy_len], s.launcher_new_project_parent[0..copy_len]);
        return;
    }
    seedFolderBrowserHome();
}

fn seedFolderBrowserHome() void {
    var s = &editor_state.current;
    seedBufferWithHome(&s.folder_browser_path);
}

fn seedBufferWithHome(buf: []u8) void {
    const home_var = if (builtin.os.tag == .windows) "USERPROFILE" else "HOME";
    if (std.process.getEnvVarOwned(g_allocator, home_var)) |h| {
        defer g_allocator.free(h);
        @memset(buf, 0);
        const copy_len = @min(h.len, buf.len - 1);
        @memcpy(buf[0..copy_len], h[0..copy_len]);
        return;
    } else |_| {}

    var tmp: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fs.cwd().realpath(".", &tmp)) |cwd| {
        @memset(buf, 0);
        const copy_len = @min(cwd.len, buf.len - 1);
        @memcpy(buf[0..copy_len], cwd[0..copy_len]);
    } else |_| {
        @memset(buf, 0);
    }
}
