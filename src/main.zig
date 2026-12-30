const rl = @import("raylib");

pub fn main() !void {
    rl.initWindow(1280, 800, "Chess AI");
    defer rl.closeWindow();
    rl.setTargetFPS(60);
    while (!rl.windowShouldClose()) {
        rl.beginDrawing();
        defer rl.endDrawing();
        rl.clearBackground(.sky_blue);
    }
}
