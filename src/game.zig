const std = @import("std");
const chess = @import("chess.zig");
const Board = chess.Board;
const Move = chess.Move;
const Color = chess.Color;
const Allocator = std.mem.Allocator;

pub const TimeControl = struct {
    label: [:0]const u8,
    kind: [:0]const u8,
    minutes: f64 = 0,
    increment: f64 = 0,

    pub fn timed(t: TimeControl) bool {
        return t.minutes > 0;
    }
};

pub const time_controls = [_]TimeControl{
    .{ .label = "No clock", .kind = "Casual" },
    .{ .label = "1 + 0", .kind = "Bullet", .minutes = 1 },
    .{ .label = "3 + 2", .kind = "Blitz", .minutes = 3, .increment = 2 },
    .{ .label = "5 + 0", .kind = "Blitz", .minutes = 5 },
    .{ .label = "10 + 5", .kind = "Rapid", .minutes = 10, .increment = 5 },
    .{ .label = "15 + 10", .kind = "Rapid", .minutes = 15, .increment = 10 },
    .{ .label = "90 + 30", .kind = "Classical", .minutes = 90, .increment = 30 },
};

pub const Clock = struct {
    seconds: [2]f64,
    increment: f64,

    pub fn init(control: TimeControl) ?Clock {
        if (!control.timed()) return null;
        return .{ .seconds = @splat(control.minutes * 60), .increment = control.increment };
    }

    pub fn format(seconds: f64, buf: *[16]u8) [:0]const u8 {
        const tenths: u64 = @intFromFloat(@ceil(@max(0, seconds) * 10));
        const whole = (tenths + 9) / 10;
        const text = if (tenths < 200)
            std.fmt.bufPrintSentinel(buf, "{d}.{d}", .{ tenths / 10, tenths % 10 }, 0)
        else if (whole >= 3600)
            std.fmt.bufPrintSentinel(buf, "{d}:{d:0>2}:{d:0>2}", .{ whole / 3600, whole / 60 % 60, whole % 60 }, 0)
        else
            std.fmt.bufPrintSentinel(buf, "{d}:{d:0>2}", .{ whole / 60, whole % 60 }, 0);
        return text catch unreachable;
    }
};

pub const Ending = enum {
    checkmate,
    timeout,
    resignation,
    stalemate,
    repetition,
    fifty_moves,
    insufficient_material,
    timeout_draw,
    agreement,

    pub fn text(e: Ending) [:0]const u8 {
        return switch (e) {
            .checkmate => "by checkmate",
            .timeout => "on time",
            .resignation => "by resignation",
            .stalemate => "Stalemate",
            .repetition => "Threefold repetition",
            .fifty_moves => "Fifty-move rule",
            .insufficient_material => "Not enough pieces to mate",
            .timeout_draw => "Time ran out, but a lone king cannot win",
            .agreement => "By agreement",
        };
    }
};

pub const Result = struct {
    winner: ?Color,
    ending: Ending,
};

pub const Played = struct {
    move: Move,
    san: [12]u8,
    san_len: usize,

    pub fn name(p: *const Played) []const u8 {
        return p.san[0..p.san_len];
    }
};

pub const Game = struct {
    positions: std.ArrayList(Board) = .empty,
    played: std.ArrayList(Played) = .empty,
    clock: ?Clock = null,
    result: ?Result = null,

    pub fn init(gpa: Allocator, start: Board, control: TimeControl) Allocator.Error!Game {
        var g: Game = .{ .clock = .init(control) };
        try g.positions.append(gpa, start);
        g.positions.items[0].dropUselessEnPassant();
        g.result = g.judge();
        return g;
    }

    pub fn deinit(g: *Game, gpa: Allocator) void {
        g.positions.deinit(gpa);
        g.played.deinit(gpa);
    }

    pub fn board(g: *const Game) *const Board {
        return &g.positions.items[g.positions.items.len - 1];
    }

    pub fn lastMove(g: *const Game) ?Move {
        const p = g.played.getLastOrNull() orelse return null;
        return p.move;
    }

    pub fn play(g: *Game, gpa: Allocator, move: Move) Allocator.Error!void {
        std.debug.assert(g.result == null);
        const before = g.board().*;
        var record: Played = .{ .move = move, .san = undefined, .san_len = 0 };
        record.san_len = before.san(move, &record.san).len;

        var after = before.apply(move);
        after.dropUselessEnPassant();
        try g.positions.ensureUnusedCapacity(gpa, 1);
        try g.played.ensureUnusedCapacity(gpa, 1);
        g.positions.appendAssumeCapacity(after);
        g.played.appendAssumeCapacity(record);
        if (g.clock) |*c| c.seconds[@backingInt(before.turn)] += c.increment;
        g.result = g.judge();
    }

    pub fn undo(g: *Game) void {
        if (g.played.items.len == 0) return;
        _ = g.played.pop();
        _ = g.positions.pop();
        g.result = null;
    }

    pub fn tick(g: *Game, dt: f64) void {
        if (g.result != null) return;
        const c = if (g.clock) |*c| c else return;
        const turn = g.board().turn;
        const left = &c.seconds[@backingInt(turn)];
        left.* -= dt;
        if (left.* > 0) return;
        left.* = 0;
        g.result = if (g.board().hasOnlyKing(turn.other()))
            .{ .winner = null, .ending = .timeout_draw }
        else
            .{ .winner = turn.other(), .ending = .timeout };
    }

    pub fn resign(g: *Game, who: Color) void {
        if (g.result == null) g.result = .{ .winner = who.other(), .ending = .resignation };
    }

    pub fn agreeDraw(g: *Game) void {
        if (g.result == null) g.result = .{ .winner = null, .ending = .agreement };
    }

    fn judge(g: *const Game) ?Result {
        const b = g.board();
        var list: chess.MoveList = .{};
        b.legalMoves(&list);
        if (list.len == 0) return if (b.inCheck(b.turn))
            .{ .winner = b.turn.other(), .ending = .checkmate }
        else
            .{ .winner = null, .ending = .stalemate };
        if (b.insufficientMaterial()) return .{ .winner = null, .ending = .insufficient_material };
        if (b.halfmove >= 100) return .{ .winner = null, .ending = .fifty_moves };
        var seen: usize = 0;
        for (g.positions.items) |*p| {
            if (p.samePosition(b)) seen += 1;
        }
        if (seen >= 3) return .{ .winner = null, .ending = .repetition };
        return null;
    }
};

fn testGame(fen: []const u8, control: TimeControl) !Game {
    return .init(std.testing.allocator, try Board.parseFen(fen), control);
}

fn testMove(text: *const [4]u8) Move {
    return .{
        .from = chess.square(text[0] - 'a', text[1] - '1'),
        .to = chess.square(text[2] - 'a', text[3] - '1'),
    };
}

test "fool's mate ends the game and undo resumes it" {
    var g = try testGame(chess.start_fen, time_controls[0]);
    defer g.deinit(std.testing.allocator);
    for ([_]*const [4]u8{ "f2f3", "e7e5", "g2g4", "d8h4" }) |m| try g.play(std.testing.allocator, testMove(m));
    try std.testing.expectEqual(Result{ .winner = .black, .ending = .checkmate }, g.result.?);
    try std.testing.expectEqualStrings("Qh4#", g.played.items[3].name());
    g.undo();
    try std.testing.expect(g.result == null);
    try std.testing.expectEqual(Color.black, g.board().turn);
}

test "threefold repetition" {
    var g = try testGame(chess.start_fen, time_controls[0]);
    defer g.deinit(std.testing.allocator);
    for (0..2) |_| for ([_]*const [4]u8{ "g1f3", "g8f6", "f3g1", "f6g8" }) |m| {
        try std.testing.expect(g.result == null);
        try g.play(std.testing.allocator, testMove(m));
    };
    try std.testing.expectEqual(Ending.repetition, g.result.?.ending);
}

test "an imported position with a useless en passant square still counts as repeated" {
    var g = try testGame("rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1", time_controls[0]);
    defer g.deinit(std.testing.allocator);
    for (0..2) |_| for ([_]*const [4]u8{ "g8f6", "g1f3", "f6g8", "f3g1" }) |m| {
        try std.testing.expect(g.result == null);
        try g.play(std.testing.allocator, testMove(m));
    };
    try std.testing.expectEqual(Ending.repetition, g.result.?.ending);
}

test "stalemate and fifty moves" {
    var stale = try testGame("k7/8/1Q6/8/8/8/8/K7 b - - 0 1", time_controls[0]);
    defer stale.deinit(std.testing.allocator);
    try std.testing.expectEqual(Ending.stalemate, stale.result.?.ending);

    var fifty = try testGame("k7/8/8/8/8/8/8/KR6 w - - 99 80", time_controls[0]);
    defer fifty.deinit(std.testing.allocator);
    try fifty.play(std.testing.allocator, testMove("b1b2"));
    try std.testing.expectEqual(Ending.fifty_moves, fifty.result.?.ending);
}

test "clock runs for the side to move, adds increment and flags" {
    var g = try testGame(chess.start_fen, time_controls[2]);
    defer g.deinit(std.testing.allocator);
    g.tick(10);
    try g.play(std.testing.allocator, testMove("e2e4"));
    try std.testing.expectEqual([2]f64{ 172, 180 }, g.clock.?.seconds);
    g.tick(200);
    try std.testing.expectEqual(Result{ .winner = .white, .ending = .timeout }, g.result.?);
}

test "running out of time against a lone king is a draw" {
    var g = try testGame("k7/8/8/8/8/8/8/KR6 w - - 0 1", time_controls[1]);
    defer g.deinit(std.testing.allocator);
    g.tick(61);
    try std.testing.expectEqual(Result{ .winner = null, .ending = .timeout_draw }, g.result.?);
}

test "clock text" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("1:30:00", Clock.format(5400, &buf));
    try std.testing.expectEqualStrings("3:00", Clock.format(180, &buf));
    try std.testing.expectEqualStrings("0:59", Clock.format(58.2, &buf));
    try std.testing.expectEqualStrings("9.5", Clock.format(9.5, &buf));
    try std.testing.expectEqualStrings("0.0", Clock.format(0, &buf));
}

test "running out of memory leaks nothing and keeps the game intact" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(gpa: Allocator) !void {
            var g: Game = try .init(gpa, .initial, time_controls[2]);
            defer g.deinit(gpa);
            for ([_]*const [4]u8{ "e2e4", "e7e5", "g1f3", "b8c6", "f1c4" }) |m| {
                const before = g.positions.items.len;
                g.play(gpa, testMove(m)) catch |err| {
                    try std.testing.expectEqual(before, g.positions.items.len);
                    try std.testing.expectEqual(before - 1, g.played.items.len);
                    return err;
                };
            }
        }
    }.run, .{});
}
