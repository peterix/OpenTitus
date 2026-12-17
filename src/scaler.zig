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

//! Alpha-aware 2D pixel-art scalers for individual tiles and sprites.
//!
//! All scalers operate on packed ARGB8888 (`0xAARRGGBB`) pixels.
//! - Tiles use `EdgeMode.clamp` (opaque, border pixels repeat).
//! - Sprites use `EdgeMode.transparent` (pixels outside the sprite bounds are transparent `0x00000000`).

const std = @import("std");

pub const Scaler = enum(u8) {
    Off = 0,
    Scale2x,
    Scale3x,
    MMPX2x,
    xBRZ2x,
    xBRZ3x,
    xBRZ4x,
    xBRZ5x,
    xBRZ6x,

    pub fn factor(self: Scaler) u8 {
        return switch (self) {
            .Off => 1,
            .Scale2x, .MMPX2x, .xBRZ2x => 2,
            .Scale3x, .xBRZ3x => 3,
            .xBRZ4x => 4,
            .xBRZ5x => 5,
            .xBRZ6x => 6,
        };
    }

    pub fn isSmooth(self: Scaler) bool {
        return switch (self) {
            .xBRZ2x, .xBRZ3x, .xBRZ4x, .xBRZ5x, .xBRZ6x => true,
            else => false,
        };
    }

    pub fn str(self: Scaler) []const u8 {
        return switch (self) {
            .Off => "Off",
            .Scale2x => "Scale2x",
            .Scale3x => "Scale3x",
            .MMPX2x => "MMPX 2x",
            .xBRZ2x => "xBRZ 2x",
            .xBRZ3x => "xBRZ 3x",
            .xBRZ4x => "xBRZ 4x",
            .xBRZ5x => "xBRZ 5x",
            .xBRZ6x => "xBRZ 6x",
        };
    }
};

pub const EdgeMode = enum {
    /// Repeat border pixels outside the source rectangle (for opaque tiles)
    clamp,
    /// Treat pixels outside the source rectangle as fully transparent (for sprites)
    transparent,
};

/// Scale a packed ARGB8888 pixel buffer `src` (`width` x `height`, tightly packed) into `dst`
/// (`width * factor` x `height * factor`, row stride `dst_stride` in `u32` pixels).
pub fn scale(
    algo: Scaler,
    src: []const u32,
    width: usize,
    height: usize,
    dst: []u32,
    dst_stride: usize,
    edge_mode: EdgeMode,
    allocator: ?std.mem.Allocator,
) !void {
    if (width == 0 or height == 0) return;

    switch (algo) {
        .Off => {
            for (0..height) |y| {
                @memcpy(dst[y * dst_stride .. y * dst_stride + width], src[y * width .. (y + 1) * width]);
            }
        },
        .Scale2x => scale2x(src, width, height, dst, dst_stride, edge_mode),
        .Scale3x => scale3x(src, width, height, dst, dst_stride, edge_mode),
        .MMPX2x => mmpx2x(src, width, height, dst, dst_stride, edge_mode),
        .xBRZ2x => try xbrzScale(2, src, width, height, dst, dst_stride, edge_mode, allocator),
        .xBRZ3x => try xbrzScale(3, src, width, height, dst, dst_stride, edge_mode, allocator),
        .xBRZ4x => try xbrzScale(4, src, width, height, dst, dst_stride, edge_mode, allocator),
        .xBRZ5x => try xbrzScale(5, src, width, height, dst, dst_stride, edge_mode, allocator),
        .xBRZ6x => try xbrzScale(6, src, width, height, dst, dst_stride, edge_mode, allocator),
    }
}

inline fn readPixel(src: []const u32, width: usize, height: usize, x: isize, y: isize, comptime edge_mode: EdgeMode) u32 {
    const w: isize = @intCast(width);
    const h: isize = @intCast(height);
    if (edge_mode == .transparent) {
        if (x < 0 or x >= w or y < 0 or y >= h) {
            return 0;
        }
        return src[@as(usize, @intCast(y)) * width + @as(usize, @intCast(x))];
    } else {
        const cx: usize = @intCast(std.math.clamp(x, 0, w - 1));
        const cy: usize = @intCast(std.math.clamp(y, 0, h - 1));
        return src[cy * width + cx];
    }
}

// ============================================================================
// Scale2x (EPX / AdvMAME2x)
// ============================================================================

fn scale2x(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, edge_mode: EdgeMode) void {
    switch (edge_mode) {
        .clamp => scale2xImpl(src, width, height, dst, dst_stride, .clamp),
        .transparent => scale2xImpl(src, width, height, dst, dst_stride, .transparent),
    }
}

fn scale2xImpl(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, comptime edge_mode: EdgeMode) void {
    for (0..height) |yu| {
        const y: isize = @intCast(yu);
        const row0 = dst[(yu * 2) * dst_stride ..];
        const row1 = dst[(yu * 2 + 1) * dst_stride ..];
        for (0..width) |xu| {
            const x: isize = @intCast(xu);
            const e = src[yu * width + xu];
            const b = readPixel(src, width, height, x, y - 1, edge_mode);
            const d = readPixel(src, width, height, x - 1, y, edge_mode);
            const f = readPixel(src, width, height, x + 1, y, edge_mode);
            const h = readPixel(src, width, height, x, y + 1, edge_mode);

            var e0 = e;
            var e1 = e;
            var e2 = e;
            var e3 = e;
            if (b != h and d != f) {
                if (d == b) e0 = d;
                if (b == f) e1 = f;
                if (d == h) e2 = d;
                if (h == f) e3 = f;
            }

            row0[xu * 2] = e0;
            row0[xu * 2 + 1] = e1;
            row1[xu * 2] = e2;
            row1[xu * 2 + 1] = e3;
        }
    }
}

// ============================================================================
// Scale3x (AdvMAME3x)
// ============================================================================

fn scale3x(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, edge_mode: EdgeMode) void {
    switch (edge_mode) {
        .clamp => scale3xImpl(src, width, height, dst, dst_stride, .clamp),
        .transparent => scale3xImpl(src, width, height, dst, dst_stride, .transparent),
    }
}

fn scale3xImpl(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, comptime edge_mode: EdgeMode) void {
    for (0..height) |yu| {
        const y: isize = @intCast(yu);
        const row0 = dst[(yu * 3) * dst_stride ..];
        const row1 = dst[(yu * 3 + 1) * dst_stride ..];
        const row2 = dst[(yu * 3 + 2) * dst_stride ..];
        for (0..width) |xu| {
            const x: isize = @intCast(xu);
            const a = readPixel(src, width, height, x - 1, y - 1, edge_mode);
            const b = readPixel(src, width, height, x, y - 1, edge_mode);
            const c = readPixel(src, width, height, x + 1, y - 1, edge_mode);
            const d = readPixel(src, width, height, x - 1, y, edge_mode);
            const e = src[yu * width + xu];
            const f = readPixel(src, width, height, x + 1, y, edge_mode);
            const g = readPixel(src, width, height, x - 1, y + 1, edge_mode);
            const h = readPixel(src, width, height, x, y + 1, edge_mode);
            const i = readPixel(src, width, height, x + 1, y + 1, edge_mode);

            var e0 = e;
            var e1 = e;
            var e2 = e;
            var e3 = e;
            const e4 = e;
            var e5 = e;
            var e6 = e;
            var e7 = e;
            var e8 = e;

            if (b != h and d != f) {
                if (d == b) e0 = d;
                if ((d == b and e != c) or (b == f and e != a)) e1 = b;
                if (b == f) e2 = f;
                if ((d == b and e != g) or (d == h and e != a)) e3 = d;
                if ((b == f and e != i) or (h == f and e != c)) e5 = f;
                if (d == h) e6 = d;
                if ((d == h and e != i) or (h == f and e != g)) e7 = h;
                if (h == f) e8 = f;
            }

            row0[xu * 3] = e0;
            row0[xu * 3 + 1] = e1;
            row0[xu * 3 + 2] = e2;
            row1[xu * 3] = e3;
            row1[xu * 3 + 1] = e4;
            row1[xu * 3 + 2] = e5;
            row2[xu * 3] = e6;
            row2[xu * 3 + 1] = e7;
            row2[xu * 3 + 2] = e8;
        }
    }
}

// ============================================================================
// MMPX 2x (Morgan McGuire & Mara Gagiu, JCGT 2021)
// ============================================================================

inline fn mmpxLuma(c: u32) u32 {
    const alpha = (c >> 24) & 0xFF;
    const r = (c >> 16) & 0xFF;
    const g = (c >> 8) & 0xFF;
    const b = c & 0xFF;
    return (r + g + b + 1) * (256 - alpha);
}

inline fn allEq2(b: u32, a0: u32, a1: u32) bool {
    return ((b ^ a0) | (b ^ a1)) == 0;
}

inline fn allEq3(b: u32, a0: u32, a1: u32, a2: u32) bool {
    return ((b ^ a0) | (b ^ a1) | (b ^ a2)) == 0;
}

inline fn allEq4(b: u32, a0: u32, a1: u32, a2: u32, a3: u32) bool {
    return ((b ^ a0) | (b ^ a1) | (b ^ a2) | (b ^ a3)) == 0;
}

inline fn anyEq3(b: u32, a0: u32, a1: u32, a2: u32) bool {
    return b == a0 or b == a1 or b == a2;
}

inline fn noneEq2(b: u32, a0: u32, a1: u32) bool {
    return b != a0 and b != a1;
}

inline fn noneEq4(b: u32, a0: u32, a1: u32, a2: u32, a3: u32) bool {
    return b != a0 and b != a1 and b != a2 and b != a3;
}

fn mmpx2x(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, edge_mode: EdgeMode) void {
    switch (edge_mode) {
        .clamp => mmpx2xImpl(src, width, height, dst, dst_stride, .clamp),
        .transparent => mmpx2xImpl(src, width, height, dst, dst_stride, .transparent),
    }
}

fn mmpx2xImpl(src: []const u32, width: usize, height: usize, dst: []u32, dst_stride: usize, comptime edge_mode: EdgeMode) void {
    for (0..height) |yu| {
        const y: isize = @intCast(yu);
        const row0 = dst[(yu * 2) * dst_stride ..];
        const row1 = dst[(yu * 2 + 1) * dst_stride ..];
        for (0..width) |xu| {
            const x: isize = @intCast(xu);
            const E = src[yu * width + xu];
            const B = readPixel(src, width, height, x, y - 1, edge_mode);
            const D = readPixel(src, width, height, x - 1, y, edge_mode);
            const F = readPixel(src, width, height, x + 1, y, edge_mode);
            const H = readPixel(src, width, height, x, y + 1, edge_mode);

            var J = E;
            var K = E;
            var L = E;
            var M = E;

            if (!allEq4(E, B, D, F, H)) {
                const A = readPixel(src, width, height, x - 1, y - 1, edge_mode);
                const C = readPixel(src, width, height, x + 1, y - 1, edge_mode);
                const G = readPixel(src, width, height, x - 1, y + 1, edge_mode);
                const I = readPixel(src, width, height, x + 1, y + 1, edge_mode);
                const P = readPixel(src, width, height, x, y - 2, edge_mode);
                const Q = readPixel(src, width, height, x - 2, y, edge_mode);
                const R = readPixel(src, width, height, x + 2, y, edge_mode);
                const S = readPixel(src, width, height, x, y + 2, edge_mode);

                const Bl = mmpxLuma(B);
                const Dl = mmpxLuma(D);
                const El = mmpxLuma(E);
                const Fl = mmpxLuma(F);
                const Hl = mmpxLuma(H);

                // 1:1 slope rules
                if (D == B and D != H and D != F and (El >= Dl or E == A) and anyEq3(E, A, C, G) and ((El < Dl) or A != D or E != P or E != Q)) J = D;
                if (B == F and B != D and B != H and (El >= Bl or E == C) and anyEq3(E, A, C, I) and ((El < Bl) or C != B or E != P or E != R)) K = B;
                if (H == D and H != F and H != B and (El >= Hl or E == G) and anyEq3(E, A, G, I) and ((El < Hl) or G != H or E != S or E != Q)) L = H;
                if (F == H and F != B and F != D and (El >= Fl or E == I) and anyEq3(E, C, G, I) and ((El < Fl) or I != H or E != R or E != S)) M = F;

                // Intersection rules
                if (E != F and allEq4(E, C, I, D, Q) and allEq2(F, B, H) and F != readPixel(src, width, height, x + 3, y, edge_mode)) {
                    K = F;
                    M = F;
                }
                if (E != D and allEq4(E, A, G, F, R) and allEq2(D, B, H) and D != readPixel(src, width, height, x - 3, y, edge_mode)) {
                    J = D;
                    L = D;
                }
                if (E != H and allEq4(E, G, I, B, P) and allEq2(H, D, F) and H != readPixel(src, width, height, x, y + 3, edge_mode)) {
                    L = H;
                    M = H;
                }
                if (E != B and allEq4(E, A, C, H, S) and allEq2(B, D, F) and B != readPixel(src, width, height, x, y - 3, edge_mode)) {
                    J = B;
                    K = B;
                }

                if (Bl < El and allEq4(E, G, H, I, S) and noneEq4(E, A, D, C, F)) {
                    J = B;
                    K = B;
                }
                if (Hl < El and allEq4(E, A, B, C, P) and noneEq4(E, D, G, F, I)) {
                    L = H;
                    M = H;
                }
                if (Fl < El and allEq4(E, A, D, G, Q) and noneEq4(E, B, C, H, I)) {
                    K = F;
                    M = F;
                }
                if (Dl < El and allEq4(E, C, F, I, R) and noneEq4(E, A, B, G, H)) {
                    J = D;
                    L = D;
                }

                // 2:1 slope rules
                if (H != B) {
                    if (H != A and H != E and H != C) {
                        if (allEq3(H, G, F, R) and noneEq2(H, D, readPixel(src, width, height, x + 2, y - 1, edge_mode))) L = M;
                        if (allEq3(H, I, D, Q) and noneEq2(H, F, readPixel(src, width, height, x - 2, y - 1, edge_mode))) M = L;
                    }
                    if (B != I and B != G and B != E) {
                        if (allEq3(B, A, F, R) and noneEq2(B, D, readPixel(src, width, height, x + 2, y + 1, edge_mode))) J = K;
                        if (allEq3(B, C, D, Q) and noneEq2(B, F, readPixel(src, width, height, x - 2, y + 1, edge_mode))) K = J;
                    }
                }
                if (F != D) {
                    if (D != I and D != E and D != C) {
                        if (allEq3(D, A, H, S) and noneEq2(D, B, readPixel(src, width, height, x + 1, y + 2, edge_mode))) J = L;
                        if (allEq3(D, G, B, P) and noneEq2(D, H, readPixel(src, width, height, x + 1, y - 2, edge_mode))) L = J;
                    }
                    if (F != E and F != A and F != G) {
                        if (allEq3(F, C, H, S) and noneEq2(F, B, readPixel(src, width, height, x - 1, y + 2, edge_mode))) K = M;
                        if (allEq3(F, I, B, P) and noneEq2(F, H, readPixel(src, width, height, x - 1, y - 2, edge_mode))) M = K;
                    }
                }
            }

            row0[xu * 2] = J;
            row0[xu * 2 + 1] = K;
            row1[xu * 2] = L;
            row1[xu * 2 + 1] = M;
        }
    }
}

// ============================================================================
// xBRZ 2x..6x with full ARGB alpha support
// Based on xBRZ by Zenju (GPLv3)
// ============================================================================

const xbrz_luminance_weight: f64 = 1.0;
const xbrz_equal_color_tolerance: f64 = 30.0;
const xbrz_center_direction_bias: f64 = 4.0;
const xbrz_dominant_direction_threshold: f64 = 3.6;
const xbrz_steep_direction_threshold: f64 = 2.2;

const BlendType = enum(u2) {
    none = 0,
    normal = 1,
    dominant = 2,
};

inline fn getAlpha(pix: u32) u32 {
    return (pix >> 24) & 0xFF;
}
inline fn getRed(pix: u32) u32 {
    return (pix >> 16) & 0xFF;
}
inline fn getGreen(pix: u32) u32 {
    return (pix >> 8) & 0xFF;
}
inline fn getBlue(pix: u32) u32 {
    return pix & 0xFF;
}

/// Perceptual YCbCr color distance between two ARGB8888 pixels with alpha weighting.
fn distARGB(pix1: u32, pix2: u32) f64 {
    if (pix1 == pix2) return 0.0;

    const a1_u = getAlpha(pix1);
    const a2_u = getAlpha(pix2);
    if (a1_u == 0 and a2_u == 0) return 0.0;
    if (a1_u == 0) return @floatFromInt(a2_u);
    if (a2_u == 0) return @floatFromInt(a1_u);

    const r_diff: f64 = @as(f64, @floatFromInt(getRed(pix1))) - @as(f64, @floatFromInt(getRed(pix2)));
    const g_diff: f64 = @as(f64, @floatFromInt(getGreen(pix1))) - @as(f64, @floatFromInt(getGreen(pix2)));
    const b_diff: f64 = @as(f64, @floatFromInt(getBlue(pix1))) - @as(f64, @floatFromInt(getBlue(pix2)));

    // BT.709 YCbCr coefficients
    const k_b: f64 = 0.0722;
    const k_r: f64 = 0.2126;
    const k_g: f64 = 1.0 - k_b - k_r;
    const scale_b: f64 = 0.5 / (1.0 - k_b);
    const scale_r: f64 = 0.5 / (1.0 - k_r);

    const y = k_r * r_diff + k_g * g_diff + k_b * b_diff;
    const c_b = scale_b * (b_diff - y);
    const c_r = scale_r * (r_diff - y);
    const d = @sqrt((xbrz_luminance_weight * y) * (xbrz_luminance_weight * y) + c_b * c_b + c_r * c_r);

    if (a1_u == 255 and a2_u == 255) return d;

    const a1: f64 = @as(f64, @floatFromInt(a1_u)) / 255.0;
    const a2: f64 = @as(f64, @floatFromInt(a2_u)) / 255.0;
    if (a1 < a2) {
        return a1 * d + 255.0 * (a2 - a1);
    } else {
        return a2 * d + 255.0 * (a1 - a2);
    }
}

inline fn eqColor(pix1: u32, pix2: u32) bool {
    return distARGB(pix1, pix2) < xbrz_equal_color_tolerance;
}

/// Alpha-weighted blend of foreground `src` onto background `dst.*` with weight `M / N`.
/// Prevents transparent pixels from darkening foreground RGB values.
inline fn alphaGrad(comptime M: u32, comptime N: u32, dst: *u32, src: u32) void {
    const pix_back = dst.*;
    const weight_front: u32 = getAlpha(src) * M;
    const weight_back: u32 = getAlpha(pix_back) * (N - M);
    const weight_sum: u32 = weight_front + weight_back;
    if (weight_sum == 0) {
        dst.* = 0;
        return;
    }
    const a: u32 = (weight_sum + N / 2) / N;
    const r: u32 = (getRed(src) * weight_front + getRed(pix_back) * weight_back + weight_sum / 2) / weight_sum;
    const g: u32 = (getGreen(src) * weight_front + getGreen(pix_back) * weight_back + weight_sum / 2) / weight_sum;
    const b: u32 = (getBlue(src) * weight_front + getBlue(pix_back) * weight_back + weight_sum / 2) / weight_sum;
    dst.* = (a << 24) | (r << 16) | (g << 8) | b;
}

// Blend info byte layout:
// bits 0..1: TR (top-right)
// bits 2..3: BR (bottom-right)
// bits 4..5: BL (bottom-left)
// bits 6..7: TL (top-left)
inline fn getTopR(b: u8) BlendType {
    return @enumFromInt(@as(u2, @truncate(b)));
}
inline fn getBottomR(b: u8) BlendType {
    return @enumFromInt(@as(u2, @truncate(b >> 2)));
}
inline fn getBottomL(b: u8) BlendType {
    return @enumFromInt(@as(u2, @truncate(b >> 4)));
}
inline fn setTopR(b: *u8, t: BlendType) void {
    b.* |= @as(u8, @intFromEnum(t));
}
inline fn setBottomR(b: *u8, t: BlendType) void {
    b.* |= @as(u8, @intFromEnum(t)) << 2;
}
inline fn setBottomL(b: *u8, t: BlendType) void {
    b.* |= @as(u8, @intFromEnum(t)) << 4;
}
inline fn setTopL(b: *u8, t: BlendType) void {
    b.* |= @as(u8, @intFromEnum(t)) << 6;
}

const BlendResult = struct {
    f: BlendType = .none,
    g: BlendType = .none,
    j: BlendType = .none,
    k: BlendType = .none,
};

/// Analyze the 4x4 neighborhood centered on the 2x2 quad (f, g, j, k).
fn preprocessCorners(
    a: u32,
    b: u32,
    c: u32,
    d: u32,
    e: u32,
    f: u32,
    g: u32,
    h: u32,
    i: u32,
    j: u32,
    k: u32,
    l: u32,
    m: u32,
    n: u32,
    o: u32,
    p: u32,
) BlendResult {
    _ = a;
    _ = d;
    _ = m;
    _ = p;
    var res = BlendResult{};
    if ((f == g and j == k) or (f == j and g == k)) {
        return res;
    }

    const jg = distARGB(i, f) + distARGB(f, c) + distARGB(n, k) + distARGB(k, h) + xbrz_center_direction_bias * distARGB(j, g);
    const fk = distARGB(e, j) + distARGB(j, o) + distARGB(b, g) + distARGB(g, l) + xbrz_center_direction_bias * distARGB(f, k);

    if (jg < fk) {
        const dominant = xbrz_dominant_direction_threshold * jg < fk;
        if (f != g and f != j) {
            res.f = if (dominant) .dominant else .normal;
        }
        if (k != g and k != j) {
            res.k = if (dominant) .dominant else .normal;
        }
    } else if (fk < jg) {
        const dominant = xbrz_dominant_direction_threshold * fk < jg;
        if (j != f and j != k) {
            res.j = if (dominant) .dominant else .normal;
        }
        if (g != f and g != k) {
            res.g = if (dominant) .dominant else .normal;
        }
    }
    return res;
}

/// Rotated view onto an N x N block in the destination pixel buffer.
fn OutputMatrix(comptime N: usize, comptime rot: u2) type {
    return struct {
        buf: [*]u32,
        stride: usize,

        inline fn ref(self: @This(), comptime row: usize, comptime col: usize) *u32 {
            const rr, const cc = comptime switch (rot) {
                0 => .{ row, col },
                1 => .{ N - 1 - col, row },
                2 => .{ N - 1 - row, N - 1 - col },
                3 => .{ col, N - 1 - row },
            };
            return &self.buf[rr * self.stride + cc];
        }
    };
}

fn XbrzKernel(comptime N: usize) type {
    return struct {
        fn blendLineShallow(comptime rot: u2, col: u32, out: OutputMatrix(N, rot)) void {
            switch (N) {
                2 => {
                    alphaGrad(1, 4, out.ref(1, 0), col);
                    alphaGrad(3, 4, out.ref(1, 1), col);
                },
                3 => {
                    alphaGrad(1, 4, out.ref(2, 0), col);
                    alphaGrad(1, 4, out.ref(1, 2), col);
                    alphaGrad(3, 4, out.ref(2, 1), col);
                    out.ref(2, 2).* = col;
                },
                4 => {
                    alphaGrad(1, 4, out.ref(3, 0), col);
                    alphaGrad(1, 4, out.ref(2, 2), col);
                    alphaGrad(3, 4, out.ref(3, 1), col);
                    alphaGrad(3, 4, out.ref(2, 3), col);
                    out.ref(3, 2).* = col;
                    out.ref(3, 3).* = col;
                },
                5 => {
                    alphaGrad(1, 4, out.ref(4, 0), col);
                    alphaGrad(1, 4, out.ref(3, 2), col);
                    alphaGrad(1, 4, out.ref(2, 4), col);
                    alphaGrad(3, 4, out.ref(4, 1), col);
                    alphaGrad(3, 4, out.ref(3, 3), col);
                    out.ref(4, 2).* = col;
                    out.ref(4, 3).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(3, 4).* = col;
                },
                6 => {
                    alphaGrad(1, 4, out.ref(5, 0), col);
                    alphaGrad(1, 4, out.ref(4, 2), col);
                    alphaGrad(1, 4, out.ref(3, 4), col);
                    alphaGrad(3, 4, out.ref(5, 1), col);
                    alphaGrad(3, 4, out.ref(4, 3), col);
                    alphaGrad(3, 4, out.ref(3, 5), col);
                    out.ref(5, 2).* = col;
                    out.ref(5, 3).* = col;
                    out.ref(5, 4).* = col;
                    out.ref(5, 5).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(4, 5).* = col;
                },
                else => @compileError("unsupported xBRZ scale"),
            }
        }

        fn blendLineSteep(comptime rot: u2, col: u32, out: OutputMatrix(N, rot)) void {
            switch (N) {
                2 => {
                    alphaGrad(1, 4, out.ref(0, 1), col);
                    alphaGrad(3, 4, out.ref(1, 1), col);
                },
                3 => {
                    alphaGrad(1, 4, out.ref(0, 2), col);
                    alphaGrad(1, 4, out.ref(2, 1), col);
                    alphaGrad(3, 4, out.ref(1, 2), col);
                    out.ref(2, 2).* = col;
                },
                4 => {
                    alphaGrad(1, 4, out.ref(0, 3), col);
                    alphaGrad(1, 4, out.ref(2, 2), col);
                    alphaGrad(3, 4, out.ref(1, 3), col);
                    alphaGrad(3, 4, out.ref(3, 2), col);
                    out.ref(2, 3).* = col;
                    out.ref(3, 3).* = col;
                },
                5 => {
                    alphaGrad(1, 4, out.ref(0, 4), col);
                    alphaGrad(1, 4, out.ref(2, 3), col);
                    alphaGrad(1, 4, out.ref(4, 2), col);
                    alphaGrad(3, 4, out.ref(1, 4), col);
                    alphaGrad(3, 4, out.ref(3, 3), col);
                    out.ref(2, 4).* = col;
                    out.ref(3, 4).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(4, 3).* = col;
                },
                6 => {
                    alphaGrad(1, 4, out.ref(0, 5), col);
                    alphaGrad(1, 4, out.ref(2, 4), col);
                    alphaGrad(1, 4, out.ref(4, 3), col);
                    alphaGrad(3, 4, out.ref(1, 5), col);
                    alphaGrad(3, 4, out.ref(3, 4), col);
                    alphaGrad(3, 4, out.ref(5, 3), col);
                    out.ref(2, 5).* = col;
                    out.ref(3, 5).* = col;
                    out.ref(4, 5).* = col;
                    out.ref(5, 5).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(5, 4).* = col;
                },
                else => @compileError("unsupported xBRZ scale"),
            }
        }

        fn blendLineSteepAndShallow(comptime rot: u2, col: u32, out: OutputMatrix(N, rot)) void {
            switch (N) {
                2 => {
                    alphaGrad(1, 4, out.ref(1, 0), col);
                    alphaGrad(1, 4, out.ref(0, 1), col);
                    alphaGrad(5, 6, out.ref(1, 1), col);
                },
                3 => {
                    alphaGrad(1, 4, out.ref(2, 0), col);
                    alphaGrad(1, 4, out.ref(0, 2), col);
                    alphaGrad(3, 4, out.ref(2, 1), col);
                    alphaGrad(3, 4, out.ref(1, 2), col);
                    out.ref(2, 2).* = col;
                },
                4 => {
                    alphaGrad(3, 4, out.ref(3, 1), col);
                    alphaGrad(3, 4, out.ref(1, 3), col);
                    alphaGrad(1, 4, out.ref(3, 0), col);
                    alphaGrad(1, 4, out.ref(0, 3), col);
                    alphaGrad(1, 3, out.ref(2, 2), col);
                    out.ref(3, 3).* = col;
                    out.ref(3, 2).* = col;
                    out.ref(2, 3).* = col;
                },
                5 => {
                    alphaGrad(1, 4, out.ref(0, 4), col);
                    alphaGrad(1, 4, out.ref(2, 3), col);
                    alphaGrad(3, 4, out.ref(1, 4), col);
                    alphaGrad(1, 4, out.ref(4, 0), col);
                    alphaGrad(1, 4, out.ref(3, 2), col);
                    alphaGrad(3, 4, out.ref(4, 1), col);
                    alphaGrad(2, 3, out.ref(3, 3), col);
                    out.ref(2, 4).* = col;
                    out.ref(3, 4).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(4, 2).* = col;
                    out.ref(4, 3).* = col;
                },
                6 => {
                    alphaGrad(1, 4, out.ref(0, 5), col);
                    alphaGrad(1, 4, out.ref(2, 4), col);
                    alphaGrad(3, 4, out.ref(1, 5), col);
                    alphaGrad(3, 4, out.ref(3, 4), col);
                    alphaGrad(1, 4, out.ref(5, 0), col);
                    alphaGrad(1, 4, out.ref(4, 2), col);
                    alphaGrad(3, 4, out.ref(5, 1), col);
                    alphaGrad(3, 4, out.ref(4, 3), col);
                    out.ref(2, 5).* = col;
                    out.ref(3, 5).* = col;
                    out.ref(4, 5).* = col;
                    out.ref(5, 5).* = col;
                    out.ref(4, 4).* = col;
                    out.ref(5, 4).* = col;
                    out.ref(5, 2).* = col;
                    out.ref(5, 3).* = col;
                },
                else => @compileError("unsupported xBRZ scale"),
            }
        }

        fn blendLineDiagonal(comptime rot: u2, col: u32, out: OutputMatrix(N, rot)) void {
            switch (N) {
                2 => {
                    alphaGrad(1, 2, out.ref(1, 1), col);
                },
                3 => {
                    alphaGrad(1, 8, out.ref(1, 2), col);
                    alphaGrad(1, 8, out.ref(2, 1), col);
                    alphaGrad(7, 8, out.ref(2, 2), col);
                },
                4 => {
                    alphaGrad(1, 2, out.ref(3, 2), col);
                    alphaGrad(1, 2, out.ref(2, 3), col);
                    out.ref(3, 3).* = col;
                },
                5 => {
                    alphaGrad(1, 8, out.ref(4, 2), col);
                    alphaGrad(1, 8, out.ref(3, 3), col);
                    alphaGrad(1, 8, out.ref(2, 4), col);
                    alphaGrad(7, 8, out.ref(4, 3), col);
                    alphaGrad(7, 8, out.ref(3, 4), col);
                    out.ref(4, 4).* = col;
                },
                6 => {
                    alphaGrad(1, 2, out.ref(5, 3), col);
                    alphaGrad(1, 2, out.ref(4, 4), col);
                    alphaGrad(1, 2, out.ref(3, 5), col);
                    out.ref(4, 5).* = col;
                    out.ref(5, 5).* = col;
                    out.ref(5, 4).* = col;
                },
                else => @compileError("unsupported xBRZ scale"),
            }
        }

        fn blendCorner(comptime rot: u2, col: u32, out: OutputMatrix(N, rot)) void {
            switch (N) {
                2 => {
                    alphaGrad(21, 100, out.ref(1, 1), col);
                },
                3 => {
                    alphaGrad(45, 100, out.ref(2, 2), col);
                },
                4 => {
                    alphaGrad(68, 100, out.ref(3, 3), col);
                    alphaGrad(9, 100, out.ref(3, 2), col);
                    alphaGrad(9, 100, out.ref(2, 3), col);
                },
                5 => {
                    alphaGrad(86, 100, out.ref(4, 4), col);
                    alphaGrad(23, 100, out.ref(4, 3), col);
                    alphaGrad(23, 100, out.ref(3, 4), col);
                },
                6 => {
                    alphaGrad(97, 100, out.ref(5, 5), col);
                    alphaGrad(42, 100, out.ref(5, 4), col);
                    alphaGrad(42, 100, out.ref(4, 5), col);
                    alphaGrad(6, 100, out.ref(5, 3), col);
                    alphaGrad(6, 100, out.ref(3, 5), col);
                },
                else => @compileError("unsupported xBRZ scale"),
            }
        }

        fn blendPixelCorner(
            comptime rot: u2,
            k3: [9]u32,
            blend_info: u8,
            block: [*]u32,
            dst_stride: usize,
        ) void {
            const blend_rot = std.math.rotl(u8, blend_info, @as(u3, rot) * 2);
            const blend = getBottomR(blend_rot);
            if (blend == .none) return;

            // Rotated 3x3 indices (row-major 0..8: a=0, b=1, c=2, d=3, e=4, f=5, g=6, h=7, i=8)
            const idx = comptime switch (rot) {
                0 => .{ 1, 2, 3, 4, 5, 6, 7, 8 },
                1 => .{ 3, 0, 7, 4, 1, 8, 5, 2 },
                2 => .{ 7, 6, 5, 4, 3, 2, 1, 0 },
                3 => .{ 5, 8, 1, 4, 7, 0, 3, 6 },
            };
            const b = k3[idx[0]];
            const c = k3[idx[1]];
            const d = k3[idx[2]];
            const e = k3[idx[3]];
            const f = k3[idx[4]];
            const g = k3[idx[5]];
            const h = k3[idx[6]];
            const i = k3[idx[7]];

            const do_line_blend: bool = blk: {
                if (blend == .dominant) break :blk true;
                if (getTopR(blend_rot) != .none and !eqColor(e, g)) break :blk false;
                if (getBottomL(blend_rot) != .none and !eqColor(e, c)) break :blk false;
                if (!eqColor(e, i) and eqColor(g, h) and eqColor(h, i) and eqColor(i, f) and eqColor(f, c)) break :blk false;
                break :blk true;
            };

            const px = if (distARGB(e, f) <= distARGB(e, h)) f else h;
            const out = OutputMatrix(N, rot){ .buf = block, .stride = dst_stride };

            if (do_line_blend) {
                const fg = distARGB(f, g);
                const hc = distARGB(h, c);
                const have_shallow_line = (xbrz_steep_direction_threshold * fg <= hc) and (e != g) and (d != g);
                const have_steep_line = (xbrz_steep_direction_threshold * hc <= fg) and (e != c) and (b != c);

                if (have_shallow_line) {
                    if (have_steep_line) {
                        blendLineSteepAndShallow(rot, px, out);
                    } else {
                        blendLineShallow(rot, px, out);
                    }
                } else {
                    if (have_steep_line) {
                        blendLineSteep(rot, px, out);
                    } else {
                        blendLineDiagonal(rot, px, out);
                    }
                }
            } else {
                blendCorner(rot, px, out);
            }
        }
    };
}

fn xbrzScale(
    comptime N: usize,
    src: []const u32,
    width: usize,
    height: usize,
    dst: []u32,
    dst_stride: usize,
    edge_mode: EdgeMode,
    allocator: ?std.mem.Allocator,
) !void {
    // Tiles (16x16 = 256) and sprites (typically <= 64x64 = 4096) fit on the stack without allocation.
    var stack_buf: [64 * 64]u8 = undefined;
    const pixel_count = width * height;
    const heap_buf: ?[]u8 = if (pixel_count > stack_buf.len)
        try (allocator orelse return error.OutOfMemory).alloc(u8, pixel_count)
    else
        null;
    defer if (heap_buf) |b| allocator.?.free(b);

    const blend_buf = if (heap_buf) |b| b else stack_buf[0..pixel_count];
    @memset(blend_buf, 0);

    switch (edge_mode) {
        .clamp => xbrzScaleImpl(N, src, width, height, dst, dst_stride, blend_buf, .clamp),
        .transparent => xbrzScaleImpl(N, src, width, height, dst, dst_stride, blend_buf, .transparent),
    }
}

fn xbrzScaleImpl(
    comptime N: usize,
    src: []const u32,
    width: usize,
    height: usize,
    dst: []u32,
    dst_stride: usize,
    blend_buf: []u8,
    comptime edge_mode: EdgeMode,
) void {
    const w_i: isize = @intCast(width);
    const h_i: isize = @intCast(height);

    // Pass 1: preprocess all 2x2 corners (including boundary quads for transparent sprite edges).
    const q_start: isize = if (edge_mode == .transparent) -1 else 0;
    const q_end_x: isize = if (edge_mode == .transparent) w_i else w_i - 1;
    const q_end_y: isize = if (edge_mode == .transparent) h_i else h_i - 1;

    var qy: isize = q_start;
    while (qy < q_end_y) : (qy += 1) {
        var qx: isize = q_start;
        while (qx < q_end_x) : (qx += 1) {
            const f = readPixel(src, width, height, qx, qy, edge_mode);
            const g = readPixel(src, width, height, qx + 1, qy, edge_mode);
            const j = readPixel(src, width, height, qx, qy + 1, edge_mode);
            const k = readPixel(src, width, height, qx + 1, qy + 1, edge_mode);
            if ((f == g and j == k) or (f == j and g == k)) continue;

            const res = preprocessCorners(
                readPixel(src, width, height, qx - 1, qy - 1, edge_mode),
                readPixel(src, width, height, qx, qy - 1, edge_mode),
                readPixel(src, width, height, qx + 1, qy - 1, edge_mode),
                readPixel(src, width, height, qx + 2, qy - 1, edge_mode),
                readPixel(src, width, height, qx - 1, qy, edge_mode),
                f,
                g,
                readPixel(src, width, height, qx + 2, qy, edge_mode),
                readPixel(src, width, height, qx - 1, qy + 1, edge_mode),
                j,
                k,
                readPixel(src, width, height, qx + 2, qy + 1, edge_mode),
                readPixel(src, width, height, qx - 1, qy + 2, edge_mode),
                readPixel(src, width, height, qx, qy + 2, edge_mode),
                readPixel(src, width, height, qx + 1, qy + 2, edge_mode),
                readPixel(src, width, height, qx + 2, qy + 2, edge_mode),
            );

            if (res.f != .none and qx >= 0 and qy >= 0 and qx < w_i and qy < h_i) {
                setBottomR(&blend_buf[@as(usize, @intCast(qy)) * width + @as(usize, @intCast(qx))], res.f);
            }
            if (res.g != .none and qx + 1 >= 0 and qy >= 0 and qx + 1 < w_i and qy < h_i) {
                setBottomL(&blend_buf[@as(usize, @intCast(qy)) * width + @as(usize, @intCast(qx + 1))], res.g);
            }
            if (res.j != .none and qx >= 0 and qy + 1 >= 0 and qx < w_i and qy + 1 < h_i) {
                setTopR(&blend_buf[@as(usize, @intCast(qy + 1)) * width + @as(usize, @intCast(qx))], res.j);
            }
            if (res.k != .none and qx + 1 >= 0 and qy + 1 >= 0 and qx + 1 < w_i and qy + 1 < h_i) {
                setTopL(&blend_buf[@as(usize, @intCast(qy + 1)) * width + @as(usize, @intCast(qx + 1))], res.k);
            }
        }
    }

    // Pass 2: fill each N x N output block and apply corner/line blends.
    const Kernel = XbrzKernel(N);
    for (0..height) |yu| {
        const y: isize = @intCast(yu);
        for (0..width) |xu| {
            const x: isize = @intCast(xu);
            const e = src[yu * width + xu];
            const block = dst.ptr + (yu * N) * dst_stride + (xu * N);

            inline for (0..N) |rr| {
                const row_ptr = block + rr * dst_stride;
                @memset(row_ptr[0..N], e);
            }

            const blend_info = blend_buf[yu * width + xu];
            if (blend_info == 0) continue;

            const k3: [9]u32 = .{
                readPixel(src, width, height, x - 1, y - 1, edge_mode),
                readPixel(src, width, height, x, y - 1, edge_mode),
                readPixel(src, width, height, x + 1, y - 1, edge_mode),
                readPixel(src, width, height, x - 1, y, edge_mode),
                e,
                readPixel(src, width, height, x + 1, y, edge_mode),
                readPixel(src, width, height, x - 1, y + 1, edge_mode),
                readPixel(src, width, height, x, y + 1, edge_mode),
                readPixel(src, width, height, x + 1, y + 1, edge_mode),
            };

            inline for (0..4) |rot_i| {
                Kernel.blendPixelCorner(@intCast(rot_i), k3, blend_info, block, dst_stride);
            }
        }
    }
}

// ============================================================================
// Tests
// ============================================================================

test "solid color image stays solid across all scalers" {
    const allocator = std.testing.allocator;
    const w = 8;
    const h = 8;
    const solid: u32 = 0xFF336699;
    const src = [_]u32{solid} ** (w * h);

    for (std.enums.values(Scaler)) |algo| {
        const f: usize = algo.factor();
        const dst = try allocator.alloc(u32, w * f * h * f);
        defer allocator.free(dst);

        try scale(algo, &src, w, h, dst, w * f, .clamp, allocator);
        for (dst) |p| {
            try std.testing.expectEqual(solid, p);
        }
    }
}

test "fully transparent image stays transparent across all scalers" {
    const allocator = std.testing.allocator;
    const w = 8;
    const h = 8;
    const src = [_]u32{0x00000000} ** (w * h);

    for (std.enums.values(Scaler)) |algo| {
        const f: usize = algo.factor();
        const dst = try allocator.alloc(u32, w * f * h * f);
        defer allocator.free(dst);

        try scale(algo, &src, w, h, dst, w * f, .transparent, allocator);
        for (dst) |p| {
            try std.testing.expectEqual(@as(u32, 0x00000000), p);
        }
    }
}

test "alpha sprite silhouette produces no dark halo on transparent edges" {
    const allocator = std.testing.allocator;
    // Pure white diamond on transparent background: any non-zero-alpha output pixel
    // MUST remain pure white RGB (0xFFFFFF), never darkened toward black by transparent pixels.
    const W: u32 = 0xFFFFFFFF;
    const T: u32 = 0x00000000;
    const src = [_]u32{
        T, T, W, W, T, T,
        T, W, W, W, W, T,
        W, W, W, W, W, W,
        W, W, W, W, W, W,
        T, W, W, W, W, T,
        T, T, W, W, T, T,
    };

    for (std.enums.values(Scaler)) |algo| {
        const f: usize = algo.factor();
        const dst = try allocator.alloc(u32, 6 * f * 6 * f);
        defer allocator.free(dst);

        try scale(algo, &src, 6, 6, dst, 6 * f, .transparent, allocator);

        var has_opaque = false;
        var has_transparent = false;
        var has_semi_transparent = false;
        for (dst) |p| {
            const a = getAlpha(p);
            if (a == 0) {
                has_transparent = true;
            } else {
                if (a == 255) has_opaque = true else has_semi_transparent = true;
                // RGB must be pure white (no halo darkening from transparent neighbors)
                try std.testing.expectEqual(@as(u32, 0x00FFFFFF), p & 0x00FFFFFF);
            }
        }
        try std.testing.expect(has_opaque);
        try std.testing.expect(has_transparent);
        if (algo.isSmooth()) {
            // xBRZ should produce smooth anti-aliased alpha along the diagonal diamond edges
            try std.testing.expect(has_semi_transparent);
        }
    }
}

test "symmetric diamond scales symmetrically horizontally, vertically, and under 90-degree rotation" {
    const allocator = std.testing.allocator;
    const A: u32 = 0xFFE04020;
    const B: u32 = 0xFF2080E0;
    const T: u32 = 0x00000000;
    const n = 8;
    const src = [_]u32{
        T, T, T, A, A, T, T, T,
        T, T, A, A, A, A, T, T,
        T, A, A, B, B, A, A, T,
        A, A, B, B, B, B, A, A,
        A, A, B, B, B, B, A, A,
        T, A, A, B, B, A, A, T,
        T, T, A, A, A, A, T, T,
        T, T, T, A, A, T, T, T,
    };

    for (std.enums.values(Scaler)) |algo| {
        const f: usize = algo.factor();
        const out_n = n * f;
        const dst = try allocator.alloc(u32, out_n * out_n);
        defer allocator.free(dst);

        try scale(algo, &src, n, n, dst, out_n, .transparent, allocator);

        for (0..out_n) |y| {
            for (0..out_n) |x| {
                const p = dst[y * out_n + x];
                // Horizontal mirror
                try std.testing.expectEqual(p, dst[y * out_n + (out_n - 1 - x)]);
                // Vertical mirror
                try std.testing.expectEqual(p, dst[(out_n - 1 - y) * out_n + x]);
                // 90-degree rotation
                try std.testing.expectEqual(p, dst[x * out_n + (out_n - 1 - y)]);
            }
        }
    }
}

test "diagonal line smoothing activates on 45-degree step" {
    const allocator = std.testing.allocator;
    const R: u32 = 0xFFFF0000;
    const B: u32 = 0xFF0000FF;
    const src = [_]u32{
        R, R, B, B,
        R, R, R, B,
        B, R, R, R,
        B, B, R, R,
    };

    // Scale2x, Scale3x, MMPX2x, xBRZ2x..6x should all differ from naive nearest-neighbor on a diagonal
    for (std.enums.values(Scaler)) |algo| {
        if (algo == .Off) continue;
        const f: usize = algo.factor();
        const out_n = 4 * f;
        const dst = try allocator.alloc(u32, out_n * out_n);
        defer allocator.free(dst);

        try scale(algo, &src, 4, 4, dst, out_n, .clamp, allocator);

        var differs_from_nearest = false;
        for (0..out_n) |y| {
            for (0..out_n) |x| {
                if (dst[y * out_n + x] != src[(y / f) * 4 + (x / f)]) {
                    differs_from_nearest = true;
                }
            }
        }
        try std.testing.expect(differs_from_nearest);
    }
}
