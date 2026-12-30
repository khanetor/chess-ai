const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const dir_name = "chess-ai";
const file_name = "settings.json";

pub const default_url = "http://localhost:11434";

pub fn Text(comptime capacity: usize) type {
    return struct {
        buf: [capacity]u8 = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn from(text: []const u8) error{Unusable}!Self {
            var t: Self = .{};
            try t.set(text);
            return t;
        }

        pub fn get(t: *const Self) []const u8 {
            return t.buf[0..t.len];
        }

        pub fn fits(text: []const u8) bool {
            for (text) |c| if (!std.ascii.isPrint(c)) return false;
            return text.len <= capacity;
        }

        pub fn set(t: *Self, text: []const u8) error{Unusable}!void {
            if (!fits(text)) return error.Unusable;
            @memcpy(t.buf[0..text.len], text);
            t.len = text.len;
        }

        pub fn append(t: *Self, text: []const u8) error{Unusable}!void {
            if (!fits(text) or t.len + text.len > capacity) return error.Unusable;
            @memcpy(t.buf[t.len..][0..text.len], text);
            t.len += text.len;
        }
    };
}

pub const Name = Text(128);
pub const Url = Text(256);

pub const Settings = struct {
    url: Url = Url.from(default_url) catch unreachable,
    token: Text(512) = .{},
    brain: Name = .{},
    coach: Name = .{},

    const Stored = struct {
        url: []const u8 = default_url,
        token: []const u8 = "",
        brain: []const u8 = "",
        coach: []const u8 = "",
    };

    pub fn read(gpa: Allocator, io: Io, dir: Io.Dir) !Settings {
        var buf: [8 * 1024]u8 = undefined;
        const parsed = try std.json.parseFromSlice(Stored, gpa, try dir.readFile(io, file_name, &buf), .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        return .{
            .url = try .from(parsed.value.url),
            .token = if (builtin.os.tag == .windows) .{} else try .from(parsed.value.token),
            .brain = try .from(parsed.value.brain),
            .coach = try .from(parsed.value.coach),
        };
    }

    pub fn write(s: *const Settings, io: Io, dir: Io.Dir) !void {
        var buf: [8 * 1024]u8 = undefined;
        var w: Io.Writer = .fixed(&buf);
        try std.json.Stringify.value(Stored{
            .url = s.url.get(),
            .token = if (builtin.os.tag == .windows) "" else s.token.get(),
            .brain = s.brain.get(),
            .coach = s.coach.get(),
        }, .{ .whitespace = .indent_2 }, &w);
        var file = try dir.createFileAtomic(io, file_name, .{
            .permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600),
            .replace = true,
        });
        defer file.deinit(io);
        try file.file.writeStreamingAll(io, w.buffered());
        try file.replace(io);
    }
};

pub fn openDir(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) !Io.Dir {
    const home = env.get("HOME");
    const base: []const []const u8 = switch (builtin.os.tag) {
        .windows => &.{ env.get("APPDATA") orelse return error.NoSettingsDir, dir_name },
        .macos => &.{ home orelse return error.NoSettingsDir, "Library", "Application Support", dir_name },
        else => if (env.get("XDG_CONFIG_HOME")) |config| &.{ config, dir_name } else &.{ home orelse return error.NoSettingsDir, ".config", dir_name },
    };
    const path = try Io.Dir.path.join(gpa, base);
    defer gpa.free(path);
    return Io.Dir.cwd().createDirPathOpen(io, path, .{});
}

test "settings survive a save and stay private" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var s: Settings = .{};
    try s.url.set("https://example.com");
    try s.token.set("se\"cret");
    try s.brain.set("tev1:4b");
    try tmp.dir.writeFile(io, .{ .sub_path = file_name, .data = "old" });
    try s.write(io, tmp.dir);
    const loaded = try Settings.read(std.testing.allocator, io, tmp.dir);
    try std.testing.expectEqualStrings("https://example.com", loaded.url.get());
    try std.testing.expectEqualStrings(if (builtin.os.tag == .windows) "" else "se\"cret", loaded.token.get());
    if (builtin.os.tag == .windows) {
        var buf: [8192]u8 = undefined;
        const contents = try tmp.dir.readFile(io, file_name, &buf);
        try std.testing.expect(std.mem.indexOf(u8, contents, "cret") == null);
    }
    try std.testing.expectEqualStrings("tev1:4b", loaded.brain.get());
    try std.testing.expectEqualStrings("", loaded.coach.get());
    if (builtin.os.tag != .windows) {
        const stat = try tmp.dir.statFile(io, file_name, .{});
        try std.testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);
    }
}

test "text that could inject a header is refused" {
    var t: Text(8) = .{};
    try std.testing.expectError(error.Unusable, t.set("a\r\nb"));
    try std.testing.expectError(error.Unusable, t.set("123456789"));
    try t.set("1234567");
    try t.append("8");
    try std.testing.expectError(error.Unusable, t.append("9"));
    try std.testing.expectEqualStrings("12345678", t.get());
}
