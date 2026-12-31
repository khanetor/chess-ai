const std = @import("std");
const rl = @import("raylib");
const ui = @import("ui.zig");
const App = @import("app.zig").App;

pub fn main(init: std.process.Init) !void {
    rl.setTraceLogLevel(.err);
    rl.setConfigFlags(.{ .window_resizable = true, .msaa_4x_hint = true, .vsync_hint = true, .window_highdpi = true });
    rl.initWindow(ui.width, ui.height, "Chess AI");
    if (!rl.isWindowReady()) return error.NoDisplay;
    defer rl.closeWindow();
    rl.setWindowMinSize(ui.width / 2, ui.height / 2);
    rl.setExitKey(.null);
    try ui.load();
    defer ui.unload();

    var app: App = try .init(init.gpa, init.io, init.environ_map);
    defer app.deinit(init.gpa, init.io);

    var typed: [32]u8 = undefined;

    while (!rl.windowShouldClose()) {
        const command = rl.isKeyDown(.left_control) or rl.isKeyDown(.right_control) or rl.isKeyDown(.left_super) or rl.isKeyDown(.right_super);
        const erase = rl.isKeyPressed(.backspace) or rl.isKeyPressedRepeat(.backspace);
        ui.beginFrame(.{
            .mouse = rl.getMousePosition(),
            .pressed = rl.isMouseButtonPressed(.left),
            .down = rl.isMouseButtonDown(.left),
            .released = rl.isMouseButtonReleased(.left),
            .right = rl.isMouseButtonDown(.right),
            .wheel = rl.getMouseWheelMove(),
            .dt = rl.getFrameTime(),
            .typed = readTyped(&typed),
            .erase = erase and !command,
            .clear = erase and command,
            .paste = command and rl.isKeyPressed(.v),
            .next = rl.isKeyPressed(.tab),
            .done = rl.isKeyPressed(.enter) or rl.isKeyPressed(.kp_enter) or rl.isKeyPressed(.escape),
        });
        rl.beginDrawing();
        defer rl.endDrawing();
        ui.beginCanvas();
        defer ui.endCanvas();
        try app.frame(init.gpa, init.io);
    }
}

fn readTyped(buf: []u8) []const u8 {
    var n: usize = 0;
    while (n < buf.len) {
        const c = rl.getCharPressed();
        if (c == 0) break;
        buf[n] = std.math.cast(u8, c) orelse continue;
        n += 1;
    }
    return buf[0..n];
}

test {
    _ = @import("chess.zig");
    _ = @import("search.zig");
    _ = @import("brain.zig");
    _ = @import("assistant.zig");
    _ = @import("game.zig");
    _ = @import("settings.zig");
    _ = @import("connection.zig");
    _ = @import("view.zig");
    _ = @import("ui.zig");
    _ = @import("app.zig");
    _ = @import("positions.zig");
}
