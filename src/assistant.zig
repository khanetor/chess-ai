const std = @import("std");
const chess = @import("chess.zig");
const search = @import("search.zig");
const brain = @import("brain.zig");
const Name = @import("settings.zig").Name;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Server = struct {
    url: []const u8,
    token: []const u8 = "",
    ollama: bool = false,

    pub const local: Server = .{ .url = "http://localhost:11434" };

    pub fn base(s: Server) error{InvalidUrl}![]const u8 {
        var url = std.mem.trim(u8, s.url, " /");
        for ([_][]const u8{ "/v1/systemone", "/v1", "/api" }) |suffix| {
            if (!std.mem.endsWith(u8, url, suffix)) continue;
            url = std.mem.trimEnd(u8, url[0 .. url.len - suffix.len], "/");
            break;
        }
        const uri = std.Uri.parse(url) catch return error.InvalidUrl;
        const web = std.mem.eql(u8, uri.scheme, "http") or std.mem.eql(u8, uri.scheme, "https");
        const host = uri.host orelse return error.InvalidUrl;
        if (!web or host.isEmpty() or uri.user != null) return error.InvalidUrl;
        return url;
    }

    const Origin = struct { scheme: []const u8, host: []const u8, port: ?u16 };

    fn origin(s: Server) error{InvalidUrl}!Origin {
        const uri = std.Uri.parse(try s.base()) catch return error.InvalidUrl;
        return .{
            .scheme = uri.scheme,
            .host = switch (uri.host.?) {
                .raw, .percent_encoded => |h| h,
            },
            .port = uri.port,
        };
    }

    pub fn sameOrigin(a: Server, b: Server) bool {
        const x = a.origin() catch return false;
        const y = b.origin() catch return false;
        return std.mem.eql(u8, x.scheme, y.scheme) and std.ascii.eqlIgnoreCase(x.host, y.host) and x.port == y.port;
    }

    pub fn isLocal(s: Server) bool {
        const host = (s.origin() catch return false).host;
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

    fn patience(j: Job) Io.Duration {
        return .fromSeconds(switch (j) {
            .models => 15,
            .rank => 120,
            .explain => 240,
        });
    }
};

pub const Models = struct {
    brains: []const []const u8 = &.{},
    coaches: []const []const u8 = &.{},
    unlabelled: bool = false,
    ollama: bool = false,
};

const max_reply = 4 * 1024 * 1024;

pub const Task = struct {
    arena: std.heap.ArenaAllocator.State = .{},
    future: Io.Future(void) = undefined,
    last_heard: std.atomic.Value(i64),
    done: std.atomic.Value(bool) = .init(false),
    job: Job,
    server: Server = undefined,
    board: chess.Board,
    earlier: []const chess.Board = &.{},
    model: []const u8 = undefined,

    failure: ?[]const u8 = null,
    models: Models = .{},
    candidates: []brain.Candidate = &.{},
    text: [16 * 1024]u8 = undefined,
    text_len: std.atomic.Value(usize) = .init(0),

    pub fn start(gpa: Allocator, io: Io, server: Server, job: Job, positions: []const chess.Board, model: []const u8) Allocator.Error!*Task {
        const t = try gpa.create(Task);
        errdefer gpa.destroy(t);
        t.* = .{ .job = job, .board = positions[positions.len - 1], .last_heard = .init(Io.Timestamp.now(io, .awake).toMilliseconds()) };
        var arena = t.arena.promote(gpa);
        errdefer arena.deinit();
        t.server = .{ .url = try arena.allocator().dupe(u8, server.url), .token = try arena.allocator().dupe(u8, server.token), .ollama = server.ollama };
        t.model = try arena.allocator().dupe(u8, model);
        t.earlier = try arena.allocator().dupe(chess.Board, positions[0 .. positions.len - 1]);
        t.arena = arena.state;
        t.future = io.concurrent(run, .{ t, gpa, io }) catch |err| switch (err) {
            error.ConcurrencyUnavailable => {
                t.failure = "Your computer is too busy to start the AI. Try again.";
                t.future = .{ .any_future = null, .result = {} };
                t.done.store(true, .release);
                return t;
            },
        };
        return t;
    }

    pub fn destroy(t: *Task, gpa: Allocator, io: Io) void {
        t.future.cancel(io);
        t.arena.promote(gpa).deinit();
        gpa.destroy(t);
    }

    pub fn finished(t: *Task, io: Io) bool {
        return t.finishedWithin(io, t.job.patience());
    }

    fn finishedWithin(t: *Task, io: Io, patience: Io.Duration) bool {
        if (t.done.load(.acquire)) return true;
        const quiet = Io.Timestamp.now(io, .awake).toMilliseconds() - t.last_heard.load(.monotonic);
        if (quiet < patience.toMilliseconds()) return false;
        t.future.cancel(io);
        t.failure = "The server stopped answering.";
        return true;
    }

    pub fn failed(t: *Task, io: Io) ?[]const u8 {
        return if (t.finished(io)) t.failure else null;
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
            if (t.failure == null) t.failure = if (err == error.ConnectionRefused and t.server.isLocal())
                "No AI found on this computer. Start Ollama, or enter another server in AI settings."
            else
                explainError(err);
        };
        t.arena = arena.state;
        t.done.store(true, .release);
    }

    fn explainError(err: anyerror) []const u8 {
        return switch (err) {
            error.ConnectionRefused => "Nothing answers at this address.",
            error.ReadFailed, error.WriteFailed, error.HttpConnectionClosing, error.ConnectionResetByPeer => "The connection was lost. Try again.",
            error.UnknownHostName, error.NameServerFailure => "This server name does not exist.",
            error.InvalidUrl => "The address must look like https://example.com",
            error.OutOfMemory => "Out of memory.",
            error.StreamTooLong => "The server's answer is too large.",
            error.AnswerTooLong => "The answer got too long and was cut off.",
            error.Interrupted => "The answer stopped halfway. Try again.",
            error.TooComplex => "This position is too complex to analyse in time.",
            error.SyntaxError, error.UnexpectedToken, error.MissingField, error.MissingAnswer, error.UnexpectedEndOfInput => "The server sent an answer this game does not understand.",
            else => @errorName(err),
        };
    }

    fn listModels(t: *Task, gpa: Allocator, arena: Allocator, io: Io) !void {
        const tags = try request(gpa, arena, io, t.server, "/api/tags", null);
        if (tags.status == .ok) if (readModels(arena, tags.body)) |found| {
            t.models = found;
            t.models.ollama = true;
            return;
        } else |err| switch (err) {
            error.NotAModelList => {},
            error.OutOfMemory => return error.OutOfMemory,
        };
        const list = try request(gpa, arena, io, t.server, "/v1/models", null);
        if (list.status != .ok) return t.fail(arena, list);
        t.models = readModels(arena, list.body) catch |err| switch (err) {
            error.NotAModelList => {
                t.failure = "This server does not list any models.";
                return error.RequestFailed;
            },
            error.OutOfMemory => return error.OutOfMemory,
        };
    }

    fn analyze(t: *Task, arena: Allocator, io: Io, budget: Io.Duration, worst: i32) !void {
        var lines: search.Lines = .{};
        try search.analyze(io, &t.board, t.earlier, budget, 12, &lines);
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
        const payload = try brain.coachRequest(arena, t.model, &t.board, t.candidates, t.server.ollama);

        var client: std.http.Client = .{ .allocator = gpa, .io = io };
        defer client.deinit();
        var req = try send(&client, arena, t.server, "/v1/chat/completions", payload);
        defer req.deinit();
        var response = try req.receiveHead(&.{});
        const status = response.head.status;
        const reader = response.reader(try arena.alloc(u8, 64 * 1024));
        if (status != .ok) return t.fail(arena, .{ .status = status, .body = try reader.allocRemaining(arena, .limited(max_reply)) });

        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        while (reader.takeDelimiter('\n') catch |err| switch (err) {
            error.ReadFailed => return error.Interrupted,
            error.StreamTooLong => return error.StreamTooLong,
        }) |line| {
            _ = scratch.reset(.retain_capacity);
            const data = std.mem.trim(u8, std.mem.cutPrefix(u8, line, "data:") orelse continue, " \r");
            if (std.mem.eql(u8, data, "[DONE]")) return;
            const Chunk = struct {
                choices: []const struct {
                    delta: struct {
                        content: ?[]const u8 = null,
                        reasoning: ?[]const u8 = null,
                        reasoning_content: ?[]const u8 = null,
                    } = .{},
                    finish_reason: ?[]const u8 = null,
                } = &.{},
                @"error": std.json.Value = .null,
            };
            const chunk = try std.json.parseFromSliceLeaky(Chunk, scratch.allocator(), data, .{ .ignore_unknown_fields = true });
            if (chunk.@"error" != .null) return t.fail(arena, .{ .status = status, .body = data });
            if (chunk.choices.len == 0) continue;
            const choice = chunk.choices[0];
            const content = choice.delta.content orelse "";
            const thought = choice.delta.reasoning orelse choice.delta.reasoning_content orelse "";
            try t.append(content);
            if (content.len + thought.len > 0)
                t.last_heard.store(Io.Timestamp.now(io, .awake).toMilliseconds(), .monotonic);
            if (choice.finish_reason) |why| return if (std.mem.eql(u8, why, "length")) error.AnswerTooLong else {};
        }
        return error.Interrupted;
    }

    fn append(t: *Task, piece: []const u8) error{AnswerTooLong}!void {
        const at = t.text_len.load(.monotonic);
        if (piece.len > t.text.len - at) return error.AnswerTooLong;
        @memcpy(t.text[at..][0..piece.len], piece);
        t.text_len.store(at + piece.len, .release);
    }

    fn fail(t: *Task, arena: Allocator, reply: Reply) error{ RequestFailed, OutOfMemory } {
        t.failure = switch (reply.status.class()) {
            .redirect => "This address redirects elsewhere. Enter the final address.",
            else => switch (reply.status) {
                .unauthorized, .forbidden => if (t.server.token.len == 0) "This server needs an API token. Add it in AI settings." else "The server refused the API token. Check it in AI settings.",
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

fn send(client: *std.http.Client, arena: Allocator, server: Server, path: []const u8, payload: ?[]u8) !std.http.Client.Request {
    const url = try std.fmt.allocPrint(arena, "{s}{s}", .{ try server.base(), path });
    var req = try client.request(if (payload == null) .GET else .POST, try std.Uri.parse(url), .{
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .headers = try headers(arena, server),
    });
    errdefer req.deinit();
    if (payload) |body| try req.sendBodyComplete(body) else try req.sendBodiless();
    return req;
}

fn request(gpa: Allocator, arena: Allocator, io: Io, server: Server, path: []const u8, payload: ?[]u8) !Reply {
    var client: std.http.Client = .{ .allocator = gpa, .io = io };
    defer client.deinit();
    var req = try send(&client, arena, server, path, payload);
    defer req.deinit();
    var response = try req.receiveHead(&.{});
    const status = response.head.status;
    var buffer: [4096]u8 = undefined;
    return .{ .status = status, .body = try response.reader(&buffer).allocRemaining(arena, .limited(max_reply)) };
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
    var unknown: std.ArrayList([]const u8) = .empty;
    var labelled = false;
    for (list.array.items) |item| {
        if (item != .object) continue;
        const name = item.object.get("id") orelse item.object.get("name") orelse continue;
        if (name != .string or !Name.fits(name.string)) continue;
        const labels = item.object.get("capabilities") orelse .null;
        const questions = if (labels == .object) labels.object.get("questions") else null;
        if (labels == .array) {
            if (contains(labels.array, "decision")) try brains.append(arena, name.string);
            if (contains(labels.array, "completion")) try coaches.append(arena, name.string);
        } else if (questions) |q| {
            if (q == .array and contains(q.array, "score")) try brains.append(arena, name.string);
        } else {
            try unknown.append(arena, name.string);
            continue;
        }
        labelled = true;
    }
    if (!labelled) {
        try brains.appendSlice(arena, unknown.items);
        try coaches.appendSlice(arena, unknown.items);
    }
    preferFirst(brains.items, &.{ "tev1", "d3", "d1" });
    preferFirst(coaches.items, &.{ "muse-glimmer", "qwen4" });
    return .{ .brains = brains.items, .coaches = coaches.items, .unlabelled = !labelled };
}

fn contains(list: std.json.Array, wanted: []const u8) bool {
    for (list.items) |v| if (v == .string and std.mem.eql(u8, v.string, wanted)) return true;
    return false;
}

fn preferFirst(names: [][]const u8, wanted: []const []const u8) void {
    std.sort.block([]const u8, names, wanted, struct {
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
        \\{"models":[{"id":"jev","name":"jev","capabilities":{"questions":["choice","score"]}},{"name":"locator","capabilities":{"questions":["choice"]}},{"name":"extractor","capabilities":{"fields":["text"]}}]}
    );
    try expectNames(&.{"jev"}, system_one.brains);
    try expectNames(&.{}, system_one.coaches);
    try std.testing.expect(!system_one.unlabelled);

    const plain = try readModels(arena,
        \\{"object":"list","data":[{"id":"a","name":"Pretty A"},{"id":"b","capabilities":{"completion_chat":true}},{"id":"bad\nname"}]}
    );
    try expectNames(&.{ "a", "b" }, plain.brains);
    try expectNames(&.{ "a", "b" }, plain.coaches);
    try std.testing.expect(plain.unlabelled);

    const old_ollama = try readModels(arena,
        \\{"models":[{"name":"tev1:4b"},{"name":"qwen4"}]}
    );
    try expectNames(&.{ "tev1:4b", "qwen4" }, old_ollama.brains);
    try expectNames(&.{ "qwen4", "tev1:4b" }, old_ollama.coaches);

    for ([_][]const u8{ "<html>", "[]", "{}", "{\"models\":3}" }) |junk| try std.testing.expectError(error.NotAModelList, readModels(arena, junk));
}

test "server addresses" {
    for ([_][]const u8{ "http://a:1", " http://a:1/ ", "http://a:1/v1", "http://a:1/v1/systemone", "http://a:1/api/" }) |url| {
        try std.testing.expectEqualStrings("http://a:1", try (Server{ .url = url }).base());
    }
    try std.testing.expectEqualStrings("https://a/api", try (Server{ .url = "https://a/api/v1/" }).base());
    for ([_][]const u8{ "", "a", "localhost:11434", "ftp://a", "http://", "http://user@a" }) |url| {
        try std.testing.expectError(error.InvalidUrl, (Server{ .url = url }).base());
    }
    try std.testing.expect((Server{ .url = "https://a/v1" }).sameOrigin(.{ .url = "https://A/" }));
    for ([_][]const u8{ "http://a", "https://a:444", "https://a.evil.com", "junk" }) |url| {
        try std.testing.expect(!(Server{ .url = "https://a" }).sameOrigin(.{ .url = url }));
    }
    try std.testing.expect(Server.local.isLocal());
    try std.testing.expect(!(Server{ .url = "http://localhost.evil.com" }).isLocal());
    try std.testing.expect((Server{ .url = "http://a", .token = "x" }).exposesToken());
    try std.testing.expect(!(Server{ .url = "https://a", .token = "x" }).exposesToken());
    try std.testing.expect(!(Server{ .url = "http://localhost:1", .token = "x" }).exposesToken());
}

const endless = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n";

fn chatReply(comptime body: []const u8) []const u8 {
    return "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" ++ body;
}

fn finish(t: *Task, io: Io) !void {
    while (!t.finished(io)) try io.sleep(.fromMilliseconds(2), .awake);
}

const FakeServer = struct {
    listener: Io.net.Server,
    replies: []const []const u8,
    seen: [12][1024]u8 = undefined,
    seen_len: [12]usize = @splat(0),

    fn serve(s: *FakeServer, io: Io) !void {
        for (s.replies, 0..) |reply, i| {
            var stream = try s.listener.accept(io);
            defer stream.close(io);
            if (reply.len == 0) {
                try io.sleep(.fromSeconds(60), .awake);
                continue;
            }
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
            if (std.mem.eql(u8, reply, endless)) writer.interface.splatByteAll('x', max_reply + 1) catch continue;
            try writer.interface.flush();
        }
    }
};

test "discovery against a server that misbehaves" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const list = "{\"models\":[{\"name\":\"jev\",\"capabilities\":{\"questions\":[\"score\"]}}]}";
    const ok = std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ list.len, list });
    const missing = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    const moved = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

    const hello = ": waiting\n\ndata: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":null,\"reasoning\":\"Hm\"}}]}\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"Hello\"},\"finish_reason\":null}]}\n\n";
    const whole = comptime chatReply(hello ++ "data: {\"choices\":[{\"delta\":{\"content\":\" there\"}}]}\n\ndata: {\"choices\":[],\"usage\":{}}\n\ndata: [DONE]\n\n");
    const half = comptime chatReply(hello);
    const long = comptime chatReply(hello ++ "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n");
    const broke = comptime chatReply(hello ++ "data: {\"error\":{\"message\":\"No credit left\"},\"choices\":[]}\n\n");
    const locked = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

    var fake: FakeServer = .{ .listener = try address.listen(io, .{}), .replies = &.{ missing, ok, moved, moved, endless, whole, half, long, broke, locked, locked, "" } };
    defer fake.listener.deinit(io);
    var serving = try io.concurrent(FakeServer.serve, .{ &fake, io });
    defer serving.cancel(io) catch {};

    var url: [64]u8 = undefined;
    const server: Server = .{
        .url = try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}", .{fake.listener.socket.address.getPort()}),
        .token = "secret",
    };
    const good = try Task.start(gpa, io, server, .models, &.{.initial}, "");
    defer good.destroy(gpa, io);
    try finish(good, io);
    try std.testing.expectEqual(null, good.failure);
    try expectNames(&.{"jev"}, good.models.brains);
    for (0..2) |i| try std.testing.expect(std.mem.indexOf(u8, fake.seen[i][0..fake.seen_len[i]], "authorization: Bearer secret") != null);

    const redirected = try Task.start(gpa, io, server, .models, &.{.initial}, "");
    defer redirected.destroy(gpa, io);
    try finish(redirected, io);
    try std.testing.expectEqualStrings("This address redirects elsewhere. Enter the final address.", redirected.failure.?);

    const flooded = try Task.start(gpa, io, server, .models, &.{.initial}, "");
    defer flooded.destroy(gpa, io);
    try finish(flooded, io);
    try std.testing.expectEqualStrings("The server's answer is too large.", flooded.failure.?);

    const mate = [_]chess.Board{try .parseFen("6k1/5ppp/8/8/8/8/8/R6K w - - 0 1")};
    const complete = try Task.start(gpa, io, server, .explain, &mate, "m");
    defer complete.destroy(gpa, io);
    try finish(complete, io);
    try std.testing.expectEqual(null, complete.failure);
    try std.testing.expectEqualStrings("Hello there", complete.written());

    for ([_][]const u8{ "The answer stopped halfway. Try again.", "The answer got too long and was cut off.", "No credit left" }) |reason| {
        const cut = try Task.start(gpa, io, server, .explain, &mate, "m");
        defer cut.destroy(gpa, io);
        try finish(cut, io);
        try std.testing.expectEqualStrings(reason, cut.failure.?);
        try std.testing.expectEqualStrings("Hello", cut.written());
    }

    const refused = try Task.start(gpa, io, .{ .url = server.url }, .models, &.{.initial}, "");
    defer refused.destroy(gpa, io);
    try finish(refused, io);
    try std.testing.expectEqualStrings("This server needs an API token. Add it in AI settings.", refused.failure.?);

    const silent = try Task.start(gpa, io, server, .models, &.{.initial}, "");
    defer silent.destroy(gpa, io);
    while (!silent.finishedWithin(io, .fromMilliseconds(150))) try io.sleep(.fromMilliseconds(2), .awake);
    try std.testing.expectEqualStrings("The server stopped answering.", silent.failure.?);
}
