//
// Copyright (C) 2024 The OpenTitus team
//
// Authors:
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

const render = @import("../render.zig");
const ScreenContext = render.ScreenContext;
const window = @import("../window.zig");
const fonts = @import("fonts.zig");
const audio = @import("../audio/audio.zig");
const lvl = @import("../level.zig");
const save_state = @import("../save_state.zig");
const settings = @import("../settings.zig");
const options_menu = @import("options_menu.zig");
const save_state_menu = @import("save_state_menu.zig");

const input = @import("../input.zig");

const menu = @import("menu.zig");
const MenuContext = menu.MenuContext;

pub const PauseResult = union(enum) {
    resume_game,
    exit_to_menu,
    quit,
    load_state: save_state.SaveState,
};

const MenuItem = enum {
    Continue,
    SaveStates,
    Options,
    ExitToMenu,
    Quit,

    fn label(self: MenuItem) []const u8 {
        return switch (self) {
            .Continue => "Continue",
            .SaveStates => "Save States",
            .Options => "Options",
            .ExitToMenu => "Exit to Menu",
            .Quit => "Quit",
        };
    }
};

const normal_menu_items: []const MenuItem = &.{ .Continue, .Options, .ExitToMenu, .Quit };
const cheat_menu_items: []const MenuItem = &.{ .Continue, .SaveStates, .Options, .ExitToMenu, .Quit };

fn activeMenuItems() []const MenuItem {
    return if (settings.cheatsEnabled()) cheat_menu_items else normal_menu_items;
}

fn renderLabel(text: []const u8, y: i16, selected: bool) void {
    const font = if (selected) &fonts.Gold else &fonts.Gray;
    const options = fonts.Font.RenderOptions{ .transparent = true };
    font.render_center(text, y, options);
}

pub fn pauseMenu(
    io: std.Io,
    allocator: std.mem.Allocator,
    context: *ScreenContext,
    level: *const lvl.Level,
    active_slot: *u8,
) PauseResult {
    // take a screenshot and use it as a background that fades to black a bit
    const image = SDL.convertSurface(window.screen.?, window.screen.?.format) catch {
        @panic("OOPS");
    };
    defer SDL.destroySurface(image);

    defer render.screencontext_reset(context);

    var menu_context: MenuContext = .{
        .background_image = image,
    };
    var selected_item: MenuItem = .Continue;
    while (true) {
        const timeout = menu_context.updateBackground();
        SDL.delay(timeout);

        const menu_items = activeMenuItems();
        var selected: usize = std.mem.indexOfScalar(MenuItem, menu_items, selected_item) orelse 0;

        const input_state = input.processEvents();
        switch (input_state.action) {
            .Quit => return .quit,
            .Escape, .Cancel => return .resume_game,
            .Up => {
                if (selected > 0) {
                    selected -= 1;
                    selected_item = menu_items[selected];
                }
            },
            .Down => {
                if (selected < menu_items.len - 1) {
                    selected += 1;
                    selected_item = menu_items[selected];
                }
            },
            .Activate => {
                switch (menu_items[selected]) {
                    .Continue => return .resume_game,
                    .SaveStates => {
                        switch (save_state_menu.saveStateMenu(io, allocator, &menu_context, level, active_slot)) {
                            .back => {},
                            .quit => return .quit,
                            .load_state => |loaded| return .{ .load_state = loaded },
                        }
                    },
                    .Options => {
                        if (options_menu.optionsMenu(&menu_context)) |result| {
                            if (result < 0) return .quit;
                        }
                    },
                    .ExitToMenu => return .exit_to_menu,
                    .Quit => return .quit,
                }
            },
            else => {},
        }

        const current_items = activeMenuItems();
        const current_selected = std.mem.indexOfScalar(MenuItem, current_items, selected_item) orelse 0;

        menu_context.renderBackground();
        const title_width = fonts.Gold.metrics("PAUSED", .{ .transparent = true }) + 4;
        var y: i16 = 40;
        fonts.Gold.render_center("PAUSED", y, .{ .transparent = true });
        y += 12;
        const bar = window.scaleRect(.{ .x = 160 - title_width / 2, .y = y, .w = title_width, .h = 1 });
        _ = SDL.fillSurfaceRect(window.screen.?, &bar, SDL.mapSurfaceRGB(window.screen, 0xd0, 0xb0, 0x00));
        y += 27;
        for (current_items, 0..) |item, i| {
            renderLabel(item.label(), y, current_selected == i);
            y += 14;
        }
        window.window_render();

        audio.music_restart_if_finished();
    }
}
