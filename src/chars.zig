//! XML 1.0 (Fifth Edition) character classification and UTF-8 decoding.
const std = @import("std");

pub const DecodedChar = struct {
    cp: u21,
    len: u3,
};

pub const DecodeError = error{
    NullByte,
    InvalidUtf8,
    InvalidCharacter,
};

/// XML 1.0 whitespace (`S ::= (#x20 | #x9 | #xD | #xA)+`).
pub inline fn isWhitespace(b: u8) bool {
    return b == ' ' or b == '\t' or b == '\n' or b == '\r';
}

/// XML 1.0 Fifth Edition `Char` production:
/// `#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] | [#x10000-#x10FFFF]`.
pub fn isValidXmlChar(cp: u21) bool {
    return cp == 0x09 or
        cp == 0x0A or
        cp == 0x0D or
        (cp >= 0x20 and cp <= 0xD7FF) or
        (cp >= 0xE000 and cp <= 0xFFFD) or
        (cp >= 0x10000 and cp <= 0x10FFFF);
}

/// Decode one UTF-8 scalar value at `input[pos]` and verify it is a valid XML 1.0 `Char`.
pub fn decodeXmlChar(input: []const u8, pos: usize) DecodeError!DecodedChar {
    const b = input[pos];
    if (b < 0x80) {
        if (b == 0) return error.NullByte;
        if (b < 0x20 and b != '\t' and b != '\n' and b != '\r') return error.InvalidCharacter;
        return .{ .cp = b, .len = 1 };
    }
    const seq_len = std.unicode.utf8ByteSequenceLength(b) catch return error.InvalidUtf8;
    if (pos + seq_len > input.len) return error.InvalidUtf8;
    const cp = std.unicode.utf8Decode(input[pos .. pos + seq_len]) catch return error.InvalidUtf8;
    if (!isValidXmlChar(cp)) return error.InvalidCharacter;
    return .{ .cp = cp, .len = seq_len };
}

/// XML 1.0 Fifth Edition `NameStartChar` (or `NCNameStartChar` when `allow_colon` is false).
pub fn isNameStartChar(cp: u21, allow_colon: bool) bool {
    if (cp < 0x80) {
        return (cp >= 'A' and cp <= 'Z') or
            (cp >= 'a' and cp <= 'z') or
            cp == '_' or
            (allow_colon and cp == ':');
    }
    return (cp >= 0xC0 and cp <= 0xD6) or
        (cp >= 0xD8 and cp <= 0xF6) or
        (cp >= 0xF8 and cp <= 0x2FF) or
        (cp >= 0x370 and cp <= 0x37D) or
        (cp >= 0x37F and cp <= 0x1FFF) or
        (cp >= 0x200C and cp <= 0x200D) or
        (cp >= 0x2070 and cp <= 0x218F) or
        (cp >= 0x2C00 and cp <= 0x2FEF) or
        (cp >= 0x3001 and cp <= 0xD7FF) or
        (cp >= 0xF900 and cp <= 0xFDCF) or
        (cp >= 0xFDF0 and cp <= 0xFFFD) or
        (cp >= 0x10000 and cp <= 0xEFFFF);
}

/// XML 1.0 Fifth Edition `NameChar` (or `NCNameChar` when `allow_colon` is false).
pub fn isNameChar(cp: u21, allow_colon: bool) bool {
    if (cp < 0x80) {
        return (cp >= 'A' and cp <= 'Z') or
            (cp >= 'a' and cp <= 'z') or
            (cp >= '0' and cp <= '9') or
            cp == '_' or
            cp == '-' or
            cp == '.' or
            (allow_colon and cp == ':');
    }
    return isNameStartChar(cp, false) or
        cp == 0xB7 or
        (cp >= 0x0300 and cp <= 0x036F) or
        (cp >= 0x203F and cp <= 0x2040);
}

/// XML 1.0 `EncName` leading character (`[A-Za-z]`).
pub inline fn isEncNameStart(b: u8) bool {
    return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z');
}

/// XML 1.0 `EncName` continuation character (`[A-Za-z0-9._-]`).
pub inline fn isEncNameChar(b: u8) bool {
    return isEncNameStart(b) or (b >= '0' and b <= '9') or b == '.' or b == '_' or b == '-';
}
