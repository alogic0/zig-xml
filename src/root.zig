//! Pure-Zig, zero-libc, bounded XML 1.0 + Namespaces streaming pull parser.
const std = @import("std");
const parser = @import("parser.zig");

pub const Parser = parser.Parser;
pub const Options = parser.Options;
pub const Error = parser.Error;
pub const Event = parser.Event;
pub const Element = parser.Element;
pub const EndElement = parser.EndElement;
pub const Attribute = parser.Attribute;
pub const Namespace = parser.Namespace;
pub const XmlDecl = parser.XmlDecl;
pub const xml_namespace = parser.xml_namespace;
pub const xmlns_namespace = parser.xmlns_namespace;

test {
    std.testing.refAllDecls(@This());
    try std.testing.expect(!@import("builtin").link_libc);
}
