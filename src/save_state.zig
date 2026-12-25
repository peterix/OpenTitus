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

//! Full gameplay state snapshots for seamless exit/resume and development save states.
//!
//! Captures the live level entities, collected bonuses, engine globals, and camera state as plain
//! JSON-serializable values (turning internal pointers into stable indices/offsets), and restores
//! them atomically after validating all bounds.

const std = @import("std");

const SDL = @import("SDL.zig");
const data = @import("data.zig");
const globals = @import("globals.zig");
const lvl = @import("level.zig");
const player = @import("player.zig");
const reset = @import("reset.zig");
const scroll = @import("scroll.zig");
const settings = @import("settings.zig");

pub const current_version: u32 = 1;
pub const slot_count: u8 = 9;
pub const state_dir = "states";
const max_state_file_bytes = 1024 * 1024;
const orig_object_count: i16 = 71;

pub const Error = error{
    UnsupportedVersion,
    InvalidGame,
    WrongGame,
    InvalidLevel,
    InvalidState,
    ClipboardEmpty,
    ClipboardFailed,
};

/// Fixed-capacity list that serializes to and from a plain JSON array without heap allocations.
pub fn BoundedList(comptime T: type, comptime capacity: usize) type {
    return struct {
        items: [capacity]T = undefined,
        len: usize = 0,

        const Self = @This();

        pub fn slice(self: *const Self) []const T {
            return self.items[0..self.len];
        }

        pub fn append(self: *Self, value: T) error{Overflow}!void {
            if (self.len >= capacity) return error.Overflow;
            self.items[self.len] = value;
            self.len += 1;
        }

        pub fn jsonStringify(self: Self, jws: anytype) !void {
            try jws.beginArray();
            for (self.items[0..self.len]) |item| {
                try jws.write(item);
            }
            try jws.endArray();
        }

        pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) !Self {
            var result = Self{};
            if (.array_begin != try source.next()) return error.UnexpectedToken;
            while (true) {
                switch (try source.peekNextTokenType()) {
                    .array_end => {
                        _ = try source.next();
                        break;
                    },
                    else => {},
                }
                if (result.len >= capacity) return error.Overflow;
                result.items[result.len] = try std.json.innerParse(T, allocator, source, options);
                result.len += 1;
            }
            return result;
        }
    };
}

/// What sprite is resting on top of a spring (`Sprite.ONTOP`)
pub const OnTopTarget = union(enum) {
    player,
    object: u8,
};

pub const SavedSprite = struct {
    x: i16 = 0,
    y: i16 = 0,
    speed_x: i16 = 0,
    speed_y: i16 = 0,
    number: i16 = 0,
    visible: bool = false,
    flash: bool = false,
    invincibility_frames: u8 = 0,
    flipped: bool = false,
    enabled: bool = false,
    has_spritedata: bool = false,
    under: u8 = 0,
    ontop: ?OnTopTarget = null,
    droptobottom: bool = false,
    killing: bool = false,
    invisible: bool = false,

    fn capture(spr: *const lvl.Sprite, level: *const lvl.Level) SavedSprite {
        return .{
            .x = spr.x,
            .y = spr.y,
            .speed_x = spr.speed_x,
            .speed_y = spr.speed_y,
            .number = spr.number,
            .visible = spr.visible,
            .flash = spr.flash,
            .invincibility_frames = spr.invincibility_frames,
            .flipped = spr.flipped,
            .enabled = spr.enabled,
            .has_spritedata = spr.spritedata != null,
            .under = spr.UNDER,
            .ontop = encodeOnTop(spr.ONTOP, level),
            .droptobottom = spr.droptobottom,
            .killing = spr.killing,
            .invisible = spr.invisible,
        };
    }

    fn validate(self: *const SavedSprite, sprite_count: usize) Error!void {
        if (self.has_spritedata or self.enabled) {
            if (self.number < 0 or @as(usize, @intCast(self.number)) >= sprite_count) {
                return error.InvalidState;
            }
        }
        if (self.ontop) |target| switch (target) {
            .player => {},
            .object => |idx| if (idx >= lvl.OBJECT_CAPACITY) return error.InvalidState,
        };
    }

    fn apply(self: *const SavedSprite, dest: *lvl.Sprite, level: *lvl.Level) void {
        dest.x = self.x;
        dest.y = self.y;
        dest.speed_x = self.speed_x;
        dest.speed_y = self.speed_y;
        dest.number = self.number;
        dest.visible = self.visible;
        dest.flash = self.flash;
        dest.invincibility_frames = self.invincibility_frames;
        dest.flipped = self.flipped;
        dest.enabled = self.enabled;
        dest.spritedata = if (self.has_spritedata or self.enabled)
            &level.spritedata[@intCast(self.number)]
        else
            null;
        dest.UNDER = self.under;
        dest.ONTOP = decodeOnTop(self.ontop, level);
        dest.animation = null;
        dest.droptobottom = self.droptobottom;
        dest.killing = self.killing;
        dest.invisible = self.invisible;
    }
};

pub const SavedPlayer = struct {
    sprite: SavedSprite = .{},
    sprite2: SavedSprite = .{},
    sprite3: SavedSprite = .{},
    anim_sequence: ?u8 = null,
    anim_offset: u16 = 0,
    animcycle: u8 = 0,
    cage_x: i16 = 0,
    cage_y: i16 = 0,
    hp: u16 = globals.MAXIMUM_ENERGY,
    init_x: i16 = 0,
    init_y: i16 = 0,
    init_hp: u8 = globals.MAXIMUM_ENERGY,
    glisse: u8 = 0,
    dropping_through: ?u8 = null,
    moved_x: i16 = 0,
    kneel_grace: u8 = 0,
};

pub const SavedObject = struct {
    index: u8 = 0,
    sprite: SavedSprite = .{},
    momentum: u8 = 0,
};

pub const SavedEnemy = struct {
    index: u8 = 0,
    dying: u8 = 0,
    phase: u8 = 0,
    sprite: SavedSprite = .{},
    anim_offset: ?u16 = null,
    saved_y: i16 = 0,
    init_y: i16 = 0,
    carry_sprite: i16 = -1,
    dead_sprite: i16 = -1,
    boss: bool = false,
    trigger: bool = false,
    visible: bool = false,
    counter: u8 = 0,
};

pub const SavedElevator = struct {
    index: u8 = 0,
    enabled: bool = false,
    sprite: SavedSprite = .{},
    counter: u32 = 0,
};

pub const SavedTrash = struct {
    index: u8 = 0,
    sprite: SavedSprite = .{},
};

pub const SavedGlobals = struct {
    resetlevel_flag: u8 = 0,
    loselife_flag: bool = false,
    gameover_flag: bool = false,
    bar_flag: u8 = 0,
    choc_flag: u8 = 0,
    kick_flag: u8 = 0,
    grandbrule_flag: bool = false,
    ladder_flag: bool = false,
    low_ceiling: bool = false,
    jump_timer: u8 = 0,
    jump_acceleration_counter: u8 = 0,
    yfall: u8 = 0,
    last_order: player.PlayerAction = .Rest,
    furtif_flag: u8 = 0,
    drop_flag: bool = false,
    dropready_flag: bool = false,
    carry_flag: bool = false,
    poseready_flag: bool = false,
    action_timer: u8 = 0,
    invulnerable_flag: u8 = 0,
    cross_flag: u8 = 0,
    gravity_flag: u8 = 0,
    fume_flag: u8 = 0,
    pocket_flag: bool = false,
    loop_cycle: u8 = 0,
    tile_anim: u8 = 0,
    bitmap_x: globals.TileCoord = 0,
    bitmap_y: globals.TileCoord = 0,
    g_scroll_x: bool = false,
    g_scroll_px_offset: globals.PixelCoord = 0,
    xlimit: globals.TileCoord = 0,
    g_scroll_y: bool = false,
    g_scroll_y_target: globals.TileCoord = 0,
    g_scroll_py_offset: globals.PixelCoord = 0,
    altitude_zero: globals.TileCoord = 0,
    image_counter: u16 = 0,
    sensx: i8 = 0,
    noscroll_flag: bool = false,
    newlevel_flag: bool = false,
    skiplevel_flag: bool = false,
    taupe_flag: u8 = 0,
    tapisfly_flag: u8 = 0,
    tapiswait_flag: u8 = 0,
    seechoc_flag: u8 = 0,
    boss_lives: u8 = 0,
    boss_alive: bool = false,
    godmode: bool = false,
    noclip: bool = false,

    fn capture() SavedGlobals {
        return .{
            .resetlevel_flag = globals.RESETLEVEL_FLAG,
            .loselife_flag = globals.LOSELIFE_FLAG,
            .gameover_flag = globals.GAMEOVER_FLAG,
            .bar_flag = globals.BAR_FLAG,
            .choc_flag = globals.CHOC_FLAG,
            .kick_flag = globals.KICK_FLAG,
            .grandbrule_flag = globals.GRANDBRULE_FLAG,
            .ladder_flag = globals.LADDER_FLAG,
            .low_ceiling = globals.low_ceiling,
            .jump_timer = globals.jump_timer,
            .jump_acceleration_counter = globals.jump_acceleration_counter,
            .yfall = globals.YFALL,
            .last_order = globals.LAST_ORDER,
            .furtif_flag = globals.FURTIF_FLAG,
            .drop_flag = globals.DROP_FLAG,
            .dropready_flag = globals.DROPREADY_FLAG,
            .carry_flag = globals.CARRY_FLAG,
            .poseready_flag = globals.POSEREADY_FLAG,
            .action_timer = globals.ACTION_TIMER,
            .invulnerable_flag = globals.INVULNERABLE_FLAG,
            .cross_flag = globals.CROSS_FLAG,
            .gravity_flag = globals.GRAVITY_FLAG,
            .fume_flag = globals.FUME_FLAG,
            .pocket_flag = globals.POCKET_FLAG,
            .loop_cycle = globals.loop_cycle,
            .tile_anim = globals.tile_anim,
            .bitmap_x = globals.BITMAP_X,
            .bitmap_y = globals.BITMAP_Y,
            .g_scroll_x = globals.g_scroll_x,
            .g_scroll_px_offset = globals.g_scroll_px_offset,
            .xlimit = globals.XLIMIT,
            .g_scroll_y = globals.g_scroll_y,
            .g_scroll_y_target = globals.g_scroll_y_target,
            .g_scroll_py_offset = globals.g_scroll_py_offset,
            .altitude_zero = globals.ALTITUDE_ZERO,
            .image_counter = globals.IMAGE_COUNTER,
            .sensx = globals.SENSX,
            .noscroll_flag = globals.NOSCROLL_FLAG,
            .newlevel_flag = globals.NEWLEVEL_FLAG,
            .skiplevel_flag = globals.SKIPLEVEL_FLAG,
            .taupe_flag = globals.TAUPE_FLAG,
            .tapisfly_flag = globals.TAPISFLY_FLAG,
            .tapiswait_flag = globals.TAPISWAIT_FLAG,
            .seechoc_flag = globals.SEECHOC_FLAG,
            .boss_lives = globals.boss_lives,
            .boss_alive = globals.boss_alive,
            .godmode = globals.GODMODE,
            .noclip = globals.NOCLIP,
        };
    }

    fn validate(self: *const SavedGlobals) Error!void {
        if (self.tile_anim > 2 or self.loop_cycle > 3) {
            return error.InvalidState;
        }
    }

    fn apply(self: *const SavedGlobals) void {
        globals.RESETLEVEL_FLAG = self.resetlevel_flag;
        globals.LOSELIFE_FLAG = self.loselife_flag;
        globals.GAMEOVER_FLAG = self.gameover_flag;
        globals.BAR_FLAG = self.bar_flag;
        globals.CHOC_FLAG = self.choc_flag;
        globals.KICK_FLAG = self.kick_flag;
        globals.GRANDBRULE_FLAG = self.grandbrule_flag;
        globals.LADDER_FLAG = self.ladder_flag;
        globals.low_ceiling = self.low_ceiling;
        globals.jump_timer = self.jump_timer;
        globals.jump_acceleration_counter = self.jump_acceleration_counter;
        globals.YFALL = self.yfall;
        globals.LAST_ORDER = self.last_order;
        globals.FURTIF_FLAG = self.furtif_flag;
        globals.DROP_FLAG = self.drop_flag;
        globals.DROPREADY_FLAG = self.dropready_flag;
        globals.CARRY_FLAG = self.carry_flag;
        globals.POSEREADY_FLAG = self.poseready_flag;
        globals.ACTION_TIMER = self.action_timer;
        globals.INVULNERABLE_FLAG = self.invulnerable_flag;
        globals.CROSS_FLAG = self.cross_flag;
        globals.GRAVITY_FLAG = self.gravity_flag;
        globals.FUME_FLAG = self.fume_flag;
        globals.POCKET_FLAG = self.pocket_flag;
        globals.loop_cycle = self.loop_cycle;
        globals.tile_anim = self.tile_anim;
        globals.BITMAP_X = self.bitmap_x;
        globals.BITMAP_Y = self.bitmap_y;
        globals.g_scroll_x = self.g_scroll_x;
        globals.g_scroll_px_offset = self.g_scroll_px_offset;
        globals.XLIMIT = self.xlimit;
        globals.g_scroll_y = self.g_scroll_y;
        globals.g_scroll_y_target = self.g_scroll_y_target;
        globals.g_scroll_py_offset = self.g_scroll_py_offset;
        globals.ALTITUDE_ZERO = self.altitude_zero;
        globals.IMAGE_COUNTER = self.image_counter;
        globals.SENSX = self.sensx;
        globals.NOSCROLL_FLAG = self.noscroll_flag;
        globals.NEWLEVEL_FLAG = self.newlevel_flag;
        globals.SKIPLEVEL_FLAG = self.skiplevel_flag;
        globals.TAUPE_FLAG = self.taupe_flag;
        globals.TAPISFLY_FLAG = self.tapisfly_flag;
        globals.TAPISWAIT_FLAG = self.tapiswait_flag;
        globals.SEECHOC_FLAG = self.seechoc_flag;
        globals.boss_lives = self.boss_lives;
        globals.boss_alive = self.boss_alive;
        globals.GODMODE = if (settings.cheatsEnabled()) self.godmode else false;
        globals.NOCLIP = if (settings.cheatsEnabled()) self.noclip else false;
    }
};

pub const SaveState = struct {
    version: u32 = current_version,
    game: data.GameType = .None,
    level: u16 = 0,
    lives: i32 = 2,
    extrabonus: i32 = 0,
    bonus_collected: usize = 0,
    ticks: usize = 0,
    /// One bit for each entry of the level's bonus list, set when it was collected
    collected: [2]u64 = .{ 0, 0 },
    player: SavedPlayer = .{},
    objects: BoundedList(SavedObject, lvl.OBJECT_CAPACITY) = .{},
    enemies: BoundedList(SavedEnemy, lvl.ENEMY_CAPACITY) = .{},
    elevators: BoundedList(SavedElevator, lvl.ELEVATOR_CAPACITY) = .{},
    trash: BoundedList(SavedTrash, lvl.TRASH_CAPACITY) = .{},
    globals: SavedGlobals = .{},
    camera: scroll.CameraState = .{},

    /// Capture the complete live gameplay state of `level`, globals, and camera.
    pub fn capture(level: *const lvl.Level) SaveState {
        var state = SaveState{
            .version = current_version,
            .game = data.game,
            .level = level.levelnumber,
            .lives = @intCast(level.lives),
            .extrabonus = @intCast(level.extrabonus),
            .bonus_collected = level.bonuscollected,
            .ticks = level.tickcount,
            .globals = SavedGlobals.capture(),
            .camera = scroll.getCameraState(),
        };

        for (level.bonus, 0..) |bonus, i| {
            if (bonus.exists and level.getTile(bonus.x, bonus.y) != bonus.bonustile) {
                state.collected[i / 64] |= @as(u64, 1) << @intCast(i % 64);
            }
        }

        const anim_ref = encodePlayerAnimation(level.player.sprite.animation);
        state.player = .{
            .sprite = SavedSprite.capture(&level.player.sprite, level),
            .sprite2 = SavedSprite.capture(&level.player.sprite2, level),
            .sprite3 = SavedSprite.capture(&level.player.sprite3, level),
            .anim_sequence = anim_ref.sequence,
            .anim_offset = anim_ref.offset,
            .animcycle = level.player.animcycle,
            .cage_x = level.player.cageX,
            .cage_y = level.player.cageY,
            .hp = level.player.hp,
            .init_x = level.player.initX,
            .init_y = level.player.initY,
            .init_hp = level.player.inithp,
            .glisse = level.player.GLISSE,
            .dropping_through = encodeObjectIndex(level.player.dropping_through, level),
            .moved_x = level.player.moved_x,
            .kneel_grace = level.player.kneel_grace,
        };

        for (level.object, 0..) |obj, i| {
            // Disabled objects with nonzero speed/momentum are still checked in enemies.SET_NMI
            if (!obj.sprite.enabled and obj.sprite.speed_x == 0 and obj.sprite.speed_y == 0 and obj.momentum == 0) {
                continue;
            }
            state.objects.append(.{
                .index = @intCast(i),
                .sprite = SavedSprite.capture(&obj.sprite, level),
                .momentum = obj.momentum,
            }) catch unreachable;
        }

        for (level.enemy, 0..) |enemy, i| {
            if (!enemy.sprite.enabled) {
                continue;
            }
            state.enemies.append(.{
                .index = @intCast(i),
                .dying = enemy.dying,
                .phase = enemy.phase,
                .sprite = SavedSprite.capture(&enemy.sprite, level),
                .anim_offset = encodeEnemyAnimation(enemy.sprite.animation),
                .saved_y = enemy.saved_y,
                .init_y = enemy.init_y,
                .carry_sprite = enemy.carry_sprite,
                .dead_sprite = enemy.dead_sprite,
                .boss = enemy.boss,
                .trigger = enemy.trigger,
                .visible = enemy.visible,
                .counter = enemy.counter,
            }) catch unreachable;
        }

        for (level.elevator, 0..) |elev, i| {
            if (!elev.enabled and !elev.sprite.enabled) {
                continue;
            }
            state.elevators.append(.{
                .index = @intCast(i),
                .enabled = elev.enabled,
                .sprite = SavedSprite.capture(&elev.sprite, level),
                .counter = @intCast(elev.counter),
            }) catch unreachable;
        }

        for (level.trash, 0..) |trash_spr, i| {
            if (!trash_spr.enabled) {
                continue;
            }
            state.trash.append(.{
                .index = @intCast(i),
                .sprite = SavedSprite.capture(&trash_spr, level),
            }) catch unreachable;
        }

        return state;
    }

    /// Validate structural invariants independent of a loaded Level (safe for untrusted/pasted JSON).
    pub fn validateHeader(self: *const SaveState) Error!void {
        if (self.version != current_version) return error.UnsupportedVersion;
        if (self.game != .Titus and self.game != .Moktar) return error.InvalidGame;
        const consts = data.constantsFor(self.game);
        if (self.level >= consts.levelfiles.len) return error.InvalidLevel;
        if (self.lives < 0 or self.extrabonus < 0) return error.InvalidState;
        if (self.player.hp > globals.MAXIMUM_ENERGY) return error.InvalidState;
        try self.globals.validate();
    }

    /// Validate everything needed to safely apply this state to `level` without partial mutation.
    pub fn validateForLevel(self: *const SaveState, level: *const lvl.Level) Error!void {
        try self.validateHeader();
        if (self.game != data.game) return error.WrongGame;
        if (self.level != level.levelnumber) return error.InvalidLevel;

        const sprite_count = level.spritedata.len;
        try self.player.sprite.validate(sprite_count);
        try self.player.sprite2.validate(sprite_count);
        try self.player.sprite3.validate(sprite_count);

        if (self.player.anim_sequence) |seq| {
            if (seq >= data.anim_player.len) return error.InvalidState;
            if (self.player.anim_offset >= data.anim_player[seq].len) return error.InvalidState;
        }
        if (self.player.dropping_through) |idx| {
            if (idx >= lvl.OBJECT_CAPACITY) return error.InvalidState;
        }

        for (self.objects.slice()) |obj| {
            if (obj.index >= lvl.OBJECT_CAPACITY) return error.InvalidState;
            try obj.sprite.validate(sprite_count);
        }
        for (self.enemies.slice()) |enemy| {
            if (enemy.index >= lvl.ENEMY_CAPACITY) return error.InvalidState;
            try enemy.sprite.validate(sprite_count);
            if (enemy.anim_offset) |off| {
                if (off >= data.anim_enemy.len) return error.InvalidState;
            }
        }
        for (self.elevators.slice()) |elev| {
            if (elev.index >= lvl.ELEVATOR_CAPACITY) return error.InvalidState;
            try elev.sprite.validate(sprite_count);
        }
        for (self.trash.slice()) |trash_item| {
            if (trash_item.index >= lvl.TRASH_CAPACITY) return error.InvalidState;
            try trash_item.sprite.validate(sprite_count);
        }
    }

    /// Validate and atomically restore this state into an already-loaded `level`.
    pub fn apply(self: *const SaveState, level: *lvl.Level) Error!void {
        try self.validateForLevel(level);

        level.lives = @intCast(self.lives);
        level.extrabonus = @intCast(self.extrabonus);
        level.bonuscollected = self.bonus_collected;
        level.tickcount = self.ticks;

        // Restore both collected and uncollected bonus tiles so loading an earlier state in-place works too
        for (level.bonus, 0..) |bonus, i| {
            if (!bonus.exists) continue;
            const is_collected = (self.collected[i / 64] & (@as(u64, 1) << @intCast(i % 64))) != 0;
            level.setTile(bonus.x, bonus.y, if (is_collected) bonus.replacetile else bonus.bonustile);
        }

        // Clear all runtime entity slots first, then populate active ones
        for (&level.object) |*obj| {
            reset.clearsprite(&obj.sprite);
            obj.momentum = 0;
            obj.objectdata = @constCast(&level.objectdata[0]);
        }
        for (self.objects.slice()) |saved| {
            var obj = &level.object[saved.index];
            saved.sprite.apply(&obj.sprite, level);
            obj.momentum = saved.momentum;
            obj.objectdata = objectDataForSprite(level, saved.sprite.number);
        }

        for (&level.enemy) |*enemy| {
            reset.clearsprite(&enemy.sprite);
            enemy.dying = 0;
            enemy.phase = 0;
            enemy.saved_y = 0;
            enemy.carry_sprite = -1;
            enemy.dead_sprite = -1;
            enemy.boss = false;
            enemy.trigger = false;
            enemy.visible = false;
            enemy.counter = 0;
        }
        for (self.enemies.slice()) |saved| {
            var enemy = &level.enemy[saved.index];
            saved.sprite.apply(&enemy.sprite, level);
            enemy.dying = saved.dying;
            enemy.phase = saved.phase;
            enemy.sprite.animation = if (saved.anim_offset) |off| &data.anim_enemy[off] else null;
            enemy.saved_y = saved.saved_y;
            enemy.init_y = saved.init_y;
            enemy.carry_sprite = saved.carry_sprite;
            enemy.dead_sprite = saved.dead_sprite;
            enemy.boss = saved.boss;
            enemy.trigger = saved.trigger;
            enemy.visible = saved.visible;
            enemy.counter = saved.counter;
        }

        for (&level.elevator) |*elev| {
            reset.clearsprite(&elev.sprite);
            elev.enabled = false;
            elev.counter = 0;
        }
        for (self.elevators.slice()) |saved| {
            var elev = &level.elevator[saved.index];
            elev.enabled = saved.enabled;
            saved.sprite.apply(&elev.sprite, level);
            elev.counter = saved.counter;
        }

        for (&level.trash) |*trash_spr| {
            reset.clearsprite(trash_spr);
        }
        for (self.trash.slice()) |saved| {
            saved.sprite.apply(&level.trash[saved.index], level);
        }

        self.player.sprite.apply(&level.player.sprite, level);
        self.player.sprite2.apply(&level.player.sprite2, level);
        self.player.sprite3.apply(&level.player.sprite3, level);
        level.player.sprite.animation = if (self.player.anim_sequence) |seq|
            &data.anim_player[seq][self.player.anim_offset]
        else
            null;
        level.player.animcycle = self.player.animcycle;
        level.player.cageX = self.player.cage_x;
        level.player.cageY = self.player.cage_y;
        level.player.hp = self.player.hp;
        level.player.initX = self.player.init_x;
        level.player.initY = self.player.init_y;
        level.player.inithp = self.player.init_hp;
        level.player.GLISSE = self.player.glisse;
        level.player.x_axis = 0;
        level.player.y_axis = 0;
        level.player.action_pressed = false;
        level.player.jump_pressed = false;
        level.player.crouch_pressed = false;
        level.player.aim_direction = .Forward;
        level.player.dropping_through = if (self.player.dropping_through) |idx| &level.object[idx] else null;
        level.player.moved_x = self.player.moved_x;
        level.player.kneel_grace = self.player.kneel_grace;

        self.globals.apply();
        scroll.setCameraState(self.camera);
    }

    /// Serialize this state to a null-terminated JSON string (compact for clipboard, indented for files).
    pub fn toJsonAllocZ(self: *const SaveState, allocator: std.mem.Allocator, compact: bool) ![:0]u8 {
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();

        var write_stream: std.json.Stringify = .{
            .writer = &out.writer,
            .options = .{
                .whitespace = if (compact) .minified else .indent_2,
                .emit_null_optional_fields = false,
            },
        };
        try write_stream.write(self.*);
        return try out.toOwnedSliceSentinel(0);
    }

    /// Parse and validate a `SaveState` from JSON text (accepts minified or pretty-printed JSON).
    pub fn fromJsonSlice(allocator: std.mem.Allocator, text: []const u8) !SaveState {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        const parsed = try std.json.parseFromSlice(
            SaveState,
            allocator,
            trimmed,
            .{
                .ignore_unknown_fields = true,
                .duplicate_field_behavior = .use_last,
            },
        );
        defer parsed.deinit();

        try parsed.value.validateHeader();
        return parsed.value;
    }

    pub fn writeFile(self: *const SaveState, io: std.Io, path: []const u8) !void {
        if (std.fs.path.dirname(path)) |dir_path| {
            if (dir_path.len > 0) {
                try std.Io.Dir.cwd().createDirPath(io, dir_path);
            }
        }
        var file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);

        var buffer: [4096]u8 = undefined;
        var writer = file.writer(io, &buffer);
        var write_stream: std.json.Stringify = .{
            .writer = &writer.interface,
            .options = .{
                .whitespace = .indent_2,
                .emit_null_optional_fields = false,
            },
        };
        try write_stream.write(self.*);
        try writer.interface.writeByte('\n');
        try writer.interface.flush();
    }

    pub fn readFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !SaveState {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(
            io,
            path,
            allocator,
            std.Io.Limit.limited(max_state_file_bytes),
        );
        defer allocator.free(bytes);
        return fromJsonSlice(allocator, bytes);
    }

    pub fn copyToClipboard(self: *const SaveState, allocator: std.mem.Allocator) !void {
        const json_z = try self.toJsonAllocZ(allocator, true);
        defer allocator.free(json_z);
        if (!SDL.setClipboardText(json_z)) {
            return error.ClipboardFailed;
        }
    }

    pub fn pasteFromClipboard(allocator: std.mem.Allocator) !SaveState {
        const maybe_text = try SDL.getClipboardText(allocator);
        const text = maybe_text orelse return error.ClipboardEmpty;
        defer allocator.free(text);
        return fromJsonSlice(allocator, text);
    }
};

pub const SlotInfo = struct {
    exists: bool = false,
    level: u16 = 0,
};

fn gameTag(game_type: data.GameType) []const u8 {
    return switch (game_type) {
        .Titus => "titus",
        .Moktar => "moktar",
        .None => "none",
    };
}

pub fn slotPath(buf: []u8, game_type: data.GameType, slot: u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "{s}/{s}_{d}.json", .{ state_dir, gameTag(game_type), slot });
}

pub fn saveSlot(state: *const SaveState, io: std.Io, slot: u8) !void {
    var buf: [64]u8 = undefined;
    const path = try slotPath(&buf, state.game, slot);
    try state.writeFile(io, path);
}

pub fn loadSlot(io: std.Io, allocator: std.mem.Allocator, game_type: data.GameType, slot: u8) !SaveState {
    var buf: [64]u8 = undefined;
    const path = try slotPath(&buf, game_type, slot);
    const state = try SaveState.readFile(io, allocator, path);
    if (state.game != game_type) return error.WrongGame;
    return state;
}

pub fn probeSlot(io: std.Io, allocator: std.mem.Allocator, game_type: data.GameType, slot: u8) SlotInfo {
    const state = loadSlot(io, allocator, game_type, slot) catch return .{};
    return .{ .exists = true, .level = state.level };
}

fn objectDataForSprite(level: *const lvl.Level, number: i16) *lvl.ObjectData {
    var index = number - globals.FIRST_OBJET;
    if (index < 0 or index >= orig_object_count) {
        index = 0;
    }
    return @constCast(&level.objectdata[@intCast(index)]);
}

fn encodeOnTop(ptr: ?*lvl.Sprite, level: *const lvl.Level) ?OnTopTarget {
    const target = ptr orelse return null;
    if (target == &level.player.sprite) return .player;
    for (&level.object, 0..) |*obj, i| {
        if (target == &obj.sprite) return .{ .object = @intCast(i) };
    }
    return null;
}

fn decodeOnTop(target: ?OnTopTarget, level: *lvl.Level) ?*lvl.Sprite {
    const t = target orelse return null;
    return switch (t) {
        .player => &level.player.sprite,
        .object => |idx| &level.object[idx].sprite,
    };
}

fn encodeObjectIndex(ptr: ?*lvl.Object, level: *const lvl.Level) ?u8 {
    const target = ptr orelse return null;
    for (&level.object, 0..) |*obj, i| {
        if (target == obj) return @intCast(i);
    }
    return null;
}

const PlayerAnimRef = struct {
    sequence: ?u8 = null,
    offset: u16 = 0,
};

fn matchSliceOffset(ptr: [*c]const i16, slice: []const i16) ?u16 {
    const addr = @intFromPtr(ptr);
    const start = @intFromPtr(slice.ptr);
    const byte_len = slice.len * @sizeOf(i16);
    if (addr >= start and addr < start + byte_len and (addr - start) % @sizeOf(i16) == 0) {
        return @intCast((addr - start) / @sizeOf(i16));
    }
    return null;
}

fn encodePlayerAnimation(ptr: [*c]const i16) PlayerAnimRef {
    if (ptr == null) return .{};
    // Prefer the sequence matching LAST_ORDER so identical slices in rodata map to the logical action
    const preferred: usize = @intFromEnum(globals.LAST_ORDER);
    if (preferred < data.anim_player.len) {
        if (matchSliceOffset(ptr, data.anim_player[preferred])) |off| {
            return .{ .sequence = @intCast(preferred), .offset = off };
        }
    }
    for (data.anim_player, 0..) |slice, i| {
        if (matchSliceOffset(ptr, slice)) |off| {
            return .{ .sequence = @intCast(i), .offset = off };
        }
    }
    return .{};
}

fn encodeEnemyAnimation(ptr: [*c]const i16) ?u16 {
    if (ptr == null) return null;
    return matchSliceOffset(ptr, data.anim_enemy);
}

fn makeTestSpriteDefs() [356]lvl.SpriteData {
    var defs: [356]lvl.SpriteData = undefined;
    for (&defs) |*d| {
        d.* = .{
            .height = 32,
            .width = 24,
            .collheight = 30,
            .collwidth = 16,
            .refheight = 32,
            .refwidth = 12,
        };
    }
    return defs;
}

fn makeTestLevel(tilemap: []u8, sprite_defs: []const lvl.SpriteData) lvl.Level {
    var level: lvl.Level = undefined;
    level.levelnumber = 2;
    level.has_cage = false;
    level.is_finish = false;
    level.boss_power = 4;
    level.width = 40;
    level.height = 24;
    level.tilemap = tilemap;
    level.spritedata = sprite_defs;
    level.objectdata = &data.object_data;
    level.finishX = 35 * 16;
    level.finishY = 18 * 16;
    level.bonuscount = 3;
    level.bonuscollected = 0;
    level.lives = 3;
    level.extrabonus = 7;
    level.tickcount = 0;
    level.music = .Play4;

    for (&level.tile) |*t| {
        t.* = .{
            .tiledata = undefined,
            .raw = [_]u8{0} ** 128,
            .animation = .{ 0, 0, 0 },
            .horizflag = .NoWall,
            .floorflag = .NoFloor,
            .ceilflag = .NoCeiling,
        };
    }
    level.tile[1].floorflag = .Floor;
    level.tile[2].horizflag = .Wall;
    level.tile[2].floorflag = .Floor;
    level.tile[2].ceilflag = .Ceiling;
    level.tile[253].floorflag = .Bonus;

    for (&level.bonus) |*b| {
        b.* = .{ .exists = false, .bonustile = 0, .replacetile = 0, .x = 0, .y = 0 };
    }
    for (&level.gate) |*g| {
        g.* = .{
            .exists = false,
            .entranceX = 0,
            .entranceY = 0,
            .exitX = 0,
            .exitY = 0,
            .screenX = 0,
            .screenY = 0,
            .noscroll = false,
        };
    }
    for (&level.object) |*o| {
        reset.clearsprite(&o.sprite);
        o.momentum = 0;
        o.init_enabled = false;
        o.init_sprite = 0;
        o.init_flash = false;
        o.init_visible = false;
        o.init_flipped = false;
        o.init_x = 0;
        o.init_y = 0;
        o.objectdata = @constCast(&data.object_data[0]);
    }
    for (&level.enemy) |*e| {
        e.* = .{};
        reset.clearsprite(&e.sprite);
    }
    for (&level.elevator) |*el| {
        reset.clearsprite(&el.sprite);
        el.enabled = false;
        el.counter = 0;
        el.range = 40;
        el.init_direction = 1;
        el.init_enabled = false;
        el.init_speed_x = 0;
        el.init_speed_y = 0;
        el.init_sprite = 30;
        el.init_flash = false;
        el.init_visible = false;
        el.init_flipped = false;
        el.init_x = 0;
        el.init_y = 0;
    }
    for (&level.trash) |*tr| {
        reset.clearsprite(tr);
    }

    level.player = .{
        .sprite = undefined,
        .sprite2 = undefined,
        .sprite3 = undefined,
        .animcycle = 0,
        .cageX = 0,
        .cageY = 0,
        .hp = globals.MAXIMUM_ENERGY,
        .initX = 6 * 16,
        .initY = 18 * 16,
        .inithp = globals.MAXIMUM_ENERGY,
        .GLISSE = 0,
        .x_axis = 0,
        .y_axis = 0,
        .action_pressed = false,
        .jump_pressed = false,
        .crouch_pressed = false,
        .aim_direction = .Forward,
        .dropping_through = null,
        .moved_x = 0,
        .kneel_grace = 0,
    };
    reset.clearsprite(&level.player.sprite);
    reset.clearsprite(&level.player.sprite2);
    reset.clearsprite(&level.player.sprite3);
    level.player.sprite.enabled = true;
    level.player.sprite.number = 0;
    level.player.sprite.spritedata = &level.spritedata[0];
    level.player.sprite.x = 6 * 16;
    level.player.sprite.y = 18 * 16;

    return level;
}

test "SaveState full JSON roundtrip preserves pointers, entities, bonuses, globals, and camera" {
    data.init(.Titus);
    var tilemap = [_]u8{0} ** (40 * 24);
    const defs = makeTestSpriteDefs();
    var level = makeTestLevel(&tilemap, &defs);

    // Bonuses: #0 collected, #1 uncollected, #2 collected
    level.bonus[0] = .{ .exists = true, .bonustile = 253, .replacetile = 0, .x = 3, .y = 5 };
    level.bonus[1] = .{ .exists = true, .bonustile = 253, .replacetile = 0, .x = 4, .y = 5 };
    level.bonus[2] = .{ .exists = true, .bonustile = 253, .replacetile = 0, .x = 5, .y = 5 };
    level.setTile(3, 5, 0);
    level.setTile(4, 5, 253);
    level.setTile(5, 5, 0);
    level.bonuscollected = 2;
    level.tickcount = 4321;

    // Player with animation pointer, carried sprite2, and dropping_through pointer
    globals.LAST_ORDER = .Walk;
    globals.CARRY_FLAG = true;
    globals.IMAGE_COUNTER = 0x05A3;
    globals.BITMAP_X = 4;
    globals.BITMAP_Y = 7;
    globals.XLIMIT = 216;
    globals.ALTITUDE_ZERO = 12;
    globals.FURTIF_FLAG = 42;
    globals.tile_anim = 2;
    globals.loop_cycle = 3;
    globals.boss_alive = true;
    globals.boss_lives = 3;

    level.player.hp = 11;
    level.player.initX = 120;
    level.player.initY = 240;
    level.player.cageX = 124;
    level.player.cageY = 244;
    level.player.GLISSE = 2;
    level.player.kneel_grace = 5;
    level.player.moved_x = 3;
    level.player.sprite.x = 188;
    level.player.sprite.y = 272;
    level.player.sprite.speed_x = 48;
    level.player.sprite.speed_y = -32;
    level.player.sprite.number = 2;
    level.player.sprite.spritedata = &level.spritedata[2];
    level.player.sprite.flipped = true;
    level.player.sprite.invincibility_frames = 17;
    level.player.sprite.animation = &data.anim_player[@intFromEnum(player.PlayerAction.Walk)][4];
    level.player.sprite2.enabled = true;
    level.player.sprite2.number = globals.FIRST_OBJET + 9;
    level.player.sprite2.spritedata = &level.spritedata[globals.FIRST_OBJET + 9];
    level.player.sprite2.x = 190;
    level.player.sprite2.y = 250;
    level.player.dropping_through = &level.object[2];

    // Objects: active spring supporting player, another spring supporting object[5], disabled moving object
    level.object[2].sprite.enabled = true;
    level.object[2].sprite.number = globals.FIRST_OBJET + 25;
    level.object[2].sprite.spritedata = &level.spritedata[globals.FIRST_OBJET + 25];
    level.object[2].sprite.x = 188;
    level.object[2].sprite.y = 288;
    level.object[2].sprite.UNDER = 2;
    level.object[2].sprite.ONTOP = &level.player.sprite;
    level.object[2].objectdata = @constCast(&data.object_data[25]);

    level.object[4].sprite.enabled = true;
    level.object[4].sprite.number = globals.FIRST_OBJET + 24;
    level.object[4].sprite.spritedata = &level.spritedata[globals.FIRST_OBJET + 24];
    level.object[4].sprite.UNDER = 1;
    level.object[4].sprite.ONTOP = &level.object[5].sprite;
    level.object[4].objectdata = @constCast(&data.object_data[24]);

    level.object[5].sprite.enabled = true;
    level.object[5].sprite.number = globals.FIRST_OBJET + 9;
    level.object[5].sprite.spritedata = &level.spritedata[globals.FIRST_OBJET + 9];
    level.object[5].momentum = 14;
    level.object[5].objectdata = @constCast(&data.object_data[9]);

    level.object[7].sprite.enabled = false;
    level.object[7].sprite.number = globals.FIRST_OBJET + 8;
    level.object[7].sprite.spritedata = &level.spritedata[globals.FIRST_OBJET + 8];
    level.object[7].sprite.speed_y = 64;
    level.object[7].momentum = 12;

    // Active enemy with anim_enemy pointer
    level.enemy[3].sprite.enabled = true;
    level.enemy[3].sprite.number = 105;
    level.enemy[3].sprite.spritedata = &level.spritedata[105];
    level.enemy[3].sprite.x = 300;
    level.enemy[3].sprite.y = 272;
    level.enemy[3].sprite.animation = &data.anim_enemy[25];
    level.enemy[3].phase = 2;
    level.enemy[3].dying = 1;
    level.enemy[3].saved_y = 260;
    level.enemy[3].init_y = 256;
    level.enemy[3].carry_sprite = 105;
    level.enemy[3].dead_sprite = -1;
    level.enemy[3].boss = true;
    level.enemy[3].trigger = true;
    level.enemy[3].visible = true;
    level.enemy[3].counter = 9;

    // Active elevator and trash
    level.elevator[1].enabled = true;
    level.elevator[1].counter = 19;
    level.elevator[1].sprite.enabled = true;
    level.elevator[1].sprite.number = 35;
    level.elevator[1].sprite.spritedata = &level.spritedata[35];
    level.elevator[1].sprite.x = 220;
    level.elevator[1].sprite.y = 200;

    level.trash[2].enabled = true;
    level.trash[2].number = 40;
    level.trash[2].spritedata = &level.spritedata[40];
    level.trash[2].x = 250;
    level.trash[2].y = 240;
    level.trash[2].speed_x = -176;

    const cam_in = scroll.CameraState{
        .easing_value = -6,
        .camera_top = 112,
        .last_settled_feet = 272,
        .last_ground_feet = 256,
        .looking_down = true,
        .down_anchor_feet = 240,
        .stepping_down = true,
    };
    scroll.setCameraState(cam_in);

    // Capture and roundtrip through both compact and indented JSON
    const captured = SaveState.capture(&level);
    const compact_json = try captured.toJsonAllocZ(std.testing.allocator, true);
    defer std.testing.allocator.free(compact_json);
    const pretty_json = try captured.toJsonAllocZ(std.testing.allocator, false);
    defer std.testing.allocator.free(pretty_json);

    const from_compact = try SaveState.fromJsonSlice(std.testing.allocator, compact_json);
    const from_pretty = try SaveState.fromJsonSlice(std.testing.allocator, pretty_json);
    try std.testing.expectEqual(from_compact.ticks, from_pretty.ticks);
    try std.testing.expectEqual(from_compact.objects.len, from_pretty.objects.len);
    try std.testing.expectEqual(from_compact.enemies.len, from_pretty.enemies.len);

    // Scramble live state completely (including opposite bonus tiles and stray active entities)
    level.setTile(3, 5, 253);
    level.setTile(4, 5, 0);
    level.setTile(5, 5, 253);
    level.lives = 0;
    level.extrabonus = 0;
    level.player.hp = 1;
    level.player.sprite.x = 0;
    level.player.sprite.animation = null;
    level.player.dropping_through = null;
    level.object[2].sprite.ONTOP = null;
    level.enemy[3].sprite.enabled = false;
    level.enemy[9].sprite.enabled = true;
    level.elevator[1].enabled = false;
    level.trash[2].enabled = false;
    globals.IMAGE_COUNTER = 0;
    globals.CARRY_FLAG = false;
    globals.boss_alive = false;
    scroll.setCameraState(.{});

    // Apply restored state
    try from_compact.apply(&level);

    // Verify full restoration
    try std.testing.expectEqual(@as(u8, 0), level.getTile(3, 5));
    try std.testing.expectEqual(@as(u8, 253), level.getTile(4, 5));
    try std.testing.expectEqual(@as(u8, 0), level.getTile(5, 5));
    try std.testing.expectEqual(@as(c_int, 3), level.lives);
    try std.testing.expectEqual(@as(c_int, 7), level.extrabonus);
    try std.testing.expectEqual(@as(usize, 2), level.bonuscollected);
    try std.testing.expectEqual(@as(usize, 4321), level.tickcount);
    try std.testing.expectEqual(@as(u16, 11), level.player.hp);
    try std.testing.expectEqual(@as(i16, 188), level.player.sprite.x);
    try std.testing.expectEqual(@as(i16, 272), level.player.sprite.y);
    try std.testing.expectEqual(&data.anim_player[@intFromEnum(player.PlayerAction.Walk)][4], level.player.sprite.animation);
    try std.testing.expectEqual(&level.object[2], level.player.dropping_through.?);
    try std.testing.expectEqual(&level.player.sprite, level.object[2].sprite.ONTOP.?);
    try std.testing.expectEqual(&level.object[5].sprite, level.object[4].sprite.ONTOP.?);
    try std.testing.expectEqual(@constCast(&data.object_data[25]), level.object[2].objectdata);
    try std.testing.expectEqual(@as(u8, 12), level.object[7].momentum);
    try std.testing.expectEqual(@as(i16, 64), level.object[7].sprite.speed_y);
    try std.testing.expect(level.enemy[3].sprite.enabled);
    try std.testing.expect(!level.enemy[9].sprite.enabled);
    try std.testing.expectEqual(&data.anim_enemy[25], level.enemy[3].sprite.animation);
    try std.testing.expectEqual(@as(i16, 256), level.enemy[3].init_y);
    try std.testing.expectEqual(@as(u8, 2), level.enemy[3].phase);
    try std.testing.expect(level.elevator[1].enabled);
    try std.testing.expectEqual(@as(c_uint, 19), level.elevator[1].counter);
    try std.testing.expect(level.trash[2].enabled);
    try std.testing.expectEqual(@as(i16, -176), level.trash[2].speed_x);
    try std.testing.expectEqual(@as(u16, 0x05A3), globals.IMAGE_COUNTER);
    try std.testing.expect(globals.CARRY_FLAG);
    try std.testing.expect(globals.boss_alive);
    try std.testing.expectEqual(cam_in, scroll.getCameraState());
}

test "SaveState rejects invalid states atomically without mutating live state" {
    data.init(.Titus);
    var tilemap = [_]u8{0} ** (40 * 24);
    const defs = makeTestSpriteDefs();
    var level = makeTestLevel(&tilemap, &defs);
    level.player.sprite.x = 777;
    level.player.hp = 12;

    // Unsupported version
    try std.testing.expectError(error.UnsupportedVersion, SaveState.fromJsonSlice(
        std.testing.allocator,
        "{\"version\":99,\"game\":\"Titus\",\"level\":0}",
    ));

    // Wrong game on apply
    var wrong_game = SaveState.capture(&level);
    wrong_game.game = .Moktar;
    try std.testing.expectError(error.WrongGame, wrong_game.apply(&level));

    // HP above maximum
    var bad_hp = SaveState.capture(&level);
    bad_hp.player.hp = globals.MAXIMUM_ENERGY + 1;
    try std.testing.expectError(error.InvalidState, bad_hp.apply(&level));

    // Out-of-bounds sprite number
    var bad_sprite = SaveState.capture(&level);
    bad_sprite.player.sprite.number = 999;
    try std.testing.expectError(error.InvalidState, bad_sprite.apply(&level));

    // Out-of-bounds enemy animation offset
    var bad_anim = SaveState.capture(&level);
    try bad_anim.enemies.append(.{
        .index = 0,
        .sprite = .{ .enabled = true, .number = 101 },
        .anim_offset = @intCast(data.anim_enemy.len),
    });
    try std.testing.expectError(error.InvalidState, bad_anim.apply(&level));

    // Live level was never touched by any failed apply
    try std.testing.expectEqual(@as(i16, 777), level.player.sprite.x);
    try std.testing.expectEqual(@as(u16, 12), level.player.hp);
}

test "SaveState resume produces bit-identical simulation over subsequent frames" {
    const elevators = @import("elevators.zig");
    const enemies_mod = @import("enemies.zig");
    const input = @import("input.zig");
    const objects_mod = @import("objects.zig");
    const sprites_mod = @import("sprites.zig");

    data.init(.Titus);
    var tilemap = [_]u8{0} ** (40 * 24);
    for (0..40) |col| {
        tilemap[19 * 40 + col] = 1; // Solid floor at row 19
    }
    const defs = makeTestSpriteDefs();
    var level = makeTestLevel(&tilemap, &defs);
    level.object[0].init_enabled = true;
    level.object[0].init_sprite = globals.FIRST_OBJET + 9;
    level.object[0].init_x = 12 * 16;
    level.object[0].init_y = 18 * 16;

    level.elevator[0].init_enabled = true;
    level.elevator[0].enabled = true;
    level.elevator[0].range = 30;
    level.elevator[0].init_sprite = 35;
    level.elevator[0].init_x = 16 * 16;
    level.elevator[0].init_y = 16 * 16;
    level.elevator[0].init_speed_x = 1;
    level.elevator[0].init_speed_y = 0;

    level.enemy[0].init_enabled = true;
    level.enemy[0].type = 0;
    level.enemy[0].init_sprite = 101;
    level.enemy[0].init_x = 20 * 16;
    level.enemy[0].init_y = 19 * 16;
    level.enemy[0].init_speed_x = 1;
    level.enemy[0].center_x = 20 * 16;
    level.enemy[0].range_x = 48;

    globals.XLIMIT = 20;
    globals.ALTITUDE_ZERO = 10;
    reset.CLEAR_DATA(&level);
    scroll.scrollToPlayer(&level);

    const stepSim = struct {
        fn step(l: *lvl.Level, frame_idx: usize) void {
            var in_state = input.InputState{};
            in_state.x_axis = if ((frame_idx / 12) % 2 == 0) 1 else -1;
            in_state.jump_pressed = (frame_idx % 15) < 4;
            in_state.crouch_pressed = (frame_idx % 23) == 10;
            in_state.y_axis = if (in_state.crouch_pressed) 1 else if (in_state.jump_pressed) -1 else 0;

            player.applyInput(l, &in_state);
            globals.IMAGE_COUNTER = (globals.IMAGE_COUNTER + 1) & 0x0FFF;
            elevators.move(l);
            objects_mod.move_objects(l);
            player.move_player(std.testing.io, l);
            enemies_mod.moveEnemies(l);
            enemies_mod.moveTrash(l);
            enemies_mod.SET_NMI(l);
            sprites_mod.animateSprites(l);
            scroll.scroll(l);
            l.tickcount += 1;
        }
    }.step;

    // Warm up 15 frames, then snapshot to JSON
    for (0..15) |f| stepSim(&level, f);
    const mid_state = SaveState.capture(&level);
    const json_bytes = try mid_state.toJsonAllocZ(std.testing.allocator, true);
    defer std.testing.allocator.free(json_bytes);
    const parsed_mid = try SaveState.fromJsonSlice(std.testing.allocator, json_bytes);

    // Path A: continue uninterrupted for 30 more frames
    for (15..45) |f| stepSim(&level, f);
    const end_continuous = SaveState.capture(&level);
    const end_continuous_json = try end_continuous.toJsonAllocZ(std.testing.allocator, true);
    defer std.testing.allocator.free(end_continuous_json);

    // Path B: restore JSON snapshot and replay the exact same 30 frames
    try parsed_mid.apply(&level);
    for (15..45) |f| stepSim(&level, f);
    const end_resumed = SaveState.capture(&level);
    const end_resumed_json = try end_resumed.toJsonAllocZ(std.testing.allocator, true);
    defer std.testing.allocator.free(end_resumed_json);

    try std.testing.expectEqualStrings(end_continuous_json, end_resumed_json);
}

test "slotPath formats per-game slot file names" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("states/titus_1.json", try slotPath(&buf, .Titus, 1));
    try std.testing.expectEqualStrings("states/moktar_9.json", try slotPath(&buf, .Moktar, 9));
}

test "SaveState respects runtime cheats setting when restoring GODMODE and NOCLIP" {
    data.init(.Titus);
    var tilemap = [_]u8{0} ** (40 * 24);
    const defs = makeTestSpriteDefs();
    var level = makeTestLevel(&tilemap, &defs);

    const prev_cheats = settings.cheatsEnabled();
    defer settings.setCheats(prev_cheats);

    globals.GODMODE = true;
    globals.NOCLIP = true;
    const saved = SaveState.capture(&level);

    settings.setCheats(false);
    try saved.apply(&level);
    try std.testing.expect(!globals.GODMODE);
    try std.testing.expect(!globals.NOCLIP);

    settings.setCheats(true);
    try saved.apply(&level);
    try std.testing.expect(globals.GODMODE);
    try std.testing.expect(globals.NOCLIP);

    // Turning cheats off clears active cheat flags
    settings.setCheats(false);
    try std.testing.expect(!globals.GODMODE);
    try std.testing.expect(!globals.NOCLIP);
}
