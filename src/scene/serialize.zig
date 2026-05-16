// Scene serialization: ECS world ↔ .scene.json on disk.
//
// Format:
// {
//   "version": 1,
//   "entities": [
//     {
//       "name": "...",
//       "transform": {"position":[x,y,z], "rotation":[x,y,z], "scale":[x,y,z]},
//       "mesh":      {"kind":"cube", "color":[r,g,b,a], "shininess": 32, ...},  (optional)
//       "light":     {"kind": 0, "color":[r,g,b], "intensity": 1.0},            (optional)
//       "camera":    {"fovy":60, "near":0.1, "far":1000, "is_main": true}       (optional)
//     }
//   ]
// }

const std = @import("std");
const ecs = @import("zflecs");
const world_mod = @import("world.zig");
const components = @import("components.zig");

pub const SaveError = error{ OutOfMemory, AccessDenied, FileBusy, Unexpected };

const Snapshot = struct {
    name: []const u8,
    transform: ?components.Transform = null,
    mesh: ?components.Mesh = null,
    light: ?components.Light = null,
    camera: ?components.Camera = null,
    mesh_asset: ?components.MeshAsset = null,
    material: ?components.Material = null,
};

fn meshKindToStr(k: components.MeshKind) []const u8 {
    return switch (k) {
        .cube => "cube",
        .sphere => "sphere",
        .cylinder => "cylinder",
        .plane => "plane",
        .cone => "cone",
        .torus => "torus",
    };
}

fn meshKindFromStr(s: []const u8) components.MeshKind {
    if (std.mem.eql(u8, s, "cube")) return .cube;
    if (std.mem.eql(u8, s, "sphere")) return .sphere;
    if (std.mem.eql(u8, s, "cylinder")) return .cylinder;
    if (std.mem.eql(u8, s, "plane")) return .plane;
    if (std.mem.eql(u8, s, "cone")) return .cone;
    if (std.mem.eql(u8, s, "torus")) return .torus;
    return .cube;
}

/// Serialize the current world to JSON text.  Caller owns the returned slice.
pub fn toJson(allocator: std.mem.Allocator) ![]u8 {
    const w = world_mod.world orelse return error.NoWorld;

    var buf = std.ArrayList(u8){};
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writer.writeAll("{\n  \"version\": 1,\n  \"entities\": [");
    var first: bool = true;

    var it = ecs.each(w, components.Transform);
    while (ecs.each_next(&it)) {
        const ents = it.entities();
        for (ents) |e| {
            if (!first) try writer.writeAll(",");
            first = false;
            try writer.writeAll("\n    {");

            const name_slice: []const u8 = blk: {
                if (ecs.get(w, e, components.Name)) |nm| break :blk nm.slice();
                break :blk "Entity";
            };
            try writer.print("\"name\": \"{s}\"", .{name_slice});

            if (ecs.get(w, e, components.Transform)) |t| {
                try writer.print(
                    ", \"transform\": {{\"position\":[{d},{d},{d}], \"rotation\":[{d},{d},{d}], \"scale\":[{d},{d},{d}]}}",
                    .{
                        t.position[0], t.position[1], t.position[2],
                        t.rotation[0], t.rotation[1], t.rotation[2],
                        t.scale[0],    t.scale[1],    t.scale[2],
                    },
                );
            }
            if (ecs.get(w, e, components.Mesh)) |m| {
                try writer.print(
                    ", \"mesh\": {{\"kind\":\"{s}\", \"color\":[{d},{d},{d},{d}], \"shininess\":{d}, \"cast_shadow\":{}, \"recv_shadow\":{}}}",
                    .{
                        meshKindToStr(m.kind),
                        m.color[0],   m.color[1], m.color[2], m.color[3],
                        m.shininess,  m.cast_shadow, m.recv_shadow,
                    },
                );
            }
            if (ecs.get(w, e, components.Light)) |l| {
                try writer.print(
                    ", \"light\": {{\"kind\":{d}, \"color\":[{d},{d},{d}], \"intensity\":{d}}}",
                    .{ l.kind, l.color[0], l.color[1], l.color[2], l.intensity },
                );
            }
            if (ecs.get(w, e, components.Camera)) |c| {
                try writer.print(
                    ", \"camera\": {{\"fovy\":{d}, \"near\":{d}, \"far\":{d}, \"is_main\":{}}}",
                    .{ c.fovy, c.near_clip, c.far_clip, c.is_main },
                );
            }
            if (ecs.get(w, e, components.MeshAsset)) |ma| {
                try writer.print(
                    ", \"mesh_asset\": {{\"path\":\"{s}\"}}",
                    .{ma.path.slice()},
                );
            }
            if (ecs.get(w, e, components.Material)) |mat| {
                try writer.print(
                    ", \"material\": {{\"texture_path\":\"{s}\", \"tint\":[{d},{d},{d},{d}]}}",
                    .{
                        mat.texture_path.slice(),
                        mat.tint[0], mat.tint[1], mat.tint[2], mat.tint[3],
                    },
                );
            }
            try writer.writeAll("}");
        }
    }
    try writer.writeAll("\n  ]\n}\n");
    return try buf.toOwnedSlice(allocator);
}

/// Save the current world to `abs_path`. Creates the file or truncates it.
pub fn saveToFile(allocator: std.mem.Allocator, abs_path: []const u8) !void {
    const json = try toJson(allocator);
    defer allocator.free(json);

    if (std.fs.path.dirname(abs_path)) |dir| {
        std.fs.makeDirAbsolute(dir) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
    }

    const file = try std.fs.createFileAbsolute(abs_path, .{ .truncate = true });
    defer file.close();
    try file.writeAll(json);
}

/// Replace the current scene with the entities described in `abs_path`.
pub fn loadFromFile(allocator: std.mem.Allocator, abs_path: []const u8) !void {
    const file = try std.fs.openFileAbsolute(abs_path, .{});
    defer file.close();

    const data = try file.readToEndAlloc(allocator, 8 * 1024 * 1024);
    defer allocator.free(data);

    try loadFromJson(allocator, data);
}

pub fn loadFromJson(allocator: std.mem.Allocator, data: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, data, .{});
    defer parsed.deinit();

    const root = parsed.value;
    if (root != .object) return error.InvalidScene;
    const obj = root.object;
    const ents_v = obj.get("entities") orelse return error.InvalidScene;
    if (ents_v != .array) return error.InvalidScene;

    world_mod.clearScene();

    for (ents_v.array.items) |ev| {
        if (ev != .object) continue;
        const eo = ev.object;

        var name: []const u8 = "Entity";
        if (eo.get("name")) |nv| if (nv == .string) {
            name = nv.string;
        };

        const e = ecs.new_id(world_mod.get());
        _ = ecs.set(world_mod.get(), e, components.Name, components.Name.fromSlice(name));

        if (eo.get("transform")) |tv| {
            if (tv == .object) {
                var t = components.Transform{};
                readVec3(tv.object, "position", &t.position);
                readVec3(tv.object, "rotation", &t.rotation);
                readVec3(tv.object, "scale", &t.scale);
                _ = ecs.set(world_mod.get(), e, components.Transform, t);
            }
        }
        if (eo.get("mesh")) |mv| {
            if (mv == .object) {
                var m = components.Mesh{};
                if (mv.object.get("kind")) |k| if (k == .string) {
                    m.kind = meshKindFromStr(k.string);
                };
                readVec4(mv.object, "color", &m.color);
                m.shininess = readF32(mv.object, "shininess", m.shininess);
                m.cast_shadow = readBool(mv.object, "cast_shadow", m.cast_shadow);
                m.recv_shadow = readBool(mv.object, "recv_shadow", m.recv_shadow);
                _ = ecs.set(world_mod.get(), e, components.Mesh, m);
            }
        }
        if (eo.get("light")) |lv| {
            if (lv == .object) {
                var l = components.Light{};
                l.kind = @intCast(@as(i64, @intFromFloat(readF32(lv.object, "kind", @floatFromInt(@as(i32, l.kind))))));
                readVec3(lv.object, "color", &l.color);
                l.intensity = readF32(lv.object, "intensity", l.intensity);
                _ = ecs.set(world_mod.get(), e, components.Light, l);
            }
        }
        if (eo.get("camera")) |cv| {
            if (cv == .object) {
                var c = components.Camera{};
                c.fovy = readF32(cv.object, "fovy", c.fovy);
                c.near_clip = readF32(cv.object, "near", c.near_clip);
                c.far_clip = readF32(cv.object, "far", c.far_clip);
                c.is_main = readBool(cv.object, "is_main", c.is_main);
                _ = ecs.set(world_mod.get(), e, components.Camera, c);
            }
        }
        if (eo.get("mesh_asset")) |mav| {
            if (mav == .object) {
                var ma = components.MeshAsset{};
                if (mav.object.get("path")) |pv| if (pv == .string) {
                    ma.path = components.PathBuf.fromSlice(pv.string);
                };
                _ = ecs.set(world_mod.get(), e, components.MeshAsset, ma);
            }
        }
        if (eo.get("material")) |matv| {
            if (matv == .object) {
                var mat = components.Material{};
                if (matv.object.get("texture_path")) |tp| if (tp == .string) {
                    mat.texture_path = components.PathBuf.fromSlice(tp.string);
                };
                readVec4(matv.object, "tint", &mat.tint);
                _ = ecs.set(world_mod.get(), e, components.Material, mat);
            }
        }
    }
}

fn readVec3(obj: std.json.ObjectMap, key: []const u8, out: *[3]f32) void {
    const v = obj.get(key) orelse return;
    if (v != .array) return;
    var i: usize = 0;
    while (i < 3 and i < v.array.items.len) : (i += 1) {
        out[i] = jsonToF32(v.array.items[i]);
    }
}

fn readVec4(obj: std.json.ObjectMap, key: []const u8, out: *[4]f32) void {
    const v = obj.get(key) orelse return;
    if (v != .array) return;
    var i: usize = 0;
    while (i < 4 and i < v.array.items.len) : (i += 1) {
        out[i] = jsonToF32(v.array.items[i]);
    }
}

fn readF32(obj: std.json.ObjectMap, key: []const u8, default: f32) f32 {
    const v = obj.get(key) orelse return default;
    return jsonToF32(v);
}

fn readBool(obj: std.json.ObjectMap, key: []const u8, default: bool) bool {
    const v = obj.get(key) orelse return default;
    return switch (v) {
        .bool => |b| b,
        else => default,
    };
}

fn jsonToF32(v: std.json.Value) f32 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        .number_string => |s| std.fmt.parseFloat(f32, s) catch 0,
        else => 0,
    };
}
