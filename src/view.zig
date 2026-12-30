const std = @import("std");
const rl = @import("raylib");
const chess = @import("chess.zig");
const ui = @import("ui.zig");
const Board = chess.Board;
const Move = chess.Move;
const Square = chess.Square;

const left = 60;
const top = 88;
pub const cell = 78;
pub const side = cell * 8;

const Hop = struct { piece: chess.Piece, from: Square, to: Square, captures: bool, t: f32 = 0 };
const Spark = struct { x: f32 = 0, y: f32 = 0, vx: f32 = 0, vy: f32 = 0, life: f32 = 0, color: ui.Color = ui.gold };

pub const Arrow = struct { move: Move, color: ui.Color };

pub const View = struct {
    flipped: bool = false,
    selected: ?Square = null,
    dragging: bool = false,
    legal: chess.MoveList = .{},
    hops: [2]Hop = undefined,
    hop_count: usize = 0,
    bounce: [64]f32 = @splat(0),
    sparks: [96]Spark = @splat(.{}),
    next_spark: usize = 0,

    pub fn corner(v: *const View, s: Square) ui.Vec {
        const file: f32 = @floatFromInt(chess.fileOf(s));
        const rank: f32 = @floatFromInt(chess.rankOf(s));
        return .{
            .x = left + cell * (if (v.flipped) 7 - file else file),
            .y = top + cell * (if (v.flipped) rank else 7 - rank),
        };
    }

    pub fn squareUnderMouse(v: *const View) ?Square {
        if (!ui.hovered(ui.rect(left, top, side - 0.01, side - 0.01))) return null;
        const f: usize = @intFromFloat((ui.input.mouse.x - left) / cell);
        const r: usize = @intFromFloat((ui.input.mouse.y - top) / cell);
        return if (v.flipped) chess.square(7 - f, r) else chess.square(f, 7 - r);
    }

    pub fn deselect(v: *View) void {
        v.selected = null;
        v.dragging = false;
    }

    pub fn clear(v: *View) void {
        v.deselect();
        v.hop_count = 0;
    }

    pub fn busy(v: *const View) bool {
        return v.hop_count > 0;
    }

    pub fn animate(v: *View, before: *const Board, m: Move, dropped: bool) void {
        v.clear();
        const p = before.squares[m.from].?;
        v.hops[0] = .{ .piece = p, .from = m.from, .to = m.to, .captures = before.isCapture(m), .t = if (dropped) 1 else 0 };
        v.hop_count = 1;
        if (before.isCastle(m)) {
            v.hops[1] = .{
                .piece = .{ .color = p.color, .kind = .rook },
                .from = chess.castlingRook(m),
                .to = if (m.to > m.from) m.from + 1 else m.from - 1,
                .captures = false,
            };
            v.hop_count = 2;
        }
    }

    pub fn chooseMove(v: *View, b: *const Board) ?Move {
        const s = v.squareUnderMouse();
        if (ui.input.pressed) {
            const at = s orelse return null;
            if (v.target(b, at)) |m| return m;
            const own = if (b.squares[at]) |p| p.color == b.turn else false;
            if (!own or v.selected == at) {
                v.selected = null;
                return null;
            }
            v.selected = at;
            v.dragging = true;
            v.bounce[at] = 1;
            b.legalMoves(&v.legal);
        } else if (v.dragging and !ui.input.down) {
            v.dragging = false;
            if (s) |at| return v.target(b, at);
        }
        return null;
    }

    fn target(v: *const View, b: *const Board, to: Square) ?Move {
        const from = v.selected orelse return null;
        for (v.legal.slice()) |m| {
            if (m.from != from) continue;
            if (m.to == to or (b.isCastle(m) and to == chess.castlingRook(m))) return m;
        }
        return null;
    }

    fn step(v: *View) void {
        const dt = ui.frame_step;
        for (&v.bounce) |*x| x.* = @max(0, x.* - dt * 3.5);
        for (&v.sparks) |*s| {
            if (s.life <= 0) continue;
            s.life -= dt * 1.6;
            s.vy += 900 * dt;
            s.x += s.vx * dt;
            s.y += s.vy * dt;
        }
        var landed = v.hop_count > 0;
        for (v.hops[0..v.hop_count]) |*h| {
            h.t += dt * 4.2;
            if (h.t < 1) landed = false;
        }
        if (!landed) return;
        for (v.hops[0..v.hop_count]) |h| {
            v.bounce[h.to] = 1;
            if (h.captures) v.burst(h.to);
        }
        v.hop_count = 0;
    }

    fn burst(v: *View, s: Square) void {
        const c = v.corner(s);
        const colors = [_]ui.Color{ ui.gold, ui.white, ui.danger, ui.yellow.face };
        for (0..22) |i| {
            const a = @as(f32, @floatFromInt(i)) * std.math.tau / 22;
            const speed: f32 = @floatFromInt(rl.getRandomValue(140, 420));
            v.sparks[v.next_spark] = .{
                .x = c.x + cell / 2,
                .y = c.y + cell / 2,
                .vx = @cos(a) * speed,
                .vy = @sin(a) * speed - 160,
                .life = 1,
                .color = colors[i % colors.len],
            };
            v.next_spark = (v.next_spark + 1) % v.sparks.len;
        }
    }

    pub fn draw(v: *View, b: *const Board, last: ?Move, arrows: []const Arrow) void {
        v.step();
        const frame: ui.Skin = .{ .face = ui.rgb(0xd9964a), .light = ui.rgb(0xefb566), .dark = ui.rgb(0x8f5423) };
        ui.slab(ui.rect(left - 20, top - 10, side + 40, side + 26), frame, 16, 9);
        ui.rounded(ui.rect(left - 4, top - 4, side + 8, side + 8), 6, ui.line);

        const checked = if (b.inCheck(b.turn)) b.kingSquare(b.turn) else null;
        for (0..64) |i| {
            const s: Square = @intCast(i);
            const c = v.corner(s);
            const pale = (i / 8 + i % 8) % 2 == 1;
            const r = ui.rect(c.x, c.y, cell, cell);
            rl.drawRectangleRec(r, ui.rgb(if (pale) 0xc3e868 else 0x8bc83f));
            rl.drawRectangleRec(ui.rect(c.x, c.y + cell - 5, cell, 5), ui.rgb(if (pale) 0xaed653 else 0x78b532));
            if (last) |m| if (m.from == s or m.to == s) rl.drawRectangleRec(r, ui.gold.fade(0.55));
            if (v.selected == s) rl.drawRectangleRec(r, ui.rgb(0xfff27a).fade(0.85));
            if (checked == s) ui.rounded(ui.grow(r, -3), 14, ui.danger.fade(0.65 + 0.3 * @sin(ui.time * 8)));
        }
        for (0..8) |i| {
            const n: u8 = @intCast(if (v.flipped) 7 - i else i);
            const at: f32 = @floatFromInt(i);
            ui.body(&.{'a' + n}, left + at * cell + cell - 12, top + side - 20, 16, ui.line.fade(0.55));
            ui.body(&.{'8' - n}, left + 4, top + at * cell + 2, 16, ui.line.fade(0.55));
        }

        for (0..64) |i| {
            const row = if (v.flipped) 7 - i / 8 else i / 8;
            const s = chess.square(i % 8, 7 - row);
            const p = b.squares[s] orelse continue;
            if (v.dragging and v.selected == s) continue;
            for (v.hops[0..v.hop_count]) |h| {
                if (h.to == s) break;
            } else v.drawPiece(p, s);
        }
        if (v.selected != null) v.drawTargets(b);
        for (arrows) |a| v.drawArrow(a);
        for (v.hops[0..v.hop_count]) |h| v.drawHop(h);
        for (v.sparks) |s| if (s.life > 0) {
            const r = 9 * s.life;
            rl.drawPoly(.{ .x = s.x, .y = s.y }, 4, r + 3, s.life * 400, ui.line.fade(s.life));
            rl.drawPoly(.{ .x = s.x, .y = s.y }, 4, r, s.life * 400, s.color);
        };
        if (v.dragging) if (v.selected) |s| if (b.squares[s]) |p| {
            const m = ui.input.mouse;
            shadow(m.x, m.y + 44, 26);
            ui.piece(p, m.x, m.y + 40, 98, 0);
        };
    }

    fn shadow(cx: f32, cy: f32, r: f32) void {
        rl.drawEllipse(@intFromFloat(cx), @intFromFloat(cy), r, r * 0.35, ui.line.fade(0.28));
    }

    fn drawPiece(v: *const View, p: chess.Piece, s: Square) void {
        const c = v.corner(s);
        const t = v.bounce[s];
        const squash = @sin((1 - t) * std.math.pi * 3) * t * 0.16;
        shadow(c.x + cell / 2, c.y + cell - 7, 28);
        ui.piece(p, c.x + cell / 2, c.y + cell - 3, 76, squash);
    }

    fn drawHop(v: *const View, h: Hop) void {
        const a = v.corner(h.from);
        const z = v.corner(h.to);
        const t = @min(1, h.t);
        const k = t * t * (3 - 2 * t);
        const x = a.x + (z.x - a.x) * k + cell / 2;
        const y = a.y + (z.y - a.y) * k + cell - 3;
        shadow(x, y - 4, 26);
        ui.piece(h.piece, x, y - @sin(t * std.math.pi) * 34, 80, -0.06 * @sin(t * std.math.pi));
    }

    fn drawTargets(v: *const View, b: *const Board) void {
        const pulse = 1 + 0.08 * @sin(ui.time * 6);
        for (v.legal.slice()) |m| {
            if (m.from != v.selected.?) continue;
            if (m.promo != null and m.promo != .queen) continue;
            const c = v.corner(m.to);
            const at: ui.Vec = .{ .x = c.x + cell / 2, .y = c.y + cell / 2 };
            if (b.isCapture(m)) {
                rl.drawRing(at, 29 * pulse, 38 * pulse, 0, 360, 40, ui.line);
                rl.drawRing(at, 31 * pulse, 36 * pulse, 0, 360, 40, ui.danger);
            } else {
                rl.drawCircleV(at, 13 * pulse, ui.line.fade(0.8));
                rl.drawCircleV(at, 9.5 * pulse, ui.white);
            }
        }
    }

    fn drawArrow(v: *const View, arrow: Arrow) void {
        const a = v.corner(arrow.move.from);
        const z = v.corner(arrow.move.to);
        const start: ui.Vec = .{ .x = a.x + cell / 2, .y = a.y + cell / 2 };
        const tip: ui.Vec = .{ .x = z.x + cell / 2, .y = z.y + cell / 2 };
        const dx = tip.x - start.x;
        const dy = tip.y - start.y;
        const len = @sqrt(dx * dx + dy * dy);
        const ux = dx / len;
        const uy = dy / len;
        for ([_]f32{ 4, 0 }) |pad| {
            const color = if (pad > 0) ui.line else arrow.color;
            const head = 32 + pad * 1.6;
            const half = 20 + pad * 1.6;
            const point: ui.Vec = .{ .x = tip.x + ux * pad * 1.6, .y = tip.y + uy * pad * 1.6 };
            const neck: ui.Vec = .{ .x = tip.x - ux * 28, .y = tip.y - uy * 28 };
            const base: ui.Vec = .{ .x = point.x - ux * head, .y = point.y - uy * head };
            rl.drawLineEx(start, neck, 13 + pad * 2, color);
            rl.drawCircleV(start, 6.5 + pad, color);
            rl.drawTriangle(
                point,
                .{ .x = base.x + uy * half, .y = base.y - ux * half },
                .{ .x = base.x - uy * half, .y = base.y + ux * half },
                color,
            );
        }
    }
};

test "the king castles when moved two squares or onto its rook" {
    const b = try Board.parseFen("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1");
    var v: View = .{ .selected = 4 };
    b.legalMoves(&v.legal);
    try std.testing.expectEqual(Move{ .from = 4, .to = 2 }, v.target(&b, 2).?);
    try std.testing.expectEqual(Move{ .from = 4, .to = 2 }, v.target(&b, 0).?);
    try std.testing.expectEqual(Move{ .from = 4, .to = 6 }, v.target(&b, 7).?);
    try std.testing.expectEqual(null, v.target(&b, 1));
}

test "letting go of a selection also ends the drag" {
    var v: View = .{ .selected = 12, .dragging = true, .hop_count = 1 };
    v.deselect();
    try std.testing.expectEqual(null, v.selected);
    try std.testing.expect(!v.dragging);
    try std.testing.expect(v.busy());
}
