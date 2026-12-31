const std = @import("std");
const chess = @import("chess.zig");
const search = @import("search.zig");
const Board = chess.Board;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

pub const max_candidates = 8;

pub const Candidate = struct {
    line: search.Line,
    san: []const u8,
    facts: []const u8,
    outcome: []const u8,
    rating: ?f32 = null,
};

pub const playable = 100;

pub fn shortlist(arena: Allocator, b: *const Board, lines: *const search.Lines, worst: i32) Allocator.Error![]Candidate {
    var count: usize = 0;
    for (lines.slice()) |*line| {
        if (count < max_candidates and lines.items[0].score - line.score <= worst) count += 1;
    }
    const out = try arena.alloc(Candidate, count);
    for (out, lines.slice()[0..out.len]) |*c, *line| {
        var facts: Writer.Allocating = .init(arena);
        describe(b, line, &facts.writer) catch return error.OutOfMemory;
        var buf: [12]u8 = undefined;
        c.* = .{
            .line = line.*,
            .san = try arena.dupe(u8, b.san(line.move, &buf)),
            .facts = std.mem.trimEnd(u8, facts.written(), " "),
            .outcome = try outcome(arena, b, line),
        };
    }
    return out;
}

fn outcome(arena: Allocator, b: *const Board, line: *const search.Line) Allocator.Error![]const u8 {
    if (!line.exact) return "Weaker";
    if (line.repeats > 1) return "Draw";
    if (line.repeats == 1) return "Repeats";
    if (line.mateIn()) |n| {
        if (n > 0) return std.fmt.allocPrint(arena, "Mate in {d}", .{n});
        return std.fmt.allocPrint(arena, "Mated in {d}", .{-n});
    }
    const swing = materialSwing(b, line);
    const points = (@abs(swing) + 50) / 100;
    if (points == 0) return "Level";
    return std.fmt.allocPrint(arena, "{s} {d} {s}", .{ if (swing > 0) "Wins" else "Loses", points, if (points == 1) "pt" else "pts" });
}

const levels = [_][]const u8{
    "Terrible: loses material or the game",
    "Poor: achieves nothing",
    "Decent: safe and useful",
    "Strong: wins material or improves the position a lot",
    "Winning: checkmate or decisive gain",
};

pub fn ratingRequest(arena: Allocator, model: []const u8, b: *const Board, candidates: []const Candidate) Allocator.Error![]u8 {
    var out: Writer.Allocating = .init(arena);
    writeRatingRequest(arena, &out.writer, model, b, candidates) catch return error.OutOfMemory;
    return out.written();
}

fn writeRatingRequest(arena: Allocator, w: *Writer, model: []const u8, b: *const Board, candidates: []const Candidate) !void {
    var fen: [100]u8 = undefined;
    var js: std.json.Stringify = .{ .writer = w };
    try js.beginObject();
    try js.objectField("model");
    try js.write(model);
    try js.objectField("state");
    try js.write(.{ .game = "chess", .side_to_move = b.turn.name(), .fen = b.writeFen(&fen) });
    try js.objectField("questions");
    try js.beginObject();
    for (candidates, 0..) |c, i| {
        try js.objectField(try std.fmt.allocPrint(arena, "m{d}", .{i}));
        try js.write(.{
            .type = "score",
            .instructions = try std.fmt.allocPrint(arena, "Rate this chess move for {s}: {s}. {s}", .{ b.turn.name(), c.san, c.facts }),
            .criteria = levels,
        });
    }
    try js.endObject();
    try js.endObject();
}

pub fn applyRatings(arena: Allocator, body: []const u8, candidates: []Candidate) !void {
    const Reply = struct {
        answers: std.json.ArrayHashMap(struct { score: f32 }),
    };
    const reply = try std.json.parseFromSliceLeaky(Reply, arena, body, .{ .ignore_unknown_fields = true });
    for (candidates, 0..) |*c, i| {
        const answer = reply.answers.map.get(try std.fmt.allocPrint(arena, "m{d}", .{i})) orelse return error.MissingAnswer;
        c.rating = std.math.clamp(answer.score / (levels.len - 1), 0, 1);
    }
    std.sort.insertion(Candidate, candidates, {}, struct {
        fn before(_: void, x: Candidate, y: Candidate) bool {
            return x.rating.? > y.rating.?;
        }
    }.before);
}

const coach_rules =
    \\You are a friendly chess coach helping a student solve a position.
    \\Every fact below was checked by a chess engine. Rely only on these facts and never invent moves, pieces, threats or variations.
    \\Explain in plain English, in at most 130 words:
    \\1. The best move and the idea behind it.
    \\2. What happens next, following the given line.
    \\3. Why one tempting alternative is worse.
    \\Write short paragraphs of plain text without markdown, headings or symbols.
;

pub fn coachRequest(arena: Allocator, model: []const u8, b: *const Board, candidates: []const Candidate, skip_thinking: bool) Allocator.Error![]u8 {
    var prompt: Writer.Allocating = .init(arena);
    writeCoachPrompt(&prompt.writer, b, candidates) catch return error.OutOfMemory;
    return std.json.Stringify.valueAlloc(arena, .{
        .model = model,
        .stream = true,
        .reasoning_effort = @as(?[]const u8, if (skip_thinking) "none" else null),
        .messages = .{
            .{ .role = "system", .content = coach_rules },
            .{ .role = "user", .content = prompt.written() },
        },
    }, .{ .emit_null_optional_fields = false });
}

fn writeCoachPrompt(w: *Writer, b: *const Board, candidates: []const Candidate) !void {
    var fen: [100]u8 = undefined;
    try w.print("{s} to move. FEN: {s}\n", .{ b.turn.name(), b.writeFen(&fen) });
    if (b.inCheck(b.turn)) try w.print("{s} is in check.\n", .{b.turn.name()});
    for ([_]chess.Color{ .white, .black }) |color| {
        try w.print("{s} pieces:", .{color.name()});
        for (b.squares, 0..) |maybe, i| if (maybe) |p| {
            if (p.color == color) try w.print(" {s} {s},", .{ @tagName(p.kind), &chess.squareName(@intCast(i)) });
        };
        try w.writeByte('\n');
    }
    var best: usize = 0;
    for (candidates, 0..) |c, i| if (c.line.score > candidates[best].line.score) {
        best = i;
    };
    try w.print("\nBest move: {s}. {s}\nLine: ", .{ candidates[best].san, candidates[best].facts });
    try writeLine(w, b, &candidates[best].line);
    try w.writeAll("\n\nAlternatives, all weaker or equal:\n");
    for (candidates, 0..) |c, i| {
        if (i == best) continue;
        try w.print("{s}. {s} Line: ", .{ c.san, c.facts });
        try writeLine(w, b, &c.line);
        try w.writeByte('\n');
    }
}

fn writeLine(w: *Writer, b: *const Board, line: *const search.Line) !void {
    var at = b.*;
    for (line.pv[0..if (line.exact) @min(line.pv_len, 6) else 1]) |m| {
        var buf: [12]u8 = undefined;
        try w.print("{s} {s}, ", .{ at.turn.name(), at.san(m, &buf) });
        at = at.apply(m);
    }
}

pub fn materialSwing(b: *const Board, line: *const search.Line) i32 {
    var at = b.*;
    for (line.pv[0..line.pv_len]) |m| at = at.apply(m);
    const us = b.turn;
    return (search.material(&at, us) - search.material(&at, us.other())) - (search.material(b, us) - search.material(b, us.other()));
}

pub fn describe(b: *const Board, line: *const search.Line, w: *Writer) Writer.Error!void {
    const m = line.move;
    const us = b.turn;
    const piece = b.squares[m.from].?;
    const next = b.apply(m);
    const from = chess.squareName(m.from);
    const to = chess.squareName(m.to);

    if (b.isCastle(m)) {
        try w.writeAll("Castles, moving the king to safety");
    } else {
        try w.print("Moves the {s} from {s} to {s}", .{ @tagName(piece.kind), &from, &to });
        if (b.captured(m)) |victim| try w.print(", capturing a {s}", .{@tagName(victim)});
        if (m.promo) |k| try w.print(", promoting to a {s}", .{@tagName(k)});
    }
    try w.writeAll(". ");

    if (!line.exact) return w.writeAll("Much weaker than the best move.");
    if (line.repeats > 1) return w.writeAll("Repeats the same position for the third time, which is a draw.");
    if (line.repeats == 1) try w.writeAll("Goes back to an earlier position and makes no progress. ");
    if (line.mateIn()) |n| {
        if (n == 1) return w.writeAll("This is checkmate and wins the game now.");
        if (n > 0) return w.print("This forces checkmate in {d} moves.", .{n});
        return w.print("This is a blunder: the opponent can force checkmate in {d}.", .{-n});
    }
    if (next.inCheck(next.turn)) try w.writeAll("Gives check. ");

    const swing = materialSwing(b, line);
    if (@abs(swing) >= 50) {
        const points = (@abs(swing) + 50) / 100;
        try w.print("{s} about {d} {s} of material. ", .{ if (swing > 0) "Wins" else "Loses", points, if (points == 1) "point" else "points" });
    } else try w.writeAll("Keeps material even. ");

    const home: u3 = if (us == .white) 0 else 7;
    if ((piece.kind == .knight or piece.kind == .bishop) and chess.rankOf(m.from) == home and chess.rankOf(m.to) != home)
        try w.writeAll("Develops a new piece. ");
    const minor = piece.kind == .pawn or piece.kind == .knight;
    const centre = minor and (m.to == 27 or m.to == 28 or m.to == 35 or m.to == 36);
    if (centre) try w.writeAll("Takes space in the centre. ");
    if (!b.isCastle(m) and b.canCastle(us) and !next.canCastle(us))
        try w.writeAll("Gives up the right to castle. ");
    if (b.attacked(m.from, us.other()) and !next.attacked(m.to, us.other())) try w.writeAll("Moves the piece out of danger. ");
}

fn testShortlist(arena: Allocator, b: *const Board) ![]Candidate {
    var lines: search.Lines = .{};
    try search.analyze(std.testing.io, b, &.{}, .fromSeconds(60), 3, &lines);
    return shortlist(arena, b, &lines, search.margin);
}

test "blunders are never offered" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const b = try Board.parseFen("r1b1kbnr/ppp2ppp/2nq4/1N2p3/3P4/5N2/PPP1BPPP/R1BQ1RK1 b kq - 1 8");
    var lines: search.Lines = .{};
    try search.analyze(std.testing.io, &b, &.{}, .fromSeconds(60), 3, &lines);
    const list = try shortlist(state.allocator(), &b, &lines, playable);
    try std.testing.expect(list.len > 0);
    for (list) |c| {
        try std.testing.expect(c.line.exact);
        try std.testing.expect(!std.mem.eql(u8, c.san, "Qxd4") and !std.mem.eql(u8, c.san, "Nxd4"));
    }
}

test "ratings reorder the shortlist" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const b = try Board.parseFen("7k/8/8/8/8/8/8/K6R b - - 0 1");
    const list = try testShortlist(arena, &b);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    const second = list[1].san;
    try applyRatings(arena, "{\"answers\":{\"m0\":{\"type\":\"score\",\"score\":1.0},\"m1\":{\"type\":\"score\",\"score\":3}},\"usage\":{}}", list);
    try std.testing.expectEqualStrings(second, list[0].san);
    try std.testing.expectEqual(@as(?f32, 0.75), list[0].rating);
    try std.testing.expectError(error.MissingAnswer, applyRatings(arena, "{\"answers\":{}}", list));
}

test "coach prompt names the mate and the line" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const b = try Board.parseFen("6k1/5ppp/8/8/8/8/8/R6K w - - 0 1");
    const list = try testShortlist(arena, &b);
    try std.testing.expectEqualStrings("Mate in 1", list[0].outcome);
    const body = try coachRequest(arena, "m", &b, list, false);
    try std.testing.expect(std.mem.indexOf(u8, body, "Best move: Ra8#") != null);
    try std.testing.expect(std.mem.indexOf(u8, body, "Line: White Ra8#") != null);
}

test "only the side that had castling rights can give them up" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const cases = .{
        .{ "4k2r/8/8/8/8/8/8/4K3 w k - 0 1", false },
        .{ "4k3/8/8/8/8/8/8/4K2R w K - 0 1", true },
        .{ "4k2r/8/8/8/8/8/8/4K3 b k - 0 1", true },
        .{ "4k3/8/8/8/8/8/8/4K2R b K - 0 1", false },
    };
    inline for (cases) |c| {
        const b = try Board.parseFen(c[0]);
        const king = b.kingSquare(b.turn).?;
        const line: search.Line = .{ .move = .{ .from = king, .to = king - 1 }, .exact = true };
        var facts: Writer.Allocating = .init(state.allocator());
        try describe(&b, &line, &facts.writer);
        try std.testing.expectEqual(c[1], std.mem.indexOf(u8, facts.written(), "right to castle") != null);
    }
}
