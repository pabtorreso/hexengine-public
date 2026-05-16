// Shared raylib C import — all modules must import raylib from here
// to avoid duplicate type definitions from separate @cImport calls.
//
// Usage:
//   const rl = @import("rl.zig").c;
//   // or from subdirectories:
//   const rl = @import("../rl.zig").c;
pub const c = @cImport({
    @cInclude("raylib.h");
    @cInclude("rlgl.h");
});
