const std = @import("std");
const settings = @import("settings.zig");
const assistant = @import("assistant.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Server = assistant.Server;
const Task = assistant.Task;

pub const Role = enum { brain, coach };

pub const Connection = struct {
    settings: settings.Settings = .{},
    dir: ?Io.Dir = null,
    known: ?*Task = null,
    search: ?*Task = null,
    editing: bool = false,
    token_url: settings.Url = .{},
    unreadable: bool = false,

    pub fn open(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) Connection {
        var c: Connection = .{ .dir = settings.openDir(gpa, io, env) catch null };
        if (c.dir) |dir| c.settings = settings.Settings.read(gpa, io, dir) catch |err| blk: {
            c.unreadable = err != error.FileNotFound;
            break :blk .{};
        };
        c.token_url = c.settings.url;
        return c;
    }

    pub fn close(c: *Connection, gpa: Allocator, io: Io) void {
        c.forget(gpa, io);
        if (c.dir) |dir| dir.close(io);
    }

    pub fn forget(c: *Connection, gpa: Allocator, io: Io) void {
        if (c.known) |t| t.destroy(gpa, io);
        if (c.search) |t| t.destroy(gpa, io);
        c.known = null;
        c.search = null;
    }

    pub fn save(c: *const Connection, io: Io) !void {
        try c.settings.write(io, c.dir orelse return error.NoSettingsDir);
    }

    pub fn edited(c: *Connection, gpa: Allocator, io: Io) void {
        c.forget(gpa, io);
        c.editing = true;
    }

    pub fn editingDone(c: *Connection) void {
        c.editing = false;
        const before: Server = .{ .url = c.token_url.get() };
        if (!before.sameOrigin(c.server(.brain))) c.settings.token.len = 0;
        c.token_url = c.settings.url;
    }

    pub fn update(c: *Connection, gpa: Allocator, io: Io) Allocator.Error!void {
        if (c.search) |t| {
            if (!t.finished(io)) return;
            if (c.known) |old| {
                if (t.failure != null and old.failure == null) {
                    t.destroy(gpa, io);
                    c.search = null;
                    return;
                }
                old.destroy(gpa, io);
            }
            c.known = t;
            c.search = null;
            settle(&c.settings.brain, t.models.brains);
            settle(&c.settings.coach, t.models.coaches);
        } else if (c.known == null) try c.refresh(gpa, io);
    }

    pub fn refresh(c: *Connection, gpa: Allocator, io: Io) Allocator.Error!void {
        if (c.search != null or c.editing) return;
        c.search = try Task.start(gpa, io, c.server(.brain), .models, &.{.initial}, "");
    }

    pub fn server(c: *const Connection, role: Role) Server {
        if (role == .coach) if (c.known) |t| return t.coach_server;
        return .{ .url = c.settings.url.get(), .token = c.settings.token.get() };
    }

    pub fn names(c: *const Connection, role: Role) []const []const u8 {
        const t = c.known orelse return &.{};
        return if (role == .brain) t.models.brains else t.models.coaches;
    }

    pub fn failure(c: *const Connection, role: Role) ?[]const u8 {
        const t = c.known orelse return null;
        return t.failure orelse if (role == .coach) t.coach_failure else null;
    }

    fn slot(c: *Connection, role: Role) *settings.Name {
        return if (role == .brain) &c.settings.brain else &c.settings.coach;
    }

    pub fn model(c: *const Connection, role: Role) ?[]const u8 {
        const name = if (role == .brain) c.settings.brain.get() else c.settings.coach.get();
        return if (indexOf(c.names(role), name) != null) name else null;
    }

    pub fn choose(c: *Connection, role: Role, name: []const u8) void {
        c.slot(role).set(name) catch unreachable;
    }

    pub fn cycle(c: *Connection, role: Role) void {
        const list = c.names(role);
        const at = indexOf(list, c.slot(role).get()) orelse return;
        c.choose(role, list[(at + 1) % list.len]);
    }
};

fn settle(name: *settings.Name, list: []const []const u8) void {
    if (list.len > 0 and indexOf(list, name.get()) == null) name.set(list[0]) catch unreachable;
}

fn indexOf(list: []const []const u8, name: []const u8) ?usize {
    for (list, 0..) |x, i| if (std.mem.eql(u8, x, name)) return i;
    return null;
}

test "a saved model is kept while the server is away and replaced when it is gone" {
    var name = try settings.Name.from("d3:4b");
    settle(&name, &.{});
    try std.testing.expectEqualStrings("d3:4b", name.get());
    settle(&name, &.{ "tev1:4b", "d3:4b" });
    try std.testing.expectEqualStrings("d3:4b", name.get());
    settle(&name, &.{"tev1:4b"});
    try std.testing.expectEqualStrings("tev1:4b", name.get());
}

test "a token never follows the address to another server" {
    var c: Connection = .{};
    try c.settings.url.set("https://a.com");
    c.editingDone();
    try c.settings.token.set("secret");
    c.editingDone();
    try c.settings.url.set("https://a.com/v1");
    c.editingDone();
    try std.testing.expectEqualStrings("secret", c.settings.token.get());
    try c.settings.url.set("https://b.com");
    c.editingDone();
    try std.testing.expectEqualStrings("", c.settings.token.get());
}

test "a failed refresh keeps the models that were found" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var c: Connection = .{};
    defer c.close(gpa, io);
    try c.settings.url.set("junk");
    c.known = try Task.start(gpa, io, .{ .url = "junk" }, .models, &.{.initial}, "");
    while (!c.known.?.finished(io)) try io.sleep(.fromMilliseconds(1), .awake);
    c.known.?.failure = null;
    c.known.?.models.brains = &.{"tev1:4b"};
    try c.settings.brain.set("tev1:4b");
    try c.refresh(gpa, io);
    while (c.search != null) {
        try c.update(gpa, io);
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqualStrings("tev1:4b", c.model(.brain).?);
}
