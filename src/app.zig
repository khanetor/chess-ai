const std = @import("std");
const rl = @import("raylib");
const chess = @import("chess.zig");
const games = @import("game.zig");
const ui = @import("ui.zig");
const view = @import("view.zig");
const Task = @import("assistant.zig").Task;
const Board = chess.Board;
const Move = chess.Move;
const Color = chess.Color;
const rect = ui.rect;

const Screen = enum { menu, play, editor };
const Mode = enum { two_players, versus_ai, practice };
const Side = enum { white, random, black };
const Brush = union(enum) { piece: chess.Piece, eraser };
const Confirm = enum { resign, draw, leave };

const Name = struct {
    buf: [128]u8 = undefined,
    len: usize = 0,

    fn get(n: *const Name) []const u8 {
        return n.buf[0..n.len];
    }

    fn set(n: *Name, text: []const u8) void {
        n.len = @min(text.len, n.buf.len);
        @memcpy(n.buf[0..n.len], text[0..n.len]);
    }

    fn indexIn(n: *const Name, list: []const []const u8) ?usize {
        for (list, 0..) |x, i| if (std.mem.eql(u8, x, n.get())) return i;
        return null;
    }

    fn settle(n: *Name, list: []const []const u8) void {
        if (n.indexIn(list) == null) n.set(if (list.len > 0) list[0] else "");
    }

    fn cycle(n: *Name, list: []const []const u8) void {
        if (list.len == 0) return;
        n.set(list[((n.indexIn(list) orelse list.len - 1) + 1) % list.len]);
    }
};

const side_x = 736;
const side_w = 508;
const rating_colors = [_]ui.Color{ ui.green.light, ui.gold, ui.blue.light };

pub const App = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    screen: Screen = .menu,
    mode: Mode = .two_players,
    control: usize = 0,
    side: Side = .white,
    human: Color = .white,
    game: games.Game,
    view: view.View = .{},
    setup: Board,
    brush: Brush = .{ .piece = .{ .color = .white, .kind = .queen } },

    models: ?*Task = null,
    models_refresh: ?*Task = null,
    brain: Name = .{},
    coach: Name = .{},
    hint: ?*Task = null,
    advice: ?*Task = null,

    promotion: ?Move = null,
    confirm: ?Confirm = null,
    result_shown: bool = false,
    result_age: f32 = 0,
    move_scroll: f32 = 0,
    text_scroll: f32 = 0,
    notice: [:0]const u8 = "",
    notice_left: f32 = 0,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) !App {
        return .{
            .gpa = gpa,
            .io = io,
            .game = try .init(gpa, .initial, games.time_controls[0]),
            .setup = Board.parseFen("4k3/8/8/8/8/8/8/4K3 w - - 0 1") catch unreachable,
        };
    }

    pub fn deinit(a: *App) void {
        a.forgetAdvice();
        discard(&a.models);
        discard(&a.models_refresh);
        a.game.deinit();
    }

    fn discard(slot: *?*Task) void {
        if (slot.*) |t| t.destroy();
        slot.* = null;
    }

    fn forgetAdvice(a: *App) void {
        discard(&a.hint);
        discard(&a.advice);
        a.text_scroll = 0;
    }

    fn say(a: *App, text: [:0]const u8) void {
        a.notice = text;
        a.notice_left = 3;
    }

    pub fn refreshModels(a: *App) void {
        if (a.models_refresh != null) return;
        a.models_refresh = Task.start(a.gpa, a.io, .models, .initial, "") catch null;
    }

    fn pollModels(a: *App) void {
        const t = a.models_refresh orelse return;
        if (!t.finished()) return;
        discard(&a.models);
        a.models = t;
        a.models_refresh = null;
        a.brain.settle(t.brains);
        a.coach.settle(t.coaches);
    }

    fn startGame(a: *App, board: Board) !void {
        const control = games.time_controls[if (a.mode == .practice) 0 else a.control];
        const next: games.Game = try .init(a.gpa, board, control);
        a.forgetAdvice();
        a.game.deinit();
        a.game = next;
        a.human = switch (a.side) {
            .white => .white,
            .black => .black,
            .random => if (rl.getRandomValue(0, 1) == 0) .white else .black,
        };
        a.view = .{ .flipped = if (a.mode == .versus_ai) a.human == .black else a.view.flipped and a.mode == .practice };
        a.screen = .play;
        a.promotion = null;
        a.confirm = null;
        a.result_shown = false;
        a.result_age = 0;
        a.move_scroll = 0;
    }

    fn goHome(a: *App) void {
        a.forgetAdvice();
        a.screen = .menu;
        a.confirm = null;
        a.promotion = null;
        a.refreshModels();
    }

    fn commit(a: *App, m: Move, dropped: bool) !void {
        const before = a.game.board().*;
        try a.game.play(m);
        a.view.animate(&before, m, dropped);
        a.forgetAdvice();
        a.move_scroll = 0;
    }

    fn takeBack(a: *App) void {
        a.game.undo();
        if (a.mode == .versus_ai and a.game.board().turn != a.human) a.game.undo();
        a.view.clear();
        a.forgetAdvice();
        a.result_shown = false;
        a.result_age = 0;
    }

    fn aiToMove(a: *const App) bool {
        return a.mode == .versus_ai and a.game.result == null and a.game.board().turn != a.human;
    }

    pub fn frame(a: *App) !void {
        a.pollModels();
        a.notice_left -= ui.input.dt;
        const modal = a.promotion != null or a.confirm != null or (a.screen == .play and a.game.result != null and !a.result_shown and a.result_age > 0.9);
        ui.enabled = !modal;
        switch (a.screen) {
            .menu => try a.menu(),
            .play => try a.play(),
            .editor => try a.editor(),
        }
        ui.enabled = true;
        if (modal) {
            rl.drawRectangle(-2000, -2000, 6000, 6000, ui.line.fade(0.6));
            if (a.promotion) |m| try a.promotionModal(m) else if (a.confirm) |c| a.confirmModal(c) else try a.resultModal();
        }
        if (a.notice_left > 0) {
            const alpha = @min(1, a.notice_left * 2);
            ui.title(a.notice, ui.width / 2, 372, 40, ui.white.fade(alpha), .center);
        }
    }

    fn menu(a: *App) !void {
        const bob = @sin(ui.time * 2) * 5;
        ui.title("CHESS AI", ui.width / 2, 26 + bob, 104, ui.gold, .center);
        ui.piece(.{ .color = .white, .kind = .king }, 330, 146 - bob, 132, 0);
        ui.piece(.{ .color = .black, .kind = .queen }, 950, 146 - bob, 132, 0);

        const cards = [_]struct { mode: Mode, name: []const u8, about: []const u8, skin: ui.Skin, pieces: [2]chess.Piece }{
            .{ .mode = .two_players, .name = "2 PLAYERS", .about = "Share the board with a friend", .skin = ui.blue, .pieces = .{ .{ .color = .white, .kind = .knight }, .{ .color = .black, .kind = .knight } } },
            .{ .mode = .versus_ai, .name = "VS AI", .about = "Fight a local decision model", .skin = ui.red, .pieces = .{ .{ .color = .white, .kind = .pawn }, .{ .color = .black, .kind = .king } } },
            .{ .mode = .practice, .name = "PRACTICE", .about = "Set up a position and solve it", .skin = ui.purple, .pieces = .{ .{ .color = .white, .kind = .queen }, .{ .color = .white, .kind = .rook } } },
        };
        for (cards, 0..) |c, i| {
            const chosen = a.mode == c.mode;
            const r = rect(100 + @as(f32, @floatFromInt(i)) * 370, 178, 340, 250);
            const p = ui.press(r, true);
            if (p.clicked) a.mode = c.mode;
            const box = if (chosen) ui.grow(p.box, 5) else p.box;
            if (chosen) ui.rounded(ui.grow(box, 11), 32, ui.gold);
            ui.slab(box, c.skin, 22, 10);
            const cx = box.x + box.width / 2;
            const jump = if (chosen) @abs(@sin(ui.time * 4)) * 8 else 0;
            ui.piece(c.pieces[0], cx - 58, box.y + 150 - jump, 128, 0);
            ui.piece(c.pieces[1], cx + 58, box.y + 150 - (if (chosen) 8 - jump else 0), 128, 0);
            ui.title(c.name, cx, box.y + 154, 44, ui.white, .center);
            ui.titleFit(c.about, cx, box.y + 206, 20, box.width - 24, ui.cream, .center);
        }

        ui.panel(rect(100, 462, 1080, 190));
        switch (a.mode) {
            .two_players => {
                ui.title("TIME CONTROL", 640, 478, 30, ui.white, .center);
                a.timeButtons(130, 528, 1020, 96);
            },
            .versus_ai => {
                ui.title("TIME CONTROL", 130, 474, 24, ui.white, .left);
                a.timeButtons(130, 506, 1020, 62);
                for ([_]Side{ .white, .random, .black }, [_][]const u8{ "WHITE", "RANDOM", "BLACK" }, 0..) |s, label, i| {
                    const r = rect(130 + @as(f32, @floatFromInt(i)) * 150, 584, 138, 50);
                    if (ui.button(r, label, if (a.side == s) ui.yellow else ui.blue, true)) a.side = s;
                }
                a.modelButton(rect(600, 584, 550, 50), "AI", &a.brain, true);
            },
            .practice => {
                ui.title("HINTS SAY WHAT TO PLAY", 370, 480, 26, ui.white, .center);
                a.modelButton(rect(130, 526, 480, 60), "HINT", &a.brain, true);
                ui.title("THE COACH SAYS WHY", 910, 480, 26, ui.white, .center);
                a.modelButton(rect(670, 526, 480, 60), "COACH", &a.coach, false);
                ui.title("Tap a model to switch", 640, 610, 20, ui.cream, .center);
            },
        }

        const ready = a.mode != .versus_ai or a.brain.len > 0;
        const label = if (a.mode == .practice) "SET UP BOARD" else "BATTLE!";
        if (ui.button(rect(460, 684, 360, 88), label, ui.yellow, ready)) switch (a.mode) {
            .practice => {
                a.view = .{};
                a.screen = .editor;
            },
            else => try a.startGame(.initial),
        };
    }

    fn timeButtons(a: *App, x: f32, y: f32, w: f32, h: f32) void {
        const n: f32 = games.time_controls.len;
        const gap = 10;
        const each = (w - gap * (n - 1)) / n;
        for (games.time_controls, 0..) |t, i| {
            const r = rect(x + @as(f32, @floatFromInt(i)) * (each + gap), y, each, h);
            const p = ui.press(r, true);
            if (p.clicked) a.control = i;
            ui.slab(p.box, if (a.control == i) ui.yellow else ui.blue, 14, 7);
            const cx = p.box.x + p.box.width / 2;
            if (h > 80) {
                ui.titleFit(t.label, cx, p.box.y + 14, 34, each - 16, ui.white, .center);
                ui.titleFit(t.kind, cx, p.box.y + 54, 20, each - 16, ui.cream, .center);
            } else ui.titleFit(t.label, cx, p.box.y + 13, 28, each - 16, ui.white, .center);
        }
    }

    fn modelButton(a: *App, r: ui.Rect, role: []const u8, choice: *Name, decision: bool) void {
        var buf: [256]u8 = undefined;
        const waiting = a.models == null;
        const missing = if (waiting)
            "Looking for Ollama..."
        else if (a.models.?.failure != null)
            "Ollama is not running. Tap to retry"
        else if (decision)
            "Run: ollama pull tev1"
        else
            "Run: ollama pull muse-glimmer";
        const label = if (choice.len > 0)
            std.fmt.bufPrint(&buf, "{s}: {s}", .{ role, choice.get() }) catch missing
        else
            missing;
        if (!ui.button(r, label, if (choice.len > 0) ui.green else ui.red, !waiting)) return;
        const list = if (decision) a.models.?.brains else a.models.?.coaches;
        if (list.len == 0) a.refreshModels() else choice.cycle(list);
    }

    fn play(a: *App) !void {
        a.game.tick(ui.input.dt);
        if (a.game.result != null) {
            a.confirm = null;
            a.promotion = null;
        }
        const b = a.game.board();
        if (a.game.result != null and !a.view.busy()) a.result_age += ui.input.dt;

        if (a.aiToMove()) try a.runAi();
        const can_move = a.game.result == null and !a.view.busy() and !(a.mode == .versus_ai and b.turn != a.human);
        if (can_move) {
            const was_dragging = a.view.dragging;
            if (a.view.chooseMove(b)) |m| {
                if (m.promo != null) {
                    a.promotion = m;
                    a.view.clear();
                } else try a.commit(m, was_dragging and !ui.input.pressed);
            }
        } else a.view.selected = null;

        var arrows: [3]view.Arrow = undefined;
        a.view.draw(a.game.board(), a.game.lastMove(), a.hintArrows(&arrows));
        const lower: Color = if (a.view.flipped) .black else .white;
        a.playerBar(lower.other(), 14);
        a.playerBar(lower, 732);
        if (a.mode == .practice) try a.practicePanel() else a.gamePanel();
    }

    fn runAi(a: *App) !void {
        if (a.view.busy()) return;
        const t = a.hint orelse {
            a.hint = try Task.start(a.gpa, a.io, .rank, a.game.board().*, a.brain.get());
            return;
        };
        if (!t.finished() or t.failure != null) return;
        try a.commit(t.candidates[0].line.move, false);
    }

    fn hintArrows(a: *const App, out: *[3]view.Arrow) []const view.Arrow {
        if (a.mode != .practice or a.view.selected != null) return &.{};
        const t = a.hint orelse return &.{};
        if (!t.finished() or t.failure != null) return &.{};
        const n = @min(out.len, t.candidates.len);
        for (0..n) |i| {
            const k = n - 1 - i;
            out[i] = .{ .move = t.candidates[k].line.move, .color = rating_colors[k] };
        }
        return out[0..n];
    }

    fn playerBar(a: *App, who: Color, y: f32) void {
        const active = a.game.result == null and a.game.board().turn == who;
        const r = rect(40, y, 664, 50);
        if (active) ui.rounded(ui.grow(r, 8), 22, ui.gold);
        ui.slab(r, if (who == .white) ui.blue else ui.red, 14, 6);
        ui.piece(.{ .color = who, .kind = .king }, r.x + 32, r.y + 45, 56, 0);
        const name = if (a.mode != .versus_ai) (if (who == .white) "WHITE" else "BLACK") else if (who == a.human) "YOU" else a.brain.get();
        ui.titleFit(name, r.x + 66, r.y + 8, 28, 190, ui.white, .left);

        var x = r.x + 270;
        const lost = a.lostPieces(who.other());
        for ([_]chess.Kind{ .queen, .rook, .bishop, .knight, .pawn }) |k| {
            for (0..lost[@backingInt(k)]) |_| {
                ui.piece(.{ .color = who.other(), .kind = k }, x, r.y + 40, 32, 0);
                x += if (k == .pawn) 12 else 16;
            }
            if (lost[@backingInt(k)] > 0) x += 6;
        }

        const clock = a.game.clock orelse return;
        const left = clock.seconds[@backingInt(who)];
        const low = active and left < 20;
        const pill = rect(r.x + r.width - 138, r.y + 5, 130, 34);
        ui.rounded(ui.grow(pill, 3), 12, ui.line);
        ui.rounded(pill, 10, if (low) ui.danger.fade(0.75 + 0.25 * @sin(ui.time * 10)) else if (active) ui.green.face else ui.well);
        var buf: [16]u8 = undefined;
        ui.titleFit(games.Clock.format(left, &buf), pill.x + pill.width / 2, pill.y + 1, 29, pill.width - 12, ui.white, .center);
    }

    fn lostPieces(a: *const App, color: Color) [6]usize {
        var count: [6]usize = @splat(0);
        for (a.game.positions.items[0].squares) |s| if (s) |p| {
            if (p.color == color) count[@backingInt(p.kind)] += 1;
        };
        for (a.game.board().squares) |s| if (s) |p| {
            if (p.color == color) count[@backingInt(p.kind)] -|= 1;
        };
        return count;
    }

    fn gamePanel(a: *App) void {
        ui.panel(rect(side_x, 14, side_w, 770));
        const control = games.time_controls[a.control];
        var buf: [64]u8 = undefined;
        const heading = if (control.timed()) std.fmt.bufPrint(&buf, "{s}  {s}", .{ control.kind, control.label }) catch control.label else control.kind;
        ui.title(heading, side_x + side_w / 2, 26, 38, ui.white, .center);
        a.moveList(rect(side_x + 22, 82, side_w - 44, 440));
        a.aiStatus(rect(side_x + 22, 534, side_w - 44, 70));

        const live = a.game.result == null;
        const casual = a.game.clock == null;
        const half = (side_w - 60) / 2;
        const x2 = side_x + 38 + half;
        const can_undo = casual and a.game.played.items.len > @as(usize, if (a.mode == .versus_ai and a.human == .black) 1 else 0);
        if (ui.button(rect(side_x + 22, 618, half, 66), "UNDO", ui.blue, can_undo)) a.takeBack();
        if (ui.button(rect(x2, 618, half, 66), "FLIP", ui.blue, true)) a.view.flipped = !a.view.flipped;
        const third = (side_w - 76) / 3;
        if (ui.button(rect(side_x + 22, 700, third, 66), "DRAW", ui.purple, live and a.mode == .two_players)) a.confirm = .draw;
        if (ui.button(rect(side_x + 38 + third, 700, third, 66), "RESIGN", ui.red, live)) a.confirm = .resign;
        if (ui.button(rect(side_x + 54 + third * 2, 700, third, 66), "MENU", ui.yellow, true)) {
            if (live and a.game.played.items.len > 0) a.confirm = .leave else a.goHome();
        }
    }

    fn aiStatus(a: *App, r: ui.Rect) void {
        const cx = r.x + r.width / 2;
        if (!a.aiToMove()) {
            const check = a.game.result == null and a.game.board().inCheck(a.game.board().turn);
            if (check) ui.title("CHECK!", cx, r.y + 12, 42, ui.danger, .center);
            return;
        }
        const failure = if (a.hint) |t| if (t.finished()) t.failure else null else null;
        if (failure) |f| {
            _ = ui.paragraph(f, rect(r.x, r.y + 6, r.width - 150, r.height), 18, ui.white);
            if (ui.button(rect(r.x + r.width - 136, r.y + 6, 136, 54), "RETRY", ui.green, true)) discard(&a.hint);
            return;
        }
        ui.title(dots("THINKING"), cx, r.y + 14, 36, ui.gold, .center);
    }

    fn dots(comptime text: []const u8) []const u8 {
        const frames = [_][]const u8{ text ++ "", text ++ ".", text ++ "..", text ++ "..." };
        return frames[@as(usize, @intFromFloat(ui.time * 3)) % frames.len];
    }

    fn moveList(a: *App, r: ui.Rect) void {
        ui.pit(r);
        const items = a.game.played.items;
        const row_h = 36;
        const skip: usize = if (a.game.positions.items[0].turn == .black) 1 else 0;
        const rows = (items.len + skip + 1) / 2;
        const content = @as(f32, @floatFromInt(rows)) * row_h;
        const overflow = @max(0, content - r.height + 12);
        if (ui.hovered(r)) a.move_scroll += ui.input.wheel * 30;
        a.move_scroll = std.math.clamp(a.move_scroll, 0, overflow);
        if (items.len == 0) ui.title(if (skip == 1) "Black, make your move!" else "White, make your move!", r.x + r.width / 2, r.y + r.height / 2 - 14, 24, ui.cream.fade(0.8), .center);

        ui.scissor(r);
        defer rl.endScissorMode();
        const base = r.y + 6 - overflow + a.move_scroll;
        const first = a.game.positions.items[0].fullmove;
        for (0..rows) |row| {
            const y = base + @as(f32, @floatFromInt(row)) * row_h;
            if (y < r.y - row_h or y > r.y + r.height) continue;
            if (row % 2 == 1) rl.drawRectangleRec(rect(r.x, y, r.width, row_h), ui.white.fade(0.05));
            var buf: [16]u8 = undefined;
            ui.body(std.fmt.bufPrint(&buf, "{d}.", .{first + row}) catch "", r.x + 16, y + 6, 22, ui.blue.light);
            for (0..2) |column| {
                const index = (row * 2 + column) -% skip;
                if (index >= items.len) continue;
                const x = r.x + 90 + @as(f32, @floatFromInt(column)) * 180;
                const latest = index + 1 == items.len;
                ui.body(items[index].name(), x, y + 5, 24, if (latest) ui.gold else ui.white);
            }
        }
    }

    fn practicePanel(a: *App) !void {
        ui.panel(rect(side_x, 14, side_w, 770));
        const b = a.game.board();
        var buf: [64]u8 = undefined;
        const heading = if (a.game.result != null) "SOLVED?" else std.fmt.bufPrint(&buf, "{s} TO MOVE", .{if (b.turn == .white) "WHITE" else "BLACK"}) catch "";
        ui.title(heading, side_x + side_w / 2, 24, 36, ui.white, .center);

        const live = a.game.result == null;
        const half = (side_w - 60) / 2;
        const x2 = side_x + 38 + half;
        if (ui.button(rect(side_x + 22, 76, half, 66), "HINT", ui.green, live and a.brain.len > 0 and a.hint == null)) {
            a.hint = try Task.start(a.gpa, a.io, .rank, b.*, a.brain.get());
        }
        if (ui.button(rect(x2, 76, half, 66), "EXPLAIN", ui.purple, live and a.coach.len > 0 and a.advice == null)) {
            a.advice = try Task.start(a.gpa, a.io, .explain, b.*, a.coach.get());
            a.text_scroll = 0;
        }
        a.hintList(rect(side_x + 22, 160, side_w - 44, 178));
        a.adviceText(rect(side_x + 22, 354, side_w - 44, 336));

        const quarter = (side_w - 80) / 4;
        const labels = [_][]const u8{ "UNDO", "RESET", "EDIT", "MENU" };
        for (labels, 0..) |label, i| {
            const r = rect(side_x + 22 + @as(f32, @floatFromInt(i)) * (quarter + 12), 708, quarter, 58);
            const usable = i > 1 or a.game.played.items.len > 0;
            if (!ui.button(r, label, if (i == 3) ui.yellow else ui.blue, usable)) continue;
            switch (i) {
                0 => a.takeBack(),
                1 => return a.startGame(a.setup),
                2 => {
                    a.forgetAdvice();
                    a.view.clear();
                    a.screen = .editor;
                },
                else => a.goHome(),
            }
            return;
        }
    }

    fn hintList(a: *App, r: ui.Rect) void {
        ui.pit(r);
        const t = a.hint orelse {
            const text = if (a.brain.len > 0) "Tap HINT to see the best moves" else "Hints need a decision model.\nRun: ollama pull tev1";
            _ = ui.paragraph(text, rect(r.x + 18, r.y + 16, r.width - 36, r.height), 21, ui.cream.fade(0.85));
            return;
        };
        if (!t.finished()) return ui.title(dots("THINKING"), r.x + r.width / 2, r.y + 68, 34, ui.gold, .center);
        if (t.failure) |f| {
            _ = ui.paragraph(f, rect(r.x + 18, r.y + 16, r.width - 36, r.height), 20, ui.white);
            return;
        }
        for (t.candidates[0..@min(4, t.candidates.len)], 0..) |c, i| {
            const y = r.y + 8 + @as(f32, @floatFromInt(i)) * 41;
            const color = if (i < rating_colors.len) rating_colors[i] else ui.grey.light;
            ui.titleFit(c.san, r.x + 14, y + 6, 27, 104, color, .left);
            const bar = rect(r.x + 126, y + 11, 160, 18);
            ui.rounded(ui.grow(bar, 3), 11, ui.line);
            ui.rounded(rect(bar.x, bar.y, @max(18, bar.width * c.rating.?), bar.height), 9, color);
            var buf: [8]u8 = undefined;
            ui.title(std.fmt.bufPrint(&buf, "{d:.0}%", .{c.rating.? * 100}) catch "", r.x + 300, y + 9, 21, ui.white, .left);
            ui.titleFit(c.outcome, r.x + r.width - 12, y + 9, 21, 100, ui.cream, .right);
        }
    }

    fn adviceText(a: *App, r: ui.Rect) void {
        ui.pit(r);
        const inner = rect(r.x + 18, r.y + 14, r.width - 36, r.height - 28);
        const t = a.advice orelse {
            const text = if (a.coach.len > 0) "Tap EXPLAIN and the coach will tell you why" else "The coach needs a language model.\nRun: ollama pull muse-glimmer";
            _ = ui.paragraph(text, inner, 21, ui.cream.fade(0.85));
            return;
        };
        const text = std.mem.trimStart(u8, t.written(), " \n");
        if (text.len == 0) {
            if (!t.finished()) return ui.title(dots("COACH IS THINKING"), r.x + r.width / 2, r.y + r.height / 2 - 20, 30, ui.gold, .center);
            _ = ui.paragraph(t.failure orelse "The coach had nothing to say. Undo a move or tap RESET to try again.", inner, 20, ui.white);
            return;
        }
        ui.scissor(r);
        const used = ui.paragraph(text, rect(inner.x, inner.y - a.text_scroll, inner.width, inner.height), 21, ui.white);
        rl.endScissorMode();
        const overflow = @max(0, used - inner.height);
        if (ui.hovered(r)) a.text_scroll -= ui.input.wheel * 30;
        a.text_scroll = std.math.clamp(a.text_scroll, 0, overflow);
        if (overflow > 0) {
            const track = inner.height;
            const thumb = track * inner.height / used;
            ui.rounded(rect(r.x + r.width - 10, inner.y + (track - thumb) * a.text_scroll / overflow, 6, thumb), 3, ui.white.fade(0.5));
        }
    }

    fn editor(a: *App) !void {
        if (a.view.squareUnderMouse()) |s| {
            if (ui.input.right) a.setup.squares[s] = null;
            switch (a.brush) {
                .eraser => if (ui.input.down) {
                    a.setup.squares[s] = null;
                },
                .piece => |p| if (ui.input.pressed) {
                    a.setup.squares[s] = p;
                    a.view.bounce[s] = 1;
                },
            }
            a.setup.ep = null;
            a.setup.dropImpossibleCastling();
        }
        a.view.draw(&a.setup, null, &.{});
        ui.title("TAP TO PLACE, RIGHT CLICK TO ERASE", 372, 26, 28, ui.white, .center);

        ui.panel(rect(side_x, 14, side_w, 770));
        ui.title("BOARD SETUP", side_x + side_w / 2, 26, 38, ui.white, .center);
        for (0..12) |i| {
            const p: chess.Piece = .{ .color = if (i < 6) .white else .black, .kind = @fromBackingInt(@as(u3, @intCast(5 - i % 6))) };
            const r = rect(side_x + 22 + @as(f32, @floatFromInt(i % 6)) * 78, 84 + @as(f32, @floatFromInt(i / 6)) * 88, 74, 78);
            const k = ui.press(r, true);
            const chosen = a.brush == .piece and std.meta.eql(a.brush.piece, p);
            if (k.clicked) a.brush = .{ .piece = p };
            ui.slab(k.box, if (chosen) ui.yellow else ui.blue, 14, 7);
            ui.piece(p, k.box.x + k.box.width / 2, k.box.y + k.box.height - 9, 62, 0);
        }

        const half = (side_w - 60) / 2;
        const x1 = side_x + 22;
        const x2 = side_x + 38 + half;
        if (ui.button(rect(x1, 272, half, 58), "ERASER", if (a.brush == .eraser) ui.yellow else ui.red, true)) a.brush = .eraser;
        if (ui.button(rect(x2, 272, half, 58), if (a.setup.turn == .white) "WHITE MOVES" else "BLACK MOVES", ui.purple, true)) {
            a.setup.turn = a.setup.turn.other();
            a.setup.ep = null;
        }

        ui.title("CASTLING", x1, 346, 22, ui.white, .left);
        a.castlingButton(0, "W O-O", "wk");
        a.castlingButton(1, "W O-O-O", "wq");
        a.castlingButton(2, "B O-O", "bk");
        a.castlingButton(3, "B O-O-O", "bq");

        if (ui.button(rect(x1, 448, half, 58), "CLEAR", ui.blue, true)) a.setup = .{};
        if (ui.button(rect(x2, 448, half, 58), "START POSITION", ui.blue, true)) a.setup = .initial;
        if (ui.button(rect(x1, 522, half, 58), "PASTE FEN", ui.blue, true)) {
            if (Board.parseFen(rl.getClipboardText())) |b| {
                a.setup = b;
            } else |_| a.say("The clipboard has no valid FEN");
        }
        if (ui.button(rect(x2, 522, half, 58), "COPY FEN", ui.blue, true)) {
            var buf: [100]u8 = undefined;
            rl.setClipboardText(a.setup.writeFen(&buf));
            a.say("FEN copied");
        }
        if (ui.button(rect(x1, 596, half, 58), "FLIP", ui.blue, true)) a.view.flipped = !a.view.flipped;
        if (ui.button(rect(x2, 596, half, 58), "MENU", ui.blue, true)) return a.goHome();
        if (ui.button(rect(x1, 676, side_w - 44, 88), "SOLVE IT!", ui.yellow, true)) {
            if (a.setup.validate()) |_| {
                a.mode = .practice;
                try a.startGame(a.setup);
            } else |err| a.say(switch (err) {
                error.MissingKing => "Both sides need a king",
                error.TooManyKings => "Only one king per side",
                error.TooManyPieces => "At most 16 pieces per side",
                error.PawnOnLastRank => "Pawns cannot stand on the first or last row",
                error.OpponentInCheck => "The side that just moved is in check",
            });
        }
    }

    fn castlingButton(a: *App, i: usize, label: []const u8, comptime field: []const u8) void {
        const w = (side_w - 80) / 4;
        const on = @field(a.setup.castling, field);
        const r = rect(side_x + 22 + @as(f32, @floatFromInt(i)) * (w + 12), 376, w, 54);
        if (!ui.button(r, label, if (on) ui.green else ui.grey, true)) return;
        @field(a.setup.castling, field) = !on;
        a.setup.dropImpossibleCastling();
        if (!on and !@field(a.setup.castling, field)) a.say("King and rook must be on their home squares");
    }

    fn promotionModal(a: *App, m: Move) !void {
        ui.panel(rect(370, 270, 540, 240));
        ui.title("PROMOTE TO", 640, 286, 40, ui.white, .center);
        const color = a.game.board().turn;
        for ([_]chess.Kind{ .queen, .rook, .bishop, .knight }, 0..) |k, i| {
            const p = ui.press(rect(396 + @as(f32, @floatFromInt(i)) * 124, 350, 116, 130), true);
            ui.slab(p.box, ui.yellow, 16, 8);
            ui.piece(.{ .color = color, .kind = k }, p.box.x + p.box.width / 2, p.box.y + p.box.height - 14, 104, 0);
            if (p.clicked) {
                a.promotion = null;
                try a.commit(.{ .from = m.from, .to = m.to, .promo = k }, false);
            }
        }
    }

    fn confirmModal(a: *App, c: Confirm) void {
        ui.panel(rect(390, 280, 500, 230));
        const question = switch (c) {
            .resign => "Give up this game?",
            .draw => "Do both players agree to a draw?",
            .leave => "Leave this game?",
        };
        ui.titleFit(question, 640, 316, 38, 450, ui.white, .center);
        if (ui.button(rect(420, 404, 210, 76), "NO", ui.blue, true)) a.confirm = null;
        if (!ui.button(rect(650, 404, 210, 76), "YES", ui.red, true)) return;
        a.confirm = null;
        switch (c) {
            .resign => a.game.resign(if (a.mode == .versus_ai) a.human else a.game.board().turn),
            .draw => a.game.agreeDraw(),
            .leave => a.goHome(),
        }
    }

    fn resultModal(a: *App) !void {
        a.result_age += ui.input.dt;
        const t = std.math.clamp((a.result_age - 0.9) * 2.4, 0, 1);
        const pop = 1 + 0.25 * @sin(t * std.math.pi) * (1 - t);
        const result = a.game.result.?;
        const won = if (result.winner) |w| a.mode != .versus_ai or w == a.human else false;
        if (won) ui.rays(640, 330, 900, ui.gold.fade(0.16));

        const headline = if (result.winner) |w| switch (a.mode) {
            .versus_ai => if (w == a.human) "VICTORY!" else "DEFEAT",
            else => if (w == .white) "WHITE WINS!" else "BLACK WINS!",
        } else "DRAW";
        ui.panel(rect(370, 250, 540, 330));
        const ribbon = rect(640 - 300 * pop, 206, 600 * pop, 110);
        ui.slab(ribbon, if (result.winner == null) ui.blue else if (won) ui.yellow else ui.red, 20, 11);
        ui.titleFit(headline, 640, 216, 72 * pop, 560 * pop, ui.white, .center);
        if (result.winner) |w| {
            ui.piece(.{ .color = w, .kind = .king }, 640, 452 - @abs(@sin(ui.time * 3)) * 12, 128, 0);
        } else {
            ui.piece(.{ .color = .white, .kind = .king }, 580, 452, 116, 0);
            ui.piece(.{ .color = .black, .kind = .king }, 700, 452, 116, 0);
        }
        ui.titleFit(result.ending.text(), 640, 456, 26, 500, ui.cream, .center);

        if (ui.button(rect(396, 496, 156, 66), "BOARD", ui.blue, true)) a.result_shown = true;
        if (ui.button(rect(562, 496, 156, 66), if (a.mode == .practice) "RETRY" else "REMATCH", ui.green, true))
            return a.startGame(if (a.mode == .practice) a.setup else .initial);
        if (ui.button(rect(728, 496, 156, 66), "MENU", ui.yellow, true)) a.goHome();
    }
};
