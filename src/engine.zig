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

const audio = @import("audio/audio.zig");
const globals = @import("globals.zig");
const sqz = @import("sqz.zig");
const scroll = @import("scroll.zig");
const sprites = @import("sprites.zig");
const data = @import("data.zig");
const window = @import("window.zig");
const elevators = @import("elevators.zig");
const objects = @import("objects.zig");
const enemies = @import("enemies.zig");
const game_state = @import("game_state.zig");
const save_state = @import("save_state.zig");
const render = @import("render.zig");
const ScreenContext = render.ScreenContext;
const reset = @import("reset.zig");
const gates = @import("gates.zig");
const lvl = @import("level.zig");
const player = @import("player.zig");

const input = @import("input.zig");

const image = @import("ui/image.zig");
const status = @import("ui/status.zig");
const hud = @import("ui/hud.zig");
const pause_menu = @import("ui/pause_menu.zig");
const final_cutscene = @import("final_cutscene.zig");

/// How `playtitus` should begin a session
pub const StartMode = union(enum) {
    /// Start a new game at this level
    new_game: u16,
    /// Continue from the saved session (exact snapshot or legacy checkpoint)
    resume_point: game_state.ResumePoint,
    /// Boot straight into an explicit save state (e.g. via --state)
    save_state: save_state.SaveState,
};

const LevelOutcome = union(enum) {
    ended,
    exit_to_menu,
    quit,
    load_state: save_state.SaveState,
};

/// Load the sprites used by all the levels. Free them with `unloadSprites`.
pub fn loadSprites(io: std.Io, allocator: std.mem.Allocator) !void {
    const spritedata = sqz.unSQZ(io, data.constants.*.sprites, allocator) catch |err| {
        std.debug.print("Failed to uncompress sprites file: {s}\n", .{data.constants.*.sprites});
        return err;
    };

    sprites.init(
        allocator,
        spritedata,
        &data.titus_palette,
    ) catch |err| {
        std.debug.print("Failed to load sprites: {}\n", .{err});
        return err;
    };
    errdefer sprites.deinit();

    const pixelformat = SDL.getWindowPixelFormat(window.window);
    sprites.sprite_cache.init(pixelformat, allocator) catch |err| {
        std.debug.print("Failed to initialize sprite cache: {}\n", .{err});
        return err;
    };
}

pub fn unloadSprites() void {
    sprites.sprite_cache.deinit();
    sprites.deinit();
}

/// Load the level `level.levelnumber`. Free it with `lvl.freelevel`.
pub fn loadLevel(io: std.Io, allocator: std.mem.Allocator, level: *lvl.Level) !c_int {
    const current_constants = data.constants.levelfiles[level.levelnumber];
    level.is_finish = current_constants.is_finish;
    level.has_cage = current_constants.has_cage;
    level.boss_power = current_constants.boss_power;
    level.music = current_constants.music;

    const leveldata = sqz.unSQZ(io, current_constants.filename, allocator) catch {
        std.debug.print("Failed to uncompress level file: {}\n", .{level.levelnumber});
        return error.CannotReadLevelFile;
    };
    defer allocator.free(leveldata);

    return lvl.loadlevel(
        level,
        allocator,
        leveldata,
        &data.object_data,
        @constCast(&current_constants.color),
    );
}

/// Returned up from the game loop when the player leaves the game for the main menu
pub const exit_to_menu: c_int = -2;

/// Advance the game by one frame with already-polled `input_state` and draw it.
pub fn stepFrame(io: std.Io, context: *ScreenContext, level: *lvl.Level, input_state: *const input.InputState) void {
    player.applyInput(level, input_state);
    globals.IMAGE_COUNTER = (globals.IMAGE_COUNTER + 1) & 0x0FFF; //Cycle from 0 to 0x0FFF
    elevators.move(level);
    objects.move_objects(level); //Object gravity
    player.move_player(io, level); //Update and move player, handle carried object and decrease timers
    enemies.moveEnemies(level); //Move enemies
    enemies.moveTrash(level); //Move enemy throwed objects
    enemies.SET_NMI(level); //Handle enemies on the screen
    gates.CROSSING_GATE(context, level); //Check and handle level completion, and if the player does a kneestand on a secret entrance
    sprites.animateSprites(level); //Animate player and objects
    scroll.scroll(level); //X- and Y-scrolling
    render.render_tiles(level);
    render.render_sprites(level);
    level.tickcount += 1;
}

/// Advance the game by one frame and draw it (used by deterministic replay).
/// Returns -1 when the player quits the game.
pub fn updateFrame(io: std.Io, context: *ScreenContext, level: *lvl.Level) c_int {
    const input_state = input.processEvents();
    if (input_state.action == .Quit) {
        return -1;
    }
    stepFrame(io, context, level, input_state);
    return 0;
}

fn renderRestoredPreview(level: *lvl.Level) void {
    const saved_bar = globals.BAR_FLAG;
    render.render_tiles(level);
    render.render_sprites(level);
    if (hud.isEnabled()) {
        hud.render(level);
    } else {
        render.render_health_bars(level);
    }
    globals.BAR_FLAG = saved_bar;
    render.render_toast();
}

/// Play the game according to `start_mode`
pub fn playtitus(io: std.Io, start_mode: StartMode, allocator: std.mem.Allocator) !c_int {
    var context = render.ScreenContext{};
    var retval: c_int = 0;
    var level: lvl.Level = undefined;
    var active_slot: u8 = 1;

    // FIXME: this is persistent between levels... do not store it in the level
    level.lives = 2;
    level.extrabonus = 0;

    loadSprites(io, allocator) catch {
        return -1;
    };
    defer unloadSprites();
    defer render.clearToast();

    var pending_state: ?save_state.SaveState = null;
    var pending_checkpoint: ?game_state.SavedGame = null;
    var reveal_on_restore: bool = true;

    switch (start_mode) {
        .new_game => |firstlevel| {
            level.levelnumber = firstlevel;
        },
        .resume_point => |rp| switch (rp) {
            .exact => |st| {
                pending_state = st;
                level.levelnumber = st.level;
            },
            .checkpoint => |saved| {
                pending_checkpoint = saved;
                level.levelnumber = saved.level;
            },
        },
        .save_state => |st| {
            pending_state = st;
            level.levelnumber = st.level;
        },
    }

    while (level.levelnumber < data.constants.*.levelfiles.len) {
        retval = loadLevel(io, allocator, &level) catch |err| switch (err) {
            error.CannotReadLevelFile => return 1,
            else => return err,
        };
        if (retval < 0) {
            return retval;
        }
        defer lvl.freelevel(&level, allocator);

        // The status screen converts extra bonus into lives when entering a level, not when continuing it
        var first = true;
        if (pending_checkpoint) |saved| {
            saved.apply(&level);
            pending_checkpoint = null;
            first = false;
        }

        var jump_to_level: ?u16 = null;

        while (true) {
            var restored = false;
            if (pending_state) |st| {
                pending_state = null;
                if (st.apply(&level)) |_| {
                    restored = true;
                    first = false;
                } else |err| {
                    std.log.err("Could not restore saved state: {}", .{err});
                }
            }

            if (restored) {
                audio.playTrack(level.music);
                render.screencontext_reset(&context);
                renderRestoredPreview(&level);
                if (reveal_on_restore) {
                    gates.OPEN_RESTORED_SCREEN(&context);
                } else {
                    render.flip_screen(&context, true);
                }
                reveal_on_restore = true;
            } else {
                audio.playTrack(.Bonus);
                reset.CLEAR_DATA(&level);
                scroll.scrollToPlayer(&level);

                globals.GODMODE = false;
                globals.NOCLIP = false;

                // The level (re)starts here, so the game can continue from here too
                saveGame(io, allocator, &level);

                const had_bonus_conversion = first and level.extrabonus >= 10;
                retval = status.viewstatus(&level, first);
                first = false;
                if (had_bonus_conversion) {
                    saveGame(io, allocator, &level);
                }
                if (retval < 0) {
                    return retval;
                }

                audio.playTrack(level.music);

                // Reveal the level from black
                gates.CLOSE_SCREEN(&context);
                gates.OPEN_SCREEN(&context, &level);

                render.render_tiles(&level);
                render.flip_screen(&context, true);
            }

            game_state.visit_level(
                io,
                allocator,
                level.levelnumber,
            ) catch |err| {
                std.log.err("Could not record level entry: {}", .{err});
            };

            switch (playlevel(io, allocator, &context, &level, &active_slot)) {
                .quit => return -1,
                .exit_to_menu => return exit_to_menu,
                .load_state => |loaded| {
                    pending_state = loaded;
                    reveal_on_restore = false;
                    jump_to_level = loaded.level;
                    break;
                },
                .ended => {},
            }

            if (globals.NEWLEVEL_FLAG) {
                if (!globals.SKIPLEVEL_FLAG) {
                    game_state.record_completion(
                        io,
                        allocator,
                        level.levelnumber,
                        level.bonuscollected,
                        level.tickcount,
                    ) catch |err| {
                        std.log.err("Could not record level completion: {}", .{err});
                    };
                }
                break;
            }
            if (globals.LOSELIFE_FLAG) {
                if (level.lives == 0) {
                    globals.GAMEOVER_FLAG = true;
                } else {
                    level.lives -= 1;
                    death(&context, &level);
                }
            } else if (globals.RESETLEVEL_FLAG == 1) {
                death(&context, &level);
            }

            if (globals.GAMEOVER_FLAG) {
                game_state.clear_saved_game(io, allocator) catch |err| {
                    std.log.err("Could not clear the saved game: {}", .{err});
                };
                gameover(&context, &level);
                return 0;
            }
        }

        if (jump_to_level) |target_level| {
            level.levelnumber = target_level;
        } else {
            level.levelnumber += 1;
        }
    }
    // The game is finished, there's nothing to continue
    game_state.clear_saved_game(io, allocator) catch |err| {
        std.log.err("Could not clear the saved game: {}", .{err});
    };
    if (data.constants.*.finish != null) {
        const finish = data.constants.*.finish.?;
        retval = image.viewImageFile(
            io,
            finish,
            .FadeOut,
            0,
            allocator,
        ) catch {
            return -1;
        };
        if (retval < 0) {
            return retval;
        }
    }

    return 0;
}

// FIXME: most of the different return values are meaningless and unused
fn resetLevel(context: *ScreenContext, level: *lvl.Level) c_int {
    if (globals.NEWLEVEL_FLAG) {
        return 1;
    }
    if (globals.GAMEOVER_FLAG) {
        return 2;
    }
    if (globals.RESETLEVEL_FLAG == 1) {
        return 3;
    }
    if (level.is_finish) {
        // FIXME: replace with error handling? or some sensible return value enum
        const retval = final_cutscene.play(context, level);
        if (retval < 0) {
            return retval;
        }
        globals.NEWLEVEL_FLAG = true;
        return 3;
    }
    return 0;
}

fn saveGame(io: std.Io, allocator: std.mem.Allocator, level: *const lvl.Level) void {
    game_state.save_game(io, allocator, level) catch |err| {
        std.log.err("Could not save the game: {}", .{err});
    };
}

fn applyLoadedStateInPlace(
    context: *ScreenContext,
    level: *lvl.Level,
    loaded: *const save_state.SaveState,
    checkpoint: *struct { i16, i16 },
    comptime toast_fmt: []const u8,
    toast_args: anytype,
) bool {
    loaded.apply(level) catch |err| {
        std.log.err("Could not apply save state: {}", .{err});
        render.showToast("LOAD FAILED", .{});
        return false;
    };
    checkpoint.* = .{ level.player.initX, level.player.initY };
    render.showToast(toast_fmt, toast_args);
    render.render_tiles(level);
    render.render_sprites(level);
    render.screencontext_reset(context);
    return true;
}

fn playlevel(
    io: std.Io,
    allocator: std.mem.Allocator,
    context: *ScreenContext,
    level: *lvl.Level,
    active_slot: *u8,
) LevelOutcome {
    var firstrun = true;
    var checkpoint = .{ level.player.initX, level.player.initY };

    while (true) {
        if (!firstrun) {
            if (hud.isEnabled()) {
                hud.render(level);
            } else {
                render.render_health_bars(level);
            }
            render.render_toast();
            audio.music_restart_if_finished();
            render.flip_screen(context, true);
        }
        firstrun = false;

        // Poll input at a clean inter-frame boundary so pausing, exiting, and save states never capture a half-stepped frame
        const input_state = input.processEvents();
        switch (input_state.action) {
            .Quit => {
                saveGame(io, allocator, level);
                return .quit;
            },
            .Escape, .ToggleMenu => {
                switch (pause_menu.pauseMenu(io, allocator, context, level, active_slot)) {
                    .resume_game => {},
                    .exit_to_menu => {
                        saveGame(io, allocator, level);
                        return .exit_to_menu;
                    },
                    .quit => {
                        saveGame(io, allocator, level);
                        return .quit;
                    },
                    .load_state => |loaded| {
                        if (loaded.level == level.levelnumber) {
                            _ = applyLoadedStateInPlace(context, level, &loaded, &checkpoint, "STATE LOADED", .{});
                            continue;
                        }
                        render.showToast("LOADED LV {d}", .{loaded.level + 1});
                        return .{ .load_state = loaded };
                    },
                }
            },
            .Status => {
                if (status.viewstatus(level, false) < 0) {
                    saveGame(io, allocator, level);
                    return .quit;
                }
                render.screencontext_reset(context);
            },
            .QuickSave => {
                const state = save_state.SaveState.capture(level);
                if (save_state.saveSlot(&state, io, active_slot.*)) |_| {
                    render.showToast("SAVED SLOT {d}", .{active_slot.*});
                } else |err| {
                    std.log.err("Could not save state slot {d}: {}", .{ active_slot.*, err });
                    render.showToast("SAVE FAILED", .{});
                }
            },
            .QuickLoad => {
                if (save_state.loadSlot(io, allocator, data.game, active_slot.*)) |loaded| {
                    if (loaded.level == level.levelnumber) {
                        _ = applyLoadedStateInPlace(context, level, &loaded, &checkpoint, "LOADED SLOT {d}", .{active_slot.*});
                        continue;
                    }
                    render.showToast("LOADED SLOT {d}", .{active_slot.*});
                    return .{ .load_state = loaded };
                } else |err| switch (err) {
                    error.FileNotFound => render.showToast("SLOT {d} EMPTY", .{active_slot.*}),
                    error.WrongGame => render.showToast("WRONG GAME", .{}),
                    else => {
                        std.log.err("Could not load state slot {d}: {}", .{ active_slot.*, err });
                        render.showToast("LOAD FAILED", .{});
                    },
                }
            },
            .PrevSaveSlot => {
                active_slot.* = if (active_slot.* <= 1) save_state.slot_count else active_slot.* - 1;
                render.showToast("SLOT {d}", .{active_slot.*});
            },
            .NextSaveSlot => {
                active_slot.* = if (active_slot.* >= save_state.slot_count) 1 else active_slot.* + 1;
                render.showToast("SLOT {d}", .{active_slot.*});
            },
            .CopyState => {
                const state = save_state.SaveState.capture(level);
                if (state.copyToClipboard(allocator)) |_| {
                    render.showToast("COPIED STATE", .{});
                } else |err| {
                    std.log.err("Could not copy state to clipboard: {}", .{err});
                    render.showToast("COPY FAILED", .{});
                }
            },
            .PasteState => {
                if (save_state.SaveState.pasteFromClipboard(allocator)) |loaded| {
                    if (loaded.game != data.game) {
                        render.showToast("WRONG GAME", .{});
                    } else if (loaded.level == level.levelnumber) {
                        _ = applyLoadedStateInPlace(context, level, &loaded, &checkpoint, "PASTED STATE", .{});
                        continue;
                    } else {
                        render.showToast("PASTED LV {d}", .{loaded.level + 1});
                        return .{ .load_state = loaded };
                    }
                } else |err| switch (err) {
                    error.ClipboardEmpty => render.showToast("CLIPBOARD EMPTY", .{}),
                    else => render.showToast("INVALID STATE", .{}),
                }
            },
            else => {},
        }

        stepFrame(io, context, level, input_state);

        // Reached a checkpoint
        if (level.player.initX != checkpoint[0] or level.player.initY != checkpoint[1]) {
            checkpoint = .{ level.player.initX, level.player.initY };
            saveGame(io, allocator, level);
        }
        const retval = resetLevel(context, level); //Check terminate flags (finishlevel, gameover, death or theend)
        if (retval < 0) {
            return .quit;
        }
        if (retval != 0) {
            return .ended;
        }
    }
}

fn death(context: *ScreenContext, level: *lvl.Level) void {
    var plr = &(level.player);

    audio.playTrack(.Death);
    _ = player.player_drop_carried(level);
    sprites.updatesprite(level, &(plr.sprite), 13, true); //Death
    plr.sprite.speed_y = 15;
    for (0..60) |_| {
        render.render_tiles(level);
        //TODO! GRAVITY();
        render.render_sprites(level);
        render.flip_screen(context, true);
        plr.sprite.speed_y -= 1;
        if (plr.sprite.speed_y < -16) {
            plr.sprite.speed_y = -16;
        }
        plr.sprite.y -= plr.sprite.speed_y;
    }

    audio.music_wait_to_finish();
    audio.playTrack(.Bonus);
    gates.CLOSE_SCREEN(context);
}

fn gameover(context: *ScreenContext, level: *lvl.Level) void {
    var plr = &(level.player);

    audio.playTrack(.GameOver);
    sprites.updatesprite(level, &(plr.sprite), 13, true); //Death
    sprites.updatesprite(level, &(plr.sprite2), 333, true); //Game
    plr.sprite2.x = @as(i16, globals.BITMAP_X << 4) - (120 - 2);
    plr.sprite2.y = @as(i16, globals.BITMAP_Y << 4) + 100;
    //over
    sprites.updatesprite(level, &(plr.sprite3), 334, true); //Over
    plr.sprite3.x = @as(i16, globals.BITMAP_X << 4) + (window.game_width + 120 - 2);
    plr.sprite3.y = @as(i16, globals.BITMAP_Y << 4) + 100;
    for (0..31) |_| {
        render.render_tiles(level);
        render.render_sprites(level);
        render.flip_screen(context, true);
        plr.sprite2.x += 8;
        plr.sprite3.x -= 8;
    }
    if (input.waitforbutton() < 0)
        return;

    render.fadeout();
}
