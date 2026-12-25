//
// Copyright (C) 2026 The OpenTitus team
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

//! Development/debugging save state submenu opened from the pause menu.
//! Lets you save/load numbered JSON slots and copy/paste states via the system clipboard.

const std = @import("std");

const SDL = @import("../SDL.zig");
const audio = @import("../audio/audio.zig");
const data = @import("../data.zig");
const fonts = @import("fonts.zig");
const input = @import("../input.zig");
const lvl = @import("../level.zig");
const menu = @import("menu.zig");
const save_state = @import("../save_state.zig");
const window = @import("../window.zig");

const MenuContext = menu.MenuContext;

pub const Result = union(enum) {
    back,
    quit,
    load_state: save_state.SaveState,
};

const Row = enum {
    Slot,
    Save,
    Load,
    Copy,
    Paste,
    Back,
};

const rows = std.enums.values(Row);

fn renderRow(text: []const u8, y: i16, selected: bool) void {
    const font = if (selected) &fonts.Gold else &fonts.Gray;
    font.render_center(text, y, .{ .transparent = true });
}

pub fn saveStateMenu(
    io: std.Io,
    allocator: std.mem.Allocator,
    menu_context: *MenuContext,
    level: *const lvl.Level,
    active_slot: *u8,
) Result {
    var selected: usize = 0;
    var slot_info = save_state.probeSlot(io, allocator, data.game, active_slot.*);
    var message_buf: [48]u8 = undefined;
    var message: []const u8 = "";

    while (true) {
        const timeout = menu_context.updateBackground();
        SDL.delay(timeout);

        const input_state = input.processEvents();
        switch (input_state.action) {
            .Quit => return .quit,
            .Escape, .Cancel => return .back,
            .Up => {
                if (selected > 0) selected -= 1;
            },
            .Down => {
                if (selected < rows.len - 1) selected += 1;
            },
            .Left => {
                if (rows[selected] == .Slot) {
                    active_slot.* = if (active_slot.* <= 1) save_state.slot_count else active_slot.* - 1;
                    slot_info = save_state.probeSlot(io, allocator, data.game, active_slot.*);
                    message = "";
                }
            },
            .Right => {
                if (rows[selected] == .Slot) {
                    active_slot.* = if (active_slot.* >= save_state.slot_count) 1 else active_slot.* + 1;
                    slot_info = save_state.probeSlot(io, allocator, data.game, active_slot.*);
                    message = "";
                }
            },
            .Activate => {
                switch (rows[selected]) {
                    .Slot => {
                        active_slot.* = if (active_slot.* >= save_state.slot_count) 1 else active_slot.* + 1;
                        slot_info = save_state.probeSlot(io, allocator, data.game, active_slot.*);
                        message = "";
                    },
                    .Save => {
                        const state = save_state.SaveState.capture(level);
                        if (save_state.saveSlot(&state, io, active_slot.*)) |_| {
                            slot_info = .{ .exists = true, .level = state.level };
                            message = std.fmt.bufPrint(&message_buf, "Saved to slot {d}", .{active_slot.*}) catch "Saved";
                        } else |err| {
                            std.log.err("Could not save state slot {d}: {}", .{ active_slot.*, err });
                            message = "Save failed";
                        }
                    },
                    .Load => {
                        if (save_state.loadSlot(io, allocator, data.game, active_slot.*)) |loaded| {
                            return .{ .load_state = loaded };
                        } else |err| {
                            message = switch (err) {
                                error.FileNotFound => "Slot is empty",
                                error.WrongGame => "Wrong game",
                                else => "Load failed",
                            };
                        }
                    },
                    .Copy => {
                        const state = save_state.SaveState.capture(level);
                        if (state.copyToClipboard(allocator)) |_| {
                            message = "Copied to clipboard";
                        } else |err| {
                            std.log.err("Could not copy save state to clipboard: {}", .{err});
                            message = "Clipboard copy failed";
                        }
                    },
                    .Paste => {
                        if (save_state.SaveState.pasteFromClipboard(allocator)) |loaded| {
                            if (loaded.game != data.game) {
                                message = "Wrong game in clipboard";
                            } else {
                                return .{ .load_state = loaded };
                            }
                        } else |err| {
                            message = switch (err) {
                                error.ClipboardEmpty => "Clipboard is empty",
                                else => "Invalid state in clipboard",
                            };
                        }
                    },
                    .Back => return .back,
                }
            },
            else => {},
        }

        menu_context.renderBackground();
        var y: i16 = menu_context.renderTitle("SAVE STATES");
        y += 22;

        var slot_buf: [32]u8 = undefined;
        const slot_label = if (slot_info.exists)
            std.fmt.bufPrint(&slot_buf, "< Slot {d}: Lv {d} >", .{ active_slot.*, slot_info.level + 1 }) catch "< Slot >"
        else
            std.fmt.bufPrint(&slot_buf, "< Slot {d}: Empty >", .{active_slot.*}) catch "< Slot >";

        for (rows, 0..) |row, i| {
            const text = switch (row) {
                .Slot => slot_label,
                .Save => "Save to Slot",
                .Load => "Load from Slot",
                .Copy => "Copy to Clipboard",
                .Paste => "Paste from Clipboard",
                .Back => "Back",
            };
            renderRow(text, y, selected == i);
            y += 14;
        }

        if (message.len > 0) {
            fonts.Gold.render_center(message, y + 10, .{ .transparent = true });
        }

        fonts.Gray.render_center("F5 Save  F9 Load  Ctrl+C/V", window.game_height - 16, .{ .transparent = true });
        window.window_render();
        audio.music_restart_if_finished();
    }
}
