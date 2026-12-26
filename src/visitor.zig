//! High-level visitor and scoped ElementTree-style text extraction helpers built on `Parser`.
const std = @import("std");
const parser_mod = @import("parser.zig");

const Parser = parser_mod.Parser;
const Options = parser_mod.Options;
const Error = parser_mod.Error;
const Element = parser_mod.Element;
const EndElement = parser_mod.EndElement;

/// Parse `input` with `Parser` and dispatch events to whichever hooks are declared on `visitor`:
/// - `startElement(el: Element)` (returning `void` or `!void`)
/// - `text(chunk: []const u8)` (returning `void` or `!void`)
/// - `endElement(el: EndElement)` (returning `void` or `!void`)
///
/// Accepts either a container value (`T`) or a single-item pointer (`*T` / `*const T`).
/// Any visitor or parser error aborts immediately and frees all internal parser buffers.
pub fn visit(
    allocator: std.mem.Allocator,
    input: []const u8,
    options: Options,
    visitor: anytype,
) !void {
    const VisitorType = @TypeOf(visitor);
    const BaseType = switch (@typeInfo(VisitorType)) {
        .pointer => |ptr| blk: {
            if (ptr.size != .one) {
                @compileError("xml.visit expects a container value or single-item pointer to a container");
            }
            break :blk ptr.child;
        },
        else => VisitorType,
    };

    switch (@typeInfo(BaseType)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => {},
        else => @compileError("xml.visit expects a container value or single-item pointer to a container"),
    }

    var parser = Parser.init(allocator, input, options);
    defer parser.deinit();

    while (try parser.next()) |event| switch (event) {
        .start_element => |el| {
            if (comptime @hasDecl(BaseType, "startElement")) {
                const res = visitor.startElement(el);
                if (comptime @typeInfo(@TypeOf(res)) == .error_union) {
                    try res;
                } else if (comptime @TypeOf(res) != void) {
                    @compileError("visitor.startElement must return void or !void");
                }
            }
        },
        .text => |chunk| {
            if (comptime @hasDecl(BaseType, "text")) {
                const res = visitor.text(chunk);
                if (comptime @typeInfo(@TypeOf(res)) == .error_union) {
                    try res;
                } else if (comptime @TypeOf(res) != void) {
                    @compileError("visitor.text must return void or !void");
                }
            }
        },
        .end_element => |el| {
            if (comptime @hasDecl(BaseType, "endElement")) {
                const res = visitor.endElement(el);
                if (comptime @typeInfo(@TypeOf(res)) == .error_union) {
                    try res;
                } else if (comptime @TypeOf(res) != void) {
                    @compileError("visitor.endElement must return void or !void");
                }
            }
        },
    };
}

/// Extracted text and structural metadata for a single target element name.
/// Follows ElementTree first-occurrence text-before-first-child semantics with
/// leading/trailing XML whitespace (` \t\r\n`) trimmed.
pub const ElementText = struct {
    found: bool = false,
    text: []const u8 = "",
    has_children: bool = false,
    occurrences: usize = 0,
};

/// Owned result slice returned by `scanTexts` and `scanTextsWithin`.
/// Always pair with `defer result.deinit(allocator)`.
pub const ScanResult = struct {
    items: []ElementText,

    pub fn deinit(self: ScanResult, allocator: std.mem.Allocator) void {
        for (self.items) |item| {
            if (item.text.len > 0) allocator.free(item.text);
        }
        allocator.free(self.items);
    }
};

const TextField = struct {
    value: ElementText = .{},
    depth: usize = 0,
    before_child: bool = true,
    bytes: std.ArrayList(u8) = .empty,
};

const TextScanner = struct {
    allocator: std.mem.Allocator,
    names: []const []const u8,
    fields: []TextField,
    scope: ?[]const u8 = null,
    scope_depths: std.ArrayList(usize) = .empty,
    depth: usize = 0,

    fn deinit(self: *TextScanner) void {
        self.scope_depths.deinit(self.allocator);
    }

    fn currentScopeDepth(self: *const TextScanner) usize {
        if (self.scope_depths.items.len == 0) return 0;
        return self.scope_depths.items[self.scope_depths.items.len - 1];
    }

    pub fn startElement(self: *TextScanner, el: Element) !void {
        self.depth = el.depth;
        const active_scope_depth = self.currentScopeDepth();
        const in_scope = self.scope == null or
            (active_scope_depth > 0 and self.depth == active_scope_depth + 1);

        for (self.fields, self.names) |*field, name| {
            if (field.depth > 0 and self.depth > field.depth) {
                field.value.has_children = true;
                field.before_child = false;
            }
            if (!in_scope) continue;
            if (std.ascii.eqlIgnoreCase(el.local_name, name)) {
                field.value.occurrences += 1;
                if (!field.value.found) {
                    field.value.found = true;
                    field.depth = self.depth;
                }
            }
        }

        if (self.scope) |scope_name| {
            if (std.ascii.eqlIgnoreCase(el.local_name, scope_name)) {
                try self.scope_depths.append(self.allocator, self.depth);
            }
        }
    }

    pub fn text(self: *TextScanner, chunk: []const u8) !void {
        for (self.fields) |*field| {
            if (field.depth > 0 and field.depth == self.depth and field.before_child) {
                try field.bytes.appendSlice(self.allocator, chunk);
            }
        }
    }

    pub fn endElement(self: *TextScanner, el: EndElement) void {
        for (self.fields) |*field| {
            if (field.depth == el.depth) {
                field.depth = 0;
            }
        }
        if (self.scope_depths.items.len > 0 and
            self.scope_depths.items[self.scope_depths.items.len - 1] == el.depth)
        {
            _ = self.scope_depths.pop();
        }
        self.depth = el.depth - 1;
    }
};

/// Scan an XML document for the given local element `names` (matched case-insensitively),
/// returning one `ElementText` per entry in `names` in the same order.
pub fn scanTexts(
    allocator: std.mem.Allocator,
    input: []const u8,
    names: []const []const u8,
    options: Options,
) Error!ScanResult {
    return scanScoped(allocator, input, names, null, options);
}

/// Scan an XML document for direct child elements matching `names` (case-insensitive local name)
/// immediately inside any element whose local name matches `scope` (case-insensitively).
pub fn scanTextsWithin(
    allocator: std.mem.Allocator,
    input: []const u8,
    names: []const []const u8,
    scope: []const u8,
    options: Options,
) Error!ScanResult {
    return scanScoped(allocator, input, names, scope, options);
}

fn scanScoped(
    allocator: std.mem.Allocator,
    input: []const u8,
    names: []const []const u8,
    scope: ?[]const u8,
    options: Options,
) Error!ScanResult {
    const fields = try allocator.alloc(TextField, names.len);
    defer allocator.free(fields);
    @memset(fields, .{});
    defer for (fields) |*field| field.bytes.deinit(allocator);

    var scanner: TextScanner = .{
        .allocator = allocator,
        .names = names,
        .fields = fields,
        .scope = scope,
    };
    defer scanner.deinit();

    try visit(allocator, input, options, &scanner);

    const items = try allocator.alloc(ElementText, names.len);
    var initialized: usize = 0;
    errdefer {
        for (items[0..initialized]) |item| {
            if (item.text.len > 0) allocator.free(item.text);
        }
        allocator.free(items);
    }

    for (fields, items) |field, *out| {
        const trimmed = std.mem.trim(u8, field.bytes.items, " \t\r\n");
        out.* = field.value;
        out.text = if (trimmed.len > 0) try allocator.dupe(u8, trimmed) else "";
        initialized += 1;
    }

    return .{ .items = items };
}
