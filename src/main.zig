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

    var app: App = try .init(init.gpa, init.io);
    defer app.deinit();
    app.refreshModels();

    while (!rl.windowShouldClose()) {
        ui.beginFrame(.{
            .mouse = rl.getMousePosition(),
            .pressed = rl.isMouseButtonPressed(.left),
            .down = rl.isMouseButtonDown(.left),
            .released = rl.isMouseButtonReleased(.left),
            .right = rl.isMouseButtonDown(.right),
            .wheel = rl.getMouseWheelMove(),
            .dt = rl.getFrameTime(),
        });
        rl.beginDrawing();
        defer rl.endDrawing();
        ui.beginCanvas();
        defer ui.endCanvas();
        try app.frame();
    }
}

test {
    _ = @import("chess.zig");
    _ = @import("search.zig");
    _ = @import("brain.zig");
    _ = @import("assistant.zig");
    _ = @import("game.zig");
}
