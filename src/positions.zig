const std = @import("std");
const Board = @import("chess.zig").Board;
const search = @import("search.zig");

pub const Position = struct {
    name: []const u8,
    goal: []const u8,
    fen: []const u8,

    pub fn board(p: Position) Board {
        return Board.parseFen(p.fen) catch unreachable;
    }
};

pub const famous = [_]Position{
    .{ .name = "START POSITION", .goal = "Play a full game", .fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" },
    .{ .name = "ITALIAN GAME", .goal = "Opening", .fen = "r1bqk1nr/pppp1ppp/2n5/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4" },
    .{ .name = "SICILIAN NAJDORF", .goal = "Opening", .fen = "rnbqkb1r/1p2pppp/p2p1n2/8/3NP3/2N5/PPP2PPP/R1BQKB1R w KQkq - 0 6" },
    .{ .name = "SCHOLAR'S MATE", .goal = "Mate in 1", .fen = "r1bqkb1r/pppp1ppp/2n2n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR w KQkq - 4 4" },
    .{ .name = "BACK RANK MATE", .goal = "Mate in 1", .fen = "6k1/5ppp/8/8/8/8/5PPP/4R1K1 w - - 0 1" },
    .{ .name = "SMOTHERED MATE", .goal = "Mate in 2", .fen = "r6k/6pp/7N/8/8/1Q6/5PPP/6K1 w - - 0 1" },
    .{ .name = "OPERA GAME, 1858", .goal = "Mate in 2", .fen = "4kb1r/p2n1ppp/4q3/4p1B1/4P3/1Q6/PPP2PPP/2KR4 w k - 0 16" },
    .{ .name = "KING AND PAWN", .goal = "White wins", .fen = "4k3/8/4K3/4P3/8/8/8/8 w - - 0 1" },
    .{ .name = "LUCENA", .goal = "White wins", .fen = "3K4/3P2k1/8/8/8/8/2r5/5R2 w - - 0 1" },
    .{ .name = "PHILIDOR", .goal = "Black holds a draw", .fen = "4k3/R7/7r/3KP3/8/8/8/8 b - - 0 1" },
    .{ .name = "RETI, 1921", .goal = "White holds a draw", .fen = "7K/8/k1P5/7p/8/8/8/8 w - - 0 1" },
    .{ .name = "SAAVEDRA, 1895", .goal = "White wins", .fen = "8/8/1KP5/3r4/8/8/8/k7 w - - 0 1" },
};

test "famous positions are playable and their mates are real" {
    const mate = "Mate in ";
    for (famous) |p| {
        const b = try Board.parseFen(p.fen);
        try b.validate();
        if (!std.mem.startsWith(u8, p.goal, mate)) continue;
        var lines: search.Lines = .{};
        try search.analyze(std.testing.io, &b, &.{}, .fromSeconds(60), 4, &lines);
        try std.testing.expectEqual(try std.fmt.parseInt(i32, p.goal[mate.len..], 10), lines.items[0].mateIn());
    }
}
