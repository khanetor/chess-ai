const std = @import("std");
const chess = @import("chess.zig");
const search = @import("search.zig");
const brain = @import("brain.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const host = "http://127.0.0.1:11434";

pub const Job = enum { models, rank, explain };

pub const Task = struct {
    gpa: Allocator,
    io: Io,
    arena: std.heap.ArenaAllocator,
    future: Io.Future(void),
    done: std.atomic.Value(bool) = .init(false),
    job: Job,
    board: chess.Board,
    model: []const u8,

    failure: ?[]const u8 = null,
    brains: []const []const u8 = &.{},
    coaches: []const []const u8 = &.{},
    candidates: []brain.Candidate = &.{},
    text: [16 * 1024]u8 = undefined,
    text_len: std.atomic.Value(usize) = .init(0),

    pub fn start(gpa: Allocator, io: Io, job: Job, board: chess.Board, model: []const u8) !*Task {
        const t = try gpa.create(Task);
        errdefer gpa.destroy(t);
        t.* = .{
            .gpa = gpa,
            .io = io,
            .arena = .init(gpa),
            .future = undefined,
            .job = job,
            .board = board,
            .model = undefined,
        };
        errdefer t.arena.deinit();
        t.model = try t.arena.allocator().dupe(u8, model);
        t.future = try io.concurrent(run, .{t});
        return t;
    }

    pub fn destroy(t: *Task) void {
        t.future.cancel(t.io);
        t.arena.deinit();
        t.gpa.destroy(t);
    }

    pub fn finished(t: *const Task) bool {
        return t.done.load(.acquire);
    }

    pub fn written(t: *const Task) []const u8 {
        return t.text[0..t.text_len.load(.acquire)];
    }

    fn run(t: *Task) void {
        const result = switch (t.job) {
            .models => t.listModels(),
            .rank => t.rank(),
            .explain => t.explain(),
        };
        result catch |err| {
            if (t.failure == null) t.failure = switch (err) {
                error.ConnectionRefused => "Ollama is not running. Start it and try again.",
                error.Canceled => "Canceled",
                else => @errorName(err),
            };
        };
        t.done.store(true, .release);
    }

    fn listModels(t: *Task) !void {
        const arena = t.arena.allocator();
        const Reply = struct {
            models: []const struct {
                name: []const u8,
                capabilities: []const []const u8 = &.{},
            },
        };
        const body = try t.fetch("/api/tags", null);
        const reply = try std.json.parseFromSliceLeaky(Reply, arena, body, .{ .ignore_unknown_fields = true });
        var brains: std.ArrayList([]const u8) = .empty;
        var coaches: std.ArrayList([]const u8) = .empty;
        for (reply.models) |m| for (m.capabilities) |c| {
            if (std.mem.eql(u8, c, "decision")) try brains.append(arena, m.name);
            if (std.mem.eql(u8, c, "completion")) try coaches.append(arena, m.name);
        };
        preferFirst(brains.items, &.{ "tev1", "d3", "d1" });
        preferFirst(coaches.items, &.{ "muse-glimmer", "qwen4" });
        t.brains = brains.items;
        t.coaches = coaches.items;
    }

    fn analyze(t: *Task, budget: Io.Duration) !void {
        var lines: search.Lines = .{};
        try search.analyze(t.io, &t.board, budget, 12, &lines);
        t.candidates = try brain.shortlist(t.arena.allocator(), &t.board, &lines);
    }

    fn rank(t: *Task) !void {
        const arena = t.arena.allocator();
        try t.analyze(.fromMilliseconds(800));
        if (t.candidates.len == 0) return;
        const body = try t.fetch("/v1/systemone", try brain.ratingRequest(arena, t.model, &t.board, t.candidates));
        try brain.applyRatings(arena, body, t.candidates);
    }

    fn explain(t: *Task) !void {
        try t.analyze(.fromMilliseconds(2000));
        if (t.candidates.len == 0) return;
        const payload = try brain.coachRequest(t.arena.allocator(), t.model, &t.board, t.candidates);

        var client: std.http.Client = .{ .allocator = t.gpa, .io = t.io };
        defer client.deinit();
        var request = try client.request(.POST, try std.Uri.parse(host ++ "/api/chat"), .{
            .redirect_behavior = .unhandled,
            .headers = .{ .accept_encoding = .omit, .content_type = .{ .override = "application/json" } },
        });
        defer request.deinit();
        try request.sendBodyComplete(payload);
        var response = try request.receiveHead(&.{});
        const status = response.head.status;
        const buffer = try t.arena.allocator().alloc(u8, 64 * 1024);
        const reader = response.reader(buffer);
        if (status != .ok) return t.fail(try reader.allocRemaining(t.arena.allocator(), .limited(64 * 1024)));

        while (try reader.takeDelimiter('\n')) |line| {
            var scratch: std.heap.ArenaAllocator = .init(t.gpa);
            defer scratch.deinit();
            const Chunk = struct {
                message: struct { content: []const u8 = "" } = .{},
                @"error": ?[]const u8 = null,
            };
            const chunk = try std.json.parseFromSliceLeaky(Chunk, scratch.allocator(), line, .{ .ignore_unknown_fields = true });
            if (chunk.@"error" != null) return t.fail(line);
            t.append(chunk.message.content);
        }
    }

    fn append(t: *Task, piece: []const u8) void {
        const at = t.text_len.load(.monotonic);
        const n = @min(piece.len, t.text.len - at);
        @memcpy(t.text[at..][0..n], piece[0..n]);
        t.text_len.store(at + n, .release);
    }

    fn fetch(t: *Task, comptime path: []const u8, payload: ?[]const u8) ![]const u8 {
        var client: std.http.Client = .{ .allocator = t.gpa, .io = t.io };
        defer client.deinit();
        var body: Io.Writer.Allocating = .init(t.arena.allocator());
        const result = try client.fetch(.{
            .location = .{ .url = host ++ path },
            .payload = payload,
            .response_writer = &body.writer,
            .headers = .{ .accept_encoding = .omit, .content_type = .{ .override = "application/json" } },
        });
        if (result.status != .ok) return t.fail(body.written());
        return body.written();
    }

    fn fail(t: *Task, body: []const u8) error{RequestFailed} {
        const arena = t.arena.allocator();
        const Reply = struct { @"error": []const u8 };
        t.failure = if (std.json.parseFromSliceLeaky(Reply, arena, arena.dupe(u8, body) catch body, .{ .ignore_unknown_fields = true })) |r|
            r.@"error"
        else |_|
            "Ollama returned an unreadable error.";
        return error.RequestFailed;
    }
};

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

test "preferred models come first" {
    var names = [_][]const u8{ "d1:3b", "other", "d3:4b", "tev1:4b" };
    preferFirst(&names, &.{ "tev1", "d3", "d1" });
    try std.testing.expectEqualStrings("tev1:4b", names[0]);
    try std.testing.expectEqualStrings("d3:4b", names[1]);
    try std.testing.expectEqualStrings("other", names[3]);
}
