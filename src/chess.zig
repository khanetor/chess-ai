const std = @import("std");

pub const Color = enum(u1) {
    white,
    black,

    pub fn other(c: Color) Color {
        return if (c == .white) .black else .white;
    }

    pub fn name(c: Color) []const u8 {
        return if (c == .white) "White" else "Black";
    }
};

pub const Kind = enum(u3) {
    pawn,
    knight,
    bishop,
    rook,
    queen,
    king,

    pub fn letter(k: Kind) u8 {
        return "PNBRQK"[@backingInt(k)];
    }
};

pub const Piece = struct {
    color: Color,
    kind: Kind,

    pub fn fenChar(p: Piece) u8 {
        const c = p.kind.letter();
        return if (p.color == .white) c else std.ascii.toLower(c);
    }

    pub fn fromFenChar(c: u8) ?Piece {
        const kind: Kind = switch (std.ascii.toUpper(c)) {
            'P' => .pawn,
            'N' => .knight,
            'B' => .bishop,
            'R' => .rook,
            'Q' => .queen,
            'K' => .king,
            else => return null,
        };
        return .{ .color = if (std.ascii.isUpper(c)) .white else .black, .kind = kind };
    }
};

pub const Square = u6;

pub fn square(file: usize, rank: usize) Square {
    return @intCast(rank * 8 + file);
}

pub fn fileOf(s: Square) u3 {
    return @intCast(s & 7);
}

pub fn rankOf(s: Square) u3 {
    return @intCast(s >> 3);
}

pub fn squareName(s: Square) [2]u8 {
    return .{ 'a' + @as(u8, fileOf(s)), '1' + @as(u8, rankOf(s)) };
}

pub const Move = struct {
    from: Square,
    to: Square,
    promo: ?Kind = null,

    pub fn eql(a: Move, b: Move) bool {
        return a.from == b.from and a.to == b.to and a.promo == b.promo;
    }
};

pub fn castlingRook(king: Move) Square {
    return if (king.to > king.from) king.from + 3 else king.from - 4;
}

pub const MoveList = struct {
    items: [512]Move = undefined,
    len: usize = 0,

    fn add(l: *MoveList, m: Move) void {
        l.items[l.len] = m;
        l.len += 1;
    }

    pub fn slice(l: *const MoveList) []const Move {
        return l.items[0..l.len];
    }

    pub fn contains(l: *const MoveList, m: Move) bool {
        for (l.slice()) |x| if (x.eql(m)) return true;
        return false;
    }
};

pub const Castling = packed struct(u4) {
    wk: bool = false,
    wq: bool = false,
    bk: bool = false,
    bq: bool = false,
};

const knight_steps = [_][2]i8{ .{ 1, 2 }, .{ 2, 1 }, .{ 2, -1 }, .{ 1, -2 }, .{ -1, -2 }, .{ -2, -1 }, .{ -2, 1 }, .{ -1, 2 } };
const diagonal_steps = [_][2]i8{ .{ 1, 1 }, .{ 1, -1 }, .{ -1, -1 }, .{ -1, 1 } };
const straight_steps = [_][2]i8{ .{ 1, 0 }, .{ 0, -1 }, .{ -1, 0 }, .{ 0, 1 } };
const all_steps = diagonal_steps ++ straight_steps;
const promotions = [_]Kind{ .queen, .rook, .bishop, .knight };

fn offset(s: Square, step: [2]i8) ?Square {
    const f = @as(i8, fileOf(s)) + step[0];
    const r = @as(i8, rankOf(s)) + step[1];
    if (f < 0 or f > 7 or r < 0 or r > 7) return null;
    return @intCast(r * 8 + f);
}

pub const FenError = error{InvalidFen};

pub const SetupError = error{
    MissingKing,
    TooManyKings,
    TooManyPieces,
    PawnOnLastRank,
    OpponentInCheck,
};

pub const start_fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";

pub const Board = struct {
    squares: [64]?Piece = @splat(null),
    turn: Color = .white,
    castling: Castling = .{},
    ep: ?Square = null,
    halfmove: u16 = 0,
    fullmove: u16 = 1,

    pub const initial: Board = blk: {
        @setEvalBranchQuota(10000);
        break :blk parseFen(start_fen) catch unreachable;
    };

    pub fn parseFen(text: []const u8) FenError!Board {
        var b: Board = .{};
        var it = std.mem.tokenizeAny(u8, text, " \t\r\n");

        var file: usize = 0;
        var rank: usize = 7;
        for (it.next() orelse return error.InvalidFen) |c| switch (c) {
            '/' => {
                if (file != 8 or rank == 0) return error.InvalidFen;
                file = 0;
                rank -= 1;
            },
            '1'...'8' => {
                file += c - '0';
                if (file > 8) return error.InvalidFen;
            },
            else => {
                if (file > 7) return error.InvalidFen;
                b.squares[square(file, rank)] = Piece.fromFenChar(c) orelse return error.InvalidFen;
                file += 1;
            },
        };
        if (rank != 0 or file != 8) return error.InvalidFen;

        const turn = it.next() orelse "w";
        b.turn = if (std.mem.eql(u8, turn, "w")) .white else if (std.mem.eql(u8, turn, "b")) .black else return error.InvalidFen;

        for (it.next() orelse "-") |c| switch (c) {
            'K' => b.castling.wk = true,
            'Q' => b.castling.wq = true,
            'k' => b.castling.bk = true,
            'q' => b.castling.bq = true,
            '-' => {},
            else => return error.InvalidFen,
        };
        b.dropImpossibleCastling();

        const ep = it.next() orelse "-";
        if (!std.mem.eql(u8, ep, "-")) {
            if (ep.len != 2 or ep[0] < 'a' or ep[0] > 'h' or ep[1] < '1' or ep[1] > '8') return error.InvalidFen;
            b.ep = square(ep[0] - 'a', ep[1] - '1');
            if (!b.epIsPlausible()) b.ep = null;
        }
        if (it.next()) |t| b.halfmove = std.fmt.parseInt(u16, t, 10) catch return error.InvalidFen;
        if (it.next()) |t| b.fullmove = @max(1, std.fmt.parseInt(u16, t, 10) catch return error.InvalidFen);
        return b;
    }

    pub fn writeFen(b: *const Board, buf: *[100]u8) [:0]const u8 {
        var w: std.Io.Writer = .fixed(buf);
        b.printFen(&w) catch unreachable;
        w.writeByte(0) catch unreachable;
        return buf[0 .. w.end - 1 :0];
    }

    fn printFen(b: *const Board, w: *std.Io.Writer) !void {
        var rank: usize = 8;
        while (rank > 0) {
            rank -= 1;
            var empty: u8 = 0;
            for (0..8) |file| {
                if (b.squares[square(file, rank)]) |p| {
                    if (empty > 0) try w.writeByte('0' + empty);
                    empty = 0;
                    try w.writeByte(p.fenChar());
                } else empty += 1;
            }
            if (empty > 0) try w.writeByte('0' + empty);
            if (rank > 0) try w.writeByte('/');
        }
        try w.writeAll(if (b.turn == .white) " w " else " b ");
        if (b.castling.wk) try w.writeByte('K');
        if (b.castling.wq) try w.writeByte('Q');
        if (b.castling.bk) try w.writeByte('k');
        if (b.castling.bq) try w.writeByte('q');
        if (@as(u4, @bitCast(b.castling)) == 0) try w.writeByte('-');
        if (b.ep) |s| try w.print(" {s} ", .{&squareName(s)}) else try w.writeAll(" - ");
        try w.print("{d} {d}", .{ b.halfmove, b.fullmove });
    }

    fn isPiece(b: *const Board, s: Square, color: Color, kind: Kind) bool {
        const p = b.squares[s] orelse return false;
        return p.color == color and p.kind == kind;
    }

    pub fn canCastle(b: *const Board, color: Color) bool {
        return if (color == .white) b.castling.wk or b.castling.wq else b.castling.bk or b.castling.bq;
    }

    pub fn dropUselessEnPassant(b: *Board) void {
        const ep = b.ep orelse return;
        var replies: MoveList = .{};
        b.legalMoves(&replies);
        for (replies.slice()) |r| {
            if (r.to == ep and b.squares[r.from].?.kind == .pawn) return;
        }
        b.ep = null;
    }

    pub fn dropImpossibleCastling(b: *Board) void {
        const wk = b.isPiece(4, .white, .king);
        const bk = b.isPiece(60, .black, .king);
        b.castling.wk = b.castling.wk and wk and b.isPiece(7, .white, .rook);
        b.castling.wq = b.castling.wq and wk and b.isPiece(0, .white, .rook);
        b.castling.bk = b.castling.bk and bk and b.isPiece(63, .black, .rook);
        b.castling.bq = b.castling.bq and bk and b.isPiece(56, .black, .rook);
    }

    fn epIsPlausible(b: *const Board) bool {
        const s = b.ep orelse return false;
        const forward: i8 = if (b.turn == .white) 1 else -1;
        if (rankOf(s) != @as(u3, if (b.turn == .white) 5 else 2)) return false;
        if (b.squares[s] != null) return false;
        if (b.squares[offset(s, .{ 0, forward }).?] != null) return false;
        return b.isPiece(offset(s, .{ 0, -forward }).?, b.turn.other(), .pawn);
    }

    pub fn validate(b: *const Board) SetupError!void {
        var kings = [2]usize{ 0, 0 };
        var count = [2]usize{ 0, 0 };
        for (b.squares, 0..) |maybe, i| {
            const p = maybe orelse continue;
            count[@backingInt(p.color)] += 1;
            if (p.kind == .king) kings[@backingInt(p.color)] += 1;
            const rank = i / 8;
            if (p.kind == .pawn and (rank == 0 or rank == 7)) return error.PawnOnLastRank;
        }
        if (kings[0] == 0 or kings[1] == 0) return error.MissingKing;
        if (kings[0] > 1 or kings[1] > 1) return error.TooManyKings;
        if (count[0] > 16 or count[1] > 16) return error.TooManyPieces;
        if (b.inCheck(b.turn.other())) return error.OpponentInCheck;
    }

    pub fn kingSquare(b: *const Board, color: Color) ?Square {
        for (0..64) |i| if (b.isPiece(@intCast(i), color, .king)) return @intCast(i);
        return null;
    }

    pub fn inCheck(b: *const Board, color: Color) bool {
        return b.attacked(b.kingSquare(color) orelse return false, color.other());
    }

    pub fn attacked(b: *const Board, s: Square, by: Color) bool {
        const back: i8 = if (by == .white) -1 else 1;
        for ([_]i8{ -1, 1 }) |df| {
            if (offset(s, .{ df, back })) |o| if (b.isPiece(o, by, .pawn)) return true;
        }
        for (knight_steps) |step| {
            if (offset(s, step)) |o| if (b.isPiece(o, by, .knight)) return true;
        }
        for (all_steps, 0..) |step, i| {
            const slider: Kind = if (i < diagonal_steps.len) .bishop else .rook;
            var at = offset(s, step);
            var first = true;
            while (at) |o| : (at = offset(o, step)) {
                if (b.squares[o]) |p| {
                    if (p.color == by and (p.kind == .queen or p.kind == slider or (first and p.kind == .king))) return true;
                    break;
                }
                first = false;
            }
        }
        return false;
    }

    fn pseudoMoves(b: *const Board, list: *MoveList, captures_only: bool) void {
        for (b.squares, 0..) |maybe, i| {
            const p = maybe orelse continue;
            if (p.color != b.turn) continue;
            const from: Square = @intCast(i);
            switch (p.kind) {
                .pawn => b.pawnMoves(from, list, captures_only),
                .knight => b.stepMoves(from, &knight_steps, false, list, captures_only),
                .bishop => b.stepMoves(from, &diagonal_steps, true, list, captures_only),
                .rook => b.stepMoves(from, &straight_steps, true, list, captures_only),
                .queen => b.stepMoves(from, &all_steps, true, list, captures_only),
                .king => {
                    b.stepMoves(from, &all_steps, false, list, captures_only);
                    if (!captures_only) b.castlingMoves(from, list);
                },
            }
        }
    }

    fn stepMoves(b: *const Board, from: Square, steps: []const [2]i8, slides: bool, list: *MoveList, captures_only: bool) void {
        for (steps) |step| {
            var at = offset(from, step);
            while (at) |to| : (at = offset(to, step)) {
                if (b.squares[to]) |p| {
                    if (p.color != b.turn) list.add(.{ .from = from, .to = to });
                    break;
                }
                if (!captures_only) list.add(.{ .from = from, .to = to });
                if (!slides) break;
            }
        }
    }

    fn pawnMoves(b: *const Board, from: Square, list: *MoveList, captures_only: bool) void {
        const forward: i8 = if (b.turn == .white) 1 else -1;
        const home: u3 = if (b.turn == .white) 1 else 6;
        if (offset(from, .{ 0, forward })) |to| if (b.squares[to] == null) {
            const promotes = rankOf(to) == 0 or rankOf(to) == 7;
            if (promotes or !captures_only) addPawnMove(from, to, list);
            if (!captures_only and rankOf(from) == home) {
                const two = offset(to, .{ 0, forward }).?;
                if (b.squares[two] == null) list.add(.{ .from = from, .to = two });
            }
        };
        for ([_]i8{ -1, 1 }) |df| {
            const to = offset(from, .{ df, forward }) orelse continue;
            const hits = if (b.squares[to]) |p| p.color != b.turn else b.ep == to;
            if (hits) addPawnMove(from, to, list);
        }
    }

    fn addPawnMove(from: Square, to: Square, list: *MoveList) void {
        if (rankOf(to) == 0 or rankOf(to) == 7) {
            for (promotions) |k| list.add(.{ .from = from, .to = to, .promo = k });
        } else list.add(.{ .from = from, .to = to });
    }

    fn castlingMoves(b: *const Board, from: Square, list: *MoveList) void {
        const enemy = b.turn.other();
        const king_side = if (b.turn == .white) b.castling.wk else b.castling.bk;
        const queen_side = if (b.turn == .white) b.castling.wq else b.castling.bq;
        if (!king_side and !queen_side) return;
        if (b.attacked(from, enemy)) return;
        if (king_side and b.squares[from + 1] == null and b.squares[from + 2] == null and !b.attacked(from + 1, enemy))
            list.add(.{ .from = from, .to = from + 2 });
        if (queen_side and b.squares[from - 1] == null and b.squares[from - 2] == null and b.squares[from - 3] == null and !b.attacked(from - 1, enemy))
            list.add(.{ .from = from, .to = from - 2 });
    }

    pub fn legalMoves(b: *const Board, list: *MoveList) void {
        b.filterLegal(list, false);
    }

    pub fn legalCaptures(b: *const Board, list: *MoveList) void {
        b.filterLegal(list, true);
    }

    fn filterLegal(b: *const Board, list: *MoveList, captures_only: bool) void {
        list.len = 0;
        b.pseudoMoves(list, captures_only);
        var kept: usize = 0;
        for (0..list.len) |i| {
            const next = b.apply(list.items[i]);
            if (next.inCheck(b.turn)) continue;
            list.items[kept] = list.items[i];
            kept += 1;
        }
        list.len = kept;
    }

    pub fn isCapture(b: *const Board, m: Move) bool {
        return b.captured(m) != null;
    }

    pub fn captured(b: *const Board, m: Move) ?Kind {
        if (b.squares[m.to]) |p| return p.kind;
        if (b.squares[m.from].?.kind == .pawn and fileOf(m.from) != fileOf(m.to)) return .pawn;
        return null;
    }

    pub fn isCastle(b: *const Board, m: Move) bool {
        return b.squares[m.from].?.kind == .king and @max(m.from, m.to) - @min(m.from, m.to) == 2;
    }

    pub fn apply(b: *const Board, m: Move) Board {
        var n = b.*;
        const piece = b.squares[m.from].?;
        const takes = b.captured(m) != null;

        n.squares[m.from] = null;
        n.squares[m.to] = .{ .color = piece.color, .kind = m.promo orelse piece.kind };
        n.ep = null;

        if (piece.kind == .pawn) {
            if (takes and b.squares[m.to] == null) n.squares[square(fileOf(m.to), rankOf(m.from))] = null;
            if (@max(m.from, m.to) - @min(m.from, m.to) == 16) {
                const enemy = piece.color.other();
                for ([_]i8{ -1, 1 }) |df| {
                    const beside = offset(m.to, .{ df, 0 }) orelse continue;
                    if (b.isPiece(beside, enemy, .pawn)) n.ep = @intCast((@as(u8, m.from) + m.to) / 2);
                }
            }
        }
        if (b.isCastle(m)) {
            const rook_from = castlingRook(m);
            const rook_to: Square = if (m.to > m.from) m.from + 1 else m.from - 1;
            n.squares[rook_to] = n.squares[rook_from];
            n.squares[rook_from] = null;
        }
        for ([_]Square{ m.from, m.to }) |s| switch (s) {
            0 => n.castling.wq = false,
            4 => {
                n.castling.wk = false;
                n.castling.wq = false;
            },
            7 => n.castling.wk = false,
            56 => n.castling.bq = false,
            60 => {
                n.castling.bk = false;
                n.castling.bq = false;
            },
            63 => n.castling.bk = false,
            else => {},
        };
        n.halfmove = if (takes or piece.kind == .pawn) 0 else b.halfmove +| 1;
        if (b.turn == .black) n.fullmove = b.fullmove +| 1;
        n.turn = b.turn.other();
        return n;
    }

    pub fn samePosition(a: *const Board, b: *const Board) bool {
        return a.turn == b.turn and a.castling == b.castling and a.ep == b.ep and std.meta.eql(a.squares, b.squares);
    }

    pub fn hasOnlyKing(b: *const Board, color: Color) bool {
        for (b.squares) |maybe| if (maybe) |p| {
            if (p.color == color and p.kind != .king) return false;
        };
        return true;
    }

    pub fn insufficientMaterial(b: *const Board) bool {
        var knights: usize = 0;
        var bishops = [2]usize{ 0, 0 };
        for (b.squares, 0..) |maybe, i| if (maybe) |p| switch (p.kind) {
            .king => {},
            .knight => knights += 1,
            .bishop => bishops[(i / 8 + i % 8) % 2] += 1,
            else => return false,
        };
        if (knights == 0) return bishops[0] == 0 or bishops[1] == 0;
        return knights == 1 and bishops[0] + bishops[1] == 0;
    }

    pub fn san(b: *const Board, m: Move, buf: *[12]u8) [:0]const u8 {
        var w: std.Io.Writer = .fixed(buf);
        b.printSan(m, &w) catch unreachable;
        w.writeByte(0) catch unreachable;
        return buf[0 .. w.end - 1 :0];
    }

    fn printSan(b: *const Board, m: Move, w: *std.Io.Writer) !void {
        const piece = b.squares[m.from].?;
        var list: MoveList = .{};
        if (b.isCastle(m)) {
            try w.writeAll(if (m.to > m.from) "O-O" else "O-O-O");
        } else {
            if (piece.kind == .pawn) {
                if (b.isCapture(m)) try w.writeByte(squareName(m.from)[0]);
            } else {
                try w.writeByte(piece.kind.letter());
                var rivals = false;
                var same_file = false;
                var same_rank = false;
                b.legalMoves(&list);
                for (list.slice()) |o| {
                    if (o.to != m.to or o.from == m.from or b.squares[o.from].?.kind != piece.kind) continue;
                    rivals = true;
                    if (fileOf(o.from) == fileOf(m.from)) same_file = true;
                    if (rankOf(o.from) == rankOf(m.from)) same_rank = true;
                }
                const from = squareName(m.from);
                if (rivals and (!same_file or same_rank)) try w.writeByte(from[0]);
                if (same_file) try w.writeByte(from[1]);
            }
            if (b.isCapture(m)) try w.writeByte('x');
            try w.writeAll(&squareName(m.to));
            if (m.promo) |k| try w.print("={c}", .{k.letter()});
        }
        const next = b.apply(m);
        if (next.inCheck(next.turn)) {
            next.legalMoves(&list);
            try w.writeByte(if (list.len == 0) '#' else '+');
        }
    }
};

fn perft(b: *const Board, depth: usize) usize {
    var list: MoveList = .{};
    b.legalMoves(&list);
    if (depth == 1) return list.len;
    var n: usize = 0;
    for (list.slice()) |m| n += perft(&b.apply(m), depth - 1);
    return n;
}

test "perft matches published node counts" {
    const cases = .{
        .{ start_fen, 3, 8902 },
        .{ "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 3, 97862 },
        .{ "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 4, 43238 },
        .{ "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 3, 9467 },
        .{ "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 3, 62379 },
    };
    inline for (cases) |c| {
        const b = try Board.parseFen(c[0]);
        try std.testing.expectEqual(@as(usize, c[2]), perft(&b, c[1]));
    }
}

test "fen round trips and rejects junk" {
    const fens = [_][]const u8{
        start_fen,
        "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R b Kq - 3 17",
        "8/8/8/3pP3/8/8/8/K6k w - d6 0 2",
    };
    for (fens) |f| {
        var buf: [100]u8 = undefined;
        try std.testing.expectEqualStrings(f, (try Board.parseFen(f)).writeFen(&buf));
    }
    for ([_][]const u8{ "", "hello", "8/8/8/8/8/8/8", "9/8/8/8/8/8/8/8 w - - 0 1", "ppppppppp/8/8/8/8/8/8/8 w", "8/8/8/8/8/8/8/8/8 w" }) |f|
        try std.testing.expectError(error.InvalidFen, Board.parseFen(f));
}

test "setup validation" {
    const cases = .{
        .{ "8/8/8/8/8/8/8/K7 w - - 0 1", error.MissingKing },
        .{ "kk6/8/8/8/8/8/8/K7 w - - 0 1", error.TooManyKings },
        .{ "k6P/8/8/8/8/8/8/K7 w - - 0 1", error.PawnOnLastRank },
        .{ "k6R/8/8/8/8/8/8/K7 w - - 0 1", error.OpponentInCheck },
        .{ "k7/8/8/8/8/QQQQQQQQ/QQQQQQQQ/K7 b - - 0 1", error.TooManyPieces },
    };
    inline for (cases) |c| try std.testing.expectError(c[1], (try Board.parseFen(c[0])).validate());
    try Board.initial.validate();
}

test "san notation" {
    const cases = .{
        .{ "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", Move{ .from = 4, .to = 6 }, "O-O" },
        .{ "k7/8/8/8/8/8/8/R4R1K w - - 0 1", Move{ .from = 0, .to = 3 }, "Rad1" },
        .{ "6k1/5ppp/8/8/8/8/8/R6K w - - 0 1", Move{ .from = 0, .to = 56 }, "Ra8#" },
        .{ "8/P6k/8/8/8/8/8/K7 w - - 0 1", Move{ .from = 48, .to = 56, .promo = .knight }, "a8=N" },
        .{ "8/8/8/3pP3/8/8/8/K6k w - d6 0 2", Move{ .from = 36, .to = 43 }, "exd6" },
        .{ "8/8/6k1/Q7/8/8/8/Q3Q2K w - - 0 1", Move{ .from = 0, .to = 18 }, "Qa1c3" },
        .{ "8/k7/8/2R5/8/8/8/2R4K w - - 0 1", Move{ .from = 2, .to = 18 }, "R1c3" },
    };
    inline for (cases) |c| {
        var buf: [12]u8 = undefined;
        const b = try Board.parseFen(c[0]);
        var list: MoveList = .{};
        b.legalMoves(&list);
        try std.testing.expect(list.contains(c[1]));
        try std.testing.expectEqualStrings(c[2], b.san(c[1], &buf));
    }
}

test "insufficient material" {
    const cases = .{
        .{ "k7/8/8/8/8/8/8/K7 w - - 0 1", true },
        .{ "k7/8/8/8/8/8/8/KN6 w - - 0 1", true },
        .{ "kb6/8/8/8/8/8/8/K1B5 w - - 0 1", true },
        .{ "kb6/8/8/8/8/8/8/KB6 w - - 0 1", false },
        .{ "k7/p7/8/8/8/8/8/K7 w - - 0 1", false },
        .{ "kn6/8/8/8/8/8/8/KN6 w - - 0 1", false },
    };
    inline for (cases) |c| try std.testing.expectEqual(c[1], (try Board.parseFen(c[0])).insufficientMaterial());
}

test "castling on both sides" {
    const king = 4;
    const cases = .{
        .{ "4k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", true, true },
        .{ "1r2k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", true, true },
        .{ "3rk3/8/8/8/8/8/8/R3K2R w KQ - 0 1", true, false },
        .{ "2r1k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", true, false },
        .{ "4k3/8/8/8/8/8/8/RN2K2R w KQ - 0 1", true, false },
        .{ "4kr2/8/8/8/8/8/8/R3K2R w KQ - 0 1", false, true },
        .{ "4k3/4r3/8/8/8/8/8/R3K2R w KQ - 0 1", false, false },
        .{ "4k3/8/8/8/8/8/8/R3K2R w K - 0 1", true, false },
    };
    inline for (cases) |c| {
        const b = try Board.parseFen(c[0]);
        var list: MoveList = .{};
        b.legalMoves(&list);
        try std.testing.expectEqual(c[1], list.contains(.{ .from = king, .to = 6 }));
        try std.testing.expectEqual(c[2], list.contains(.{ .from = king, .to = 2 }));
    }
    const black = try Board.parseFen("r3k2r/8/8/8/8/8/8/4K3 b kq - 0 1");
    const after = black.apply(.{ .from = 60, .to = 58 });
    var buf: [100]u8 = undefined;
    try std.testing.expectEqualStrings("2kr3r/8/8/8/8/8/8/4K3 w - - 1 2", after.writeFen(&buf));
}
