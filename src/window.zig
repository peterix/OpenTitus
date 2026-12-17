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

const SDL = @import("SDL.zig");
const globals = @import("globals.zig");
const game = @import("game.zig");
const data = @import("data.zig");
const input = @import("input.zig");
const debug = @import("_debug.zig");
const scaler = @import("scaler.zig");
const sprites = @import("sprites.zig");

pub fn getGameTitle() [*c]const u8 {
    switch (data.game) {
        .Titus, .None => {
            return "OpenTitus";
        },
        .Moktar => {
            return "OpenMoktar";
        },
    }
}

pub const game_width = 320;
pub const game_height = 200;

var black: u32 = 0;
var current_scaler: scaler.Scaler = .Off;

pub var screen: ?*SDL.Surface = null;
pub var window: ?*SDL.Window = null;
var renderer: ?*SDL.Renderer = null;
var frame_texture: ?*SDL.Texture = null;
pub var icon: ?*SDL.Surface = null;

const iconBMP = @embedFile("../res/titus.bmp");

const WindowError = error{
    CannotSetDisplayMode,
    CannotCreateWindow,
    Other,
};

pub fn toggle_fullscreen() void {
    if (!game.settings.fullscreen) {
        // FIXME: process error.
        _ = SDL.setWindowFullscreen(window, true);
        game.settings.fullscreen = true;
    } else {
        // FIXME: process error.
        _ = SDL.setWindowFullscreen(window, false);
        game.settings.fullscreen = false;
    }
}

pub fn is_fullscreen() bool {
    return game.settings.fullscreen;
}

pub fn set_fullscreen(fullscreen: bool) void {
    if(game.settings.fullscreen != fullscreen) {
        toggle_fullscreen();
    }
}

pub fn getScaler() scaler.Scaler {
    return current_scaler;
}

pub fn getScale() c_int {
    return @intCast(current_scaler.factor());
}

pub fn scaleRect(rect: SDL.Rect) SDL.Rect {
    const s = getScale();
    return .{
        .x = rect.x * s,
        .y = rect.y * s,
        .w = rect.w * s,
        .h = rect.h * s,
    };
}

/// Blit a 1x logical-coordinate surface onto `window.screen`, scaling to the active screen scale.
pub fn blitLogical(surface: *SDL.Surface, src: ?*const SDL.Rect, dest: ?*const SDL.Rect) void {
    const dst_surface = screen orelse return;
    if (dest) |d| {
        var scaled = scaleRect(d.*);
        _ = SDL.blitSurfaceScaled(surface, src, dst_surface, &scaled, SDL.SCALEMODE_NEAREST);
    } else {
        _ = SDL.blitSurfaceScaled(surface, src, dst_surface, null, SDL.SCALEMODE_NEAREST);
    }
}

/// Blit a full-screen surface (at any resolution) across the entire `window.screen`.
pub fn blitFull(surface: *SDL.Surface) void {
    const dst_surface = screen orelse return;
    _ = SDL.blitSurfaceScaled(surface, null, dst_surface, null, SDL.SCALEMODE_NEAREST);
}

fn recreateScreenSurface() !void {
    const win = window orelse return;
    const rend = renderer orelse return;
    const pixelFormat = SDL.getWindowPixelFormat(win);
    const s = getScale();
    const scaled_w: c_int = game_width * s;
    const scaled_h: c_int = game_height * s;

    const new_screen = SDL.createSurface(scaled_w, scaled_h, pixelFormat);
    if (new_screen == null) {
        std.debug.print("Unable to create screen surface: {s}\n", .{SDL.getError()});
        return WindowError.Other;
    }
    errdefer SDL.destroySurface(new_screen);

    const new_texture = SDL.createTexture(rend, pixelFormat, SDL.TEXTUREACCESS_STREAMING, scaled_w, scaled_h);
    if (new_texture == null) {
        std.debug.print("Unable to create frame texture: {s}\n", .{SDL.getError()});
        return WindowError.Other;
    }

    const scale_mode: SDL.ScaleMode = if (current_scaler == .Off)
        SDL.SCALEMODE_NEAREST
    else if (current_scaler.isSmooth())
        SDL.SCALEMODE_LINEAR
    else
        SDL.SCALEMODE_PIXELART;
    _ = SDL.setTextureScaleMode(new_texture, scale_mode);

    const new_black = SDL.mapSurfaceRGB(new_screen, 0, 0, 0);
    if (screen) |old_screen| {
        // Preserve the current frame so live scaler changes in the options menu don't flash black for a frame.
        _ = SDL.blitSurfaceScaled(old_screen, null, new_screen, null, SDL.SCALEMODE_NEAREST);
        SDL.destroySurface(old_screen);
    } else {
        _ = SDL.fillSurfaceRect(new_screen, null, new_black);
    }
    if (frame_texture != null) {
        SDL.destroyTexture(frame_texture);
    }
    screen = new_screen;
    frame_texture = new_texture;
    black = new_black;
}

pub fn setScaler(new_scaler: scaler.Scaler) void {
    game.settings.scaler = new_scaler;
    if (current_scaler == new_scaler) {
        return;
    }
    const previous = current_scaler;
    current_scaler = new_scaler;
    recreateScreenSurface() catch {
        current_scaler = previous;
        game.settings.scaler = previous;
        return;
    };
    sprites.sprite_cache.evictAll();
}

pub fn window_init() !void {
    // Resizable even when starting in fullscreen, the window keeps its flags when switching to windowed mode
    var windowflags: u32 = SDL.WINDOW_RESIZABLE | SDL.WINDOW_OPENGL;
    const w: c_int = game.settings.window_width;
    const h: c_int = game.settings.window_height;
    if (game.settings.fullscreen) {
        windowflags |= SDL.WINDOW_FULLSCREEN;
    }

    window = SDL.createWindow(getGameTitle(), w, h, windowflags);
    if (window == null) {
        std.debug.print("Unable to create window: {s}\n", .{SDL.getError()});
        return WindowError.CannotCreateWindow;
    }
    errdefer {
        SDL.destroyWindow(window);
        window = null;
    }
    _ = SDL.setWindowMinimumSize(window, game_width, game_height);

    {
        const rwops = SDL.IOFromMem(@constCast(@ptrCast(&iconBMP[0])), @intCast(iconBMP.len));
        if (rwops == null) {
            return error.CannotLoadIcon;
        }

        icon = SDL.loadBMP_IO(rwops, true);
        if (icon == null) {
            return error.CannotLoadIcon;
        }
        _ = SDL.setWindowIcon(window, icon);
    }

    renderer = SDL.createRenderer(window, null);
    if (renderer == null) {
        std.debug.print("Unable to set video mode: {s}\n", .{SDL.getError()});
        return WindowError.CannotSetDisplayMode;
    }
    errdefer {
        SDL.destroyRenderer(renderer);
        renderer = null;
    }

    current_scaler = game.settings.scaler;
    try recreateScreenSurface();
    errdefer {
        if (frame_texture != null) {
            SDL.destroyTexture(frame_texture);
            frame_texture = null;
        }
        if (screen != null) {
            SDL.destroySurface(screen);
            screen = null;
        }
    }

    if (!SDL.setRenderLogicalPresentation(renderer, game_width, game_height, SDL.LOGICAL_PRESENTATION_LETTERBOX)) {
        return WindowError.Other;
    }

    if (!SDL.setRenderDrawColor(renderer, 0, 0, 0, 255)) {
        return WindowError.Other;
    }
}

pub fn window_deinit() void {
    if (frame_texture != null) {
        SDL.destroyTexture(frame_texture);
        frame_texture = null;
    }
    if (screen != null) {
        SDL.destroySurface(screen);
        screen = null;
    }
    if (icon != null) {
        SDL.destroySurface(icon);
        icon = null;
    }
    if (renderer != null) {
        SDL.destroyRenderer(renderer);
        renderer = null;
    }
    if (window != null) {
        SDL.destroyWindow(window);
        window = null;
    }
}

pub fn window_clear(rect: [*c]SDL.Rect) void {
    // FIXME: process error.
    if (rect != null) {
        var scaled = scaleRect(rect.*);
        _ = SDL.fillSurfaceRect(screen, &scaled, black);
    } else {
        _ = SDL.fillSurfaceRect(screen, null, black);
    }
}

pub fn window_render() void {
    const surface = screen orelse return;
    const texture = frame_texture orelse return;
    _ = SDL.updateTexture(texture, null, surface.pixels, surface.pitch);
    // FIXME: process error.
    _ = SDL.setRenderDrawColor(renderer, 0, 0, 0, 255);
    _ = SDL.renderClear(renderer);
    var rect = SDL.FRect{
        .x = 0,
        .y = 0,
        .w = game_width,
        .h = game_height,
    };

    // draw game
    _ = SDL.renderTexture(renderer, texture, null, &rect);

    // draw debug overlay
    if(debug.controller_osd) {
        if (input.getCurrentGamepad()) |gamepad| {
            _ = SDL.setRenderDrawColor(renderer, 255, 255, 255, 255);
            _ = SDL.renderLine(
                renderer,
                rect.w / 2,
                rect.h / 2,
                rect.w / 2 + gamepad.left_x * 50.0,
                rect.h / 2 + gamepad.left_y * 50.0
            );
            _ = SDL.renderLine(
                renderer,
                rect.w / 4,
                rect.h / 2 + 25,
                rect.w / 4,
                rect.h / 2 + 25 - gamepad.left_trigger * 50.0
            );
            _ = SDL.renderLine(
                renderer,
                rect.w * 0.75,
                rect.h / 2 + 25,
                rect.w * 0.75,
                rect.h / 2 + 25 - gamepad.right_trigger * 50.0
            );
        }
    }

    _ = SDL.renderPresent(renderer);
}
