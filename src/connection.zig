const std = @import("std");
const settings = @import("settings.zig");
const assistant = @import("assistant.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Server = assistant.Server;
const Task = assistant.Task;

pub const Role = enum { brain, coach };

pub const Link = struct {
    role: Role,
    saved: settings.Endpoint = .{},
    known: ?*Task = null,
    search: ?*Task = null,
    editing: bool = false,
    token_url: settings.Url = .{},

    fn open(role: Role, saved: settings.Endpoint) Link {
        return .{ .role = role, .saved = saved, .token_url = saved.url };
    }

    fn forget(l: *Link, gpa: Allocator, io: Io) void {
        if (l.known) |t| t.destroy(gpa, io);
        if (l.search) |t| t.destroy(gpa, io);
        l.known = null;
        l.search = null;
    }

    pub fn edited(l: *Link, gpa: Allocator, io: Io) void {
        l.forget(gpa, io);
        l.editing = true;
    }

    pub fn editingDone(l: *Link) void {
        l.editing = false;
        if (!serverAt(&l.token_url).sameOrigin(l.server())) l.saved.token.len = 0;
        l.token_url = l.saved.url;
    }

    fn update(l: *Link, gpa: Allocator, io: Io) Allocator.Error!void {
        if (l.search) |t| {
            if (!t.finished(io)) return;
            if (l.known) |old| {
                if (t.failure != null and old.failure == null) {
                    t.destroy(gpa, io);
                    l.search = null;
                    return;
                }
                old.destroy(gpa, io);
            }
            l.known = t;
            l.search = null;
            if (!t.models.unlabelled) settle(&l.saved.model, l.names());
        } else if (l.known == null) try l.refresh(gpa, io);
    }

    fn refresh(l: *Link, gpa: Allocator, io: Io) Allocator.Error!void {
        if (l.search != null or l.editing) return;
        l.search = try Task.start(gpa, io, l.server(), .models, &.{.initial}, "");
    }

    pub fn server(l: *const Link) Server {
        var s = serverAt(&l.saved.url);
        s.token = l.saved.token.get();
        s.ollama = if (l.known) |t| t.models.ollama else false;
        return s;
    }

    pub fn names(l: *const Link) []const []const u8 {
        const t = l.known orelse return &.{};
        return if (l.role == .brain) t.models.brains else t.models.coaches;
    }

    pub fn failure(l: *const Link) ?[]const u8 {
        return (l.known orelse return null).failure;
    }

    pub fn model(l: *const Link) ?[]const u8 {
        const name = l.saved.model.get();
        return if (indexOf(l.names(), name) != null) name else null;
    }

    pub fn choose(l: *Link, name: []const u8) void {
        l.saved.model.set(name) catch unreachable;
    }

    pub fn cycle(l: *Link) void {
        const list = l.names();
        const at = indexOf(list, l.saved.model.get()) orelse return;
        l.choose(list[(at + 1) % list.len]);
    }
};

pub const Connection = struct {
    brain: Link = .open(.brain, .{}),
    coach: Link = .open(.coach, .{}),
    dir: ?Io.Dir = null,
    unreadable: bool = false,

    pub fn open(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) Connection {
        const dir = settings.openDir(gpa, io, env) catch return .{};
        const saved = settings.Settings.read(gpa, io, dir) catch |err| return .{ .dir = dir, .unreadable = err != error.FileNotFound };
        return .{ .brain = .open(.brain, saved.brain), .coach = .open(.coach, saved.coach), .dir = dir };
    }

    pub fn close(c: *Connection, gpa: Allocator, io: Io) void {
        c.forget(gpa, io);
        if (c.dir) |dir| dir.close(io);
    }

    pub fn save(c: *const Connection, io: Io) !void {
        const s: settings.Settings = .{ .brain = c.brain.saved, .coach = c.coach.saved };
        try s.write(io, c.dir orelse return error.NoSettingsDir);
    }

    pub fn link(c: *Connection, role: Role) *Link {
        return if (role == .brain) &c.brain else &c.coach;
    }

    pub fn forget(c: *Connection, gpa: Allocator, io: Io) void {
        c.brain.forget(gpa, io);
        c.coach.forget(gpa, io);
    }

    pub fn update(c: *Connection, gpa: Allocator, io: Io) Allocator.Error!void {
        try c.brain.update(gpa, io);
        try c.coach.update(gpa, io);
    }

    pub fn refresh(c: *Connection, gpa: Allocator, io: Io) Allocator.Error!void {
        try c.brain.refresh(gpa, io);
        try c.coach.refresh(gpa, io);
    }
};

fn serverAt(url: *const settings.Url) Server {
    return if (url.len == 0) .local else .{ .url = url.get() };
}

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
    var l: Link = .open(.coach, .{ .url = try .from("https://a.com"), .token = try .from("secret") });
    try l.saved.url.set("https://a.com/v1");
    l.editingDone();
    try std.testing.expectEqualStrings("secret", l.saved.token.get());
    try l.saved.url.set("https://b.com");
    l.editingDone();
    try std.testing.expectEqualStrings("", l.saved.token.get());
    try l.saved.token.set("secret");
    l.saved.url.len = 0;
    l.editingDone();
    try std.testing.expectEqualStrings("", l.saved.token.get());
    try std.testing.expect(l.server().isLocal());
}

test "the AI player and the coach keep separate servers" {
    var c: Connection = .{};
    try c.link(.coach).saved.url.set("https://chat.example/v1");
    try c.link(.coach).saved.token.set("secret");
    try std.testing.expectEqualStrings("https://chat.example/v1", c.coach.server().url);
    try std.testing.expect(c.brain.server().isLocal());
    try std.testing.expectEqualStrings("", c.brain.server().token);
}

test "a failed refresh keeps the models that were found" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var l: Link = .open(.brain, .{ .url = try .from("junk"), .model = try .from("tev1:4b") });
    defer l.forget(gpa, io);
    l.known = try Task.start(gpa, io, l.server(), .models, &.{.initial}, "");
    while (!l.known.?.finished(io)) try io.sleep(.fromMilliseconds(1), .awake);
    l.known.?.failure = null;
    l.known.?.models.brains = &.{"tev1:4b"};
    try l.refresh(gpa, io);
    while (l.search != null) {
        try l.update(gpa, io);
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqualStrings("tev1:4b", l.model().?);
}

test "a model is only picked for you when the server says what it can do" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    for ([_]bool{ true, false }) |unlabelled| {
        var l: Link = .open(.coach, .{ .url = try .from("junk") });
        defer l.forget(gpa, io);
        try l.refresh(gpa, io);
        while (!l.search.?.finished(io)) try io.sleep(.fromMilliseconds(1), .awake);
        l.search.?.failure = null;
        l.search.?.models = .{ .coaches = &.{"pricey"}, .unlabelled = unlabelled };
        try l.update(gpa, io);
        try std.testing.expectEqual(unlabelled, l.model() == null);
    }
}
