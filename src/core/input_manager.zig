const std = @import("std");
const rl = @import("../rl.zig").c;

/// Logical actions that can be triggered by input.
/// Decouples game/editor logic from physical key bindings.
pub const Action = enum {
    // --- Editor Shortcuts ---
    undo,
    redo,
    delete,
    duplicate,
    save,
    toggle_snap,
    focus_selected,

    // --- Camera Movement ---
    move_forward,
    move_back,
    move_left,
    move_right,
    move_up,
    move_down,

    // --- Camera Control ---
    look, // Right mouse button hold
    orbit, // View gizmo drag (handled separately)

    // --- Game ---
    jump,
};

/// Modifier keys
pub const Modifier = enum {
    ctrl,
    shift,
    alt,
};

/// A key binding: optional modifier + key
pub const KeyBind = struct {
    key: c_int,
    modifier: ?Modifier = null,
};

/// Action-based input manager.
/// Maps logical actions to physical key bindings.
pub const InputManager = struct {
    bindings: std.EnumArray(Action, KeyBind),

    /// Create an InputManager with default key bindings.
    pub fn initDefaults() InputManager {
        var bindings = std.EnumArray(Action, KeyBind).initFill(.{ .key = rl.KEY_NULL });

        // Editor shortcuts
        bindings.set(.undo, .{ .key = rl.KEY_Z, .modifier = .ctrl });
        bindings.set(.redo, .{ .key = rl.KEY_Y, .modifier = .ctrl });
        bindings.set(.delete, .{ .key = rl.KEY_DELETE });
        bindings.set(.duplicate, .{ .key = rl.KEY_D, .modifier = .ctrl });
        bindings.set(.save, .{ .key = rl.KEY_S, .modifier = .ctrl });
        bindings.set(.toggle_snap, .{ .key = rl.KEY_G });
        bindings.set(.focus_selected, .{ .key = rl.KEY_F });

        // Camera movement
        bindings.set(.move_forward, .{ .key = rl.KEY_W });
        bindings.set(.move_back, .{ .key = rl.KEY_S });
        bindings.set(.move_left, .{ .key = rl.KEY_A });
        bindings.set(.move_right, .{ .key = rl.KEY_D });
        bindings.set(.move_up, .{ .key = rl.KEY_SPACE });
        bindings.set(.move_down, .{ .key = rl.KEY_LEFT_SHIFT });

        // Game
        bindings.set(.jump, .{ .key = rl.KEY_SPACE });

        return .{ .bindings = bindings };
    }

    /// Returns true if the action's key was just pressed this frame.
    /// For modifier combos (e.g. Ctrl+Z), checks modifier is held + key pressed.
    pub fn isActionPressed(self: InputManager, action: Action) bool {
        const bind = self.bindings.get(action);
        if (bind.key == rl.KEY_NULL) return false;

        if (bind.modifier) |mod| {
            if (!isModifierDown(mod)) return false;
        }
        return rl.IsKeyPressed(bind.key);
    }

    /// Returns true if the action's key is currently held down.
    /// For modifier combos, checks both modifier + key are held.
    pub fn isActionDown(self: InputManager, action: Action) bool {
        const bind = self.bindings.get(action);
        if (bind.key == rl.KEY_NULL) return false;

        if (bind.modifier) |mod| {
            if (!isModifierDown(mod)) return false;
        }
        return rl.IsKeyDown(bind.key);
    }

    /// Check if a modifier key is currently held.
    pub fn isModifierDown(modifier: Modifier) bool {
        return switch (modifier) {
            .ctrl => rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL),
            .shift => rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT),
            .alt => rl.IsKeyDown(rl.KEY_LEFT_ALT) or rl.IsKeyDown(rl.KEY_RIGHT_ALT),
        };
    }

    /// Rebind an action to a new key (for future settings UI).
    pub fn rebind(self: *InputManager, action: Action, new_bind: KeyBind) void {
        self.bindings.set(action, new_bind);
    }
};
