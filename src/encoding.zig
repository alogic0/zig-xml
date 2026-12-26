//! Character encoding validation, ASCII-compatibility checks, and UTF-8 transcoding.
const std = @import("std");
const chars = @import("chars.zig");

/// Result returned by a custom `EncodingResolver` callback.
pub const EncodingResolution = union(enum) {
    /// Encoding name is unrecognized (`error.UnknownEncoding`).
    unknown,
    /// Encoding is recognized but unsupported (`error.UnsupportedEncoding`).
    unsupported,
    /// 256-entry byte-to-Unicode-scalar mapping table. Entries `< 0` represent
    /// unmapped/invalid bytes. All XML markup ASCII syntax characters must map
    /// identically to themselves, and no other byte may map to an XML syntax ASCII character.
    single_byte: *const [256]i32,
};

/// Pluggable resolver for non-built-in single-byte XML character encodings.
pub const EncodingResolver = struct {
    context: ?*const anyopaque = null,
    resolve: *const fn (context: ?*const anyopaque, encoding_name: []const u8) EncodingResolution,
};

pub const TranscodeError = error{
    OutOfMemory,
    InputTooLarge,
    NullByte,
    InvalidCharacter,
    Canceled,
};

/// Returns true for ASCII characters that carry syntactic meaning in XML 1.0 markup.
pub fn isXmlSyntaxAscii(b: u8) bool {
    return switch (b) {
        '\t',
        '\n',
        '\r',
        ' ',
        '!',
        '"',
        '#',
        '%',
        '&',
        '\'',
        '(',
        ')',
        '*',
        '+',
        ',',
        '-',
        '.',
        '/',
        '0'...'9',
        ':',
        ';',
        '<',
        '=',
        '>',
        '?',
        'A'...'Z',
        '[',
        ']',
        '_',
        'a'...'z',
        '|',
        => true,
        else => false,
    };
}

/// Validates that a 256-entry single-byte encoding table is XML-ASCII-compatible:
/// every XML markup ASCII syntax character maps to itself, and no other byte
/// maps to an XML markup ASCII syntax character.
pub fn isXmlAsciiCompatible(map: *const [256]i32) bool {
    for (0..256) |i| {
        const b: u8 = @intCast(i);
        if (isXmlSyntaxAscii(b)) {
            if (map[i] != b) return false;
        } else if (map[i] >= 0 and map[i] < 128 and isXmlSyntaxAscii(@intCast(map[i]))) {
            return false;
        }
    }
    return true;
}

/// Rejects any byte `>= 0x80` anywhere in `input`, periodically checking `io` cancellation.
pub fn validateAscii(input: []const u8, io: ?std.Io) TranscodeError!void {
    for (input, 0..) |b, i| {
        if ((i & 4095) == 0) {
            if (io) |cancel_io| try cancel_io.checkCancel();
        }
        if (b >= 0x80) return error.InvalidCharacter;
    }
}

/// Transcodes ISO-8859-1 (Latin-1) bytes to UTF-8, validating every codepoint as an XML 1.0 `Char`
/// and bounding the resulting UTF-8 buffer to `max_bytes`.
pub fn transcodeLatin1(
    allocator: std.mem.Allocator,
    raw: []const u8,
    max_bytes: usize,
    io: ?std.Io,
) TranscodeError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @min(raw.len, max_bytes));

    for (raw, 0..) |b, i| {
        if ((i & 4095) == 0) {
            if (io) |cancel_io| try cancel_io.checkCancel();
        }
        if (b == 0) return error.NullByte;
        const cp: u21 = b;
        if (!chars.isValidXmlChar(cp)) return error.InvalidCharacter;
        if (cp < 0x80) {
            if (out.items.len + 1 > max_bytes) return error.InputTooLarge;
            try out.append(allocator, b);
        } else {
            var encoded: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &encoded) catch return error.InvalidCharacter;
            if (out.items.len + n > max_bytes) return error.InputTooLarge;
            try out.appendSlice(allocator, encoded[0..n]);
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Transcodes bytes using a validated XML-ASCII-compatible 256-entry single-byte map to UTF-8,
/// rejecting negative, out-of-range, or non-XML-`Char` entries with `error.InvalidCharacter`
/// and bounding the resulting UTF-8 buffer to `max_bytes`.
pub fn transcodeSingleByte(
    allocator: std.mem.Allocator,
    raw: []const u8,
    map: *const [256]i32,
    max_bytes: usize,
    io: ?std.Io,
) TranscodeError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @min(raw.len, max_bytes));

    for (raw, 0..) |b, i| {
        if ((i & 4095) == 0) {
            if (io) |cancel_io| try cancel_io.checkCancel();
        }
        const mapped = map[b];
        if (mapped < 0 or mapped > 0x10FFFF) return error.InvalidCharacter;
        const cp: u21 = @intCast(mapped);
        if (!chars.isValidXmlChar(cp)) return error.InvalidCharacter;
        if (cp < 0x80) {
            if (out.items.len + 1 > max_bytes) return error.InputTooLarge;
            try out.append(allocator, @intCast(cp));
        } else {
            var encoded: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &encoded) catch return error.InvalidCharacter;
            if (out.items.len + n > max_bytes) return error.InputTooLarge;
            try out.appendSlice(allocator, encoded[0..n]);
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Transcodes UTF-16LE or UTF-16BE bytes (after the 2-byte BOM) to UTF-8.
/// Rejects odd trailing byte, unpaired surrogates, U+0000 (`error.NullByte`),
/// and illegal XML 1.0 `Char` codepoints (`error.InvalidCharacter`), bounding the
/// resulting UTF-8 buffer to `max_bytes`.
pub fn transcodeUtf16(
    allocator: std.mem.Allocator,
    raw: []const u8,
    endian: std.builtin.Endian,
    max_bytes: usize,
    io: ?std.Io,
) TranscodeError![]u8 {
    if ((raw.len & 1) != 0) return error.InvalidCharacter;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @min(raw.len / 2, max_bytes));

    var i: usize = 0;
    var next_cancel_check: usize = 0;
    while (i < raw.len) {
        if (i >= next_cancel_check) {
            if (io) |cancel_io| try cancel_io.checkCancel();
            next_cancel_check = i + 4096;
        }
        const unit = std.mem.readInt(u16, raw[i..][0..2], endian);
        i += 2;

        if (unit == 0) return error.NullByte;

        const cp: u21 = if (unit >= 0xD800 and unit <= 0xDBFF) blk: {
            if (i + 2 > raw.len) return error.InvalidCharacter;
            const low = std.mem.readInt(u16, raw[i..][0..2], endian);
            if (low < 0xDC00 or low > 0xDFFF) return error.InvalidCharacter;
            i += 2;
            const combined: u21 = 0x10000 + ((@as(u21, unit - 0xD800) << 10) | @as(u21, low - 0xDC00));
            if (!chars.isValidXmlChar(combined)) return error.InvalidCharacter;
            break :blk combined;
        } else if (unit >= 0xDC00 and unit <= 0xDFFF) {
            return error.InvalidCharacter;
        } else blk: {
            const bmp: u21 = unit;
            if (!chars.isValidXmlChar(bmp)) return error.InvalidCharacter;
            break :blk bmp;
        };

        if (cp < 0x80) {
            if (out.items.len + 1 > max_bytes) return error.InputTooLarge;
            try out.append(allocator, @intCast(cp));
        } else {
            var encoded: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &encoded) catch return error.InvalidCharacter;
            if (out.items.len + n > max_bytes) return error.InputTooLarge;
            try out.appendSlice(allocator, encoded[0..n]);
        }
    }

    return out.toOwnedSlice(allocator);
}
