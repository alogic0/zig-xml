//! Pure-Zig, zero-libc, bounded XML 1.0 + Namespaces streaming pull parser.
const std = @import("std");
const parser = @import("parser.zig");
const visitor = @import("visitor.zig");

pub const Parser = parser.Parser;
pub const Options = parser.Options;
pub const Error = parser.Error;
pub const Event = parser.Event;
pub const Element = parser.Element;
pub const EndElement = parser.EndElement;
pub const Attribute = parser.Attribute;
pub const Namespace = parser.Namespace;
pub const XmlDecl = parser.XmlDecl;
pub const EncodingResolution = parser.EncodingResolution;
pub const EncodingResolver = parser.EncodingResolver;
pub const xml_namespace = parser.xml_namespace;
pub const xmlns_namespace = parser.xmlns_namespace;

pub const visit = visitor.visit;
pub const ElementText = visitor.ElementText;
pub const ScanResult = visitor.ScanResult;
pub const scanTexts = visitor.scanTexts;
pub const scanTextsWithin = visitor.scanTextsWithin;

test {
    std.testing.refAllDecls(@This());
    try std.testing.expect(!@import("builtin").link_libc);
}
