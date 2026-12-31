const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const ui = @import("ui.zig");
const settings = @import("settings.zig");
const connection = @import("connection.zig");
const Connection = connection.Connection;
const Link = connection.Link;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const rect = ui.rect;

const Focus = struct {
    role: connection.Role,
    part: enum { url, token, filter },

    fn next(focus: ?Focus) Focus {
        const f = focus orelse return .{ .role = .brain, .part = .url };
        if (f.part == .url) return .{ .role = f.role, .part = .token };
        return .{ .role = if (f.role == .brain) .coach else .brain, .part = .url };
    }
};

pub const Outcome = enum { stay, done };

const column_w = 490;
const long_list = 5;

pub const SettingsScreen = struct {
    focus: ?Focus = null,
    scroll: [2]f32 = @splat(0),
    filter: [2]settings.Name = @splat(.{}),

    pub fn frame(s: *SettingsScreen, gpa: Allocator, io: Io, c: *Connection) Outcome {
        ui.title("AI SETTINGS", 640, 20, 64, ui.gold, .center);
        ui.panel(rect(90, 108, 1100, 576));

        const before = s.focus;
        if (ui.input.pressed) s.focus = null;
        s.column(&c.brain, 124);
        s.column(&c.coach, 666);

        if (s.focus) |f| {
            const link = c.link(f.role);
            const filter = &s.filter[@backingInt(f.role)];
            const changed = switch (f.part) {
                .url => edit(&link.saved.url),
                .token => edit(&link.saved.token),
                .filter => edit(filter),
            };
            if (changed) s.scroll[@backingInt(f.role)] = 0;
            if (changed and f.part != .filter) {
                filter.len = 0;
                link.edited(gpa, io);
            }
        }
        if (ui.input.next) s.focus = .next(s.focus);
        const finished = ui.input.done and s.focus == null;
        if (ui.input.done) s.focus = null;
        if (before) |f| if (!std.meta.eql(before, s.focus)) c.link(f.role).editingDone();

        return if (ui.button(rect(490, 706, 300, 72), "DONE", ui.yellow, true) or finished) .done else .stay;
    }

    fn input(s: *SettingsScreen, r: ui.Rect, shown: []const u8, placeholder: []const u8, focus: Focus) void {
        if (ui.field(r, shown, placeholder, std.meta.eql(s.focus, focus))) s.focus = focus;
    }

    fn column(s: *SettingsScreen, l: *Link, x: f32) void {
        ui.title(if (l.role == .brain) "AI PLAYER AND HINTS" else "COACH", x, 120, 28, ui.gold, .left);
        if (l.model()) |name| ui.titleFit(name, x + column_w, 124, 22, 220, ui.green.light, .right);

        ui.title("SERVER ADDRESS", x, 160, 20, ui.white, .left);
        s.input(rect(x, 188, column_w, 46), l.saved.url.get(), "Empty: Ollama on this computer", .{ .role = l.role, .part = .url });

        ui.title("API TOKEN", x, 244, 20, ui.white, .left);
        const token = &l.saved.token;
        const dot = "•";
        const hidden = "••••••••••••••••";
        const focus: Focus = .{ .role = l.role, .part = .token };
        const shown = if (std.meta.eql(s.focus, focus)) token.get() else hidden[0..@min(hidden.len, token.len * dot.len)];
        s.input(rect(x, 272, column_w, 46), shown, "Only if the server needs one", focus);

        const note = rect(x, 326, column_w, 44);
        if (l.server().exposesToken()) {
            _ = ui.paragraph("Careful: this http:// address sends your token unencrypted. Use https:// if you can.", note, 16, ui.gold);
        } else {
            const works = if (l.role == .brain) "Works with System One APIs. " else "Works with OpenAI-compatible APIs. ";
            const kept = if (builtin.os.tag == .windows) "The token is kept until you quit." else "The token is saved as plain text in your user folder.";
            var buf: [160]u8 = undefined;
            _ = ui.paragraph(std.fmt.bufPrint(&buf, "{s}{s}", .{ works, kept }) catch unreachable, note, 16, ui.cream);
        }
        s.modelList(l, rect(x, 380, column_w, 288));
    }

    fn modelList(s: *SettingsScreen, l: *Link, whole: ui.Rect) void {
        ui.pit(whole);
        const names = l.names();
        const note = rect(whole.x + 18, whole.y + 16, whole.width - 36, whole.height);
        if (names.len == 0) {
            const local = l.server().isLocal();
            const text = if (l.editing)
                "Press Enter to look for models"
            else if (l.known == null)
                "Looking for models..."
            else if (l.failure()) |f|
                f
            else switch (l.role) {
                .brain => if (local) "No decision models here. To get one, run:\nollama pull tev1" else "This server has no decision models.",
                .coach => if (local) "No language models here. To get one, run:\nollama pull muse-glimmer" else "This server has no language models.",
            };
            _ = ui.paragraph(text, note, 20, ui.cream);
            return;
        }

        const i = @backingInt(l.role);
        const searching = names.len > long_list;
        const filter = if (searching) s.filter[i].get() else "";
        if (searching) s.input(rect(whole.x + 14, whole.y + 12, whole.width - 28, 40), s.filter[i].get(), "Search models", .{ .role = l.role, .part = .filter });
        const top: f32 = if (searching) 60 else 0;
        const r = rect(whole.x, whole.y + top, whole.width, whole.height - top);

        const row = 56;
        const gap: f32 = if (l.known.?.models.unlabelled) 54 else 0;
        const scroll = &s.scroll[i];
        if (ui.hovered(r)) scroll.* -= ui.input.wheel * 30;
        var matches: f32 = 0;
        for (names) |name| {
            if (std.ascii.findIgnoreCase(name, filter) != null) matches += 1;
        }
        scroll.* = std.math.clamp(scroll.*, 0, @max(0, gap + row * matches + 12 - r.height));

        ui.scissor(r);
        defer rl.endScissorMode();
        if (gap > 0) _ = ui.paragraph(if (l.role == .brain) "This server does not say which models are decision models, so all are listed." else "This server does not say which models can chat, so all are listed.", rect(note.x, r.y + 8 - scroll.*, note.width, 50), 17, ui.gold);
        const chosen = l.model();
        var y = r.y + 10 + gap - scroll.*;
        for (names) |name| {
            if (std.ascii.findIgnoreCase(name, filter) == null) continue;
            const b = rect(r.x + 14, y, r.width - 28, 44);
            y += row;
            if (b.y + b.height < r.y or b.y > r.y + r.height) continue;
            const selected = chosen != null and std.mem.eql(u8, chosen.?, name);
            if (ui.button(b, name, if (selected) ui.green else ui.blue, true) and ui.hovered(r)) l.choose(name);
        }
    }
};

fn edit(text: anytype) bool {
    const in = ui.input;
    if (in.clear and text.len > 0) {
        text.len = 0;
        return true;
    }
    if (in.erase and text.len > 0) {
        text.len -= 1;
        return true;
    }
    if (in.paste) {
        const pasted = std.mem.trim(u8, ui.clipboard() orelse return false, " \r\n\t");
        text.append(pasted) catch return false;
        return pasted.len > 0;
    }
    if (in.typed.len == 0) return false;
    text.append(in.typed) catch return false;
    return true;
}
