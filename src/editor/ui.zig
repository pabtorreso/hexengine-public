const zgui = @import("zgui");
const editor_state = @import("state.zig");
const game_state = @import("../engine/game_state.zig");
const theme = @import("theme.zig");
const launcher = @import("launcher.zig");
const ViewportState = @import("viewport_state.zig").ViewportState;
const rl = @import("../rl.zig").c;
const world_mod = @import("../scene/world.zig");
const selection = @import("selection.zig");
const commands = @import("commands.zig");
const scene_io = @import("scene_io.zig");
const file_browser = @import("file_browser.zig");
const asset_drop = @import("asset_drop.zig");

fn getState() *editor_state.State {
    return &editor_state.current;
}

pub fn drawEditor(viewport_tex_id: zgui.TextureRef, viewport: *ViewportState, allocator: std.mem.Allocator) void {
    drawMenuBar(allocator);

    const dockspace_id = zgui.dockSpaceOverViewport(0, zgui.getMainViewport(), .{ .passthru_central_node = true });

    var s = getState();
    if (!s.layout_initialized) {
        s.layout_initialized = true;

        zgui.dockBuilderRemoveNode(dockspace_id);
        _ = zgui.dockBuilderAddNode(dockspace_id, .{ .dock_space = true });
        zgui.dockBuilderSetNodeSize(dockspace_id, zgui.getMainViewport().work_size);

        var dock_main_id = dockspace_id;
        var dock_id_left = zgui.dockBuilderSplitNode(dock_main_id, .left, 0.20, null, &dock_main_id);
        const dock_id_right = zgui.dockBuilderSplitNode(dock_main_id, .right, 0.25, null, &dock_main_id);
        const dock_id_bottom = zgui.dockBuilderSplitNode(dock_main_id, .down, 0.25, null, &dock_main_id);
        const dock_id_left_bottom = zgui.dockBuilderSplitNode(dock_id_left, .down, 0.40, null, &dock_id_left);

        zgui.dockBuilderDockWindow("3D Viewport", dock_main_id);
        zgui.dockBuilderDockWindow("Scene Hierarchy", dock_id_left);
        zgui.dockBuilderDockWindow("File Browser", dock_id_left_bottom);
        zgui.dockBuilderDockWindow("Inspector", dock_id_right);
        zgui.dockBuilderDockWindow("Console", dock_id_bottom);

        zgui.dockBuilderFinish(dockspace_id);
    }

    drawSceneHierarchy();
    file_browser.draw(allocator);
    drawViewport(viewport_tex_id, viewport);
    drawConsole();
    drawInspector();

    if (s.show_add_node) {
        zgui.openPopup("Add Node", .{});
        s.show_add_node = false;
    }
    if (s.show_settings) {
        zgui.openPopup("Editor Settings", .{});
        s.show_settings = false;
    }
    if (s.show_export_modal) {
        zgui.openPopup("Export Project", .{});
        s.show_export_modal = false;
    }
    drawAddNodeDialog();
    drawSettingsDialog();
    drawExportDialog();
    drawFolderBrowser();
    drawSaveAsModal(allocator);
    drawOpenSceneModal(allocator);
}

fn drawMenuBar(allocator: std.mem.Allocator) void {
    var s = getState();
    if (zgui.beginMainMenuBar()) {
        zgui.textColored(theme.accent_teal, "ZIG ENGINE", .{});
        zgui.separator();

        if (zgui.beginMenu("Scene", true)) {
            if (zgui.menuItem("New Scene", .{})) {
                scene_io.newScene();
            }
            if (zgui.menuItem("Open Scene...", .{})) {
                file_browser.refresh();
                s.show_open_scene_modal = true;
            }
            if (zgui.menuItem("Save Scene", .{})) {
                scene_io.saveActive(allocator);
            }
            if (zgui.menuItem("Save Scene As...", .{})) {
                s.show_save_as_modal = true;
            }
            zgui.endMenu();
        }
        if (zgui.beginMenu("Project", true)) {
            if (zgui.menuItem("New Project", .{})) {
                // Return to the launcher with the New Project modal queued.
                s.current_screen = .launcher;
                s.launcher_show_new_modal = true;
            }
            if (zgui.menuItem("Open Project...", .{})) {
                // Return to the launcher; the user can pick from the list
                // or use Open Project... there to import a folder.
                s.current_screen = .launcher;
            }
            zgui.separator();
            if (zgui.menuItem("Build Project...", .{})) s.show_export_modal = true;
            zgui.endMenu();
        }
        if (zgui.beginMenu("Editor", true)) {
            if (zgui.menuItem("Settings...", .{})) s.show_settings = true;
            zgui.endMenu();
        }
        if (zgui.beginMenu("Help", true)) {
            if (zgui.menuItem("About", .{})) {}
            zgui.endMenu();
        }
        zgui.endMainMenuBar();
    }
}

fn drawSceneHierarchy() void {
    _ = zgui.begin("Scene Hierarchy", .{});
    defer zgui.end();

    var s = getState();
    if (zgui.button("+ Add Node", .{ .w = -1, .h = 24 })) {
        s.show_add_node = true;
    }
    zgui.separator();

    var buf: [1024]world_mod.Entity = undefined;
    const ents = world_mod.collectTransformed(&buf);

    for (ents) |e| {
        const name_slice = world_mod.getName(e);
        var label_buf: [80:0]u8 = undefined;
        const label = std.fmt.bufPrintZ(&label_buf, "{s}", .{name_slice}) catch "Entity";

        const is_selected = selection.contains(e);
        if (zgui.selectable(label, .{ .selected = is_selected })) {
            if (rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT)) {
                selection.add(e);
            } else if (rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL)) {
                selection.toggle(e);
            } else {
                selection.selectOnly(e);
            }
        }
    }

    if (ents.len == 0) {
        zgui.textColored(theme.text_secondary, "  (empty scene)", .{});
    }
}

fn drawViewport(viewport_tex_id: zgui.TextureRef, viewport: *ViewportState) void {
    var s = getState();
    zgui.pushStyleVar2f(.{ .idx = .window_padding, .v = .{ 0, 0 } });
    _ = zgui.begin("3D Viewport", .{});
    zgui.popStyleVar(.{});
    defer zgui.end();

    s.viewport_hovered = zgui.isWindowHovered(.{});

    // ── Mode toolbar ────────────────────────────────────────
    zgui.setCursorPos(.{ 8, 30 });

    inline for (.{ "Editor 3D", "Editor 2D", "LevelBuilder" }, 0..) |label, i| {
        if (i > 0) zgui.sameLine(.{});
        const idx: i32 = @intCast(i);
        const is_active = (s.mode == idx);
        if (is_active) {
            zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
            zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        }
        if (zgui.button(label, .{ .w = 100, .h = 26 })) s.mode = idx;
        if (is_active) zgui.popStyleColor(.{ .count = 2 });
    }

    // ── Tool toolbar ────────────────────────────────────────
    zgui.setCursorPos(.{ 8, zgui.getCursorPosY() });

    inline for (.{ "Sel", "Mov", "Rot", "Scl" }, 0..) |label, i| {
        if (i > 0) zgui.sameLine(.{});
        const idx: i32 = @intCast(i);
        const is_active = (s.tool == idx);
        if (is_active) {
            zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
            zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        }
        if (zgui.button(label, .{ .w = 28, .h = 26 })) s.tool = idx;
        if (is_active) zgui.popStyleColor(.{ .count = 2 });
    }

    zgui.sameLine(.{});
    const snap_label: [:0]const u8 = if (viewport.snap_enabled) " | Snap: ON" else " | Snap: OFF";
    zgui.textColored(theme.text_secondary, "{s}", .{snap_label});

    zgui.separator();

    // ── 3D Viewport image (fills remaining space) ───────────
    const img_origin_y = zgui.getCursorPosY();
    const avail = zgui.getContentRegionAvail();

    // Update viewport size on the ViewportState
    viewport.size = .{ .x = @max(1.0, avail[0]), .y = @max(1.0, avail[1]) };

    // Capture screen-space origin of the viewport image so that the view
    // gizmo can translate raw mouse coordinates into render-texture-local
    // coordinates.  getCursorScreenPos returns absolute window coordinates.
    const screen_pos = zgui.getCursorScreenPos();
    viewport.screen_origin = .{ .x = screen_pos[0], .y = screen_pos[1] };

    zgui.image(viewport_tex_id, .{ .w = avail[0], .h = avail[1], .uv0 = .{ 0, 1 }, .uv1 = .{ 1, 0 } });

    // ── Asset drag-drop target (ImGui native) ───────────────
    // The viewport image becomes a drop target.  When the user releases a
    // drag started from the File Browser, decode the payload, arm the
    // pending drop, and execute it immediately using the cursor's
    // world-space ray.
    if (zgui.beginDragDropTarget()) {
        defer zgui.endDragDropTarget();
        if (zgui.acceptDragDropPayload("ASSET_DROP", .{})) |payload| {
            if (payload.data) |raw| {
                const total: usize = @intCast(payload.data_size);
                if (total >= 2) {
                    const bytes: [*]const u8 = @ptrCast(@alignCast(raw));
                    const kind_byte = bytes[0];
                    const path = bytes[1..total];
                    const viewport_interaction_mod = @import("viewport_interaction.zig");
                    const kind: asset_drop.Kind = if (kind_byte == 1) .texture else .mesh;
                    asset_drop.arm(kind, path);
                    viewport_interaction_mod.dropAtCursor(viewport);
                }
            }
        }
    }

    // ── Overlay stats on the viewport image ─────────────────
    zgui.setCursorPos(.{ 8, img_origin_y + 8 });
    const fps = rl.GetFPS();
    zgui.textColored(theme.accent_teal, "{d} FPS", .{fps});
    zgui.spacing();
    const mode_label: [:0]const u8 = if (viewport.is_ortho) "Orthographic" else "Perspective";
    zgui.textColored(theme.text_secondary, "{s} | FOV: 45", .{mode_label});
    var ent_buf: [1024]world_mod.Entity = undefined;
    const ent_count = world_mod.collectTransformed(&ent_buf).len;
    zgui.textColored(theme.text_secondary, "objects: {d}", .{ent_count});

    if (asset_drop.current()) |p| {
        const kind_label: [:0]const u8 = switch (p.kind) {
            .mesh => "mesh",
            .texture => "texture",
        };
        zgui.spacing();
        zgui.textColored(theme.accent_orange, "Placing {s}: {s}  (ESC cancels)", .{ kind_label, p.relPath() });
    }

    // ── Rectangle selection overlay ─────────────────────────────
    const viewport_interaction = @import("viewport_interaction.zig");
    if (viewport_interaction.getRectSelection(viewport)) |rect| {
        const draw_list = zgui.getWindowDrawList();
        const fill_col = zgui.colorConvertFloat4ToU32(.{ 0.26, 0.75, 0.75, 0.15 });
        const border_col = zgui.colorConvertFloat4ToU32(.{ 0.26, 0.75, 0.75, 0.8 });
        draw_list.addRectFilled(.{
            .pmin = .{ rect[0], rect[1] },
            .pmax = .{ rect[2], rect[3] },
            .col = fill_col,
        });
        draw_list.addRect(.{
            .pmin = .{ rect[0], rect[1] },
            .pmax = .{ rect[2], rect[3] },
            .col = border_col,
            .thickness = 1.5,
        });
    }
}

fn drawConsole() void {
    var s = getState();
    _ = zgui.begin("Console", .{});
    defer zgui.end();

    inline for (.{ "All", "Info", "Warn", "Error" }, 0..) |label, i| {
        if (i > 0) zgui.sameLine(.{});
        const idx: i32 = @intCast(i);
        const is_active = (s.console_filter == idx);
        if (is_active) {
            zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.bg_elevated });
        }
        if (zgui.smallButton(label)) s.console_filter = idx;
        if (is_active) zgui.popStyleColor(.{ .count = 1 });
    }

    zgui.separator();

    zgui.textColored(theme.accent_teal, "[INFO]", .{});
    zgui.sameLine(.{});
    zgui.textColored(theme.text_secondary, "Engine Initialized", .{});

    zgui.textColored(theme.accent_teal, "[INFO]", .{});
    zgui.sameLine(.{});
    zgui.textColored(theme.text_secondary, "Controls: RMB+WASD+Space/Shift", .{});

    zgui.textColored(theme.accent_teal, "[INFO]", .{});
    zgui.sameLine(.{});
    zgui.textColored(theme.text_secondary, "Ctrl+Z Undo | Ctrl+Y Redo", .{});

    zgui.textColored(theme.accent_orange, "[WARN]", .{});
    zgui.sameLine(.{});
    zgui.textColored(theme.text_secondary, "Texture 'ground_diffuse.png' not found", .{});

    zgui.textColored(theme.gizmo_red, "[ERR]", .{});
    zgui.sameLine(.{});
    zgui.textColored(.{ 1, 0.53, 0.53, 1 }, "Shader compile failed: fragment_pbr:42", .{});
}

// Inspector state — persists across frames so the Name `inputText` keeps
// its buffer, and gets reloaded from the entity whenever the selection
// changes.
var insp_name_buf: [64:0]u8 = [_:0]u8{0} ** 64;
var insp_last_sel: ?world_mod.Entity = null;
// Edit-session tracking for undo: capture the entity's state when any
// inspector widget first becomes active and commit a single undo entry
// when it goes inactive again.  This zgui binding doesn't expose
// `isAnyItemActive`, so each modifying widget OR's `isItemActive()` into
// `insp_any_active_this_frame` after rendering.
var insp_pre_edit_snap: ?commands.EntitySnapshot = null;
var insp_pre_edit_entity: ?world_mod.Entity = null;
var insp_was_active_last_frame: bool = false;
var insp_any_active_this_frame: bool = false;

/// Mark the just-rendered ImGui item as part of the inspector's
/// active-tracking aggregation.
fn trackActive() void {
    if (zgui.isItemActive()) insp_any_active_this_frame = true;
}

fn drawInspector() void {
    _ = zgui.begin("Inspector", .{});
    defer zgui.end();

    const sel = selection.primaryEntity() orelse {
        zgui.textColored(theme.text_secondary, "No object selected", .{});
        insp_last_sel = null;
        insp_pre_edit_snap = null;
        insp_pre_edit_entity = null;
        insp_was_active_last_frame = false;
        return;
    };

    // Frame-start snapshot — represents the entity state from before any
    // widget on this frame had a chance to mutate it.  When an edit
    // begins (active transitions false→true), this is the value we'll
    // ultimately compare against on edit-end to emit a single undo entry.
    const frame_start_snap = commands.snapshotEntity(sel);

    // Re-seed the name buffer when the user switches to a different
    // entity. Also reset edit-tracking state on selection change.
    if (insp_last_sel == null or insp_last_sel.? != sel) {
        @memset(&insp_name_buf, 0);
        const cur = world_mod.getName(sel);
        const n = @min(cur.len, insp_name_buf.len - 1);
        @memcpy(insp_name_buf[0..n], cur[0..n]);
        insp_last_sel = sel;
        insp_pre_edit_snap = null;
        insp_pre_edit_entity = null;
        insp_was_active_last_frame = false;
    }

    // Reset the per-frame active aggregator before any widget renders.
    insp_any_active_this_frame = false;

    // ── Entity name ────────────────────────────────────────────
    zgui.textColored(theme.accent_teal, "Entity", .{});
    if (zgui.inputText("##entity_name", .{ .buf = &insp_name_buf })) {
        var n: usize = 0;
        while (n < insp_name_buf.len and insp_name_buf[n] != 0) : (n += 1) {}
        world_mod.renameEntity(sel, insp_name_buf[0..n]);
        editor_state.current.scene_dirty = true;
    }
    trackActive();
    zgui.separator();

    // ── Transform ──────────────────────────────────────────────
    if (world_mod.getTransformMut(sel)) |t| {
        if (zgui.collapsingHeader("Transform", .{ .default_open = true })) {
            if (zgui.dragFloat3("Position", .{ .v = &t.position, .speed = 0.1 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.dragFloat3("Rotation", .{ .v = &t.rotation, .speed = 1.0 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.dragFloat3("Scale", .{ .v = &t.scale, .speed = 0.1 })) editor_state.current.scene_dirty = true;
            trackActive();
        }
    }

    // ── Mesh (primitive) ───────────────────────────────────────
    if (world_mod.getMeshMut(sel)) |m| {
        if (zgui.collapsingHeader("Mesh", .{ .default_open = true })) {
            zgui.textUnformatted("Kind:");
            const Pair = struct { label: [:0]const u8, k: world_mod.MeshKind };
            const kinds = [_]Pair{
                .{ .label = "Cube", .k = .cube },
                .{ .label = "Sphere", .k = .sphere },
                .{ .label = "Cylinder", .k = .cylinder },
                .{ .label = "Plane", .k = .plane },
                .{ .label = "Cone", .k = .cone },
                .{ .label = "Torus", .k = .torus },
            };
            for (kinds, 0..) |kp, i| {
                if (zgui.radioButton(kp.label, .{ .active = m.kind == kp.k })) {
                    m.kind = kp.k;
                    editor_state.current.scene_dirty = true;
                }
                trackActive();
                if (i + 1 < kinds.len and (i + 1) % 3 != 0) zgui.sameLine(.{});
            }
            zgui.spacing();
            if (zgui.colorEdit4("Color", .{ .col = &m.color })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.dragFloat("Shininess", .{ .v = &m.shininess, .speed = 0.5, .min = 1, .max = 256 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.checkbox("Cast Shadow", .{ .v = &m.cast_shadow })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.checkbox("Recv Shadow", .{ .v = &m.recv_shadow })) editor_state.current.scene_dirty = true;
            trackActive();
        }
    }

    // ── Mesh Asset (external model) ────────────────────────────
    if (world_mod.getMeshAsset(sel)) |ma| {
        if (zgui.collapsingHeader("Mesh Asset", .{ .default_open = true })) {
            const path_slice = ma.path.slice();
            if (path_slice.len > 0) {
                zgui.textColored(theme.text_secondary, "Path: {s}", .{path_slice});
            } else {
                zgui.textColored(theme.text_secondary, "(no asset path)", .{});
            }
        }
    }

    // ── Material ───────────────────────────────────────────────
    if (world_mod.getMaterialMut(sel)) |mat| {
        if (zgui.collapsingHeader("Material", .{ .default_open = true })) {
            const tex_path = mat.texture_path.slice();
            if (tex_path.len > 0) {
                zgui.textColored(theme.text_secondary, "Texture: {s}", .{tex_path});
                if (zgui.button("Clear texture", .{ .w = 130, .h = 22 })) {
                    mat.texture_path = .{};
                    editor_state.current.scene_dirty = true;
                }
                trackActive();
            } else {
                zgui.textColored(theme.text_secondary, "(no texture — drag a .png onto this entity)", .{});
            }
            if (zgui.colorEdit4("Tint", .{ .col = &mat.tint })) editor_state.current.scene_dirty = true;
            trackActive();
            zgui.spacing();
            if (zgui.button("Remove Material", .{ .w = 150, .h = 22 })) {
                world_mod.removeMaterial(sel);
                editor_state.current.scene_dirty = true;
            }
            trackActive();
        }
    } else if (world_mod.getMesh(sel) != null or world_mod.getMeshAsset(sel) != null) {
        if (zgui.button("Add Material", .{ .w = 150, .h = 22 })) {
            world_mod.ensureMaterial(sel);
            editor_state.current.scene_dirty = true;
        }
        trackActive();
    }

    // ── Light ──────────────────────────────────────────────────
    if (world_mod.getLightMut(sel)) |l| {
        if (zgui.collapsingHeader("Light", .{ .default_open = true })) {
            zgui.textUnformatted("Kind:");
            if (zgui.radioButton("Directional", .{ .active = l.kind == 0 })) {
                l.kind = 0;
                editor_state.current.scene_dirty = true;
            }
            trackActive();
            zgui.sameLine(.{});
            if (zgui.radioButton("Point", .{ .active = l.kind == 1 })) {
                l.kind = 1;
                editor_state.current.scene_dirty = true;
            }
            trackActive();
            zgui.spacing();
            // colorEdit3 isn't exposed in this zgui binding, so route
            // through colorEdit4 with a throwaway alpha.
            var col4: [4]f32 = .{ l.color[0], l.color[1], l.color[2], 1.0 };
            if (zgui.colorEdit4("Color", .{ .col = &col4 })) {
                l.color[0] = col4[0];
                l.color[1] = col4[1];
                l.color[2] = col4[2];
                editor_state.current.scene_dirty = true;
            }
            trackActive();
            if (zgui.dragFloat("Intensity", .{ .v = &l.intensity, .speed = 0.05, .min = 0, .max = 100 })) editor_state.current.scene_dirty = true;
            trackActive();
        }
    }

    // ── Camera ─────────────────────────────────────────────────
    if (world_mod.getCameraMut(sel)) |c| {
        if (zgui.collapsingHeader("Camera", .{ .default_open = true })) {
            if (zgui.dragFloat("FOV Y", .{ .v = &c.fovy, .speed = 0.5, .min = 10, .max = 170 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.dragFloat("Near", .{ .v = &c.near_clip, .speed = 0.01, .min = 0.001, .max = 100 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.dragFloat("Far", .{ .v = &c.far_clip, .speed = 1.0, .min = 1, .max = 100000 })) editor_state.current.scene_dirty = true;
            trackActive();
            if (zgui.checkbox("Is Main", .{ .v = &c.is_main })) editor_state.current.scene_dirty = true;
            trackActive();
        }
    }

    // ── Undo coalescing ────────────────────────────────────────
    // false→true transition: a new edit just started this frame. Capture
    // the entity's state from *before* widgets ran so the undo entry
    // restores the exact pre-edit values, not the partially-modified
    // ones.
    if (!insp_was_active_last_frame and insp_any_active_this_frame) {
        insp_pre_edit_snap = frame_start_snap;
        insp_pre_edit_entity = sel;
    }
    // true→false transition: the edit just finished. Compare and emit
    // one undo entry covering everything that changed.
    if (insp_was_active_last_frame and !insp_any_active_this_frame) {
        if (insp_pre_edit_snap) |before_snap| {
            if (insp_pre_edit_entity) |before_e| {
                if (before_e == sel) {
                    const after_snap = commands.snapshotEntity(sel);
                    commands.recordEntitySnapshotChange(sel, before_snap, after_snap);
                }
            }
        }
        insp_pre_edit_snap = null;
        insp_pre_edit_entity = null;
    }
    insp_was_active_last_frame = insp_any_active_this_frame;
}

fn drawAddNodeDialog() void {
    var is_open: bool = true;
    if (zgui.beginPopupModal("Add Node", .{ .popen = &is_open, .flags = .{ .always_auto_resize = true } })) {
        if (!is_open) zgui.closeCurrentPopup();
        zgui.textUnformatted("Select node type:");
        zgui.separator();

        const MK = world_mod.MeshKind;
        if (zgui.treeNodeFlags("3D Primitives", .{ .default_open = true })) {
            inline for (.{ .{ "Cube", MK.cube }, .{ "Sphere", MK.sphere }, .{ "Cylinder", MK.cylinder }, .{ "Plane", MK.plane }, .{ "Cone", MK.cone }, .{ "Torus", MK.torus } }) |pair| {
                if (zgui.selectable(pair[0], .{})) {
                    const e = world_mod.createMesh(pair[0], pair[1], .{ 0, 1, 0 });
                    commands.recordCreate(e);
                    selection.selectOnly(e);
                    editor_state.current.scene_dirty = true;
                    zgui.closeCurrentPopup();
                }
            }
            zgui.treePop();
        }
        if (zgui.treeNodeFlags("Lights", .{})) {
            if (zgui.selectable("Directional Light", .{})) {
                const e = world_mod.createLight("Directional Light", .{ 0, 5, 5 }, 0);
                commands.recordCreate(e);
                selection.selectOnly(e);
                editor_state.current.scene_dirty = true;
                zgui.closeCurrentPopup();
            }
            if (zgui.selectable("Point Light", .{})) {
                const e = world_mod.createLight("Point Light", .{ 0, 3, 0 }, 1);
                commands.recordCreate(e);
                selection.selectOnly(e);
                editor_state.current.scene_dirty = true;
                zgui.closeCurrentPopup();
            }
            zgui.treePop();
        }
        if (zgui.treeNodeFlags("Camera", .{})) {
            if (zgui.selectable("Camera", .{})) {
                const e = world_mod.createCamera("Camera", .{ 0, 5, 10 });
                commands.recordCreate(e);
                selection.selectOnly(e);
                editor_state.current.scene_dirty = true;
                zgui.closeCurrentPopup();
            }
            zgui.treePop();
        }

        zgui.separator();
        if (zgui.button("Cancel", .{ .w = 90, .h = 28 })) {
            zgui.closeCurrentPopup();
        }
        zgui.endPopup();
    }
}

fn drawSettingsDialog() void {
    var s = getState();
    const g = &game_state.current;
    var is_open: bool = true;
    if (zgui.beginPopupModal("Editor Settings", .{ .popen = &is_open, .flags = .{ .always_auto_resize = true } })) {
        if (!is_open) zgui.closeCurrentPopup();
        inline for (.{ "General", "Camera", "Renderer", "Input", "Perf" }, 0..) |label, i| {
            const idx: i32 = @intCast(i);
            const is_active = (s.settings_tab == idx);
            if (is_active) {
                zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
                zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
            }
            if (zgui.button(label, .{ .w = 90, .h = 26 })) s.settings_tab = idx;
            if (is_active) zgui.popStyleColor(.{ .count = 2 });
            if (i < 4) zgui.sameLine(.{});
        }
        zgui.newLine();
        zgui.separator();

        zgui.textUnformatted("Theme: Dark");
        zgui.textUnformatted("Language: English");
        _ = zgui.checkbox("Auto Save", .{ .v = &s.auto_save });

        zgui.separator();
        _ = zgui.dragFloat("Speed", .{ .v = &s.cam_speed, .speed = 0.1 });
        _ = zgui.dragFloat("FOV", .{ .v = &g.cam_fov, .speed = 0.5, .min = 30, .max = 120 });
        _ = zgui.dragFloat("Near Clip", .{ .v = &g.near_clip, .speed = 0.01 });
        _ = zgui.dragFloat("Far Clip", .{ .v = &g.far_clip, .speed = 1 });

        zgui.separator();
        _ = zgui.checkbox("Show Grid", .{ .v = &s.show_grid });
        _ = zgui.checkbox("Show Gizmos", .{ .v = &s.show_gizmos });
        _ = zgui.checkbox("Snap to Grid", .{ .v = &s.snap_grid });
        _ = zgui.dragFloat("Grid Size", .{ .v = &s.grid_size, .speed = 0.1, .min = 0.1, .max = 10 });

        zgui.separator();

        if (zgui.button("Cancel", .{ .w = 90, .h = 28 })) {
            zgui.closeCurrentPopup();
        }
        zgui.sameLine(.{});
        if (zgui.button("Reset", .{ .w = 90, .h = 28 })) {
            s.cam_speed = 10;
            g.cam_fov = 60;
            g.near_clip = 0.1;
            g.far_clip = 1000;
        }
        zgui.sameLine(.{});
        zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
        zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        if (zgui.button("Apply", .{ .w = 90, .h = 28 })) {
            zgui.closeCurrentPopup();
        }
        zgui.popStyleColor(.{ .count = 2 });

        zgui.endPopup();
    }
}

fn drawOpenSceneModal(allocator: std.mem.Allocator) void {
    var s = getState();
    if (s.show_open_scene_modal) {
        zgui.openPopup("Open Scene", .{});
        s.show_open_scene_modal = false;
    }
    var is_open: bool = true;
    if (zgui.beginPopupModal("Open Scene", .{ .popen = &is_open, .flags = .{ .always_auto_resize = true } })) {
        defer zgui.endPopup();
        if (!is_open) zgui.closeCurrentPopup();

        zgui.textColored(theme.accent_teal, "Pick a scene to load", .{});
        zgui.separator();

        const entries = file_browser.scenes();
        var any_scene = false;
        for (entries) |*entry| {
            if (!file_browser.entryIsFile(entry)) continue;
            const name = file_browser.entryName(entry);
            if (!std.mem.endsWith(u8, name, ".scene.json")) continue;
            any_scene = true;

            var label_buf: [128:0]u8 = undefined;
            const label = std.fmt.bufPrintZ(&label_buf, "{s}", .{name}) catch continue;
            if (zgui.selectable(label, .{})) {
                const proj_buf = &editor_state.current.project_path;
                var proj_len: usize = 0;
                while (proj_len < proj_buf.len and proj_buf[proj_len] != 0) : (proj_len += 1) {}
                if (proj_len > 0) {
                    var abs_buf: [std.fs.max_path_bytes]u8 = undefined;
                    const trimmed = std.mem.trimRight(u8, proj_buf[0..proj_len], &.{ '/', '\\' });
                    const abs = std.fmt.bufPrint(&abs_buf, "{s}{s}scenes{s}{s}", .{
                        trimmed,
                        std.fs.path.sep_str,
                        std.fs.path.sep_str,
                        name,
                    }) catch {
                        zgui.closeCurrentPopup();
                        continue;
                    };
                    if (std.fs.path.isAbsolute(abs)) {
                        scene_io.load(allocator, abs);
                    }
                }
                zgui.closeCurrentPopup();
            }
        }
        if (!any_scene) {
            zgui.textColored(theme.text_secondary, "  (no .scene.json files in scenes/)", .{});
        }

        zgui.separator();
        if (zgui.button("Refresh", .{ .w = 90, .h = 26 })) {
            file_browser.refresh();
        }
        zgui.sameLine(.{});
        if (zgui.button("Cancel", .{ .w = 90, .h = 26 })) {
            zgui.closeCurrentPopup();
        }
    }
}

fn drawSaveAsModal(allocator: std.mem.Allocator) void {
    var s = getState();
    if (s.show_save_as_modal) {
        zgui.openPopup("Save Scene As", .{});
        s.show_save_as_modal = false;
    }
    var is_open: bool = true;
    if (zgui.beginPopupModal("Save Scene As", .{ .popen = &is_open, .flags = .{ .always_auto_resize = true } })) {
        if (!is_open) zgui.closeCurrentPopup();
        zgui.textUnformatted("Scene name:");
        _ = zgui.inputText("##scenename", .{ .buf = &s.save_as_name });
        zgui.separator();
        if (zgui.button("Cancel", .{ .w = 90, .h = 28 })) {
            zgui.closeCurrentPopup();
        }
        zgui.sameLine(.{});
        zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
        zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        if (zgui.button("Save", .{ .w = 90, .h = 28 })) {
            var name_len: usize = 0;
            while (name_len < s.save_as_name.len and s.save_as_name[name_len] != 0) : (name_len += 1) {}
            if (name_len > 0) {
                scene_io.saveAs(allocator, s.save_as_name[0..name_len]);
                zgui.closeCurrentPopup();
            }
        }
        zgui.popStyleColor(.{ .count = 2 });
        zgui.endPopup();
    }
}

const std = @import("std");

fn runExportThread() void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var s = getState();

    // Get the length of the string safely
    var name_len: usize = 0;
    while (name_len < s.export_name.len and s.export_name[name_len] != 0) {
        name_len += 1;
    }
    const safe_name = s.export_name[0..name_len];

    const opt_flag: []const u8 = switch (s.export_mode) {
        0 => "-Doptimize=Debug",
        1 => "-Doptimize=ReleaseFast",
        2 => "-Doptimize=ReleaseSmall",
        else => "-Doptimize=Debug",
    };

    const target_flag: []const u8 = switch (s.export_os) {
        0 => "-Dtarget=x86_64-windows",
        1 => "-Dtarget=x86_64-linux",
        else => "-Dtarget=x86_64-windows",
    };

    const name_arg = std.fmt.allocPrint(allocator, "-Dname={s}", .{safe_name}) catch return;
    defer allocator.free(name_arg);

    var path_len: usize = 0;
    while (path_len < s.export_path.len and s.export_path[path_len] != 0) {
        path_len += 1;
    }

    std.log.info("Iniciando compilacion de exportacion externa...", .{});

    var child: std.process.Child = undefined;
    if (path_len > 0) {
        const safe_path = s.export_path[0..path_len];
        child = std.process.Child.init(&[_][]const u8{
            "zig", "build", "-Dexport=true", name_arg, opt_flag, target_flag, "--prefix-exe-dir", safe_path
        }, allocator);
    } else {
        child = std.process.Child.init(&[_][]const u8{
            "zig", "build", "-Dexport=true", name_arg, opt_flag, target_flag
        }, allocator);
    }

    const term = child.spawnAndWait() catch |err| {
        std.log.err("Exportacion fallida: {}", .{err});
        return;
    };
    switch (term) {
        .Exited => |code| {
            if (code == 0) {
                std.log.info("Exportacion terminada con exito.", .{});
            } else {
                std.log.err("Exportacion fallida: zig build exit code {d}", .{code});
            }
        },
        else => std.log.err("Exportacion fallida: proceso terminado anormalmente ({any})", .{term}),
    }
}

fn drawExportDialog() void {
    var s = getState();
    var is_open: bool = true;
    if (zgui.beginPopupModal("Export Project", .{ .popen = &is_open, .flags = .{ .always_auto_resize = true } })) {
        if (!is_open) zgui.closeCurrentPopup();
        
        zgui.textColored(theme.accent_teal, "Game Build Options", .{});
        zgui.separator();
        
        zgui.textUnformatted("Executable Name:");
        _ = zgui.inputText("##exename", .{ .buf = &s.export_name });
        
        zgui.spacing();

        zgui.textUnformatted("Output Directory (Leaves empty for default zig-out/bin):");
        zgui.setNextItemWidth(360);
        _ = zgui.inputText("##outpath", .{ .buf = &s.export_path });
        zgui.sameLine(.{});
        if (zgui.button("Browse...", .{ .w = 90, .h = 0 })) {
            // Seed the browser path with whatever is currently typed,
            // or the current working directory as a reasonable default.
            seedFolderBrowserPath();
            s.show_folder_browser = true;
            s.folder_browser_needs_refresh = true;
            // Close the export modal so we can show the browser on top of it.
            // The folder browser will reopen the export modal when it closes.
            zgui.closeCurrentPopup();
        }

        zgui.spacing();

        zgui.textUnformatted("Optimization Mode (Release):");
        if (zgui.radioButton("Debug (Fat & Slow)", .{ .active = s.export_mode == 0 })) s.export_mode = 0;
        if (zgui.radioButton("ReleaseFast (Production)", .{ .active = s.export_mode == 1 })) s.export_mode = 1;
        if (zgui.radioButton("ReleaseSmall (Smallest Size)", .{ .active = s.export_mode == 2 })) s.export_mode = 2;

        zgui.spacing();

        zgui.textUnformatted("Target Build Platform:");
        if (zgui.radioButton("Windows (Native)", .{ .active = s.export_os == 0 })) s.export_os = 0;
        zgui.beginDisabled(.{ .disabled = true });
        if (zgui.radioButton("Linux (Requires compiled C headers)", .{ .active = s.export_os == 1 })) s.export_os = 1;
        zgui.endDisabled();
        
        zgui.separator();
        
        if (zgui.button("Cancel", .{ .w = 110, .h = 30 })) {
            zgui.closeCurrentPopup();
        }
        zgui.sameLine(.{});
        zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
        zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        if (zgui.button("Build Project!", .{ .w = 110, .h = 30 })) {
            // Spawn the builder thread
            _ = std.Thread.spawn(.{}, runExportThread, .{}) catch unreachable;
            zgui.closeCurrentPopup();
        }
        zgui.popStyleColor(.{ .count = 2 });

        zgui.endPopup();
    }
}

// ─── Folder browser ─────────────────────────────────────────────────────
// A simple ImGui-based directory picker used by the export dialog so the
// user doesn't have to type an absolute path by hand.

const MAX_BROWSER_ENTRIES: usize = 512;
const MAX_BROWSER_NAME: usize = 255;

var folder_entries_names: [MAX_BROWSER_ENTRIES][MAX_BROWSER_NAME + 1]u8 = undefined;
var folder_entries_lens: [MAX_BROWSER_ENTRIES]usize = undefined;
var folder_entries_count: usize = 0;

fn cStrLen(buf: []const u8) usize {
    var n: usize = 0;
    while (n < buf.len and buf[n] != 0) : (n += 1) {}
    return n;
}

fn seedFolderBrowserPath() void {
    var s = getState();
    const ep_len = cStrLen(&s.export_path);
    if (ep_len > 0) {
        @memset(&s.folder_browser_path, 0);
        const copy_len = @min(ep_len, s.folder_browser_path.len - 1);
        @memcpy(s.folder_browser_path[0..copy_len], s.export_path[0..copy_len]);
        return;
    }
    // Fall back to current working directory.
    var tmp: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fs.cwd().realpath(".", &tmp)) |cwd| {
        @memset(&s.folder_browser_path, 0);
        const copy_len = @min(cwd.len, s.folder_browser_path.len - 1);
        @memcpy(s.folder_browser_path[0..copy_len], cwd[0..copy_len]);
    } else |_| {
        @memset(&s.folder_browser_path, 0);
    }
}

fn refreshFolderEntries() void {
    const s = getState();
    folder_entries_count = 0;

    const path_len = cStrLen(&s.folder_browser_path);
    if (path_len == 0) return;
    const path = s.folder_browser_path[0..path_len];

    if (!std.fs.path.isAbsolute(path)) return;

    var dir = std.fs.openDirAbsolute(path, .{ .iterate = true }) catch |err| {
        std.log.warn("Folder browser: could not open '{s}': {}", .{ path, err });
        return;
    };
    defer dir.close();

    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if (folder_entries_count >= MAX_BROWSER_ENTRIES) break;
        if (entry.kind != .directory) continue;
        if (entry.name.len == 0) continue;
        if (entry.name[0] == '.') continue; // skip hidden

        const n = @min(entry.name.len, MAX_BROWSER_NAME);
        @memcpy(folder_entries_names[folder_entries_count][0..n], entry.name[0..n]);
        folder_entries_names[folder_entries_count][n] = 0;
        folder_entries_lens[folder_entries_count] = n;
        folder_entries_count += 1;
    }
}

fn enterFolder(name: []const u8) void {
    var s = getState();
    const cur_len = cStrLen(&s.folder_browser_path);
    const sep = std.fs.path.sep;

    var new_len: usize = cur_len;
    if (new_len > 0 and s.folder_browser_path[new_len - 1] != sep) {
        if (new_len + 1 >= s.folder_browser_path.len) return;
        s.folder_browser_path[new_len] = sep;
        new_len += 1;
    }
    const room = s.folder_browser_path.len - 1 - new_len;
    const take = @min(name.len, room);
    @memcpy(s.folder_browser_path[new_len .. new_len + take], name[0..take]);
    new_len += take;
    s.folder_browser_path[new_len] = 0;
    var i: usize = new_len + 1;
    while (i < s.folder_browser_path.len) : (i += 1) s.folder_browser_path[i] = 0;
}

fn goUpFolder() void {
    var s = getState();
    const cur_len = cStrLen(&s.folder_browser_path);
    if (cur_len == 0) return;
    const cur = s.folder_browser_path[0..cur_len];
    const parent = std.fs.path.dirname(cur) orelse return;
    // dirname returns a slice of `cur`, so copy it out before mutating.
    var tmp: [512]u8 = undefined;
    const plen = @min(parent.len, tmp.len);
    @memcpy(tmp[0..plen], parent[0..plen]);

    @memset(&s.folder_browser_path, 0);
    @memcpy(s.folder_browser_path[0..plen], tmp[0..plen]);
}

fn closeFolderBrowser(accept: bool) void {
    var s = getState();
    const target = s.folder_browser_target;
    if (accept) {
        const path_len = cStrLen(&s.folder_browser_path);
        switch (target) {
            .export_path => {
                const copy_len = @min(path_len, s.export_path.len - 1);
                @memset(&s.export_path, 0);
                @memcpy(s.export_path[0..copy_len], s.folder_browser_path[0..copy_len]);
            },
            .new_project_parent => {
                const copy_len = @min(path_len, s.launcher_new_project_parent.len - 1);
                @memset(&s.launcher_new_project_parent, 0);
                @memcpy(
                    s.launcher_new_project_parent[0..copy_len],
                    s.folder_browser_path[0..copy_len],
                );
            },
            .open_project => {
                if (path_len > 0) {
                    launcher.addProjectAndOpen(s.folder_browser_path[0..path_len]);
                }
            },
        }
    }
    s.show_folder_browser = false;
    s.folder_browser_initialized = false;

    // Reopen whichever parent modal launched the browser.
    switch (target) {
        .export_path => s.show_export_modal = true,
        .new_project_parent => s.launcher_show_new_modal = true,
        .open_project => {},
    }
    s.folder_browser_target = .export_path;
}

pub fn drawFolderBrowser() void {
    var s = getState();

    if (s.show_folder_browser and !s.folder_browser_initialized) {
        zgui.openPopup("Select Output Folder", .{});
        s.folder_browser_initialized = true;
    }

    var is_open: bool = true;
    if (zgui.beginPopupModal("Select Output Folder", .{
        .popen = &is_open,
        .flags = .{ .always_auto_resize = false },
    })) {
        defer zgui.endPopup();

        if (s.folder_browser_needs_refresh) {
            refreshFolderEntries();
            s.folder_browser_needs_refresh = false;
        }

        const prompt: [:0]const u8 = switch (s.folder_browser_target) {
            .export_path => "Pick a folder for the exported build",
            .new_project_parent => "Pick the parent directory for the new project",
            .open_project => "Pick a folder containing project.json",
        };
        zgui.textColored(theme.accent_teal, "{s}", .{prompt});
        zgui.separator();

        zgui.textUnformatted("Current path:");
        zgui.setNextItemWidth(560);
        if (zgui.inputText("##browserpath", .{ .buf = &s.folder_browser_path })) {
            s.folder_browser_needs_refresh = true;
        }

        if (zgui.button("^ Up", .{ .w = 80, .h = 24 })) {
            goUpFolder();
            s.folder_browser_needs_refresh = true;
        }
        zgui.sameLine(.{});
        if (zgui.button("Refresh", .{ .w = 90, .h = 24 })) {
            s.folder_browser_needs_refresh = true;
        }
        zgui.sameLine(.{});
        if (zgui.button("Home", .{ .w = 70, .h = 24 })) {
            const maybe_home: ?[]u8 = blk: {
                if (std.process.getEnvVarOwned(std.heap.page_allocator, "HOME")) |h| {
                    break :blk h;
                } else |_| {}
                if (std.process.getEnvVarOwned(std.heap.page_allocator, "USERPROFILE")) |h| {
                    break :blk h;
                } else |_| {}
                break :blk null;
            };
            if (maybe_home) |h| {
                defer std.heap.page_allocator.free(h);
                @memset(&s.folder_browser_path, 0);
                const copy_len = @min(h.len, s.folder_browser_path.len - 1);
                @memcpy(s.folder_browser_path[0..copy_len], h[0..copy_len]);
                s.folder_browser_needs_refresh = true;
            }
        }

        zgui.separator();

        _ = zgui.beginChild("##folderlist", .{
            .w = 560,
            .h = 320,
            .child_flags = .{ .border = true },
        });

        var i: usize = 0;
        while (i < folder_entries_count) : (i += 1) {
            const n = folder_entries_lens[i];
            const name_slice = folder_entries_names[i][0..n];

            var label_buf: [MAX_BROWSER_NAME + 16]u8 = undefined;
            const label = std.fmt.bufPrintZ(&label_buf, "[DIR] {s}", .{name_slice}) catch continue;
            if (zgui.selectable(label, .{})) {
                enterFolder(name_slice);
                s.folder_browser_needs_refresh = true;
            }
        }

        if (folder_entries_count == 0) {
            zgui.textColored(theme.text_secondary, "  (no subfolders, or the path is invalid)", .{});
        }

        zgui.endChild();

        zgui.separator();

        if (zgui.button("Cancel", .{ .w = 110, .h = 30 })) {
            closeFolderBrowser(false);
            zgui.closeCurrentPopup();
        }
        zgui.sameLine(.{});
        zgui.pushStyleColor4f(.{ .idx = .button, .c = theme.accent_teal });
        zgui.pushStyleColor4f(.{ .idx = .text, .c = theme.text_on_accent });
        if (zgui.button("Select This Folder", .{ .w = 170, .h = 30 })) {
            closeFolderBrowser(true);
            zgui.closeCurrentPopup();
        }
        zgui.popStyleColor(.{ .count = 2 });

        if (!is_open) {
            closeFolderBrowser(false);
        }
    }
}
