const std = @import("std");
const chess = @import("chess.zig");
const Board = chess.Board;
const Move = chess.Move;
const Kind = chess.Kind;
const Io = std.Io;

pub const max_ply = 32;
const infinity = 1_000_000;
const mate_score = 100_000;
const mate_threshold = mate_score - 1000;

pub fn value(k: Kind) i32 {
    return switch (k) {
        .pawn => 100,
        .knight => 320,
        .bishop => 330,
        .rook => 500,
        .queen => 900,
        .king => 0,
    };
}

const pawn_table = [64]i8{
    0,  0,  0,   0,   0,   0,   0,  0,
    50, 50, 50,  50,  50,  50,  50, 50,
    10, 10, 20,  30,  30,  20,  10, 10,
    5,  5,  10,  25,  25,  10,  5,  5,
    0,  0,  0,   20,  20,  0,   0,  0,
    5,  -5, -10, 0,   0,   -10, -5, 5,
    5,  10, 10,  -20, -20, 10,  10, 5,
    0,  0,  0,   0,   0,   0,   0,  0,
};
const knight_table = [64]i8{
    -50, -40, -30, -30, -30, -30, -40, -50,
    -40, -20, 0,   0,   0,   0,   -20, -40,
    -30, 0,   10,  15,  15,  10,  0,   -30,
    -30, 5,   15,  20,  20,  15,  5,   -30,
    -30, 0,   15,  20,  20,  15,  0,   -30,
    -30, 5,   10,  15,  15,  10,  5,   -30,
    -40, -20, 0,   5,   5,   0,   -20, -40,
    -50, -40, -30, -30, -30, -30, -40, -50,
};
const bishop_table = [64]i8{
    -20, -10, -10, -10, -10, -10, -10, -20,
    -10, 0,   0,   0,   0,   0,   0,   -10,
    -10, 0,   5,   10,  10,  5,   0,   -10,
    -10, 5,   5,   10,  10,  5,   5,   -10,
    -10, 0,   10,  10,  10,  10,  0,   -10,
    -10, 10,  10,  10,  10,  10,  10,  -10,
    -10, 5,   0,   0,   0,   0,   5,   -10,
    -20, -10, -10, -10, -10, -10, -10, -20,
};
const rook_table = [64]i8{
    0,  0,  0,  0,  0,  0,  0,  0,
    5,  10, 10, 10, 10, 10, 10, 5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    -5, 0,  0,  0,  0,  0,  0,  -5,
    0,  0,  0,  5,  5,  0,  0,  0,
};
const queen_table = [64]i8{
    -20, -10, -10, -5, -5, -10, -10, -20,
    -10, 0,   0,   0,  0,  0,   0,   -10,
    -10, 0,   5,   5,  5,  5,   0,   -10,
    -5,  0,   5,   5,  5,  5,   0,   -5,
    0,   0,   5,   5,  5,  5,   0,   -5,
    -10, 5,   5,   5,  5,  5,   0,   -10,
    -10, 0,   5,   0,  0,  0,   0,   -10,
    -20, -10, -10, -5, -5, -10, -10, -20,
};
const king_table = [64]i8{
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -30, -40, -40, -50, -50, -40, -40, -30,
    -20, -30, -30, -40, -40, -30, -30, -20,
    -10, -20, -20, -20, -20, -20, -20, -10,
    20,  20,  0,   0,   0,   0,   20,  20,
    20,  30,  10,  0,   0,   10,  30,  20,
};
const king_endgame_table = [64]i8{
    -50, -40, -30, -20, -20, -30, -40, -50,
    -30, -20, -10, 0,   0,   -10, -20, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 30,  40,  40,  30,  -10, -30,
    -30, -10, 20,  30,  30,  20,  -10, -30,
    -30, -30, 0,   0,   0,   0,   -30, -30,
    -50, -30, -30, -30, -30, -30, -30, -50,
};

fn evaluate(b: *const Board) i32 {
    var heavy: i32 = 0;
    for (b.squares) |maybe| if (maybe) |p| {
        if (p.kind != .pawn) heavy += value(p.kind);
    };
    const endgame = heavy <= 2600;
    var score: i32 = 0;
    for (b.squares, 0..) |maybe, i| {
        const p = maybe orelse continue;
        const at = if (p.color == .white) i ^ 56 else i;
        const table: *const [64]i8 = switch (p.kind) {
            .pawn => &pawn_table,
            .knight => &knight_table,
            .bishop => &bishop_table,
            .rook => &rook_table,
            .queen => &queen_table,
            .king => if (endgame) &king_endgame_table else &king_table,
        };
        const worth = value(p.kind) + table[at];
        score += if (p.color == .white) worth else -worth;
    }
    return if (b.turn == .white) score else -score;
}

pub fn material(b: *const Board, color: chess.Color) i32 {
    var total: i32 = 0;
    for (b.squares) |maybe| if (maybe) |p| {
        if (p.color == color) total += value(p.kind);
    };
    return total;
}

pub const Line = struct {
    move: Move,
    score: i32 = 0,
    exact: bool = false,
    repeats: usize = 0,
    pv: [max_ply]Move = undefined,
    pv_len: usize = 0,

    pub fn mateIn(l: *const Line) ?i32 {
        if (l.score > mate_threshold) return @divTrunc(mate_score - l.score + 1, 2);
        if (l.score < -mate_threshold) return -@divTrunc(mate_score + l.score, 2);
        return null;
    }
};

pub const Lines = struct {
    items: [512]Line = undefined,
    len: usize = 0,
    depth: usize = 0,

    pub fn slice(l: *const Lines) []const Line {
        return l.items[0..l.len];
    }
};

const Searcher = struct {
    io: Io,
    deadline: Io.Timestamp,
    nodes: u64 = 0,
    stopped: bool = false,
    canceled: bool = false,
    pv: [max_ply + 1][max_ply + 1]Move = undefined,
    pv_len: [max_ply + 1]usize = @splat(0),

    fn outOfTime(s: *Searcher) bool {
        s.nodes += 1;
        if (s.nodes % 1024 == 0) {
            const now = Io.Timestamp.now(s.io, .awake);
            if (now.nanoseconds >= s.deadline.nanoseconds) s.stopped = true;
            s.io.checkCancel() catch {
                s.canceled = true;
                s.stopped = true;
            };
        }
        return s.stopped;
    }

    fn remember(s: *Searcher, ply: usize, m: Move) void {
        const tail = s.pv_len[ply + 1];
        s.pv[ply][0] = m;
        @memcpy(s.pv[ply][1..][0..tail], s.pv[ply + 1][0..tail]);
        s.pv_len[ply] = tail + 1;
    }

    fn negamax(s: *Searcher, b: *const Board, depth: usize, ply: usize, alpha_in: i32, beta: i32) i32 {
        s.pv_len[ply] = 0;
        if (s.outOfTime()) return 0;
        const checked = b.inCheck(b.turn);
        const drawn = b.halfmove >= 100 or b.insufficientMaterial();
        if (drawn and (!checked or b.hasLegalMove())) return 0;
        if (ply >= max_ply - 1) return evaluate(b);
        if (depth == 0 and !checked) return s.quiesce(b, ply, alpha_in, beta);

        var list: chess.MoveList = .{};
        b.pseudoMoves(&list, false);
        order(b, &list);

        const left = if (checked) depth else depth - 1;
        var alpha = alpha_in;
        var best: i32 = -infinity;
        for (list.slice()) |m| {
            const next = b.apply(m);
            if (next.inCheck(b.turn)) continue;
            const score = -s.negamax(&next, left, ply + 1, -beta, -alpha);
            if (s.stopped) return 0;
            best = @max(best, score);
            if (score > alpha) {
                alpha = score;
                s.remember(ply, m);
            }
            if (alpha >= beta) break;
        }
        if (best == -infinity) return if (checked) -mate_score + @as(i32, @intCast(ply)) else 0;
        return best;
    }

    fn quiesce(s: *Searcher, b: *const Board, ply: usize, alpha_in: i32, beta: i32) i32 {
        if (b.inCheck(b.turn)) return s.negamax(b, 0, ply, alpha_in, beta);
        s.pv_len[ply] = 0;
        if (s.outOfTime()) return 0;
        const stand = evaluate(b);
        if (stand >= beta or ply >= max_ply - 1) return stand;
        var alpha = @max(alpha_in, stand);
        var best = stand;
        var list: chess.MoveList = .{};
        b.pseudoMoves(&list, true);
        order(b, &list);
        for (list.slice()) |m| {
            const next = b.apply(m);
            if (next.inCheck(b.turn)) continue;
            const score = -s.quiesce(&next, ply + 1, -beta, -alpha);
            if (s.stopped) return 0;
            best = @max(best, score);
            if (score > alpha) {
                alpha = score;
                s.remember(ply, m);
            }
            if (alpha >= beta) break;
        }
        return best;
    }
};

fn priority(b: *const Board, m: Move) i32 {
    var p: i32 = 0;
    if (b.captured(m)) |victim| p += 10_000 + value(victim) * 10 - value(b.squares[m.from].?.kind);
    if (m.promo) |k| p += value(k);
    return p;
}

fn order(b: *const Board, list: *chess.MoveList) void {
    std.sort.insertion(Move, list.items[0..list.len], b, struct {
        fn before(board: *const Board, x: Move, y: Move) bool {
            return priority(board, x) > priority(board, y);
        }
    }.before);
}

fn stronger(_: void, a: Line, b: Line) bool {
    return a.score > b.score;
}

pub const Error = error{TooComplex} || Io.Cancelable;

fn occurrences(earlier: []const Board, position: Board) usize {
    var p = position;
    p.dropUselessEnPassant();
    var n: usize = 0;
    for (earlier) |*e| {
        if (e.samePosition(&p)) n += 1;
    }
    return n;
}

pub fn analyze(io: Io, b: *const Board, earlier: []const Board, budget: Io.Duration, max_depth: usize, out: *Lines) Error!void {
    var list: chess.MoveList = .{};
    b.legalMoves(&list);
    order(b, &list);
    out.len = list.len;
    out.depth = 0;
    for (list.slice(), 0..) |m, i| out.items[i] = .{ .move = m, .repeats = occurrences(earlier, b.apply(m)) };
    if (list.len == 0) return;

    var s: Searcher = .{ .io = io, .deadline = Io.Timestamp.now(io, .awake).addDuration(budget) };
    var scratch: [512]Line = undefined;
    for (1..max_depth + 1) |depth| {
        var best: i32 = -infinity;
        for (out.slice(), 0..) |line, i| {
            const floor = @max(-infinity, best -| margin);
            s.pv_len[1] = 0;
            var score = if (line.repeats > 1) 0 else -s.negamax(&b.apply(line.move), depth - 1, 1, -infinity, -floor);
            if (line.repeats > 0) score = @min(score, 0);
            if (s.canceled) return error.Canceled;
            if (s.stopped) return if (out.depth == 0) error.TooComplex;
            best = @max(best, score);
            scratch[i] = .{ .move = line.move, .repeats = line.repeats, .score = score, .exact = score > floor, .pv_len = s.pv_len[1] + 1 };
            scratch[i].pv[0] = line.move;
            @memcpy(scratch[i].pv[1..][0..s.pv_len[1]], s.pv[1][0..s.pv_len[1]]);
        }
        @memcpy(out.items[0..out.len], scratch[0..out.len]);
        std.sort.insertion(Line, out.items[0..out.len], {}, stronger);
        out.depth = depth;
        if (@abs(out.items[0].score) > mate_threshold) return;
    }
}

pub const margin = 400;

fn testAnalyze(fen: []const u8, depth: usize) !Lines {
    const b = try Board.parseFen(fen);
    var out: Lines = .{};
    try analyze(std.testing.io, &b, &.{}, .fromSeconds(60), depth, &out);
    return out;
}

test "finds forced mates" {
    const one = try testAnalyze("6k1/5ppp/8/8/8/8/8/R6K w - - 0 1", 3);
    try std.testing.expectEqual(@as(?i32, 1), one.items[0].mateIn());
    try std.testing.expectEqual(@as(chess.Square, 56), one.items[0].move.to);

    const two = try testAnalyze("kbK5/pp6/1P6/8/8/8/8/R7 w - - 0 1", 4);
    try std.testing.expectEqual(@as(?i32, 2), two.items[0].mateIn());
    try std.testing.expectEqual(@as(chess.Square, 40), two.items[0].move.to);

    const last_chance = try testAnalyze("6k1/5ppp/8/8/8/8/8/R6K w - - 99 80", 3);
    try std.testing.expectEqual(@as(?i32, 1), last_chance.items[0].mateIn());
}

test "a capture that gives check is answered with every legal reply" {
    const lines = try testAnalyze("3r2k1/5ppp/8/8/8/8/3R4/3R3K w - - 0 1", 1);
    try std.testing.expectEqual(@as(chess.Square, 59), lines.items[0].move.to);
    try std.testing.expectEqual(@as(?i32, 1), lines.items[0].mateIn());
}

test "a mating capture beyond the search depth is seen" {
    const lines = try testAnalyze("6k1/1b3ppp/6q1/8/8/8/P4PPP/5RK1 w - - 0 1", 1);
    const passive: Move = .{ .from = 8, .to = 16 };
    for (lines.slice()) |*l| {
        if (l.move.eql(passive)) try std.testing.expectEqual(@as(?i32, -1), l.mateIn());
    }
}

test "running out of time before any answer is an error" {
    var lines: Lines = .{};
    const busy = try Board.parseFen("r1b1k1nr/ppp1qppp/2n5/1N2p3/1b1P4/5N2/PPP1BPPP/R1BQ1RK1 w kq - 1 8");
    try std.testing.expectError(error.TooComplex, analyze(std.testing.io, &busy, &.{}, .fromNanoseconds(-1), 3, &lines));
}

test "sees that it is getting mated" {
    const lines = try testAnalyze("7k/8/6K1/8/8/8/8/R7 b - - 0 1", 3);
    try std.testing.expectEqual(@as(?i32, -1), lines.items[0].mateIn());
}

test "wins a hanging queen and does not grab a defended pawn" {
    const hanging = try testAnalyze("k7/8/8/3q4/8/8/8/K2R4 w - - 0 1", 3);
    try std.testing.expectEqual(@as(chess.Square, 35), hanging.items[0].move.to);
    try std.testing.expect(hanging.items[0].exact);
    try std.testing.expect(!hanging.items[hanging.len - 1].exact);
    const defended = try testAnalyze("k7/8/2p5/3p4/8/8/8/K2Q4 w - - 0 1", 3);
    try std.testing.expect(defended.items[0].move.to != 35);
}

test "cancel stops a long search quickly" {
    const io = std.testing.io;
    var lines: Lines = .{};
    var future = try io.concurrent(analyze, .{ io, &Board.initial, &.{}, .fromSeconds(60), 30, &lines });
    try io.sleep(.fromMilliseconds(300), .awake);
    const before = Io.Timestamp.now(io, .awake);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(before.durationTo(.now(io, .awake)).toMilliseconds() < 200);
}

test "repetition is avoided when winning and only a third one saves a lost game" {
    const winning = "7k/8/8/8/8/8/8/KQ6 w - - 0 1";
    const losing = "7k/8/8/8/8/8/1q6/7K w - - 0 1";
    const cases = .{ .{ winning, 1, false }, .{ winning, 2, false }, .{ losing, 1, null }, .{ losing, 2, true } };
    inline for (cases) |c| {
        const b = try Board.parseFen(c[0]);
        var lines: Lines = .{};
        try analyze(std.testing.io, &b, &.{}, .fromSeconds(60), 2, &lines);
        const again = lines.items[0].move;
        const honest = lines.items[0].score;
        const earlier: [c[1]]Board = @splat(b.apply(again));
        try analyze(std.testing.io, &b, &earlier, .fromSeconds(60), 2, &lines);
        const chosen = lines.items[0].move.eql(again);
        if (@as(?bool, c[2])) |expected| try std.testing.expectEqual(expected, chosen);
        for (lines.slice()) |l| if (l.move.eql(again)) {
            try std.testing.expectEqual(@as(usize, c[1]), l.repeats);
            try std.testing.expectEqual(if (c[1] == 2) 0 else @min(honest, 0), l.score);
        };
    }
}
