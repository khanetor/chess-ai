const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const ui = @import("ui.zig");
const settings = @import("settings.zig");
const connection = @import("connection.zig");
const Connection = connection.Connection;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const rect = ui.rect;

const Focus = enum { none, url, token };

pub const Outcome = enum { stay, done };

pub const SettingsScreen = struct {
    focus: Focus = .none,
    scroll: [2]f32 = @splat(0),

    pub fn frame(s: *SettingsScreen, gpa: Allocator, io: Io, c: *Connection) Outcome {
        ui.title("AI SETTINGS", 640, 20, 64, ui.gold, .center);
        ui.panel(rect(90, 108, 1100, 576));

        const before = s.focus;
        if (ui.input.pressed) s.focus = .none;
        ui.title("SERVER ADDRESS", 124, 124, 24, ui.white, .left);
        if (ui.field(rect(124, 158, 1032, 50), c.settings.url.get(), settings.default_url, s.focus == .url)) s.focus = .url;
        ui.body("Ollama, or any server that speaks the System One API", 124, 216, 18, ui.cream);

        ui.title("API TOKEN", 124, 250, 24, ui.white, .left);
        const token = &c.settings.token;
        const dot = "•";
        const hidden = "••••••••••••••••";
        const shown = if (s.focus == .token) token.get() else hidden[0..@min(hidden.len, token.len * dot.len)];
        if (ui.field(rect(124, 284, 1032, 50), shown, "Leave empty for a local Ollama", s.focus == .token)) s.focus = .token;
        if (c.server(.brain).exposesToken())
            ui.body("Careful: this http:// address sends your token unencrypted. Use https:// if you can.", 124, 342, 18, ui.gold)
        else
            ui.body(if (builtin.os.tag == .windows) "The token is kept only until you quit the game." else "Only if the server needs one. It is saved as plain text in your user folder.", 124, 342, 18, ui.cream);

        const changed = switch (s.focus) {
            .none => false,
            .url => edit(&c.settings.url),
            .token => edit(token),
        };
        if (changed) c.edited(gpa, io);
        if (ui.input.next) s.focus = if (s.focus == .url) .token else .url;
        const finished = ui.input.done and s.focus == .none;
        if (ui.input.done) s.focus = .none;
        if (s.focus != before) c.editingDone();

        ui.title("PLAYS AND HINTS", 124, 376, 24, ui.white, .left);
        s.modelList(c, .brain, rect(124, 410, 506, 250));
        ui.title("COACH", 650, 376, 24, ui.white, .left);
        s.modelList(c, .coach, rect(650, 410, 506, 250));

        if (ui.button(rect(90, 706, 300, 72), "LOCAL OLLAMA", ui.blue, true)) {
            c.settings.url.set(settings.default_url) catch unreachable;
            token.len = 0;
            c.edited(gpa, io);
            c.editingDone();
        }
        return if (ui.button(rect(890, 706, 300, 72), "DONE", ui.yellow, true) or finished) .done else .stay;
    }

    fn modelList(s: *SettingsScreen, c: *Connection, role: connection.Role, r: ui.Rect) void {
        ui.pit(r);
        const names = c.names(role);
        const note = rect(r.x + 18, r.y + 16, r.width - 36, r.height);
        if (names.len == 0) {
            const text = if (c.editing)
                "Press Enter to look for models"
            else if (c.known == null)
                "Looking for models..."
            else if (c.failure(role)) |f|
                f
            else if (role == .brain)
                "No decision models here. For a local Ollama, run:\nollama pull tev1"
            else
                "No language models here. For a local Ollama, run:\nollama pull muse-glimmer";
            _ = ui.paragraph(text, note, 20, ui.cream);
            return;
        }
        const row = 56;
        const gap: f32 = if (role == .brain and c.known.?.models.unlabelled) 54 else 0;
        const content = gap + row * @as(f32, @floatFromInt(names.len)) + 12;
        const scroll = &s.scroll[@backingInt(role)];
        if (ui.hovered(r)) scroll.* -= ui.input.wheel * 30;
        scroll.* = std.math.clamp(scroll.*, 0, @max(0, content - r.height));

        ui.scissor(r);
        defer rl.endScissorMode();
        if (gap > 0) _ = ui.paragraph("This server does not say which models are decision models, so all are listed.", rect(note.x, r.y + 8 - scroll.*, note.width, 50), 17, ui.gold);
        const chosen = c.model(role);
        for (names, 0..) |name, i| {
            const b = rect(r.x + 14, r.y + 10 + gap + row * @as(f32, @floatFromInt(i)) - scroll.*, r.width - 28, 44);
            if (b.y + b.height < r.y or b.y > r.y + r.height) continue;
            const selected = chosen != null and std.mem.eql(u8, chosen.?, name);
            if (ui.button(b, name, if (selected) ui.green else ui.blue, true) and ui.hovered(r)) c.choose(role, name);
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
