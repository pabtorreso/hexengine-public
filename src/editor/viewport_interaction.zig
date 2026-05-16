const std = @import("std");
const rl = @import("../rl.zig").c;
const editor_state = @import("state.zig");
const math = @import("../core/math.zig");
const gizmos = @import("gizmos.zig");
const ViewportState = @import("viewport_state.zig").ViewportState;
const TransformState = @import("viewport_state.zig").TransformState;
const world_mod = @import("../scene/world.zig");
const selection = @import("selection.zig");
const commands = @import("commands.zig");
const asset_drop = @import("asset_drop.zig");

// Tool indices in editor_state.current.tool
const TOOL_SELECT: i32 = 0;
const TOOL_MOVE: i32 = 1;
const TOOL_ROTATE: i32 = 2;
const TOOL_SCALE: i32 = 3;

// Mode IDs used by ViewportState.active_gizmo_mode (kept as plain u8 to
// avoid import cycles).
const MODE_TRANSLATE: u8 = 0;
const MODE_ROTATE: u8 = 1;
const MODE_SCALE: u8 = 2;

/// Pick test thickness for translate/scale axis hit boxes (world units, at
/// gizmo_scale == 1.0; actual thickness scales with the gizmo).
const axis_pick_thickness: f32 = 0.12;
/// Half-size of the tight pick box around each scale cube handle. Slightly
/// larger than axis_pick_thickness so that when the click lands on the cube
/// region of the axis, scale wins the distance comparison against translate.
const scale_handle_pick_half: f32 = 0.16;
/// Pick tolerance for rotation rings (world units, in plane distance from ring).
const ring_pick_tolerance: f32 = 0.18;

/// Reference view-space depth at which the gizmo renders at its base size
/// (scale factor == 1). Closer than this shrinks the gizmo, farther enlarges
/// it — that keeps its on-screen footprint roughly constant.
const gizmo_reference_depth: f32 = 10.0;
const gizmo_min_scale: f32 = 0.25;

/// Compute the view-space constant size factor for the gizmo at `pos`. In
/// perspective mode this is proportional to the camera→object depth along
/// the view forward; in orthographic mode it tracks `ortho_size` so zooming
/// the ortho view also resizes the gizmo.
fn computeGizmoScale(viewport: *ViewportState, pos: rl.Vector3) f32 {
    if (viewport.is_ortho) {
        return @max(gizmo_min_scale, viewport.ortho_size / 15.0);
    }
    const cam = viewport.getCamera3D();
    var fwd = rl.Vector3{
        .x = cam.target.x - cam.position.x,
        .y = cam.target.y - cam.position.y,
        .z = cam.target.z - cam.position.z,
    };
    const flen = @sqrt(fwd.x * fwd.x + fwd.y * fwd.y + fwd.z * fwd.z);
    if (flen < 0.0001) return 1.0;
    fwd.x /= flen;
    fwd.y /= flen;
    fwd.z /= flen;
    const dx = pos.x - cam.position.x;
    const dy = pos.y - cam.position.y;
    const dz = pos.z - cam.position.z;
    const depth = @abs(dx * fwd.x + dy * fwd.y + dz * fwd.z);
    return @max(gizmo_min_scale, depth / gizmo_reference_depth);
}

/// Convert the current tool index into a gizmo Mode. Returns null when the
/// active tool is "Select" — the Select tool draws all three gizmos at once.
pub fn currentGizmoMode() ?gizmos.Mode {
    return switch (editor_state.current.tool) {
        TOOL_MOVE => gizmos.Mode.translate,
        TOOL_ROTATE => gizmos.Mode.rotate,
        TOOL_SCALE => gizmos.Mode.scale,
        else => null,
    };
}

fn modeId(mode: gizmos.Mode) u8 {
    return switch (mode) {
        .translate => MODE_TRANSLATE,
        .rotate => MODE_ROTATE,
        .scale => MODE_SCALE,
    };
}

fn modeFromId(id: u8) gizmos.Mode {
    return switch (id) {
        MODE_TRANSLATE => .translate,
        MODE_ROTATE => .rotate,
        MODE_SCALE => .scale,
        else => .translate,
    };
}

/// Main viewport interaction update — call once per frame from the main loop.
/// Handles object picking, gizmo hover highlight, and gizmo / body drag.
pub fn update(viewport: *ViewportState) void {
    const s = &editor_state.current;

    // Pending asset drop hijacks LMB on the viewport so that selection
    // / rect-drag don't fire on the placement event.  We accept the drop
    // on either:
    //   * a fresh LMB press over the viewport (two-step click flow), or
    //   * an LMB release over the viewport (true drag flow: the user
    //     pressed on a file row in the File Browser and dragged the mouse
    //     into the viewport without releasing).
    // Camera nav (RMB / MMB) still works because that is handled in
    // viewport_state, not here. Cancel is reserved for ESC (main.zig).
    if (asset_drop.isArmed()) {
        if (s.viewport_hovered) {
            const trigger = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) or
                rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT);
            if (trigger) {
                if (computeMouseRay(viewport)) |ray| executePendingDrop(ray);
            }
        }
        return;
    }

    const sel_entity = selection.primaryEntity();
    const has_sel = sel_entity != null;

    if (has_sel) {
        if (selection.getCenter()) |pos| {
            viewport.gizmo_scale = computeGizmoScale(viewport, pos);
        }
    }

    if (!s.viewport_hovered) {
        cancelDrag(viewport);
        return;
    }

    if (viewport.is_looking or viewport.is_orbiting or viewport.hovered_view_gizmo) {
        cancelDrag(viewport);
        return;
    }

    const maybe_ray = computeMouseRay(viewport);
    if (maybe_ray == null) {
        clearHover(viewport);
        return;
    }
    const ray = maybe_ray.?;

    const mouse_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT);
    const mouse_pressed = rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT);

    // ── Drag in progress ───────────────────────────────────────────────────
    if (rect_selecting) {
        rect_end = localMousePos(viewport);
        if (!mouse_down) {
            finishRectSelection(viewport);
        }
        return;
    }
    if (viewport.is_dragging) {
        if (mouse_down) { applyGizmoDrag(viewport, ray); } else { endDrag(viewport); }
        return;
    }
    if (viewport.is_face_dragging) {
        if (mouse_down) { applyFaceDrag(viewport, ray); } else { endDrag(viewport); }
        return;
    }
    if (viewport.is_body_dragging) {
        if (mouse_down) { applyBodyDrag(viewport, ray); } else { endDrag(viewport); }
        return;
    }

    // ── Hover highlight ────────────────────────────────────────────────────
    var hovered_mode: ?u8 = null;
    var hovered_axis: ?u8 = null;
    var gizmo_dist: f32 = std.math.floatMax(f32);
    var hovered_face: ?u8 = null;
    var face_dist: f32 = std.math.floatMax(f32);

    if (has_sel) {
        // Face scale handles only make sense for a single selected entity —
        // they edit that mesh's extents directly. Skip in multi-select so the
        // shared gizmo stays clickable.
        if (selection.count() == 1) {
            const e = sel_entity.?;
            if (world_mod.getTransform(e)) |tf| {
                if (world_mod.getMesh(e) != null) {
                    if (pickFaceHandleECS(ray, tf)) |fh| {
                        hovered_face = fh.handle;
                        face_dist = fh.distance;
                    }
                }
            }
        }

        if (selection.getCenter()) |pos| {
            const gs = viewport.gizmo_scale;

            if (s.tool == TOOL_SELECT) {
                if (pickAnyGizmo(ray, pos, gs)) |r| {
                    hovered_mode = r.mode_id;
                    hovered_axis = r.axis;
                    gizmo_dist = r.distance;
                }
            } else if (currentGizmoMode()) |mode| {
                if (pickGizmoAxis(ray, mode, pos, gs)) |h| {
                    hovered_mode = modeId(mode);
                    hovered_axis = h.axis;
                    gizmo_dist = h.distance;
                }
            }
        }
    }

    if (hovered_face != null and face_dist <= gizmo_dist) {
        viewport.active_face_handle = hovered_face;
        viewport.active_gizmo_mode = null;
        viewport.active_gizmo_axis = null;
    } else if (hovered_mode != null) {
        viewport.active_face_handle = null;
        viewport.active_gizmo_mode = hovered_mode;
        viewport.active_gizmo_axis = if (hovered_axis) |a| @as(usize, a) else null;
    } else {
        viewport.active_face_handle = null;
        viewport.active_gizmo_mode = null;
        viewport.active_gizmo_axis = null;
    }

    if (!mouse_pressed) return;

    // ── Click handling: face handle > gizmo > body > deselect ─────────────
    if (has_sel and viewport.active_face_handle != null) {
        startFaceDrag(viewport, sel_entity.?, viewport.active_face_handle.?, ray);
        return;
    }
    if (has_sel and hovered_mode != null and hovered_axis != null) {
        startGizmoDrag(viewport, sel_entity.?, modeFromId(hovered_mode.?), hovered_axis.?, ray);
        return;
    }

    // Try to pick any entity body.
    if (raycastScene(ray)) |hit_entity| {
        const ctrl = rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL);
        if (ctrl) {
            selection.toggle(hit_entity);
        } else {
            // Clicking an entity that's already part of a multi-selection
            // keeps the group intact so the drag moves all of them together.
            // Otherwise the click selects that single entity.
            if (!(selection.contains(hit_entity) and selection.count() > 1)) {
                selection.selectOnly(hit_entity);
            }
            if (s.tool == TOOL_SELECT or s.tool == TOOL_MOVE) {
                startBodyDrag(viewport, hit_entity, ray);
            }
        }
        return;
    }

    // Clicked empty space — start rectangle selection (Ctrl+drag or plain drag)
    {
        const ctrl = rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL);
        if (!ctrl) selection.clear();
        startRectSelection(viewport);
    }
}

fn clearHover(viewport: *ViewportState) void {
    viewport.active_gizmo_axis = null;
    viewport.active_gizmo_mode = null;
    viewport.active_face_handle = null;
}

// ── Asset drop execution ────────────────────────────────────────────────────

/// Execute a pending asset drop using the current mouse position to build
/// the ray.  Used by the ImGui drag-drop target callback (it knows the user
/// just released over the viewport, but not the world-space hit point).
pub fn dropAtCursor(viewport: *ViewportState) void {
    if (computeMouseRay(viewport)) |ray| executePendingDrop(ray);
}

fn executePendingDrop(ray: rl.Ray) void {
    const payload = asset_drop.take() orelse return;
    const rel_path = payload.relPath();
    if (rel_path.len == 0) return;

    switch (payload.kind) {
        .mesh => {
            // Drop on the Y=0 plane (below the camera).  Fall back to the
            // origin if the camera is looking at the sky.
            const plane_p = rl.Vector3{ .x = 0, .y = 0, .z = 0 };
            const plane_n = rl.Vector3{ .x = 0, .y = 1, .z = 0 };
            const hit_pt = math.rayPlaneIntersect(ray.position, ray.direction, plane_p, plane_n) orelse rl.Vector3{ .x = 0, .y = 0, .z = 0 };

            // Friendly entity name = file basename without extension.
            const basename = std.fs.path.basename(rel_path);
            const dot = std.mem.lastIndexOfScalar(u8, basename, '.');
            const name = if (dot) |d| basename[0..d] else basename;

            const e = world_mod.createMeshAsset(name, rel_path, .{ hit_pt.x, hit_pt.y, hit_pt.z });
            commands.recordCreate(e);
            selection.selectOnly(e);
            editor_state.current.scene_dirty = true;
            std.log.info("asset_drop: spawned '{s}' from {s}", .{ name, rel_path });
        },
        .texture => {
            // Apply to the entity under the cursor; fall back to the primary
            // selection so dropping into empty space still does something
            // sensible when the user already has an object selected.
            const target_e: ?world_mod.Entity = blk: {
                if (raycastScene(ray)) |hit| break :blk hit;
                break :blk selection.primaryEntity();
            };
            if (target_e) |e| {
                const has_renderable = world_mod.getMeshAsset(e) != null or world_mod.getMesh(e) != null;
                if (has_renderable) {
                    const before = commands.snapshotEntity(e);
                    _ = world_mod.setMaterialTexture(e, rel_path);
                    const after = commands.snapshotEntity(e);
                    commands.recordEntitySnapshotChange(e, before, after);
                    selection.selectOnly(e);
                    editor_state.current.scene_dirty = true;
                    std.log.info("asset_drop: applied texture {s} to entity", .{rel_path});
                } else {
                    std.log.warn("asset_drop: target entity has no mesh / mesh asset — texture ignored", .{});
                }
            } else {
                std.log.warn("asset_drop: no target entity for texture drop", .{});
            }
        },
    }
}

// ── Mouse ray ────────────────────────────────────────────────────────────────

fn computeMouseRay(viewport: *ViewportState) ?rl.Ray {
    const raw = rl.GetMousePosition();
    const local = rl.Vector2{
        .x = raw.x - viewport.screen_origin.x,
        .y = raw.y - viewport.screen_origin.y,
    };
    if (local.x < 0 or local.y < 0 or local.x > viewport.size.x or local.y > viewport.size.y) {
        return null;
    }
    const cam = viewport.getCamera3D();
    const w: c_int = @intFromFloat(@max(1.0, viewport.size.x));
    const h: c_int = @intFromFloat(@max(1.0, viewport.size.y));
    return rl.GetScreenToWorldRayEx(local, cam, w, h);
}

// ── Scene picking ────────────────────────────────────────────────────────────

fn raycastScene(ray: rl.Ray) ?world_mod.Entity {
    var buf: [1024]world_mod.Entity = undefined;
    const ents = world_mod.collectTransformed(&buf);
    var best_entity: ?world_mod.Entity = null;
    var best_dist: f32 = std.math.floatMax(f32);
    for (ents) |e| {
        const t = world_mod.getTransform(e) orelse continue;
        if (world_mod.getMesh(e) == null and world_mod.getMeshAsset(e) == null) continue;
        const half = rl.Vector3{ .x = t.scale[0] * 0.5, .y = t.scale[1] * 0.5, .z = t.scale[2] * 0.5 };
        const box = rl.BoundingBox{
            .min = .{ .x = t.position[0] - half.x, .y = t.position[1] - half.y, .z = t.position[2] - half.z },
            .max = .{ .x = t.position[0] + half.x, .y = t.position[1] + half.y, .z = t.position[2] + half.z },
        };
        const col = rl.GetRayCollisionBox(ray, box);
        if (col.hit and col.distance < best_dist) {
            best_dist = col.distance;
            best_entity = e;
        }
    }
    return best_entity;
}

// ── Gizmo axis picking ───────────────────────────────────────────────────────

const PickResult = struct { mode_id: u8, axis: u8, distance: f32 };

/// Try every gizmo mode and return the closest axis hit (used in Select tool).
fn pickAnyGizmo(ray: rl.Ray, pos: rl.Vector3, gs: f32) ?PickResult {
    var best: ?PickResult = null;

    if (pickLinearAxisDetailed(ray, pos, (gizmos.axis_len + gizmos.arrow_len) * gs, gs)) |hit| {
        best = .{ .mode_id = MODE_TRANSLATE, .axis = hit.axis, .distance = hit.distance };
    }
    if (pickRotationRingDetailed(ray, pos, gs)) |hit| {
        if (best == null or hit.distance < best.?.distance) {
            best = .{ .mode_id = MODE_ROTATE, .axis = hit.axis, .distance = hit.distance };
        }
    }
    // Scale picking in Select mode uses a tight box around the cube handle
    // only — the shaft is left to the translate gizmo, so the two no longer
    // fight for the same click.
    if (pickScaleHandleDetailed(ray, pos, gs)) |hit| {
        if (best == null or hit.distance < best.?.distance) {
            best = .{ .mode_id = MODE_SCALE, .axis = hit.axis, .distance = hit.distance };
        }
    }

    return best;
}

fn pickGizmoAxis(ray: rl.Ray, mode: gizmos.Mode, pos: rl.Vector3, gs: f32) ?AxisHit {
    return switch (mode) {
        .translate => pickLinearAxisDetailed(ray, pos, (gizmos.axis_len + gizmos.arrow_len) * gs, gs),
        .scale => pickLinearAxisDetailed(ray, pos, (gizmos.scale_dist + gizmos.scale_size) * gs, gs),
        .rotate => pickRotationRingDetailed(ray, pos, gs),
    };
}

const AxisHit = struct { axis: u8, distance: f32 };

fn pickLinearAxisDetailed(ray: rl.Ray, pos: rl.Vector3, length: f32, gs: f32) ?AxisHit {
    var best: ?AxisHit = null;
    const t = axis_pick_thickness * gs;

    const boxes = [3]rl.BoundingBox{
        .{
            .min = .{ .x = pos.x, .y = pos.y - t, .z = pos.z - t },
            .max = .{ .x = pos.x + length, .y = pos.y + t, .z = pos.z + t },
        },
        .{
            .min = .{ .x = pos.x - t, .y = pos.y, .z = pos.z - t },
            .max = .{ .x = pos.x + t, .y = pos.y + length, .z = pos.z + t },
        },
        .{
            .min = .{ .x = pos.x - t, .y = pos.y - t, .z = pos.z },
            .max = .{ .x = pos.x + t, .y = pos.y + t, .z = pos.z + length },
        },
    };

    for (boxes, 0..) |box, i| {
        const hit = rl.GetRayCollisionBox(ray, box);
        if (hit.hit) {
            if (best == null or hit.distance < best.?.distance) {
                best = .{ .axis = @intCast(i), .distance = hit.distance };
            }
        }
    }
    return best;
}

/// Tight pick box around each scale cube handle (one per axis). Used by the
/// Select tool so the cube handle is pickable without fighting the translate
/// axis that runs through the same region.
fn pickScaleHandleDetailed(ray: rl.Ray, pos: rl.Vector3, gs: f32) ?AxisHit {
    var best: ?AxisHit = null;
    const r = scale_handle_pick_half * gs;
    const d = gizmos.scale_dist * gs;

    const centers = [3]rl.Vector3{
        .{ .x = pos.x + d, .y = pos.y, .z = pos.z },
        .{ .x = pos.x, .y = pos.y + d, .z = pos.z },
        .{ .x = pos.x, .y = pos.y, .z = pos.z + d },
    };

    for (centers, 0..) |c, i| {
        const box = rl.BoundingBox{
            .min = .{ .x = c.x - r, .y = c.y - r, .z = c.z - r },
            .max = .{ .x = c.x + r, .y = c.y + r, .z = c.z + r },
        };
        const hit = rl.GetRayCollisionBox(ray, box);
        if (hit.hit) {
            if (best == null or hit.distance < best.?.distance) {
                best = .{ .axis = @intCast(i), .distance = hit.distance };
            }
        }
    }
    return best;
}

fn pickRotationRingDetailed(ray: rl.Ray, pos: rl.Vector3, gs: f32) ?AxisHit {
    var best: ?AxisHit = null;

    const normals = [3]rl.Vector3{
        .{ .x = 1, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
        .{ .x = 0, .y = 0, .z = 1 },
    };

    const ring_radius = gizmos.ring_rad * gs;
    const tolerance = ring_pick_tolerance * gs;

    for (normals, 0..) |n, i| {
        const hit_opt = math.rayPlaneIntersect(ray.position, ray.direction, pos, n);
        if (hit_opt == null) continue;
        const hit = hit_opt.?;
        const dx = hit.x - pos.x;
        const dy = hit.y - pos.y;
        const dz = hit.z - pos.z;
        const radial = @sqrt(dx * dx + dy * dy + dz * dz);
        if (@abs(radial - ring_radius) > tolerance) continue;

        const ddx = hit.x - ray.position.x;
        const ddy = hit.y - ray.position.y;
        const ddz = hit.z - ray.position.z;
        const ray_dist = @sqrt(ddx * ddx + ddy * ddy + ddz * ddz);

        if (best == null or ray_dist < best.?.distance) {
            best = .{ .axis = @intCast(i), .distance = ray_dist };
        }
    }
    return best;
}

// ── Gizmo drag lifecycle ─────────────────────────────────────────────

/// Entity being dragged (primary — gizmo is anchored to this one).
var drag_entity: ?world_mod.Entity = null;

/// Multi-entity drag: snapshots of all selected entities at drag start.
const MAX_MULTI_DRAG: usize = 128;
var multi_drag_entities: [MAX_MULTI_DRAG]world_mod.Entity = undefined;
var multi_drag_starts: [MAX_MULTI_DRAG]commands.TransformSnapshot = undefined;
var multi_drag_count: usize = 0;

/// Snapshot transforms of all selected entities for multi-drag.
fn snapshotSelected() void {
    const sel_items = selection.items();
    multi_drag_count = @min(sel_items.len, MAX_MULTI_DRAG);
    for (sel_items[0..multi_drag_count], 0..) |e, i| {
        multi_drag_entities[i] = e;
        if (world_mod.getTransform(e)) |tf| {
            multi_drag_starts[i] = .{ .position = tf.position, .rotation = tf.rotation, .scale = tf.scale };
        } else {
            multi_drag_starts[i] = .{};
        }
    }
}

fn startGizmoDrag(
    viewport: *ViewportState,
    entity: world_mod.Entity,
    mode: gizmos.Mode,
    axis: u8,
    ray: rl.Ray,
) void {
    const tf = world_mod.getTransform(entity) orelse return;
    const pivot = selection.getCenter() orelse return;
    const start = TransformState{
        .position = .{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] },
        .rotation = .{ .x = tf.rotation[0], .y = tf.rotation[1], .z = tf.rotation[2] },
        .scale = .{ .x = tf.scale[0], .y = tf.scale[1], .z = tf.scale[2] },
    };

    var ref: f32 = 0;
    var ok = false;
    switch (mode) {
        .translate, .scale => {
            if (math.closestPointOnLineFromRay(pivot, axisDir(axis), ray.position, ray.direction)) |t| {
                ref = t;
                ok = true;
            }
        },
        .rotate => {
            if (computeAngleOnRing(ray, pivot, axis)) |a| {
                ref = a;
                ok = true;
            }
        },
    }
    if (!ok) return;

    drag_entity = entity;
    snapshotSelected();
    viewport.is_dragging = true;
    viewport.active_gizmo_axis = @as(usize, axis);
    viewport.active_gizmo_mode = modeId(mode);
    viewport.interaction_start_state = start;
    viewport.interaction_start_pivot = pivot;
    viewport.initial_hit_point = .{ .x = ref, .y = 0, .z = 0 };
}

fn applyGizmoDrag(viewport: *ViewportState, ray: rl.Ray) void {
    if (drag_entity == null) return;
    const axis_usize = viewport.active_gizmo_axis orelse return;
    const mode_id = viewport.active_gizmo_mode orelse return;
    const mode = modeFromId(mode_id);
    const ref = viewport.initial_hit_point.x;
    const pivot = viewport.interaction_start_pivot;
    const axis: u8 = @intCast(axis_usize);

    switch (mode) {
        .translate => {
            if (math.closestPointOnLineFromRay(pivot, axisDir(axis), ray.position, ray.direction)) |t| {
                applyTranslateDeltaToAll(viewport, axis_usize, t - ref);
            }
        },
        .scale => {
            if (math.closestPointOnLineFromRay(pivot, axisDir(axis), ray.position, ray.direction)) |t| {
                applyScaleDeltaToAll(viewport, axis_usize, t - ref);
            }
        },
        .rotate => {
            if (computeAngleOnRing(ray, pivot, axis)) |angle_now| {
                var delta_rad = angle_now - ref;
                while (delta_rad > std.math.pi) delta_rad -= 2.0 * std.math.pi;
                while (delta_rad < -std.math.pi) delta_rad += 2.0 * std.math.pi;
                applyRotateDeltaToAll(viewport, axis_usize, delta_rad, pivot);
            }
        },
    }
}

/// Apply a translate delta along `axis` to every selected entity. Snapping
/// is computed off the primary entity once so the cluster moves rigidly.
fn applyTranslateDeltaToAll(viewport: *ViewportState, axis: usize, raw_delta: f32) void {
    const primary = drag_entity orelse return;
    var snapped_delta: f32 = raw_delta;
    if (viewport.snap_enabled) {
        for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
            if (e == primary) {
                const start_val = snap.position[axis];
                snapped_delta = snapAbs(viewport, start_val + raw_delta) - start_val;
                break;
            }
        }
    }
    for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
        if (world_mod.getTransformMut(e)) |otf| {
            otf.position[axis] = snap.position[axis] + snapped_delta;
        }
    }
}

/// Apply a scale delta along `axis` to every selected entity. Each entity
/// scales from its own start value; positions are not adjusted because the
/// scale gizmo is additive and a multiplicative pivot scale isn't well
/// defined here.
fn applyScaleDeltaToAll(viewport: *ViewportState, axis: usize, delta: f32) void {
    for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
        if (world_mod.getTransformMut(e)) |otf| {
            const start_val = snap.scale[axis];
            otf.scale[axis] = @max(0.01, snapAbs(viewport, start_val + delta));
        }
    }
}

/// Rotate every selected entity by `delta_rad` around the centroid `pivot`
/// on the given axis. Each entity gains the same angular delta and its
/// position is orbited around the pivot.
fn applyRotateDeltaToAll(viewport: *ViewportState, axis: usize, delta_rad: f32, pivot: rl.Vector3) void {
    const delta_deg = delta_rad * (180.0 / std.math.pi);
    const c = @cos(delta_rad);
    const s = @sin(delta_rad);
    for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
        if (world_mod.getTransformMut(e)) |otf| {
            otf.rotation[axis] = snapAbs(viewport, snap.rotation[axis] + delta_deg);

            const dx = snap.position[0] - pivot.x;
            const dy = snap.position[1] - pivot.y;
            const dz = snap.position[2] - pivot.z;
            var nx = dx;
            var ny = dy;
            var nz = dz;
            switch (axis) {
                0 => { // X
                    ny = dy * c - dz * s;
                    nz = dy * s + dz * c;
                },
                1 => { // Y
                    nx = dx * c + dz * s;
                    nz = -dx * s + dz * c;
                },
                2 => { // Z
                    nx = dx * c - dy * s;
                    ny = dx * s + dy * c;
                },
                else => {},
            }
            otf.position[0] = pivot.x + nx;
            otf.position[1] = pivot.y + ny;
            otf.position[2] = pivot.z + nz;
        }
    }
}

// ── Body drag (free move on the camera-facing plane) ────────────────────────

fn startBodyDrag(viewport: *ViewportState, entity: world_mod.Entity, ray: rl.Ray) void {
    const tf = world_mod.getTransform(entity) orelse return;
    const cam = viewport.getCamera3D();
    var fwd = rl.Vector3{
        .x = cam.target.x - cam.position.x,
        .y = cam.target.y - cam.position.y,
        .z = cam.target.z - cam.position.z,
    };
    const flen = @sqrt(fwd.x * fwd.x + fwd.y * fwd.y + fwd.z * fwd.z);
    if (flen < 0.0001) return;
    fwd.x /= flen;
    fwd.y /= flen;
    fwd.z /= flen;

    const pos = rl.Vector3{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] };
    const initial = math.rayPlaneIntersect(ray.position, ray.direction, pos, fwd) orelse return;

    drag_entity = entity;
    snapshotSelected();
    viewport.is_body_dragging = true;
    viewport.body_drag_plane_normal = .{ .x = fwd.x, .y = fwd.y, .z = fwd.z };
    viewport.interaction_start_state = TransformState{
        .position = .{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] },
        .rotation = .{ .x = tf.rotation[0], .y = tf.rotation[1], .z = tf.rotation[2] },
        .scale = .{ .x = tf.scale[0], .y = tf.scale[1], .z = tf.scale[2] },
    };
    viewport.initial_hit_point = .{ .x = initial.x, .y = initial.y, .z = initial.z };
}

fn applyBodyDrag(viewport: *ViewportState, ray: rl.Ray) void {
    const start = viewport.interaction_start_state orelse return;
    const plane_point = rl.Vector3{ .x = start.position.x, .y = start.position.y, .z = start.position.z };
    const normal = rl.Vector3{
        .x = viewport.body_drag_plane_normal.x,
        .y = viewport.body_drag_plane_normal.y,
        .z = viewport.body_drag_plane_normal.z,
    };

    const hit = math.rayPlaneIntersect(ray.position, ray.direction, plane_point, normal) orelse return;

    // Snap the resulting primary position, then derive a single rigid delta
    // that we apply uniformly to every selected entity so the cluster moves
    // together without deforming.
    const sd_x = snapAbs(viewport, start.position.x + hit.x - viewport.initial_hit_point.x) - start.position.x;
    const sd_y = snapAbs(viewport, start.position.y + hit.y - viewport.initial_hit_point.y) - start.position.y;
    const sd_z = snapAbs(viewport, start.position.z + hit.z - viewport.initial_hit_point.z) - start.position.z;

    for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
        if (world_mod.getTransformMut(e)) |otf| {
            otf.position[0] = snap.position[0] + sd_x;
            otf.position[1] = snap.position[1] + sd_y;
            otf.position[2] = snap.position[2] + sd_z;
        }
    }
}

// ── Drag end / cancel ────────────────────────────────────────────────────────

fn endDrag(viewport: *ViewportState) void {
    // Record undo for ALL dragged entities.
    for (multi_drag_entities[0..multi_drag_count], multi_drag_starts[0..multi_drag_count]) |e, snap| {
        if (world_mod.getTransform(e)) |tf| {
            const after = commands.TransformSnapshot{
                .position = tf.position,
                .rotation = tf.rotation,
                .scale = tf.scale,
            };
            commands.recordTransformChange(e, snap, after);
        }
    }
    if (multi_drag_count > 0) {
        editor_state.current.scene_dirty = true;
    }
    drag_entity = null;
    multi_drag_count = 0;
    viewport.is_dragging = false;
    viewport.is_body_dragging = false;
    viewport.is_face_dragging = false;
    viewport.active_gizmo_axis = null;
    viewport.active_gizmo_mode = null;
    viewport.active_face_handle = null;
    viewport.interaction_start_state = null;
}

fn cancelDrag(viewport: *ViewportState) void {
    if (viewport.is_dragging or viewport.is_body_dragging or viewport.is_face_dragging) {
        endDrag(viewport);
    }
    viewport.active_gizmo_axis = null;
    viewport.active_gizmo_mode = null;
    viewport.active_face_handle = null;
}

// ── Face scale handle picking & drag ─────────────────────────────────────────

const FaceHit = struct { handle: u8, distance: f32 };

fn pickFaceHandleECS(ray: rl.Ray, tf: *const world_mod.Transform) ?FaceHit {
    const pos = rl.Vector3{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] };
    const hx = tf.scale[0] * 0.5;
    const hy = tf.scale[1] * 0.5;
    const hz = tf.scale[2] * 0.5;

    const local_centers = [6]rl.Vector3{
        .{ .x = hx, .y = 0, .z = 0 },
        .{ .x = -hx, .y = 0, .z = 0 },
        .{ .x = 0, .y = hy, .z = 0 },
        .{ .x = 0, .y = -hy, .z = 0 },
        .{ .x = 0, .y = 0, .z = hz },
        .{ .x = 0, .y = 0, .z = -hz },
    };

    const pick_r = gizmos.face_handle_radius * 2.0;
    var best: ?FaceHit = null;

    for (local_centers, 0..) |lc, i| {
        const rot = math.rotateByEulerYXZ(lc, tf.rotation[0], tf.rotation[1], tf.rotation[2]);
        const wc = rl.Vector3{ .x = pos.x + rot.x, .y = pos.y + rot.y, .z = pos.z + rot.z };

        const box = rl.BoundingBox{
            .min = .{ .x = wc.x - pick_r, .y = wc.y - pick_r, .z = wc.z - pick_r },
            .max = .{ .x = wc.x + pick_r, .y = wc.y + pick_r, .z = wc.z + pick_r },
        };
        const hit = rl.GetRayCollisionBox(ray, box);
        if (hit.hit) {
            if (best == null or hit.distance < best.?.distance) {
                best = .{ .handle = @intCast(i), .distance = hit.distance };
            }
        }
    }
    return best;
}

fn startFaceDrag(viewport: *ViewportState, entity: world_mod.Entity, handle: u8, ray: rl.Ray) void {
    const tf = world_mod.getTransform(entity) orelse return;
    const pos = rl.Vector3{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] };
    const axis: u8 = handle / 2;

    const local_dir = axisDir(axis);
    const world_dir = math.rotateByEulerYXZ(local_dir, tf.rotation[0], tf.rotation[1], tf.rotation[2]);

    const t = math.closestPointOnLineFromRay(pos, world_dir, ray.position, ray.direction) orelse return;

    drag_entity = entity;
    viewport.is_face_dragging = true;
    viewport.active_face_handle = handle;
    viewport.interaction_start_state = TransformState{
        .position = .{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] },
        .rotation = .{ .x = tf.rotation[0], .y = tf.rotation[1], .z = tf.rotation[2] },
        .scale = .{ .x = tf.scale[0], .y = tf.scale[1], .z = tf.scale[2] },
    };
    viewport.initial_hit_point = .{ .x = t, .y = 0, .z = 0 };
}

fn applyFaceDrag(viewport: *ViewportState, ray: rl.Ray) void {
    const e = drag_entity orelse return;
    const tf = world_mod.getTransformMut(e) orelse return;
    const start = viewport.interaction_start_state orelse return;
    const handle = viewport.active_face_handle orelse return;

    const axis: usize = handle / 2;
    const positive = (handle % 2 == 0);

    const pivot = rl.Vector3{ .x = start.position.x, .y = start.position.y, .z = start.position.z };
    const local_dir = axisDir(@intCast(axis));
    const world_dir = math.rotateByEulerYXZ(local_dir, start.rotation.x, start.rotation.y, start.rotation.z);

    const t = math.closestPointOnLineFromRay(pivot, world_dir, ray.position, ray.direction) orelse return;
    const ref = viewport.initial_hit_point.x;
    const delta = t - ref;

    const old_scale = axisStart(start.scale, axis);
    const new_scale = @max(0.01, snapAbs(viewport, if (positive) old_scale + delta else old_scale - delta));
    tf.scale[axis] = new_scale;

    const scale_change = new_scale - old_scale;
    const pos_shift: f32 = if (positive) scale_change * 0.5 else -scale_change * 0.5;
    tf.position[0] = start.position.x + world_dir.x * pos_shift;
    tf.position[1] = start.position.y + world_dir.y * pos_shift;
    tf.position[2] = start.position.z + world_dir.z * pos_shift;
}

// ── Helpers ──────────────────────────────────────────────────────────────────

fn entityPos(e: world_mod.Entity) ?rl.Vector3 {
    const t = world_mod.getTransform(e) orelse return null;
    return .{ .x = t.position[0], .y = t.position[1], .z = t.position[2] };
}

fn axisDir(axis: u8) rl.Vector3 {
    return switch (axis) {
        0 => .{ .x = 1, .y = 0, .z = 0 },
        1 => .{ .x = 0, .y = 1, .z = 0 },
        2 => .{ .x = 0, .y = 0, .z = 1 },
        else => .{ .x = 0, .y = 0, .z = 0 },
    };
}

fn axisStart(v: math.Vec3, axis: usize) f32 {
    return switch (axis) {
        0 => v.x,
        1 => v.y,
        2 => v.z,
        else => 0,
    };
}


/// Snap an absolute value to the nearest snap_increment when snapping is on.
fn snapAbs(viewport: *ViewportState, value: f32) f32 {
    if (!viewport.snap_enabled) return value;
    const inc = viewport.snap_increment;
    if (inc < 0.0001) return value;
    return @round(value / inc) * inc;
}

/// Returns the angle (radians) of the mouse hit on the rotation plane,
/// measured around the given axis.
fn computeAngleOnRing(ray: rl.Ray, pos: rl.Vector3, axis: u8) ?f32 {
    const normal = axisDir(axis);
    const hit_opt = math.rayPlaneIntersect(ray.position, ray.direction, pos, normal);
    if (hit_opt == null) return null;
    const hit = hit_opt.?;

    // In-plane orthogonal basis (u, v) for each axis. (u × v = normal, right-handed.)
    const u: rl.Vector3 = switch (axis) {
        0 => .{ .x = 0, .y = 1, .z = 0 },
        1 => .{ .x = 0, .y = 0, .z = 1 },
        2 => .{ .x = 1, .y = 0, .z = 0 },
        else => .{ .x = 1, .y = 0, .z = 0 },
    };
    const v: rl.Vector3 = switch (axis) {
        0 => .{ .x = 0, .y = 0, .z = 1 },
        1 => .{ .x = 1, .y = 0, .z = 0 },
        2 => .{ .x = 0, .y = 1, .z = 0 },
        else => .{ .x = 0, .y = 1, .z = 0 },
    };

    const d = rl.Vector3{ .x = hit.x - pos.x, .y = hit.y - pos.y, .z = hit.z - pos.z };
    const du = d.x * u.x + d.y * u.y + d.z * u.z;
    const dv = d.x * v.x + d.y * v.y + d.z * v.z;
    return std.math.atan2(dv, du);
}

// ── Rectangle selection ───────────────────────────────────────────────

var rect_selecting: bool = false;
var rect_start: rl.Vector2 = .{ .x = 0, .y = 0 };
var rect_end: rl.Vector2 = .{ .x = 0, .y = 0 };
var rect_ctrl_held: bool = false;

fn localMousePos(viewport: *ViewportState) rl.Vector2 {
    const raw = rl.GetMousePosition();
    return .{
        .x = raw.x - viewport.screen_origin.x,
        .y = raw.y - viewport.screen_origin.y,
    };
}

fn startRectSelection(viewport: *ViewportState) void {
    rect_selecting = true;
    rect_start = localMousePos(viewport);
    rect_end = rect_start;
    rect_ctrl_held = rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL);
}

fn finishRectSelection(viewport: *ViewportState) void {
    rect_selecting = false;

    // Build the normalized rectangle (min/max).
    const min_x = @min(rect_start.x, rect_end.x);
    const max_x = @max(rect_start.x, rect_end.x);
    const min_y = @min(rect_start.y, rect_end.y);
    const max_y = @max(rect_start.y, rect_end.y);

    // If the rect is too small, treat as a click (already handled).
    if ((max_x - min_x) < 3.0 and (max_y - min_y) < 3.0) return;

    const cam = viewport.getCamera3D();
    const vp_w = viewport.size.x;
    const vp_h = viewport.size.y;

    // Project every entity and check if its screen pos is inside the rect.
    var buf: [1024]world_mod.Entity = undefined;
    const ents = world_mod.collectTransformed(&buf);

    for (ents) |e| {
        const tf = world_mod.getTransform(e) orelse continue;
        const world_pos = rl.Vector3{ .x = tf.position[0], .y = tf.position[1], .z = tf.position[2] };
        const screen = rl.GetWorldToScreenEx(world_pos, cam, @intFromFloat(vp_w), @intFromFloat(vp_h));

        if (screen.x >= min_x and screen.x <= max_x and screen.y >= min_y and screen.y <= max_y) {
            if (!selection.contains(e)) {
                selection.add(e);
            }
        }
    }
}

/// Returns the selection rectangle in screen-space (absolute coords).
/// Returns null when no rect selection is active.
pub fn getRectSelection(viewport: *ViewportState) ?[4]f32 {
    if (!rect_selecting) return null;
    return .{
        viewport.screen_origin.x + rect_start.x,
        viewport.screen_origin.y + rect_start.y,
        viewport.screen_origin.x + rect_end.x,
        viewport.screen_origin.y + rect_end.y,
    };
}
