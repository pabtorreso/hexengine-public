const std = @import("std");
const rl = @import("../rl.zig").c;
const math = @import("../core/math.zig");
const InputManager = @import("../core/input_manager.zig").InputManager;

/// Saved transform state for undo/redo (Phase 2).
pub const TransformState = struct {
    position: math.Vec3 = .{},
    rotation: math.Vec3 = .{},
    scale: math.Vec3 = .{ .x = 1, .y = 1, .z = 1 },
};

/// Viewport state — all transient editor infrastructure.
/// Camera, gizmo interaction, selection, picking.
/// None of this is saved — it's purely for working in the editor.
pub const ViewportState = struct {
    // Camera (TrenchBroom style)
    yaw: f32 = 3.14159,
    pitch: f32 = -0.4,
    pos: rl.Vector3 = .{ .x = 0, .y = 5, .z = 10 },
    move_speed: f32 = 10.0,
    mouse_sensitivity: f32 = 0.003,
    is_looking: bool = false,

    // Orbit focal point
    focal_point: rl.Vector3 = .{ .x = 0, .y = 0, .z = 0 },
    orbit_distance: f32 = 12.0,
    is_orbiting: bool = false,

    // Orthographic mode
    is_ortho: bool = false,
    ortho_size: f32 = 15.0,
    ortho_axis: u8 = 1,

    // Scroll zoom (works in both perspective and ortho)
    zoom_distance: f32 = 10.0,

    // Selection (Phase 2)
    selected_index: ?usize = null,

    // Gizmo interaction (Phase 2)
    is_dragging: bool = false,
    active_gizmo_axis: ?usize = null,
    /// Which gizmo mode the active axis belongs to (used for hover highlight
    /// and drag dispatch in Select mode where multiple gizmos coexist).
    /// 0=translate, 1=rotate, 2=scale.
    active_gizmo_mode: ?u8 = null,
    /// Free body-drag (Select tool only): user clicked the cube body and
    /// is moving it freely on the camera-facing plane.
    is_body_dragging: bool = false,
    /// Camera-facing plane normal snapshotted at body-drag start.
    body_drag_plane_normal: math.Vec3 = .{},
    interaction_start_state: ?TransformState = null,
    interaction_start_pivot: rl.Vector3 = .{ .x = 0, .y = 0, .z = 0 },
    initial_hit_point: math.Vec3 = .{},

    /// Face scale handle interaction. The 6 handles sit at the center of each
    /// bounding-box face and allow per-face (asymmetric) scaling.
    /// Index mapping: 0=+X, 1=-X, 2=+Y, 3=-Y, 4=+Z, 5=-Z.
    is_face_dragging: bool = false,
    active_face_handle: ?u8 = null,

    /// View-space constant size factor for the transform gizmos. Recomputed
    /// each frame (when an object is selected) from the camera→object depth
    /// so the gizmo keeps roughly the same size on screen regardless of how
    /// close or far the camera is. Both drawing and picking multiply their
    /// base dimensions by this value.
    gizmo_scale: f32 = 1.0,

    // Viewport bounds
    hovered: bool = false,
    hovered_view_gizmo: bool = false,
    mouse_pos: rl.Vector2 = .{ .x = 0, .y = 0 },
    size: rl.Vector2 = .{ .x = 800, .y = 600 },
    /// Screen-space origin of the viewport render texture (top-left corner
    /// of the ImGui image widget on the actual window). Used to convert
    /// raw mouse coordinates into render-texture-local coordinates.
    screen_origin: rl.Vector2 = .{ .x = 0, .y = 0 },

    // Grid config
    grid_size: f32 = 1.0,
    grid_divisions: i32 = 20,
    snap_enabled: bool = false,
    snap_increment: f32 = 0.5,

    // Zoom indicator timer
    zoom_show_timer: f32 = 0,

    // Temp for sync
    temp_position: [3]f32 = .{ 0, 0, 0 },

    // --- Camera ---

    pub fn getForward(self: ViewportState) rl.Vector3 {
        return .{
            .x = std.math.cos(self.pitch) * std.math.sin(self.yaw),
            .y = std.math.sin(self.pitch),
            .z = std.math.cos(self.pitch) * std.math.cos(self.yaw),
        };
    }

    pub fn getRight(self: ViewportState) rl.Vector3 {
        return .{
            .x = std.math.cos(self.yaw),
            .y = 0,
            .z = -std.math.sin(self.yaw),
        };
    }

    pub fn getCamera3D(self: ViewportState) rl.Camera3D {
        if (self.is_ortho) {
            return self.getOrthoCamera();
        }
        const fwd = self.getForward();
        return rl.Camera3D{
            .position = self.pos,
            .target = math.rlVec3Add(self.pos, fwd),
            .up = .{ .x = 0, .y = 1, .z = 0 },
            .fovy = 45,
            .projection = rl.CAMERA_PERSPECTIVE,
        };
    }

    fn getOrthoCamera(self: ViewportState) rl.Camera3D {
        const dist: f32 = 500.0;
        var cam_pos: rl.Vector3 = undefined;
        var cam_target: rl.Vector3 = undefined;
        var cam_up: rl.Vector3 = .{ .x = 0, .y = 1, .z = 0 };
        const look_at = self.pos;

        switch (self.ortho_axis) {
            0 => {
                cam_pos = .{ .x = look_at.x + dist, .y = look_at.y, .z = look_at.z };
                cam_target = look_at;
                cam_up = .{ .x = 0, .y = 1, .z = 0 };
            },
            1 => {
                cam_pos = .{ .x = look_at.x, .y = look_at.y + dist, .z = look_at.z };
                cam_target = look_at;
                cam_up = .{ .x = 0, .y = 0, .z = -1 };
            },
            2 => {
                cam_pos = .{ .x = look_at.x, .y = look_at.y, .z = look_at.z + dist };
                cam_target = look_at;
                cam_up = .{ .x = 0, .y = 1, .z = 0 };
            },
            else => {
                cam_pos = self.pos;
                cam_target = math.rlVec3Add(self.pos, self.getForward());
                cam_up = .{ .x = 0, .y = 1, .z = 0 };
            },
        }

        return rl.Camera3D{
            .position = cam_pos,
            .target = cam_target,
            .up = cam_up,
            .fovy = self.ortho_size,
            .projection = rl.CAMERA_ORTHOGRAPHIC,
        };
    }

    pub fn handleCamera(self: *ViewportState, dt: f32, input: InputManager) void {
        // Decay zoom indicator timer
        if (self.zoom_show_timer > 0) {
            self.zoom_show_timer -= dt;
            if (self.zoom_show_timer < 0) self.zoom_show_timer = 0;
        }

        // ESC handling is done in main.zig globally.

        // Scroll wheel zoom (both modes)
        const scroll = rl.GetMouseWheelMove();
        if (scroll != 0) {
            self.zoom_show_timer = 1.5;
            if (self.is_ortho) {
                self.ortho_size -= scroll * 2.0;
                self.ortho_size = std.math.clamp(self.ortho_size, 1.0, 200.0);
            } else {
                const fwd = self.getForward();
                const zoom_speed = scroll * 3.0;
                self.pos = math.rlVec3Add(self.pos, math.rlVec3Scale(fwd, zoom_speed));
                // Also update orbit distance
                self.orbit_distance = @max(self.orbit_distance - scroll * 3.0, 1.0);
            }
        }

        // Don't process normal camera input while orbiting via view gizmo
        if (self.is_orbiting) return;

        if (self.is_ortho) {
            self.handleOrthoCamera(dt);
        } else {
            self.handlePerspectiveCamera(dt, input);
        }
    }

    fn handleOrthoCamera(self: *ViewportState, dt: f32) void {
        _ = dt;
        if (rl.IsMouseButtonDown(rl.MOUSE_BUTTON_RIGHT)) {
            if (!self.is_looking) {
                rl.HideCursor();
                rl.DisableCursor();
                self.is_looking = true;
            }

            const delta = rl.GetMouseDelta();
            const pan_speed = self.ortho_size * 0.002;

            switch (self.ortho_axis) {
                0 => {
                    self.pos.z += delta.x * pan_speed;
                    self.pos.y -= delta.y * pan_speed;
                },
                1 => {
                    self.pos.x -= delta.x * pan_speed;
                    self.pos.z -= delta.y * pan_speed;
                },
                2 => {
                    self.pos.x += delta.x * pan_speed;
                    self.pos.y -= delta.y * pan_speed;
                },
                else => {},
            }
            // Move focal point with pan
            self.focal_point = self.pos;
        } else {
            if (self.is_looking) {
                rl.ShowCursor();
                rl.EnableCursor();
                self.is_looking = false;
            }
        }
    }

    fn handlePerspectiveCamera(self: *ViewportState, dt: f32, input: InputManager) void {
        // Mouse Look (Right Click Hold) - TrenchBroom Style
        if (rl.IsMouseButtonDown(rl.MOUSE_BUTTON_RIGHT)) {
            if (!self.is_looking) {
                rl.HideCursor();
                rl.DisableCursor();
                self.is_looking = true;
            }

            const delta = rl.GetMouseDelta();
            self.yaw -= delta.x * self.mouse_sensitivity;
            self.pitch -= delta.y * self.mouse_sensitivity;

            const max_pitch = std.math.pi / 2.0 - 0.01;
            self.pitch = std.math.clamp(self.pitch, -max_pitch, max_pitch);
        } else {
            if (self.is_looking) {
                rl.ShowCursor();
                rl.EnableCursor();
                self.is_looking = false;
            }
        }

        // Movement (WASD + Space/Shift) — only when looking
        if (self.is_looking) {
            const fwd = self.getForward();
            const right = self.getRight();
            const up = rl.Vector3{ .x = 0, .y = 1, .z = 0 };

            var move_dir = rl.Vector3{ .x = 0, .y = 0, .z = 0 };

            if (input.isActionDown(.move_forward)) move_dir = math.rlVec3Add(move_dir, fwd);
            if (input.isActionDown(.move_back)) move_dir = math.rlVec3Sub(move_dir, fwd);
            if (input.isActionDown(.move_right)) move_dir = math.rlVec3Sub(move_dir, right);
            if (input.isActionDown(.move_left)) move_dir = math.rlVec3Add(move_dir, right);
            if (input.isActionDown(.move_up)) move_dir = math.rlVec3Add(move_dir, up);
            if (input.isActionDown(.move_down)) move_dir = math.rlVec3Sub(move_dir, up);

            const move_len = math.rlVec3Length(move_dir);
            if (move_len > 0.01) {
                const normalized = math.rlVec3Scale(move_dir, 1.0 / move_len);
                const move_vec = math.rlVec3Scale(normalized, self.move_speed * dt);
                self.pos = math.rlVec3Add(self.pos, move_vec);
                // Move focal point along with camera during WASD movement
                self.focal_point = math.rlVec3Add(self.focal_point, move_vec);
            }
        }
    }

    /// Orbit camera around the focal point by delta yaw/pitch
    pub fn orbitAroundFocalPoint(self: *ViewportState, delta_yaw: f32, delta_pitch: f32) void {
        // Exit ortho if needed
        if (self.is_ortho) {
            self.exitOrtho();
        }

        // Update angles
        self.yaw -= delta_yaw;
        self.pitch -= delta_pitch;

        const max_pitch = std.math.pi / 2.0 - 0.01;
        self.pitch = std.math.clamp(self.pitch, -max_pitch, max_pitch);

        // Reposition camera: place it at orbit_distance behind the focal point
        const fwd = self.getForward();
        self.pos = math.rlVec3Sub(self.focal_point, math.rlVec3Scale(fwd, self.orbit_distance));
    }

    /// Focus camera on the given position (e.g. selected object)
    pub fn focusOn(self: *ViewportState, target: rl.Vector3) void {
        self.focal_point = target;

        if (self.is_ortho) {
            self.pos = target;
        } else {
            self.orbit_distance = 10.0;
            const fwd = self.getForward();
            self.pos = math.rlVec3Sub(target, math.rlVec3Scale(fwd, self.orbit_distance));
        }
    }

    pub fn setOrthoView(self: *ViewportState, axis: u8) void {
        self.is_ortho = true;
        self.ortho_axis = axis;
        if (self.ortho_size < 2.0) self.ortho_size = 15.0;

        self.focal_point = self.pos;

        switch (axis) {
            0 => { // X axis
                self.yaw = -std.math.pi / 2.0;
                self.pitch = 0.0;
            },
            1 => { // Y axis (top)
                self.yaw = 0.0;
                self.pitch = -std.math.pi / 2.0 + 0.01;
            },
            2 => { // Z axis
                self.yaw = std.math.pi;
                self.pitch = 0.0;
            },
            else => {},
        }
    }

    pub fn exitOrtho(self: *ViewportState) void {
        self.is_ortho = false;
    }

    /// Update the default focal point to be in front of the camera
    pub fn updateDefaultFocalPoint(self: *ViewportState) void {
        const fwd = self.getForward();
        self.focal_point = math.rlVec3Add(self.pos, math.rlVec3Scale(fwd, self.orbit_distance));
    }
};
