const std = @import("std");
const rl = @import("raylib");
const chess = @import("chess.zig");

pub const Color = rl.Color;
pub const Rect = rl.Rectangle;
pub const Vec = rl.Vector2;

pub const width = 1280;
pub const height = 800;

pub const line = rgb(0x14103a);
pub const white = rgb(0xffffff);
pub const cream = rgb(0xfff3c9);
pub const gold = rgb(0xffd23c);
pub const danger = rgb(0xff4b5c);
pub const well = rgb(0x173a94);

pub const Skin = struct { face: Color, light: Color, dark: Color };
pub const yellow: Skin = .{ .face = rgb(0xffb81f), .light = rgb(0xffd548), .dark = rgb(0xd67a00) };
pub const green: Skin = .{ .face = rgb(0x4cc52b), .light = rgb(0x7ce24a), .dark = rgb(0x2a8a15) };
pub const blue: Skin = .{ .face = rgb(0x2f8dff), .light = rgb(0x5cb2ff), .dark = rgb(0x1659c4) };
pub const red: Skin = .{ .face = rgb(0xf0404f), .light = rgb(0xff6f78), .dark = rgb(0xa81c33) };
pub const purple: Skin = .{ .face = rgb(0x9a55f0), .light = rgb(0xbb82ff), .dark = rgb(0x6428b0) };
pub const grey: Skin = .{ .face = rgb(0x8b95ab), .light = rgb(0xa9b3c7), .dark = rgb(0x5b647a) };
pub const plate: Skin = .{ .face = rgb(0x2358cc), .light = rgb(0x2d6be4), .dark = rgb(0x143a94) };

pub const Input = struct {
    mouse: Vec = .{ .x = -1, .y = -1 },
    pressed: bool = false,
    down: bool = false,
    released: bool = false,
    right: bool = false,
    wheel: f32 = 0,
    dt: f32 = 0,
    typed: []const u8 = "",
    erase: bool = false,
    clear: bool = false,
    paste: bool = false,
    next: bool = false,
    done: bool = false,
};

pub var input: Input = .{};
pub var enabled = true;
pub var time: f32 = 0;
pub var frame_step: f32 = 0;
var zoom: f32 = 1;
var offset: Vec = .{ .x = 0, .y = 0 };

var title_font: rl.Font = undefined;
var body_font: rl.Font = undefined;
var pieces: rl.Texture2D = undefined;

const Spring = struct { scale: f32 = 1, speed: f32 = 0 };
var springs: [256]Spring = @splat(.{});
var active: ?usize = null;

pub fn rgb(hex: u24) Color {
    return .{ .r = @intCast(hex >> 16), .g = @intCast(hex >> 8 & 0xff), .b = @intCast(hex & 0xff), .a = 255 };
}

pub fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .width = w, .height = h };
}

pub fn load() !void {
    const glyphs = comptime blk: {
        var list: [224 + 12]i32 = undefined;
        for (0..224) |i| list[i] = 32 + i;
        for ([_]i32{ 0x2013, 0x2014, 0x2018, 0x2019, 0x201c, 0x201d, 0x2026, 0x2022, 0x2192, 0x2212, 0x2260, 0x2191 }, 224..) |c, i| list[i] = c;
        break :blk list;
    };
    title_font = try loadFont(@embedFile("LilitaOne-Regular.ttf"), &glyphs);
    body_font = try loadFont(@embedFile("Nunito-ExtraBold.ttf"), &glyphs);
    const image = try rl.loadImageFromMemory(".png", @embedFile("pieces.png"));
    defer rl.unloadImage(image);
    pieces = try rl.loadTextureFromImage(image);
    smooth(&pieces);
}

fn loadFont(data: []const u8, glyphs: []const i32) !rl.Font {
    var font = try rl.loadFontFromMemory(".ttf", data, 72, glyphs);
    smooth(&font.texture);
    return font;
}

fn smooth(texture: *rl.Texture2D) void {
    rl.genTextureMipmaps(texture);
    rl.setTextureFilter(texture.*, .trilinear);
}

pub fn unload() void {
    rl.unloadFont(title_font);
    rl.unloadFont(body_font);
    rl.unloadTexture(pieces);
}

pub fn beginFrame(in: Input) void {
    const w: f32 = @floatFromInt(rl.getScreenWidth());
    const h: f32 = @floatFromInt(rl.getScreenHeight());
    zoom = @min(w / width, h / height);
    offset = .{ .x = (w - width * zoom) / 2, .y = (h - height * zoom) / 2 };
    advance(in);
    input.mouse = .{ .x = (in.mouse.x - offset.x) / zoom, .y = (in.mouse.y - offset.y) / zoom };
}

fn advance(in: Input) void {
    input = in;
    frame_step = @min(in.dt, 1.0 / 30.0);
    time += frame_step;
    for (&springs) |*s| {
        s.speed += ((1 - s.scale) * 420 - s.speed * 20) * frame_step;
        s.scale += s.speed * frame_step;
    }
}

test "a slow frame limits animation but not the time charged to the clock" {
    advance(.{ .dt = 2 });
    try std.testing.expectEqual(@as(f32, 2), input.dt);
    try std.testing.expectEqual(@as(f32, 1.0 / 30.0), frame_step);
}

pub fn beginCanvas() void {
    background();
    rl.gl.rlPushMatrix();
    rl.gl.rlTranslatef(offset.x, offset.y, 0);
    rl.gl.rlScalef(zoom, zoom, 1);
}

pub fn endCanvas() void {
    rl.gl.rlPopMatrix();
    if (!input.down) active = null;
}

pub fn hovered(r: Rect) bool {
    return enabled and rl.checkCollisionPointRec(input.mouse, r);
}

fn zero(buf: []u8, str: []const u8) [:0]const u8 {
    var n = @min(str.len, buf.len - 1);
    while (n < str.len and n > 0 and str[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(buf[0..n], str[0..n]);
    buf[n] = 0;
    return buf[0..n :0];
}

fn measure(font: rl.Font, str: []const u8, size: f32) f32 {
    var buf: [1024]u8 = undefined;
    return rl.measureTextEx(font, zero(&buf, str), size, 0).x;
}

pub const Align = enum { left, center, right };

pub fn title(str: []const u8, x: f32, y: f32, size: f32, color: Color, alignment: Align) void {
    var buf: [1024]u8 = undefined;
    const s = zero(&buf, str);
    const w = rl.measureTextEx(title_font, s, size, 0).x;
    const left = switch (alignment) {
        .left => x,
        .center => x - w / 2,
        .right => x - w,
    };
    const r = @max(1.6, size * 0.065);
    const ink = Color{ .r = line.r, .g = line.g, .b = line.b, .a = color.a };
    for (0..12) |i| {
        const a = @as(f32, @floatFromInt(i)) * std.math.tau / 12;
        rl.drawTextEx(title_font, s, .{ .x = left + @cos(a) * r, .y = y + @sin(a) * r }, size, 0, ink);
        rl.drawTextEx(title_font, s, .{ .x = left + @cos(a) * r, .y = y + @sin(a) * r + size * 0.07 }, size, 0, ink);
    }
    rl.drawTextEx(title_font, s, .{ .x = left, .y = y }, size, 0, color);
}

pub fn titleFit(str: []const u8, x: f32, y: f32, size: f32, max: f32, color: Color, alignment: Align) void {
    const fitted = size * @min(1, max / @max(1, measure(title_font, str, size)));
    title(str, x, y + (size - fitted) / 2, fitted, color, alignment);
}

pub fn body(str: []const u8, x: f32, y: f32, size: f32, color: Color) void {
    var buf: [1024]u8 = undefined;
    rl.drawTextEx(body_font, zero(&buf, str), .{ .x = x, .y = y }, size, 0, color);
}

pub fn paragraph(str: []const u8, r: Rect, size: f32, color: Color) f32 {
    const step = size * 1.28;
    var y = r.y;
    var lines = std.mem.splitScalar(u8, str, '\n');
    while (lines.next()) |text| {
        var rest = text;
        while (rest.len > 0) {
            var fit: usize = 0;
            var end: usize = 0;
            while (end < rest.len) {
                const next = std.mem.indexOfScalarPos(u8, rest, end + 1, ' ') orelse rest.len;
                if (fit > 0 and measure(body_font, rest[0..next], size) > r.width) break;
                fit = next;
                end = next;
            }
            if (y > r.y - 5000) body(rest[0..fit], r.x, y, size, color);
            rest = std.mem.trimStart(u8, rest[fit..], " ");
            y += step;
        }
        if (text.len == 0) y += step * 0.5;
    }
    return y - r.y;
}

pub fn rounded(r: Rect, radius: f32, color: Color) void {
    rl.drawRectangleRounded(r, @min(1, 2 * radius / @min(r.width, r.height)), 10, color);
}

pub fn grow(r: Rect, by: f32) Rect {
    return .{ .x = r.x - by, .y = r.y - by, .width = r.width + 2 * by, .height = r.height + 2 * by };
}

pub fn slab(r: Rect, skin: Skin, radius: f32, lip: f32) void {
    rounded(.{ .x = r.x - 4, .y = r.y + 2, .width = r.width + 8, .height = r.height + 10 }, radius + 4, line.fade(0.35));
    rounded(grow(r, 4), radius + 4, line);
    rounded(r, radius, skin.dark);
    const face: Rect = .{ .x = r.x, .y = r.y, .width = r.width, .height = r.height - lip };
    rounded(face, radius, skin.face);
    rounded(.{ .x = r.x + 4, .y = r.y + 4, .width = r.width - 8, .height = @min(face.height * 0.5, 90) }, @max(2, radius - 4), skin.light);
}

pub fn panel(r: Rect) void {
    slab(r, plate, 20, 8);
}

pub fn pit(r: Rect) void {
    rounded(grow(r, 3), 15, line);
    rounded(r, 12, well);
}

fn springFor(r: Rect) usize {
    const x: u64 = @intFromFloat(@max(0, r.x));
    const y: u64 = @intFromFloat(@max(0, r.y));
    return @intCast((x * 7919 + y * 104729) % springs.len);
}

pub fn press(r: Rect, usable: bool) struct { clicked: bool, box: Rect } {
    const id = springFor(r);
    const over = usable and hovered(r);
    if (over and input.pressed) active = id;
    const held = over and input.down and active == id;
    const s = &springs[id];
    if (held) s.scale += (0.92 - s.scale) * @min(1, frame_step * 40);
    const clicked = over and input.released and active == id;
    if (clicked) s.speed = 3;
    const k = s.scale + @as(f32, if (over and !held) 0.02 else 0);
    return .{ .clicked = clicked, .box = .{
        .x = r.x + r.width * (1 - k) / 2,
        .y = r.y + r.height * (1 - k) / 2,
        .width = r.width * k,
        .height = r.height * k,
    } };
}

pub fn button(r: Rect, label: []const u8, skin: Skin, usable: bool) bool {
    const p = press(r, usable);
    slab(p.box, if (usable) skin else grey, @min(16, r.height * 0.3), 7);
    const size = @min(44, r.height * 0.5) * p.box.width / r.width;
    titleFit(label, p.box.x + p.box.width / 2, p.box.y + (p.box.height - 7 - size) / 2, size, p.box.width - 20, white, .center);
    return p.clicked;
}

pub fn clipboard() ?[]const u8 {
    const text: ?[*:0]const u8 = rl.cdef.GetClipboardText();
    return std.mem.span(text orelse return null);
}

pub fn field(r: Rect, shown: []const u8, placeholder: []const u8, focused: bool) bool {
    if (focused) rounded(grow(r, 7), 19, gold);
    pit(r);
    const size = r.height * 0.46;
    const y = r.y + (r.height - size * 1.2) / 2;
    if (shown.len == 0 and !focused) {
        body(placeholder, r.x + 16, y, size, cream.fade(0.5));
    } else {
        scissor(rect(r.x + 10, r.y, r.width - 20, r.height));
        defer rl.endScissorMode();
        const w = measure(body_font, shown, size);
        const shift = if (focused) @max(0, w - (r.width - 40)) else 0;
        body(shown, r.x + 16 - shift, y, size, white);
        if (focused and @mod(time, 1) < 0.55) rl.drawRectangleRec(rect(r.x + 18 + w - shift, r.y + 10, 3, r.height - 20), gold);
    }
    return hovered(r) and input.pressed;
}

pub fn piece(p: chess.Piece, cx: f32, foot: f32, size: f32, squash: f32) void {
    const w = size * (1 + squash);
    const h = size * (1 - squash);
    const cell = 256;
    const source: Rect = .{
        .x = @as(f32, @floatFromInt(@backingInt(p.kind))) * cell,
        .y = @as(f32, @floatFromInt(@backingInt(p.color))) * cell,
        .width = cell,
        .height = cell,
    };
    rl.drawTexturePro(pieces, source, rect(cx - w / 2, foot - h, w, h), .{ .x = 0, .y = 0 }, 0, .white);
}

pub fn rays(cx: f32, cy: f32, radius: f32, color: Color) void {
    for (0..12) |i| {
        const start = @as(f32, @floatFromInt(i)) * 30 + time * 14;
        rl.drawCircleSector(.{ .x = cx, .y = cy }, radius, start, start + 15, 4, color);
    }
}

fn background() void {
    const w = rl.getScreenWidth();
    const h = rl.getScreenHeight();
    rl.drawRectangleGradientV(0, 0, w, h, rgb(0x3fa2ff), rgb(0x1a3fae));
    const size = 64 * zoom;
    const drift = @mod(time * 10 * zoom, size * 2);
    var y: f32 = -size * 2;
    var row: usize = 0;
    while (y < @as(f32, @floatFromInt(h)) + size) : (row += 1) {
        var x = -size * 2 + @as(f32, if (row % 2 == 0) 0 else size);
        while (x < @as(f32, @floatFromInt(w)) + size) : (x += size * 2)
            rl.drawPoly(.{ .x = x + drift, .y = y + drift }, 4, size * 0.62, 0, white.fade(0.05));
        y += size;
    }
}

pub fn scissor(r: Rect) void {
    rl.beginScissorMode(
        @intFromFloat(r.x * zoom + offset.x),
        @intFromFloat(r.y * zoom + offset.y),
        @intFromFloat(r.width * zoom),
        @intFromFloat(r.height * zoom),
    );
}
