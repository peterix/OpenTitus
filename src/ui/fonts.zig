//
// Copyright (C) 2008 - 2024 The OpenTitus team
//
// Authors:
// Eirik Stople
// Petr Mrázek
//
// "Titus the Fox: To Marrakech and Back" (1992) and
// "Lagaf': Les Aventures de Moktar - Vol 1: La Zoubida" (1991)
// was developed by, and is probably copyrighted by Titus Software,
// which, according to Wikipedia, stopped buisness in 2005.
//
// OpenTitus is not affiliated with Titus Software.
//
// OpenTitus is  free software; you can redistribute  it and/or modify
// it under the  terms of the GNU General  Public License as published
// by the Free  Software Foundation; either version 3  of the License,
// or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT  ANY  WARRANTY;  without   even  the  implied  warranty  of
// MERCHANTABILITY or  FITNESS FOR A PARTICULAR PURPOSE.   See the GNU
// General Public License for more details.
//

const std = @import("std");

const SDL = @import("../SDL.zig");

const window = @import("../window.zig");
const globals = @import("../globals.zig");
const scaler = @import("../scaler.zig");

const Character = struct {
    x: u16 = 0,
    x_mono: u16 = 0,
    y: u16 = 0,
    w: u16 = 0,
    w_mono: u16 = 0,
    h: u16 = 0,
    x_offset: i8 = 0,
};

pub const Font = struct {
    /// Original 1x ARGB8888 sheet with transparent background
    source: *SDL.Surface,
    /// Upscaled ARGB8888 sheet matching `scaled_for`
    sheet: *SDL.Surface,
    scaled_for: scaler.Scaler,
    char_w: u16,
    char_h: u16,
    characters: [256]Character,
    fallback: Character,

    fn init(self: *Font, data: []const u8) !void {
        const rwops = SDL.IOFromMem(@constCast(@ptrCast(&data[0])), @intCast(data.len));
        if (rwops == null) {
            print_sdl_error("Could not load font: {s}");
            return FontError.CannotLoad;
        }
        const image = SDL.loadBMP_IO(rwops, true);
        if (image == null) {
            print_sdl_error("Could not load font: {s}");
            return FontError.CannotLoad;
        }
        try loadfont(image, self);
    }
    fn deinit(self: *Font) void {
        SDL.destroySurface(self.sheet);
        SDL.destroySurface(self.source);
    }

    fn buildScaledSheet(self: *const Font, algo: scaler.Scaler) !*SDL.Surface {
        if (algo == .Off) {
            const copy = try SDL.duplicateSurface(self.source);
            _ = SDL.setSurfaceBlendMode(copy, SDL.BLENDMODE_BLEND);
            return copy;
        }

        const f: usize = algo.factor();
        const cw: usize = self.char_w;
        const ch: usize = self.char_h;
        const out_w: usize = @as(usize, @intCast(self.source.w)) * f;
        const out_h: usize = @as(usize, @intCast(self.source.h)) * f;

        const scaled = SDL.createSurface(@intCast(out_w), @intCast(out_h), SDL.PIXELFORMAT_ARGB8888);
        if (scaled == null) return FontError.CannotLoad;
        errdefer SDL.destroySurface(scaled);

        const src_stride: usize = @intCast(@divExact(self.source.pitch, 4));
        const src_ptr: [*]const u32 = @ptrCast(@alignCast(self.source.pixels));
        const dst_stride: usize = @intCast(@divExact(scaled.*.pitch, 4));
        const dst_ptr: [*]u32 = @ptrCast(@alignCast(scaled.*.pixels));
        const total_dst = out_h * dst_stride;

        // Scale each glyph cell individually with transparent borders so neighboring glyphs never bleed.
        var cell_src: [32 * 32]u32 = undefined;
        std.debug.assert(cw * ch <= cell_src.len);

        for (0..16) |gy| {
            for (0..16) |gx| {
                const sx0 = gx * cw;
                const sy0 = gy * ch;
                for (0..ch) |y| {
                    const src_row = src_ptr + (sy0 + y) * src_stride + sx0;
                    @memcpy(cell_src[y * cw .. (y + 1) * cw], src_row[0..cw]);
                }

                const dx0 = gx * cw * f;
                const dy0 = gy * ch * f;
                const dst_offset = dy0 * dst_stride + dx0;
                try scaler.scale(algo, cell_src[0 .. cw * ch], cw, ch, dst_ptr[dst_offset..total_dst], dst_stride, .transparent, null);
            }
        }

        _ = SDL.setSurfaceBlendMode(scaled, SDL.BLENDMODE_BLEND);
        return scaled;
    }

    fn ensureScaled(self: *Font, algo: scaler.Scaler) void {
        if (self.scaled_for == algo) return;
        const new_sheet = self.buildScaledSheet(algo) catch return;
        SDL.destroySurface(self.sheet);
        self.sheet = new_sheet;
        self.scaled_for = algo;
    }

    pub const RenderOptions = packed struct {
        monospace: bool = false,
        transparent: bool = false,
        /// Black shadow one pixel to the left and below, like the menu text in Moktar. Implies `transparent`.
        shadow: bool = false,
    };

    pub fn render_columns(self: *Font, left: []const u8, right: []const u8, y: c_int, options: RenderOptions) void {
        const margin = 5 * 8;
        const width_right = metrics(self, right, options);

        render(self, left, margin, y, options);
        render(self, right, 320 - margin - width_right, y, options);
    }

    pub fn render_center(self: *Font, text: []const u8, y: c_int, options: RenderOptions) void {
        const width = metrics(self, text, options);
        const x = 160 - width / 2;
        render(self, text, x, y, options);
    }

    pub fn render(self: *Font, text: []const u8, x: c_int, y: c_int, options: RenderOptions) void {
        self.renderOnScaled(window.screen.?, text, x, y, options, window.getScaler());
    }

    /// Render text onto any surface at 1x scale
    pub fn renderOn(self: *Font, target: *SDL.Surface, text: []const u8, x: c_int, y: c_int, options: RenderOptions) void {
        self.renderOnScaled(target, text, x, y, options, .Off);
    }

    /// Render text onto any surface using the given scaler (with logical 1x coordinates)
    pub fn renderOnScaled(self: *Font, target: *SDL.Surface, text: []const u8, x: c_int, y: c_int, options: RenderOptions, algo: scaler.Scaler) void {
        self.ensureScaled(algo);
        const scale: c_int = @intCast(self.scaled_for.factor());

        if (options.shadow) {
            var shadow_options = options;
            shadow_options.shadow = false;
            shadow_options.transparent = true;
            _ = SDL.setSurfaceColorMod(self.sheet, 0, 0, 0);
            self.renderOnScaled(target, text, x - 1, y, shadow_options, algo);
            self.renderOnScaled(target, text, x, y + 1, shadow_options, algo);
            _ = SDL.setSurfaceColorMod(self.sheet, 255, 255, 255);
            var text_options = options;
            text_options.shadow = false;
            text_options.transparent = true;
            self.renderOnScaled(target, text, x, y, text_options, algo);
            return;
        }

        var logical_x = x;
        const black = SDL.mapSurfaceRGB(target, 0, 0, 0);

        // Let's assume ASCII for now... original code was trying to do something with UTF-8, but had the font files have no support for that
        for (text) |character| {
            const chardesc = self.characters[character];
            if (options.monospace) {
                var src = SDL.Rect{
                    .x = @as(c_int, chardesc.x_mono) * scale,
                    .y = @as(c_int, chardesc.y) * scale,
                    .w = @as(c_int, chardesc.w_mono) * scale,
                    .h = @as(c_int, chardesc.h) * scale,
                };
                var dest = SDL.Rect{ .x = logical_x * scale, .y = y * scale, .w = src.w, .h = src.h };
                if (!options.transparent) {
                    _ = SDL.fillSurfaceRect(target, &dest, black);
                }
                _ = SDL.blitSurface(self.sheet, &src, target, &dest);
                logical_x += chardesc.w_mono;
            } else {
                logical_x += chardesc.x_offset;
                var src = SDL.Rect{
                    .x = @as(c_int, chardesc.x) * scale,
                    .y = @as(c_int, chardesc.y) * scale,
                    .w = @as(c_int, chardesc.w) * scale,
                    .h = @as(c_int, chardesc.h) * scale,
                };
                var dest = SDL.Rect{ .x = logical_x * scale, .y = y * scale, .w = src.w, .h = src.h };
                if (!options.transparent) {
                    _ = SDL.fillSurfaceRect(target, &dest, black);
                }
                _ = SDL.blitSurface(self.sheet, &src, target, &dest);
                logical_x += chardesc.w;
            }
        }
    }

    pub fn metrics(self: *Font, text: []const u8, options: RenderOptions) u16 {
        var size: i17 = 0;

        // Let's assume ASCII for now... original code was trying to do something with UTF-8, but had the font files have no support for that
        for (text) |character| {
            const chardesc = self.characters[character];
            if (options.monospace) {
                size += chardesc.w_mono;
            } else {
                size += chardesc.x_offset;
                size += chardesc.w;
            }
        }
        if (size > 0) {
            return @intCast(size);
        }
        return 0;
    }
};

const gold_font_data = @embedFile("gold_font.bmp");
pub var Gold: Font = undefined;

const gray_font_data = @embedFile("gray_font.bmp");
pub var Gray: Font = undefined;

/// Like the Titus the Fox menu text
const red_font_data = @embedFile("red_font.bmp");
pub var Red: Font = undefined;

pub fn fonts_load() !void {
    try Gold.init(gold_font_data);
    try Gray.init(gray_font_data);
    try Red.init(red_font_data);
}

pub fn fonts_free() void {
    Gold.deinit();
    Gray.deinit();
    Red.deinit();
}

const CHAR_QUESTION = 63;

const FontError = error{
    CannotLoad,
    NotDivisibleBy16,
};

fn print_sdl_error(comptime format: []const u8) void {
    std.log.err(format, .{SDL.getError()});
}

fn loadfont(image: *SDL.Surface, font: *Font) !void {
    defer SDL.destroySurface(image);

    const surface_w = @as(u16, @intCast(image.*.w));
    if (@rem(surface_w, 16) != 0) {
        std.log.err("Font width is not divisible by 16.", .{});
        return FontError.NotDivisibleBy16;
    }

    const surface_h = @as(u16, @intCast(image.*.h));
    if (@rem(surface_h, 16) != 0) {
        std.log.err("Font height is not divisible by 16.", .{});
        return FontError.NotDivisibleBy16;
    }

    const source = SDL.convertSurface(image, SDL.PIXELFORMAT_ARGB8888) catch {
        print_sdl_error("Cannot convert font surface: {s}");
        return FontError.CannotLoad;
    };
    errdefer SDL.destroySurface(source);

    // Convert black background pixels to transparent alpha for alpha-aware glyph scaling.
    const src_stride: usize = @intCast(@divExact(source.pitch, 4));
    const src_ptr: [*]u32 = @ptrCast(@alignCast(source.pixels));
    for (0..surface_h) |y| {
        const row = src_ptr + y * src_stride;
        for (0..surface_w) |x| {
            const p = row[x];
            row[x] = if ((p & 0x00FFFFFF) == 0) 0x00000000 else (p | 0xFF000000);
        }
    }
    _ = SDL.setSurfaceBlendMode(source, SDL.BLENDMODE_BLEND);

    const character_w = @divTrunc(surface_w, 16);
    const character_h = @divTrunc(surface_h, 16);

    font.*.source = source;
    font.*.char_w = character_w;
    font.*.char_h = character_h;
    font.*.scaled_for = window.getScaler();
    font.*.sheet = font.buildScaledSheet(font.*.scaled_for) catch {
        print_sdl_error("Cannot scale font surface: {s}");
        return FontError.CannotLoad;
    };
    font.*.fallback = font.*.characters[CHAR_QUESTION];

    for (0..16) |y| {
        for (0..16) |x| {
            const xx = x * character_w;
            const yy = y * character_h;
            const character: u8 = @as(u8, @truncate(y)) * 16 + @as(u8, @truncate(x));
            var chardesc = &font.characters[character];
            // FIXME: read the pixels, use a special color to use the font file as a source of this information
            chardesc.x_mono = @truncate(xx);
            chardesc.w_mono = @truncate(character_w);
            chardesc.x_offset = 0;
            switch (character) {
                '1', ' ', '`' => {
                    chardesc.x = @truncate(xx + 1);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 3);
                    chardesc.h = @truncate(character_h);
                },
                '\'' => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 3);
                    chardesc.h = @truncate(character_h);
                },
                ',' => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 2);
                    chardesc.h = @truncate(character_h);
                },
                'I', '!', '|' => {
                    chardesc.x = @truncate(xx + 2);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 4);
                    chardesc.h = @truncate(character_h);
                },
                'J', '.' => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 2);
                    chardesc.h = @truncate(character_h);
                },
                'C', 'c', 'E', 'e', 'F', 'f', 'i', 'j', 'l', 'L', 'n', 'o', 's', 't', 'v', 'z', '{', '}', '%', '(', ')' => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 1);
                    chardesc.h = @truncate(character_h);
                },
                '[', ']' => {
                    chardesc.x = @truncate(xx + 1);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w - 2);
                    chardesc.h = @truncate(character_h);
                },
                'y' => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w);
                    chardesc.h = @truncate(character_h);
                    chardesc.x_offset = -1;
                },
                else => {
                    chardesc.x = @truncate(xx);
                    chardesc.y = @truncate(yy);
                    chardesc.w = @truncate(character_w);
                    chardesc.h = @truncate(character_h);
                },
            }
        }
    }
}
