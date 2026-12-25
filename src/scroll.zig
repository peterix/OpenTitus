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
const assert = std.debug.assert;

const globals = @import("globals.zig");
const window = @import("window.zig");
const lvl = @import("level.zig");

/// Easign function for the camera.
///
/// Assumes input is between edge0 and edge1 inclusive and that edge0 < edge1
///
/// See: https://www.wolframalpha.com/input?i=x%5E3+%2810+%2B+x+%28-15+%2B+6+x%29%29
fn smootherstep(edge0: f32, edge1: f32, input: f32) f32 {
    assert(edge0 < edge1);
    assert(input >= edge0 and input <= edge1);
    // Scale, and clamp input to 0..1 range
    const x = std.math.clamp((input - edge0) / (edge1 - edge0), 0.0, 1.0);
    // Evaluate polynomial
    return x * x * x * (x * (x * 6 - 15) + 10);
}

// NOTE: a full camera turn takes 2 * EASING_RANGE frames
const EASING_RANGE = 9;
const CAMERA_DISTANCE = 60;
const CAMERA_RANGE = CAMERA_DISTANCE * 2;

// TODO: put this on the player struct
var easing_value: i16 = 0;

/// World X pixel of the right-edge barrier defined by XLIMIT.
/// XLIMIT stores the maximum BITMAP_X (left edge of the screen in tiles), so the barrier is one
/// screen width to its right, symmetric with ALTITUDE_ZERO.
fn xLimitLine() i16 {
    return (@as(i16, globals.XLIMIT) + globals.screen_width) * 16;
}

fn X_ADJUST(level: *lvl.Level) void {
    const player = &(level.player);
    globals.g_scroll_x = true;

    const player_position = player.sprite.x;

    // Determine the rightmost allowed camera center (screen center = right edge - 160).
    // Matching fox.com, the XLIMIT barrier stops the right edge of the view at (XLIMIT + screen_width) * 16
    // until the player is past that line (e.g. inside a gate-accessed area on the right side of the map).
    const level_right: i16 = @intCast(level.width * 16 - 160);
    const limit_line = xLimitLine();
    const right_limit: i16 = if (player_position > limit_line)
        level_right
    else
        @min(limit_line - 160, level_right);

    // update the camera offset from the player (using an easing function)
    const facing_right = !level.player.sprite.flipped;
    const easing_target: i16 = if (facing_right) EASING_RANGE else -EASING_RANGE;
    if (easing_value < easing_target) {
        easing_value += 1;
    } else if (easing_value > easing_target) {
        easing_value -= 1;
    }
    const real_camera_offset: i16 = @intFromFloat(@floor(smootherstep(-EASING_RANGE, EASING_RANGE, @floatFromInt(easing_value)) * CAMERA_RANGE - CAMERA_DISTANCE));

    // clamp the camera inside the world space
    var camera_position: i16 = player_position + real_camera_offset;
    if (camera_position < 160) {
        camera_position = 160;
    }
    if (camera_position > right_limit) {
        camera_position = right_limit;
    }

    const camera_screen_px: i16 = camera_position - @as(i16, globals.BITMAP_X) * 16;
    const scroll_px_target: i16 = 160;
    const scroll_offset_x: i16 = scroll_px_target - camera_screen_px;
    const tile_offset_x: i16 = @divTrunc(scroll_offset_x, 16);
    const px_offset_x: i16 = @rem(scroll_offset_x, 16);
    if (tile_offset_x < 0) {
        globals.BITMAP_X += 1;
        globals.g_scroll_px_offset = px_offset_x;
        globals.g_scroll_x = true;
    } else if (tile_offset_x > 0) {
        globals.BITMAP_X -= 1;
        globals.g_scroll_px_offset = px_offset_x;
        globals.g_scroll_x = true;
    } else {
        globals.g_scroll_px_offset = scroll_offset_x;
        globals.g_scroll_x = false;
    }
}

// Vertical camera.
//
// Unlike the horizontal camera, this one is deliberately asymmetric: the levels hide things below the player
// (like the sewers in level 3) or fill the space below unbroken floors with solid wall tiles (like the
// catacombs). We scan downward from the player's current room across the visible screen to find the nearest
// unbroken floor (`closedFloorLimit`) and combine it with `ALTITUDE_ZERO` and the level bottom so the view
// never scrolls into unreachable walls or hidden rooms.
//
// Within that bound:
// - Walking horizontally on flat ground stays calm.
// - Stepping up or down stairs smoothly tracks a balanced `REST_LINE` framing without bumping into screen edges.
// - Falling further than two tiles or climbing down a ladder looks ahead quickly to `DOWN_TARGET_LINE` and
//   stays settled there until the player climbs back up or moves onto a closed floor.

/// Top of the view in world pixels
var camera_top: i16 = 0;

/// Height of the player's feet the last time they stood on something or held on to a ladder
var last_settled_feet: i16 = 0;

/// Height of the player's feet on the previous grounded frame (detects stepping down stairs)
var last_ground_feet: i16 = 0;

/// True after a deep fall or ladder descent to keep the area below visible after landing
var looking_down: bool = false;

/// Feet height where `looking_down` settled; landing higher than this returns to normal framing
var down_anchor_feet: i16 = 0;

/// True after stepping onto a lower surface so stairs smoothly ease down toward `REST_LINE`
var stepping_down: bool = false;

/// Snapshot of the camera's internal easing and vertical lookahead state
pub const CameraState = struct {
    easing_value: i16 = 0,
    camera_top: i16 = 0,
    last_settled_feet: i16 = 0,
    last_ground_feet: i16 = 0,
    looking_down: bool = false,
    down_anchor_feet: i16 = 0,
    stepping_down: bool = false,
};

pub fn getCameraState() CameraState {
    return .{
        .easing_value = easing_value,
        .camera_top = camera_top,
        .last_settled_feet = last_settled_feet,
        .last_ground_feet = last_ground_feet,
        .looking_down = looking_down,
        .down_anchor_feet = down_anchor_feet,
        .stepping_down = stepping_down,
    };
}

pub fn setCameraState(state: CameraState) void {
    easing_value = std.math.clamp(state.easing_value, -EASING_RANGE, EASING_RANGE);
    camera_top = state.camera_top;
    last_settled_feet = state.last_settled_feet;
    last_ground_feet = state.last_ground_feet;
    looking_down = state.looking_down;
    down_anchor_feet = state.down_anchor_feet;
    stepping_down = state.stepping_down;
}

/// If the player's feet go below this line on the screen, the view follows them down.
/// This shows the tile they stand on and nothing more, same as the original.
const BOTTOM_LINE = window.game_height - 16;
/// Drop distance below the last settled surface that starts a downward lookahead scroll (> 2 tiles)
const FALL_TRIGGER_DEPTH = 32;
/// Where the player's feet sit on screen after a fall or while climbing down a ladder (tile 5, matching the original)
const DOWN_TARGET_LINE = 80;
/// Hard top clamp: if the player's feet go above this line on the screen, the view follows them up
const TOP_LINE = 48;
/// Balanced grounded framing when moving up/down stairs or climbing up a ladder (8 tiles above, 4.5 below)
const REST_LINE = 128;
/// Easing speed when moving up, tracking stairs, or returning to a floor/altitude limit
const EASING_DIVISOR = 6;
/// Faster easing speed when revealing the area below during a fall or ladder descent
const DOWN_EASING_DIVISOR = 5;
/// Maximum screen-space lookahead shift per frame (pixels), on top of the player's own vertical velocity
const MAX_LOOKAHEAD_STEP = 12;
/// Maximum tile rows to scan downward when looking for a closed floor below the player
const FLOOR_SCAN_DEPTH = 10;
/// Half-width (in tiles) of the player-centered horizontal scan window for `closedFloorLimit`
const FLOOR_SCAN_HALF_WIDTH = 10;
/// Rows to check beneath a sealed floor to distinguish a floating platform from solid wall/earth
const FLOOR_BELOW_CHECK_DEPTH = 7;

fn easeStep(distance: i16, divisor: i16) i16 {
    if (distance <= 0) {
        return 0;
    }
    const step = @divTrunc(distance, divisor);
    return if (step > 0) step else 1;
}

fn easeTowards(current: i16, target: i16) i16 {
    const distance = target - current;
    if (distance == 0) {
        return current;
    }
    var step = @divTrunc(distance, EASING_DIVISOR);
    if (step == 0) {
        step = if (distance > 0) 1 else -1;
    }
    return current + step;
}

/// Move `top` downwards towards `target`, feeding forward the player's own downward speed so lookahead doesn't lag behind
fn stepDownTowards(top: i16, target: i16, player_down_speed: i16) i16 {
    const dist = target - top;
    if (dist <= 0) {
        return top;
    }
    const remaining = @max(0, dist - player_down_speed);
    const lookahead_step = @min(MAX_LOOKAHEAD_STEP, easeStep(remaining, DOWN_EASING_DIVISOR));
    return top + @min(dist, player_down_speed + lookahead_step);
}

/// Move `top` upwards towards `target`, feeding forward the player's own upward speed
fn stepUpTowards(top: i16, target: i16, player_up_speed: i16) i16 {
    const dist = top - target;
    if (dist <= 0) {
        return top;
    }
    const remaining = @max(0, dist - player_up_speed);
    const lookahead_step = @min(MAX_LOOKAHEAD_STEP, easeStep(remaining, EASING_DIVISOR));
    return top - @min(dist, player_up_speed + lookahead_step);
}

/// Lowest allowed top of the view for the whole level
fn levelBottomLimit(level: *lvl.Level) i16 {
    return @max(0, @as(i16, @intCast(level.height)) * 16 - window.game_height);
}

/// Lowest allowed top of the view while the player is above the ALTITUDE_ZERO line
fn altitudeLimit(level: *lvl.Level) ?i16 {
    const line: i16 = (@as(i16, globals.ALTITUDE_ZERO) + globals.screen_height) * 16;
    if (level.player.sprite.y > line) {
        return null;
    }
    // The original stops one tile row past the line
    return @max(0, line + 16 - window.game_height);
}

fn isSolidFloor(floor: lvl.FloorType) bool {
    return switch (floor) {
        .Floor, .SlightlySlipperyFloor, .SlipperyFloor, .VerySlipperyFloor => true,
        else => false,
    };
}

fn isTerminalHazard(floor: lvl.FloorType) bool {
    return switch (floor) {
        .Water, .Fire, .Spikes => true,
        else => false,
    };
}

/// Scan downward from the player across a player-centered horizontal window to find the lowest row
/// reachable without passing through a solid floor or terminal hazard. Returns a `camera_top` limit
/// only when there is no playable space directly below that floor (e.g. solid catacomb walls), so
/// stacked horizontal platforms remain stable while walking or jumping across them.
fn closedFloorLimit(level: *lvl.Level) ?i16 {
    if (level.tilemap.len < level.width * level.height or level.width == 0 or level.height == 0) {
        return null;
    }
    const level_w: i16 = @intCast(level.width);
    const level_h: i16 = @intCast(level.height);
    const player_tile_x: i16 = std.math.clamp(level.player.sprite.x >> 4, 0, level_w - 1);
    const start_row: i16 = @max(0, (level.player.sprite.y >> 4) - 1);
    if (start_row >= level_h) {
        return null;
    }

    // Center on the player rather than BITMAP_X so turning left/right never shifts the floor limit
    const max_win_w: i16 = FLOOR_SCAN_HALF_WIDTH * 2 + 1;
    const win_left: i16 = std.math.clamp(player_tile_x - FLOOR_SCAN_HALF_WIDTH, 0, @max(0, level_w - max_win_w));
    const win_w: usize = @intCast(@min(max_win_w, level_w - win_left));
    const player_col: u5 = @intCast(player_tile_x - win_left);

    var reachable: u32 = @as(u32, 1) << player_col;
    var visited_cols: u32 = reachable;
    var max_sealed_row: i16 = start_row;

    var step: i16 = 0;
    while (step < FLOOR_SCAN_DEPTH) : (step += 1) {
        const r = start_row + step;
        if (r + 1 >= level_h) {
            return null;
        }

        // Expand horizontally across open tiles only so we never tunnel through a step riser into hollow filler bricks
        var c: usize = 1;
        while (c < win_w) : (c += 1) {
            const prev_bit = @as(u32, 1) << @as(u5, @intCast(c - 1));
            if ((reachable & prev_bit) != 0) {
                const wx = win_left + @as(i16, @intCast(c));
                if (!level.getTileWall(wx, r).isSolid() and !isSolidFloor(level.getTileFloor(wx, r))) {
                    reachable |= @as(u32, 1) << @as(u5, @intCast(c));
                }
            }
        }
        if (win_w >= 2) {
            var rev: usize = win_w - 1;
            while (rev > 0) {
                rev -= 1;
                const next_bit = @as(u32, 1) << @as(u5, @intCast(rev + 1));
                if ((reachable & next_bit) != 0) {
                    const wx = win_left + @as(i16, @intCast(rev));
                    if (!level.getTileWall(wx, r).isSolid() and !isSolidFloor(level.getTileFloor(wx, r))) {
                        reachable |= @as(u32, 1) << @as(u5, @intCast(rev));
                    }
                }
            }
        }
        visited_cols |= reachable;

        // Propagate downward into row r + 1 wherever a reachable column is not sealed by solid floor/wall/hazard
        var next_reachable: u32 = 0;
        for (0..win_w) |col| {
            const bit = @as(u32, 1) << @as(u5, @intCast(col));
            if ((reachable & bit) == 0) {
                continue;
            }
            const wx = win_left + @as(i16, @intCast(col));
            if (level.getTileWall(wx, r).isSolid() or isSolidFloor(level.getTileFloor(wx, r))) {
                max_sealed_row = @max(max_sealed_row, r);
                continue;
            }
            const below_wall = level.getTileWall(wx, r + 1);
            const below_floor = level.getTileFloor(wx, r + 1);
            if (below_wall.isSolid() or isSolidFloor(below_floor)) {
                max_sealed_row = @max(max_sealed_row, r + 1);
            } else if (isTerminalHazard(below_floor)) {
                // Keep one tile of ground visible beneath water, fire, or spikes
                max_sealed_row = @max(max_sealed_row, @min(level_h - 1, r + 2));
            } else {
                next_reachable |= bit;
            }
        }

        if (next_reachable == 0) {
            // If open space directly beneath this floor leads to another walkable platform/floor/hazard,
            // it's a floating platform (like stacked scaffolding), not solid wall/earth to clamp against.
            if (max_sealed_row + 2 < level_h) {
                for (0..win_w) |col| {
                    const bit = @as(u32, 1) << @as(u5, @intCast(col));
                    if ((visited_cols & bit) == 0) {
                        continue;
                    }
                    const wx = win_left + @as(i16, @intCast(col));
                    const under_row = max_sealed_row + 1;
                    if (level.getTileWall(wx, under_row).isSolid() or isSolidFloor(level.getTileFloor(wx, under_row))) {
                        continue;
                    }
                    const scan_end = @min(level_h - 1, max_sealed_row + FLOOR_BELOW_CHECK_DEPTH);
                    var r2 = max_sealed_row + 2;
                    while (r2 <= scan_end) : (r2 += 1) {
                        if (level.getTileWall(wx, r2).isSolid()) {
                            break;
                        }
                        const f2 = level.getTileFloor(wx, r2);
                        if (isSolidFloor(f2) or f2 == .Drop or f2 == .Ladder or isTerminalHazard(f2)) {
                            return null;
                        }
                    }
                }
            }
            return @max(0, (max_sealed_row + 1) * 16 - window.game_height);
        }
        reachable = next_reachable;
    }
    return null;
}

fn effectiveBottomLimit(level: *lvl.Level) i16 {
    var limit = levelBottomLimit(level);
    if (altitudeLimit(level)) |alt| {
        limit = @min(limit, alt);
    }
    if (closedFloorLimit(level)) |floor| {
        limit = @min(limit, floor);
    }
    return limit;
}

fn applyCamera() void {
    // BITMAP_Y is the first tile row that starts on the screen, the row above it is partially visible
    globals.BITMAP_Y = @intCast(@divFloor(camera_top + 15, 16));
    globals.g_scroll_py_offset = globals.BITMAP_Y * 16 - camera_top;
}

fn Y_ADJUST(level: *lvl.Level) void {
    const player = &level.player;
    const feet = player.sprite.y;
    const prev_top = camera_top;
    var top = camera_top;
    const level_bottom = levelBottomLimit(level);
    const altitude_limit = altitudeLimit(level);
    const floor_limit = closedFloorLimit(level);
    var max_top = level_bottom;
    if (altitude_limit) |alt| {
        max_top = @min(max_top, alt);
    }
    if (floor_limit) |fl| {
        max_top = @min(max_top, fl);
    }

    if (globals.NOCLIP) {
        looking_down = false;
        stepping_down = false;
        last_settled_feet = feet;
        last_ground_feet = feet;
    } else {
        const on_ladder = globals.LADDER_FLAG;
        // player_collide sets YFALL = 2 on floors/elevators/objects/ladders, 1 or 255 in air, and 0 during jump accel.
        const in_air = !on_ladder and (globals.YFALL == 1 or globals.YFALL == 255 or globals.jump_acceleration_counter != 0);
        const on_ground = !on_ladder and !in_air;

        if (on_ground or on_ladder) {
            last_settled_feet = feet;
        }

        if (on_ladder) {
            stepping_down = false;
            last_ground_feet = feet;
            if (player.sprite.speed_y > 0) {
                looking_down = true;
                down_anchor_feet = feet;
                const target = @min(feet - DOWN_TARGET_LINE, @max(max_top, prev_top));
                top = stepDownTowards(top, target, player.sprite.speed_y >> 4);
            } else if (player.sprite.speed_y < 0) {
                looking_down = false;
                const target = @max(0, feet - REST_LINE);
                top = stepUpTowards(top, target, @divTrunc(-player.sprite.speed_y, 16));
            }
        } else {
            if (in_air and player.sprite.speed_y > 0 and feet - last_settled_feet >= FALL_TRIGGER_DEPTH) {
                looking_down = true;
                stepping_down = false;
                down_anchor_feet = feet;
            } else if (on_ground) {
                if (looking_down) {
                    if (feet < down_anchor_feet) {
                        looking_down = false;
                    } else {
                        down_anchor_feet = feet;
                    }
                }
                if (feet > last_ground_feet) {
                    stepping_down = true;
                } else if (feet < last_ground_feet) {
                    stepping_down = false;
                }
                last_ground_feet = feet;
            }

            if (looking_down) {
                const target = @min(feet - DOWN_TARGET_LINE, @max(max_top, prev_top));
                const fall_speed: i16 = if (player.sprite.speed_y > 0) player.sprite.speed_y >> 4 else 0;
                top = stepDownTowards(top, target, fall_speed);
            } else if (on_ground) {
                const rest_up = @max(0, feet - REST_LINE);
                if (rest_up < top) {
                    top = easeTowards(top, rest_up);
                    stepping_down = false;
                } else if (stepping_down) {
                    const rest_down = @min(feet - REST_LINE, max_top);
                    if (rest_down > top) {
                        top = easeTowards(top, rest_down);
                    } else {
                        stepping_down = false;
                    }
                }
            } else if (stepping_down and player.sprite.speed_y > 0 and feet > last_ground_feet) {
                const rest_down = @min(feet - REST_LINE, max_top);
                if (rest_down > top) {
                    top = easeTowards(top, rest_down);
                }
            }

            // Landing on a closed floor (or ALTITUDE_ZERO floor) clears downward lookahead so it won't fire later
            if (on_ground and feet - max_top >= BOTTOM_LINE) {
                looking_down = false;
                stepping_down = false;
            }
        }

        // Always respect ALTITUDE_ZERO; only ease up toward a closed floor when grounded so jumping beneath
        // an overhanging platform never yanks the view up mid-jump.
        if (altitude_limit) |alt| {
            if (top > alt) {
                top = easeTowards(top, alt);
                if (on_ground) {
                    looking_down = false;
                    stepping_down = false;
                }
            }
        }
        if (on_ground) {
            if (floor_limit) |fl| {
                if (top > fl) {
                    top = easeTowards(top, fl);
                    looking_down = false;
                    stepping_down = false;
                }
            }
        }
    }

    // Keep the player on the screen
    if (feet - top > BOTTOM_LINE) {
        top = feet - BOTTOM_LINE;
        if (altitude_limit) |alt| {
            // The feet are above the ALTITUDE_ZERO line, so the player stays visible anyway
            top = @min(top, @max(alt, prev_top));
        }
    }
    if (feet - top < TOP_LINE) {
        top = feet - TOP_LINE;
    }

    camera_top = std.math.clamp(top, 0, level_bottom);
    globals.g_scroll_y = camera_top != prev_top;
    applyCamera();
}

/// Put the camera where it would settle around the player, without easing
fn snapCameraY(level: *lvl.Level) void {
    const feet = level.player.sprite.y;
    last_settled_feet = feet;
    last_ground_feet = feet;
    down_anchor_feet = feet;
    looking_down = false;
    stepping_down = false;
    const top = @min(feet - BOTTOM_LINE, effectiveBottomLimit(level));
    camera_top = std.math.clamp(top, 0, levelBottomLimit(level));
    applyCamera();
}

/// Call after moving BITMAP_Y by whole tiles (like the gates do), so the camera continues from there.
/// Matches how those fixed screens always looked: half a tile of the row above is visible.
pub fn syncCameraY(player_feet: i16) void {
    camera_top = if (globals.BITMAP_Y > 0) globals.BITMAP_Y * 16 - 8 else 0;
    last_settled_feet = player_feet;
    last_ground_feet = player_feet;
    down_anchor_feet = player_feet;
    looking_down = false;
    stepping_down = false;
    applyCamera();
}

// TODO: put this somewhere else, like `engine`, it has nothing to do with scrolling
pub fn animate_tiles() void {
    globals.loop_cycle += 1; //Cycle from 0 to 3
    if (globals.loop_cycle > 3) {
        globals.loop_cycle = 0;
    }
    if (globals.loop_cycle == 0) { //Every 4th call
        globals.tile_anim += 1; //Cycle tile animation (0-1-2)
        if (globals.tile_anim > 2) {
            globals.tile_anim = 0;
        }
    }
}

pub fn scrollToPlayer(level: *lvl.Level) void {
    globals.BITMAP_X = 0;
    globals.g_scroll_x = true;
    while (globals.g_scroll_x) {
        animate_tiles();
        X_ADJUST(level);
    }
    snapCameraY(level);
}

pub fn scroll(level: *lvl.Level) void {
    animate_tiles();
    //Scroll
    if (!globals.NOSCROLL_FLAG) {
        X_ADJUST(level);
        Y_ADJUST(level);
    }
}

pub fn scroll_left(level: *lvl.Level) bool {
    _ = level;
    if (globals.BITMAP_X == 0) {
        return true;
    }
    globals.BITMAP_X -= 1;
    return false;
}

pub fn scroll_right(level: *lvl.Level) bool {
    const level_max: i16 = @as(i16, @intCast(level.width)) - globals.screen_width;
    const maxX: i16 = if (level.player.sprite.x > xLimitLine()) level_max else @min(globals.XLIMIT, level_max);
    if (globals.BITMAP_X >= maxX) {
        return true;
    }
    globals.BITMAP_X += 1;
    return false;
}

pub fn scroll_up(level: *lvl.Level) bool {
    _ = level;
    if (globals.BITMAP_Y == 0) {
        return true;
    }
    globals.BITMAP_Y -= 1;
    return false;
}

pub fn scroll_down(level: *lvl.Level) bool {
    if (globals.BITMAP_Y >= (level.height - globals.screen_height)) {
        return true;
    }
    globals.BITMAP_Y += 1;
    return false;
}

const TestTile = enum(u8) {
    air = 0,
    floor = 1,
    wall = 2,
    ladder = 3,
    water = 4,
    drop = 5,
};

fn initTestTiles(level: *lvl.Level) void {
    for (&level.tile) |*t| {
        t.horizflag = .NoWall;
        t.floorflag = .NoFloor;
        t.ceilflag = .NoCeiling;
    }
    level.tile[@intFromEnum(TestTile.floor)].floorflag = .Floor;
    level.tile[@intFromEnum(TestTile.wall)].horizflag = .Wall;
    level.tile[@intFromEnum(TestTile.ladder)].floorflag = .Ladder;
    level.tile[@intFromEnum(TestTile.water)].floorflag = .Water;
    level.tile[@intFromEnum(TestTile.drop)].floorflag = .Drop;
}

fn testSetupLevel(height_tiles: usize, feet_y: i16, altitude_zero: i16) lvl.Level {
    var level: lvl.Level = undefined;
    level.height = height_tiles;
    level.width = 40;
    level.tilemap = &.{};
    level.player.sprite.x = 10 * 16;
    level.player.sprite.y = feet_y;
    level.player.sprite.speed_y = 0;

    globals.ALTITUDE_ZERO = altitude_zero;
    globals.LADDER_FLAG = false;
    globals.YFALL = 2;
    globals.jump_acceleration_counter = 0;
    globals.NOCLIP = false;
    globals.BITMAP_X = 0;
    globals.BITMAP_Y = 0;
    globals.g_scroll_py_offset = 0;
    globals.g_scroll_y = false;

    snapCameraY(&level);
    return level;
}

fn testSetupTilemapLevel(width_tiles: usize, height_tiles: usize, map: []u8, px: i16, feet_y: i16, altitude_zero: i16) lvl.Level {
    var level = testSetupLevel(height_tiles, feet_y, altitude_zero);
    level.width = width_tiles;
    level.tilemap = map;
    initTestTiles(&level);
    level.player.sprite.x = px;
    level.player.sprite.y = feet_y;
    globals.BITMAP_X = @max(0, (px >> 4) - 10);
    snapCameraY(&level);
    return level;
}

fn simulateFall(level: *lvl.Level, drop_px: i16) void {
    const target_y = level.player.sprite.y + drop_px;
    level.player.sprite.speed_y = 0;
    globals.LADDER_FLAG = false;
    globals.jump_acceleration_counter = 0;
    while (true) {
        level.player.sprite.y += level.player.sprite.speed_y >> 4;
        if (level.player.sprite.y >= target_y and level.player.sprite.speed_y > 0) {
            level.player.sprite.y = target_y;
            level.player.sprite.speed_y = 0;
            globals.YFALL = 2;
            Y_ADJUST(level);
            break;
        }
        level.player.sprite.speed_y = @min(globals.MAX_Y * 16, level.player.sprite.speed_y + 16);
        globals.YFALL = 1;
        Y_ADJUST(level);
    }
}

test "flat-ground jump and walking past a ladder do not move camera vertically" {
    var map = [_]u8{@intFromEnum(TestTile.air)} ** (40 * 32);
    // Unbroken floor at row 20, except a ladder going down at col 24
    for (0..40) |c| {
        map[20 * 40 + c] = @intFromEnum(TestTile.floor);
    }
    map[20 * 40 + 24] = @intFromEnum(TestTile.ladder);
    map[21 * 40 + 24] = @intFromEnum(TestTile.ladder);
    map[22 * 40 + 24] = @intFromEnum(TestTile.ladder);

    var level = testSetupTilemapLevel(40, 32, &map, 10 * 16, 20 * 16, 0);
    const start_top = camera_top;
    try std.testing.expectEqual(@as(i16, 20 * 16 - BOTTOM_LINE), start_top);

    // Normal jump up and land back on the same floor
    const jump_speeds = [_]i16{ -48, -80, -112 };
    for (jump_speeds, 1..) |sy, i| {
        level.player.sprite.speed_y = sy;
        level.player.sprite.y += sy >> 4;
        globals.YFALL = 0;
        globals.jump_acceleration_counter = @intCast(i);
        Y_ADJUST(&level);
    }
    globals.jump_acceleration_counter = 0;
    while (level.player.sprite.y < 20 * 16 or level.player.sprite.speed_y < 0) {
        level.player.sprite.y += level.player.sprite.speed_y >> 4;
        if (level.player.sprite.y >= 20 * 16 and level.player.sprite.speed_y >= 0) {
            level.player.sprite.y = 20 * 16;
            level.player.sprite.speed_y = 0;
            globals.YFALL = 2;
        } else {
            level.player.sprite.speed_y = @min(globals.MAX_Y * 16, level.player.sprite.speed_y + 16);
            globals.YFALL = 1;
        }
        Y_ADJUST(&level);
    }
    try std.testing.expectEqual(start_top, camera_top);

    // Walk horizontally past the ladder without climbing it: view stays rock-steady
    var x: i16 = 10 * 16;
    while (x <= 30 * 16) : (x += 4) {
        level.player.sprite.x = x;
        globals.BITMAP_X = std.math.clamp((x >> 4) - 10, 0, 20);
        Y_ADJUST(&level);
        try std.testing.expectEqual(start_top, camera_top);
    }
}

test "dropping onto an unbroken floor (catacombs) does not show solid wall below" {
    var map = [_]u8{@intFromEnum(TestTile.air)} ** (40 * 32);
    // Shaft walls rows 0..17, unbroken floor at row 20, decorative filler (air flags) below row 20
    for (0..18) |r| {
        for (0..40) |c| {
            if (c < 8 or c > 11) {
                map[r * 40 + c] = @intFromEnum(TestTile.wall);
            }
        }
    }
    for (0..40) |c| {
        map[20 * 40 + c] = @intFromEnum(TestTile.floor);
    }

    var level = testSetupTilemapLevel(40, 32, &map, 10 * 16, 12 * 16, 0);
    simulateFall(&level, 8 * 16);
    for (0..30) |_| Y_ADJUST(&level);
    // Floor stays at the bottom of the screen, leaving full arches visible above
    try std.testing.expectEqual(@as(i16, BOTTOM_LINE), level.player.sprite.y - camera_top);
    try std.testing.expect(!looking_down);
}

test "dropping down a shaft above a ladder and water reveals area below and stays settled" {
    var map = [_]u8{@intFromEnum(TestTile.air)} ** (40 * 32);
    // Platform at row 16 with ladder at col 4, drop-off at col 10+, water at row 21, floor at row 22
    for (3..10) |c| map[16 * 40 + c] = @intFromEnum(TestTile.floor);
    map[16 * 40 + 4] = @intFromEnum(TestTile.ladder);
    map[17 * 40 + 4] = @intFromEnum(TestTile.ladder);
    map[18 * 40 + 4] = @intFromEnum(TestTile.ladder);
    for (0..40) |c| {
        map[21 * 40 + c] = @intFromEnum(TestTile.water);
        map[22 * 40 + c] = @intFromEnum(TestTile.floor);
    }

    var level = testSetupTilemapLevel(40, 32, &map, 5 * 16, 12 * 16, 0);
    globals.BITMAP_X = 2;
    simulateFall(&level, 4 * 16);
    for (0..30) |_| Y_ADJUST(&level);
    // Platform settles around y = 88 (showing ladder, drop, water, and floor under water)
    try std.testing.expect(level.player.sprite.y - camera_top <= 96);

    // Jumping in place on the platform keeps the lower area visible
    const floor_y = level.player.sprite.y;
    const jump_speeds = [_]i16{ -48, -80, -112 };
    for (jump_speeds, 1..) |sy, i| {
        level.player.sprite.speed_y = sy;
        level.player.sprite.y += sy >> 4;
        globals.YFALL = 0;
        globals.jump_acceleration_counter = @intCast(i);
        Y_ADJUST(&level);
    }
    globals.jump_acceleration_counter = 0;
    while (level.player.sprite.y < floor_y or level.player.sprite.speed_y < 0) {
        level.player.sprite.y += level.player.sprite.speed_y >> 4;
        if (level.player.sprite.y >= floor_y and level.player.sprite.speed_y >= 0) {
            level.player.sprite.y = floor_y;
            level.player.sprite.speed_y = 0;
            globals.YFALL = 2;
        } else {
            level.player.sprite.speed_y = @min(globals.MAX_Y * 16, level.player.sprite.speed_y + 16);
            globals.YFALL = 1;
        }
        Y_ADJUST(&level);
    }
    for (0..30) |_| Y_ADJUST(&level);
    try std.testing.expect(level.player.sprite.y - camera_top <= 96);

    // Landing on a higher ledge returns smoothly toward REST_LINE
    level.player.sprite.y = floor_y - 32;
    level.player.sprite.speed_y = 0;
    globals.YFALL = 2;
    for (0..40) |_| Y_ADJUST(&level);
    try std.testing.expectEqual(@as(i16, REST_LINE), level.player.sprite.y - camera_top);
}

test "walking up and down diagonal stairs tracks smoothly without hitting screen limits" {
    var map = [_]u8{@intFromEnum(TestTile.air)} ** (40 * 36);
    // Upper landing row 14 (cols 0..5), diagonal stairs rows 15..23 (cols 6..14), bottom landing row 24 (cols 15..39).
    // Leave tiles below the stairs as air (decorative filler bricks often have NoWall/NoFloor flags in the original data).
    for (0..6) |c| map[14 * 40 + c] = @intFromEnum(TestTile.floor);
    for (1..10) |s| {
        const row = 14 + s;
        const col = 5 + s;
        map[row * 40 + col] = @intFromEnum(TestTile.floor);
        // Diagonal ceiling 5 tiles above the stairs
        for (0..row - 5) |wr| {
            map[wr * 40 + col] = @intFromEnum(TestTile.wall);
        }
    }
    for (15..40) |c| map[24 * 40 + c] = @intFromEnum(TestTile.floor);

    var level = testSetupTilemapLevel(40, 36, &map, 5 * 16, 14 * 16, 0);
    // Walk down the 10 steps smoothly
    for (1..10) |s| {
        level.player.sprite.x = @intCast((5 + s) * 16);
        globals.BITMAP_X = std.math.clamp((level.player.sprite.x >> 4) - 6, 0, 20);
        simulateFall(&level, 16);
        for (0..6) |_| Y_ADJUST(&level);
        // Never glued to BOTTOM_LINE while descending open stairs
        if (s >= 2 and s <= 7) {
            const screen_y = level.player.sprite.y - camera_top;
            try std.testing.expect(screen_y <= 152);
            try std.testing.expect(screen_y >= 112);
        }
    }
    // Reaching the unbroken bottom landing settles cleanly at BOTTOM_LINE
    level.player.sprite.x = 20 * 16;
    globals.BITMAP_X = 10;
    simulateFall(&level, 16);
    for (0..30) |_| Y_ADJUST(&level);
    try std.testing.expectEqual(@as(i16, BOTTOM_LINE), level.player.sprite.y - camera_top);

    // Climb back UP the stairs: smoothly tracks around REST_LINE without bumping into TOP_LINE
    var s: usize = 9;
    while (s > 0) : (s -= 1) {
        level.player.sprite.x = @intCast((5 + s) * 16);
        level.player.sprite.y = @intCast((14 + s) * 16);
        globals.BITMAP_X = std.math.clamp((level.player.sprite.x >> 4) - 12, 0, 20);
        for (0..8) |_| Y_ADJUST(&level);
        if (s <= 5) {
            const screen_y = level.player.sprite.y - camera_top;
            try std.testing.expect(screen_y >= 112);
            try std.testing.expect(screen_y <= 144);
        }
    }
}

test "climbing down a ladder reveals below, pausing holds steady, climbing up eases up" {
    var level = testSetupLevel(64, 300, 0);
    // Start with player at screen y = 144 (like standing on the platform in issue #33)
    camera_top = 300 - 144;
    applyCamera();

    // Climb down 3 tiles (12 frames at 4 px/frame)
    globals.LADDER_FLAG = true;
    globals.YFALL = 2;
    level.player.sprite.speed_y = 4 * 16;
    for (0..12) |_| {
        level.player.sprite.y += 4;
        Y_ADJUST(&level);
    }
    // Should have revealed well over 100px below the player
    const screen_y_after_descent = level.player.sprite.y - camera_top;
    try std.testing.expect(screen_y_after_descent <= 96);

    // Pausing on the ladder holds the camera steady
    level.player.sprite.speed_y = 0;
    const paused_top = camera_top;
    for (0..20) |_| Y_ADJUST(&level);
    try std.testing.expectEqual(paused_top, camera_top);

    // Climbing up 3 tiles eases the camera up to show what's above
    level.player.sprite.speed_y = -4 * 16;
    for (0..12) |_| {
        level.player.sprite.y -= 4;
        Y_ADJUST(&level);
    }
    try std.testing.expect(level.player.sprite.y - camera_top >= 112);
}

test "ALTITUDE_ZERO blocks downward scroll during fall and ladder descent while above the line" {
    // ALTITUDE_ZERO = 10 -> line = (10 + 12) * 16 = 352, limit = 352 + 16 - 200 = 168
    var level = testSetupLevel(64, 240, 10);
    const limit = altitudeLimit(&level).?;
    try std.testing.expectEqual(@as(i16, 168), limit);

    // Drop 6 tiles (96px) from 240 to 336 (still above line 352)
    simulateFall(&level, 96);
    for (0..30) |_| Y_ADJUST(&level);
    try std.testing.expect(camera_top <= limit);

    // Climbing down a ladder while still above line 352 also stops at limit
    globals.LADDER_FLAG = true;
    level.player.sprite.speed_y = 4 * 16;
    for (0..4) |_| {
        level.player.sprite.y += 4; // ends at 352, still <= line
        Y_ADJUST(&level);
    }
    try std.testing.expect(camera_top <= limit);

    // Crossing below line 352 unlocks the lower area
    for (0..8) |_| {
        level.player.sprite.y += 4;
        Y_ADJUST(&level);
    }
    try std.testing.expect(camera_top > limit);
}

test "XLIMIT caps right edge at (XLIMIT + screen_width) * 16 and unlocks past it" {
    var level = testSetupLevel(32, 300, 0);
    level.width = 256;
    level.player.sprite.flipped = false;
    easing_value = EASING_RANGE;

    // Unlimited level (XLIMIT = 256 - 20 = 236): scrolls smoothly all the way to the right edge (4096)
    globals.XLIMIT = 236;
    level.player.sprite.x = 245 * 16; // 3920 -> camera_position = 3920 + 60 clamped to 3936 (right edge 4096)
    globals.BITMAP_X = 225;
    for (0..20) |_| X_ADJUST(&level);
    const screen_right_unlimited = @as(i16, globals.BITMAP_X) * 16 - globals.g_scroll_px_offset + window.game_width;
    try std.testing.expectEqual(@as(i16, 256 * 16), screen_right_unlimited);

    // Road Works Ahead (XLIMIT = 216 -> right-edge barrier at 236 * 16 = 3776)
    globals.XLIMIT = 216;
    level.player.sprite.x = 3700; // left of 3776 wall, right of finish (3504)
    globals.BITMAP_X = 210;
    for (0..20) |_| X_ADJUST(&level);
    const screen_right_limited = @as(i16, globals.BITMAP_X) * 16 - globals.g_scroll_px_offset + window.game_width;
    try std.testing.expectEqual(@as(i16, 3776), screen_right_limited);

    // Inside secret room past 3776: unlocks scrolling to the level right edge
    level.player.sprite.x = 3900;
    for (0..30) |_| X_ADJUST(&level);
    const screen_right_secret = @as(i16, globals.BITMAP_X) * 16 - globals.g_scroll_px_offset + window.game_width;
    try std.testing.expectEqual(@as(i16, 256 * 16), screen_right_secret);

    // Returning left of 3776 (e.g. via gate) immediately re-applies the 3776 limit
    level.player.sprite.x = 3700;
    for (0..30) |_| X_ADJUST(&level);
    const screen_right_returned = @as(i16, globals.BITMAP_X) * 16 - globals.g_scroll_px_offset + window.game_width;
    try std.testing.expectEqual(@as(i16, 3776), screen_right_returned);
}

test "walking and jumping on stacked horizontal platforms stays settled" {
    // Layout like Road Works Ahead: street at row 36 (ALTITUDE_ZERO = 24),
    // stacked horizontal platforms at rows 33, 30, and overhanging platform at row 28.
    var map = [_]u8{@intFromEnum(TestTile.air)} ** (60 * 44);
    for (0..60) |c| map[36 * 60 + c] = @intFromEnum(TestTile.floor);
    for (6..45) |c| map[33 * 60 + c] = @intFromEnum(TestTile.floor);
    for (10..42) |c| map[30 * 60 + c] = @intFromEnum(TestTile.floor);
    for (12..40) |c| map[28 * 60 + c] = @intFromEnum(TestTile.floor);

    var level = testSetupTilemapLevel(60, 44, &map, 14 * 16, 30 * 16, 24);
    // Settle at REST_LINE on platform row 30 (feet = 480 -> top = 480 - 128 = 352)
    camera_top = 36 * 16 + 16 - window.game_height; // start from street camera (392)
    applyCamera();
    for (0..40) |_| Y_ADJUST(&level);
    const settled_top = camera_top;
    try std.testing.expectEqual(@as(i16, 30 * 16 - REST_LINE), settled_top);

    // Walk across the entire stacked platform and turn around: camera stays completely still
    var x: i16 = 10 * 16;
    while (x <= 41 * 16) : (x += 4) {
        level.player.sprite.x = x;
        globals.BITMAP_X = std.math.clamp((x >> 4) - 6, 0, 40);
        Y_ADJUST(&level);
        try std.testing.expectEqual(settled_top, camera_top);
    }
    // Turn left (BITMAP_X swings left by 8 tiles): camera stays completely still
    globals.BITMAP_X = 25;
    for (0..10) |_| {
        Y_ADJUST(&level);
        try std.testing.expectEqual(settled_top, camera_top);
    }

    // Jump on row 30 beneath the overhanging platform at row 28: no mid-jump camera yank
    const jump_speeds = [_]i16{ -48, -80, -112 };
    for (jump_speeds, 1..) |sy, i| {
        level.player.sprite.speed_y = sy;
        level.player.sprite.y += sy >> 4;
        globals.YFALL = 0;
        globals.jump_acceleration_counter = @intCast(i);
        Y_ADJUST(&level);
        try std.testing.expectEqual(settled_top, camera_top);
    }
    globals.jump_acceleration_counter = 0;
    while (level.player.sprite.y < 30 * 16 or level.player.sprite.speed_y < 0) {
        level.player.sprite.y += level.player.sprite.speed_y >> 4;
        if (level.player.sprite.y >= 30 * 16 and level.player.sprite.speed_y >= 0) {
            level.player.sprite.y = 30 * 16;
            level.player.sprite.speed_y = 0;
            globals.YFALL = 2;
        } else {
            level.player.sprite.speed_y = @min(globals.MAX_Y * 16, level.player.sprite.speed_y + 16);
            globals.YFALL = 1;
        }
        Y_ADJUST(&level);
        try std.testing.expectEqual(settled_top, camera_top);
    }
}
