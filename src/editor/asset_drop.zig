// "Drag-and-drop" pipeline for assets coming out of the File Browser.
//
// Drag-and-drop on top of an immediate-mode UI (Dear ImGui) and a separate
// 3D viewport rendered into an off-screen texture is fiddly to do with the
// real OS-level drag protocol; instead we run a two-step "armed placement"
// flow that feels close to drag-and-drop:
//
//   1. The user clicks an asset row in the File Browser, which arms a
//      `Pending` payload here (mesh or texture).
//   2. The viewport shows a banner ("Click in viewport to place …") and,
//      on the next click inside the viewport, consumes the payload:
//        - mesh   → spawns a new entity at the ray hit on Y=0
//        - texture → applies to the entity under the cursor, falling back
//                    to the primary selected entity
//   3. Right-click, ESC, or clicking on a non-viewport panel cancels.
//
// Module state is a single optional `pending` slot; only one drop can be
// in flight at a time.

const std = @import("std");

pub const Kind = enum { mesh, texture };

pub const Pending = struct {
    kind: Kind,
    /// Asset path relative to the project root (e.g. "assets/cube.glb").
    rel_path_buf: [256]u8 = [_]u8{0} ** 256,
    rel_path_len: usize = 0,

    pub fn relPath(self: *const Pending) []const u8 {
        return self.rel_path_buf[0..self.rel_path_len];
    }
};

var g_pending: ?Pending = null;

pub fn arm(kind: Kind, rel_path: []const u8) void {
    var p = Pending{ .kind = kind };
    const n = @min(rel_path.len, p.rel_path_buf.len - 1);
    @memcpy(p.rel_path_buf[0..n], rel_path[0..n]);
    p.rel_path_len = n;
    g_pending = p;
}

pub fn cancel() void {
    g_pending = null;
}

pub fn isArmed() bool {
    return g_pending != null;
}

pub fn current() ?*const Pending {
    if (g_pending) |*p| return p;
    return null;
}

/// Caller takes the payload and clears the pending slot.  Returns null when
/// nothing is armed.
pub fn take() ?Pending {
    const out = g_pending;
    g_pending = null;
    return out;
}
