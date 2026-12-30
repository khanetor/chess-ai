const std = @import("std");
const chess = @import("chess.zig");
const search = @import("search.zig");
const brain = @import("brain.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Server = struct {
    url: []const u8,
    token: []const u8 = "",

    pub const local: Server = .{ .url = "http://localhost:11434" };

    pub fn base(s: Server) error{InvalidUrl}![]const u8 {
        var url = std.mem.trim(u8, s.url, " /");
        for ([_][]const u8{ "/v1/systemone", "/v1", "/api" }) |suffix| {
            if (std.mem.endsWith(u8, url, suffix)) url = std.mem.trimEnd(u8, url[0 .. url.len - suffix.len], "/");
        }
        const uri = std.Uri.parse(url) catch return error.InvalidUrl;
        const web = std.mem.eql(u8, uri.scheme, "http") or std.mem.eql(u8, uri.scheme, "https");
        const host = uri.host orelse return error.InvalidUrl;
        if (!web or host.isEmpty() or uri.user != null) return error.InvalidUrl;
        return url;
    }

    pub fn isLocal(s: Server) bool {
        const url = s.base() catch return false;
        const uri = std.Uri.parse(url) catch return false;
        const host = switch (uri.host orelse return false) {
            .raw, .percent_encoded => |h| h,
        };
        for ([_][]const u8{ "localhost", "127.0.0.1", "[::1]" }) |own| if (std.ascii.eqlIgnoreCase(host, own)) return true;
        return false;
    }

    pub fn exposesToken(s: Server) bool {
        return s.token.len > 0 and !s.isLocal() and std.mem.startsWith(u8, s.base() catch return false, "http://");
    }
};

pub const Job = enum {
    models,
    rank,
    explain,

    fn patience(j: Job) i64 {
        return switch (j) {
            .models => 15,
            .rank => 120,
            .explain => 240,
        };
    }
};

pub const Models = struct {
    brains: []const []const u8 = &.{},
    coaches: []const []const u8 = &.{},
    unlabelled: bool = false,
};

pub const Task = struct {
    arena: std.heap.ArenaAllocator.State = .{},
    future: Io.Future(void) = undefined,
    started: Io.Timestamp,
    done: std.atomic.Value(bool) = .init(false),
    job: Job,
    server: Server = undefined,
    board: chess.Board,
    model: []const u8 = undefined,

    failure: ?[]const u8 = null,
    models: Models = .{},
    coach_server: Server = .local,
    candidates: []brain.Candidate = &.{},
    text: [16 * 1024]u8 = undefined,
    text_len: std.atomic.Value(usize) = .init(0),

    pub fn start(gpa: Allocator, io: Io, server: Server, job: Job, board: chess.Board, model: []const u8) !*Task {
        const t = try gpa.create(Task);
        errdefer gpa.destroy(t);
        t.* = .{ .job = job, .board = board, .started = .now(io, .awake) };
        var arena = t.arena.promote(gpa);
        errdefer arena.deinit();
        t.server = .{ .url = try arena.allocator().dupe(u8, server.url), .token = try arena.allocator().dupe(u8, server.token) };
        t.model = try arena.allocator().dupe(u8, model);
        t.arena = arena.state;
        t.future = try io.concurrent(run, .{ t, gpa, io });
        return t;
    }

    pub fn destroy(t: *Task, gpa: Allocator, io: Io) void {
        t.future.cancel(io);
        t.arena.promote(gpa).deinit();
        gpa.destroy(t);
    }

    pub fn finished(t: *Task, io: Io) bool {
        if (t.done.load(.acquire)) return true;
        const waited = t.started.durationTo(.now(io, .awake)).toSeconds();
        if (waited < t.job.patience() or t.written().len > 0) return false;
        t.future.cancel(io);
        t.failure = "The server took too long to answer.";
        return true;
    }

    pub fn written(t: *const Task) []const u8 {
        return t.text[0..t.text_len.load(.acquire)];
    }

    fn run(t: *Task, gpa: Allocator, io: Io) void {
        var arena = t.arena.promote(gpa);
        const result = switch (t.job) {
            .models => t.listModels(gpa, arena.allocator(), io),
            .rank => t.rank(gpa, arena.allocator(), io),
            .explain => t.explain(gpa, arena.allocator(), io),
        };
        result catch |err| {
            if (t.failure == null) t.failure = explainError(err);
        };
        t.arena = arena.state;
        t.done.store(true, .release);
    }

    fn explainError(err: anyerror) []const u8 {
        return switch (err) {
            error.ConnectionRefused => "Nothing answers at this address. Is Ollama running?",
            error.UnknownHostName, error.NameServerFailure => "This server name does not exist.",
            error.InvalidUrl => "The address must look like http://localhost:11434",
            error.OutOfMemory => "Out of memory.",
            error.SyntaxError, error.UnexpectedToken, error.MissingField, error.MissingAnswer, error.UnexpectedEndOfInput => "The answer is not from a System One model.",
            else => @errorName(err),
        };
    }

    fn listModels(t: *Task, gpa: Allocator, arena: Allocator, io: Io) !void {
        t.models = try t.discover(gpa, arena, io, t.server);
        t.coach_server = t.server;
        if (t.models.coaches.len > 0 or t.server.isLocal()) return;
        t.coach_server = .local;
        const own = t.discover(gpa, arena, io, .local) catch |err| {
            t.failure = null;
            return if (err == error.Canceled) error.Canceled;
        };
        t.models.coaches = own.coaches;
    }

    fn discover(t: *Task, gpa: Allocator, arena: Allocator, io: Io, server: Server) !Models {
        const tags = try request(gpa, arena, io, server, "/api/tags", null);
        if (tags.status == .ok) if (readModels(arena, tags.body)) |found| return found else |err| switch (err) {
            error.NotAModelList => {},
            error.OutOfMemory => return error.OutOfMemory,
        };
        const list = try request(gpa, arena, io, server, "/v1/models", null);
        if (list.status != .ok) return t.fail(arena, list);
        return readModels(arena, list.body) catch |err| switch (err) {
            error.NotAModelList => {
                t.failure = "This server does not list any models.";
                return error.RequestFailed;
            },
            error.OutOfMemory => error.OutOfMemory,
        };
    }

    fn analyze(t: *Task, arena: Allocator, io: Io, budget: Io.Duration, worst: i32) !void {
        var lines: search.Lines = .{};
        try search.analyze(io, &t.board, budget, 12, &lines);
        t.candidates = try brain.shortlist(arena, &t.board, &lines, worst);
    }

    fn rank(t: *Task, gpa: Allocator, arena: Allocator, io: Io) !void {
        try t.analyze(arena, io, .fromMilliseconds(800), brain.playable);
        if (t.candidates.len == 0) return;
        const reply = try request(gpa, arena, io, t.server, "/v1/systemone", try brain.ratingRequest(arena, t.model, &t.board, t.candidates));
        if (reply.status != .ok) return t.fail(arena, reply);
        try brain.applyRatings(arena, reply.body, t.candidates);
    }

    fn explain(t: *Task, gpa: Allocator, arena: Allocator, io: Io) !void {
        try t.analyze(arena, io, .fromMilliseconds(2000), std.math.maxInt(i32));
        if (t.candidates.len == 0) return;
        const payload = try brain.coachRequest(arena, t.model, &t.board, t.candidates);

        var client: std.http.Client = .{ .allocator = gpa, .io = io };
        defer client.deinit();
        const url = try std.fmt.allocPrint(arena, "{s}/api/chat", .{try t.server.base()});
        var req = try client.request(.POST, try std.Uri.parse(url), .{
            .redirect_behavior = .unhandled,
            .headers = try headers(arena, t.server),
        });
        defer req.deinit();
        try req.sendBodyComplete(payload);
        var response = try req.receiveHead(&.{});
        const status = response.head.status;
        const reader = response.reader(try arena.alloc(u8, 64 * 1024));
        if (status != .ok) return t.fail(arena, .{ .status = status, .body = try reader.allocRemaining(arena, .limited(64 * 1024)) });

        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        while (try reader.takeDelimiter('\n')) |line| {
            _ = scratch.reset(.retain_capacity);
            const Chunk = struct {
                message: struct { content: []const u8 = "" } = .{},
                @"error": std.json.Value = .null,
            };
            const chunk = try std.json.parseFromSliceLeaky(Chunk, scratch.allocator(), line, .{ .ignore_unknown_fields = true });
            if (chunk.@"error" != .null) return t.fail(arena, .{ .status = status, .body = line });
            t.append(chunk.message.content);
        }
    }

    fn append(t: *Task, piece: []const u8) void {
        const at = t.text_len.load(.monotonic);
        const n = @min(piece.len, t.text.len - at);
        @memcpy(t.text[at..][0..n], piece[0..n]);
        t.text_len.store(at + n, .release);
    }

    fn fail(t: *Task, arena: Allocator, reply: Reply) error{ RequestFailed, OutOfMemory } {
        t.failure = switch (reply.status.class()) {
            .redirect => "This address redirects elsewhere. Enter the final address.",
            else => switch (reply.status) {
                .unauthorized, .forbidden => "The server refused the API token. Check it in AI settings.",
                else => try errorText(arena, reply),
            },
        };
        return error.RequestFailed;
    }
};

const Reply = struct { status: std.http.Status, body: []const u8 };

fn headers(arena: Allocator, server: Server) Allocator.Error!std.http.Client.Request.Headers {
    return .{
        .accept_encoding = .omit,
        .content_type = .{ .override = "application/json" },
        .authorization = if (server.token.len == 0) .omit else .{ .override = try std.fmt.allocPrint(arena, "Bearer {s}", .{server.token}) },
    };
}

fn request(gpa: Allocator, arena: Allocator, io: Io, server: Server, path: []const u8, payload: ?[]const u8) !Reply {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var body: Io.Writer.Allocating = .init(arena);
    const result = try client.fetch(.{
        .location = .{ .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ try server.base(), path }) },
        .payload = payload,
        .response_writer = &body.writer,
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = try headers(arena, server),
    });
    return .{ .status = result.status, .body = body.written() };
}

fn errorText(arena: Allocator, reply: Reply) Allocator.Error![]const u8 {
    const Failure = struct { @"error": std.json.Value };
    const parsed = std.json.parseFromSliceLeaky(Failure, arena, reply.body, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return std.fmt.allocPrint(arena, "The server answered with HTTP status {d}.", .{@backingInt(reply.status)}),
    };
    return switch (parsed.@"error") {
        .string => |s| s,
        .object => |o| if (o.get("message")) |m| if (m == .string) m.string else "The server reported an error." else "The server reported an error.",
        else => "The server reported an error.",
    };
}

fn readModels(arena: Allocator, body: []const u8) error{ NotAModelList, OutOfMemory }!Models {
    const root = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.NotAModelList,
    };
    if (root != .object) return error.NotAModelList;
    const list = root.object.get("models") orelse root.object.get("data") orelse return error.NotAModelList;
    if (list != .array) return error.NotAModelList;

    var brains: std.ArrayList([]const u8) = .empty;
    var coaches: std.ArrayList([]const u8) = .empty;
    var unlabelled = false;
    for (list.array.items) |item| {
        if (item != .object) continue;
        const name = item.object.get("name") orelse item.object.get("id") orelse continue;
        if (name != .string) continue;
        switch (item.object.get("capabilities") orelse .null) {
            .array => |tags| {
                if (contains(tags, "decision")) try brains.append(arena, name.string);
                if (contains(tags, "completion")) try coaches.append(arena, name.string);
            },
            .object => |o| {
                const questions = o.get("questions") orelse continue;
                if (questions == .array and contains(questions.array, "score")) try brains.append(arena, name.string);
            },
            else => {
                unlabelled = true;
                try brains.append(arena, name.string);
            },
        }
    }
    preferFirst(brains.items, &.{ "tev1", "d3", "d1" });
    preferFirst(coaches.items, &.{ "muse-glimmer", "qwen4" });
    return .{ .brains = brains.items, .coaches = coaches.items, .unlabelled = unlabelled };
}

fn contains(list: std.json.Array, wanted: []const u8) bool {
    for (list.items) |v| if (v == .string and std.mem.eql(u8, v.string, wanted)) return true;
    return false;
}

fn preferFirst(names: [][]const u8, wanted: []const []const u8) void {
    std.sort.insertion([]const u8, names, wanted, struct {
        fn rankOf(list: []const []const u8, name: []const u8) usize {
            for (list, 0..) |w, i| if (std.mem.startsWith(u8, name, w)) return i;
            return list.len;
        }
        fn before(list: []const []const u8, a: []const u8, b: []const u8) bool {
            return rankOf(list, a) < rankOf(list, b);
        }
    }.before);
}

fn expectNames(expected: []const []const u8, actual: []const []const u8) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| try std.testing.expectEqualStrings(e, a);
}

test "models are read from every known kind of list" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();

    const ollama = try readModels(arena,
        \\{"models":[{"name":"d1:3b","capabilities":["decision","vision"]},{"name":"qwen4","capabilities":["completion"]},{"name":"tev1:4b","capabilities":["decision"]},{"name":"embed","capabilities":["embedding"]}]}
    );
    try expectNames(&.{ "tev1:4b", "d1:3b" }, ollama.brains);
    try expectNames(&.{"qwen4"}, ollama.coaches);

    const system_one = try readModels(arena,
        \\{"models":[{"id":"jev","name":"jev","capabilities":{"questions":["choice","score"]}},{"name":"locator","capabilities":{"questions":["choice"]}}]}
    );
    try expectNames(&.{"jev"}, system_one.brains);
    try std.testing.expect(!system_one.unlabelled);

    const plain = try readModels(arena,
        \\{"object":"list","data":[{"id":"a"},{"id":"b"}]}
    );
    try expectNames(&.{ "a", "b" }, plain.brains);
    try std.testing.expect(plain.unlabelled);

    for ([_][]const u8{ "<html>", "[]", "{}", "{\"models\":3}" }) |junk| try std.testing.expectError(error.NotAModelList, readModels(arena, junk));
}

test "server addresses" {
    for ([_][]const u8{ "http://a:1", " http://a:1/ ", "http://a:1/v1", "http://a:1/v1/systemone", "http://a:1/api/" }) |url| {
        try std.testing.expectEqualStrings("http://a:1", try (Server{ .url = url }).base());
    }
    for ([_][]const u8{ "", "a", "localhost:11434", "ftp://a", "http://", "http://user@a" }) |url| {
        try std.testing.expectError(error.InvalidUrl, (Server{ .url = url }).base());
    }
    try std.testing.expect(Server.local.isLocal());
    try std.testing.expect(!(Server{ .url = "http://localhost.evil.com" }).isLocal());
    try std.testing.expect((Server{ .url = "http://a", .token = "x" }).exposesToken());
    try std.testing.expect(!(Server{ .url = "https://a", .token = "x" }).exposesToken());
    try std.testing.expect(!(Server{ .url = "http://localhost:1", .token = "x" }).exposesToken());
}

const FakeServer = struct {
    listener: Io.net.Server,
    replies: []const []const u8,
    seen: [4][1024]u8 = undefined,
    seen_len: [4]usize = @splat(0),

    fn serve(s: *FakeServer, io: Io) !void {
        for (s.replies, 0..) |reply, i| {
            var stream = try s.listener.accept(io);
            defer stream.close(io);
            var in: [1024]u8 = undefined;
            var reader = stream.reader(io, &in);
            while (try reader.interface.takeDelimiter('\n')) |line| {
                if (line.len <= 1) break;
                @memcpy(s.seen[i][s.seen_len[i]..][0..line.len], line);
                s.seen_len[i] += line.len;
            }
            var out: [1024]u8 = undefined;
            var writer = stream.writer(io, &out);
            try writer.interface.writeAll(reply);
            try writer.interface.flush();
        }
    }
};

test "discovery sends the token, falls back to the other list and never follows a redirect" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const list = "{\"models\":[{\"name\":\"jev\",\"capabilities\":{\"questions\":[\"score\"]}}]}";
    const ok = std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ list.len, list });
    const missing = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    const moved = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

    var fake: FakeServer = .{ .listener = try address.listen(io, .{}), .replies = &.{ missing, ok, moved, moved } };
    defer fake.listener.deinit(io);
    var serving = try io.concurrent(FakeServer.serve, .{ &fake, io });
    defer serving.cancel(io) catch {};

    var url: [64]u8 = undefined;
    const server: Server = .{
        .url = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{fake.listener.socket.address.getPort()}),
        .token = "secret",
    };
    const good = try Task.start(gpa, io, server, .models, .initial, "");
    defer good.destroy(gpa, io);
    while (!good.finished(io)) try io.sleep(.fromMilliseconds(2), .awake);
    try std.testing.expectEqual(null, good.failure);
    try expectNames(&.{"jev"}, good.models.brains);
    for (0..2) |i| try std.testing.expect(std.mem.indexOf(u8, fake.seen[i][0..fake.seen_len[i]], "authorization: Bearer secret") != null);

    const redirected = try Task.start(gpa, io, server, .models, .initial, "");
    defer redirected.destroy(gpa, io);
    while (!redirected.finished(io)) try io.sleep(.fromMilliseconds(2), .awake);
    try std.testing.expectEqualStrings("This address redirects elsewhere. Enter the final address.", redirected.failure.?);
}
