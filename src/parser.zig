//! Bounded, zero-libc, pure-Zig XML 1.0 + Namespaces streaming pull parser.
const std = @import("std");
const chars = @import("chars.zig");
const encoding = @import("encoding.zig");

pub const EncodingResolution = encoding.EncodingResolution;
pub const EncodingResolver = encoding.EncodingResolver;

/// Reserved URI permanently bound to the `xml` prefix.
pub const xml_namespace = "http://www.w3.org/XML/1998/namespace";
/// Reserved URI for the `xmlns` prefix (cannot be explicitly bound).
pub const xmlns_namespace = "http://www.w3.org/2000/xmlns/";

/// Parser limits, encoding resolver, cooperative cancellation, and namespace enforcement policy.
pub const Options = struct {
    /// Maximum allowed input size in bytes (also bounds transcoded UTF-8 output). Defaults to 8 MiB.
    max_input_bytes: usize = 8 * 1024 * 1024,
    /// Maximum allowed element nesting depth (root element has depth 1). Defaults to 64.
    max_depth: usize = 64,
    /// Maximum allowed attributes per element (including `xmlns` declarations). Defaults to 64.
    max_attributes: usize = 64,
    /// Maximum allowed byte length for element, attribute, PI target, or entity names. Defaults to 1024.
    max_name_bytes: usize = 1024,
    /// Enforce Namespaces in XML 1.0 rules (QName syntax, unbound prefixes,
    /// expanded attribute uniqueness, reserved `xml`/`xmlns` prefixes and URIs).
    strict_namespaces: bool = true,
    /// Optional pluggable resolver for non-built-in single-byte XML character encodings.
    /// When `null`, any non-built-in encoding fails with `error.UnsupportedEncoding`.
    encoding_resolver: ?EncodingResolver = null,
    /// Optional `std.Io` handle used for periodic cooperative cancellation (`io.checkCancel()`).
    io: ?std.Io = null,
};

pub const Error = error{
    OutOfMemory,
    InputTooLarge,
    NullByte,
    InvalidUtf8,
    InvalidCharacter,
    DoctypeNotAllowed,
    EntityDeclarationNotAllowed,
    UnsupportedDeclaration,
    InvalidXmlDeclaration,
    UnsupportedEncoding,
    UnknownEncoding,
    Canceled,
    InvalidProcessingInstruction,
    UnterminatedProcessingInstruction,
    InvalidComment,
    UnterminatedComment,
    UnterminatedCdata,
    InvalidCharacterData,
    UnexpectedEof,
    EmptyDocument,
    MultipleRootElements,
    TrailingContent,
    UnexpectedContent,
    MaxDepthExceeded,
    TooManyAttributes,
    NameTooLong,
    InvalidName,
    InvalidTag,
    InvalidAttribute,
    DuplicateAttribute,
    MismatchedEndTag,
    UnexpectedEndTag,
    UnclosedElement,
    InvalidEntityReference,
    UnknownEntity,
    InvalidCharacterReference,
    UnboundNamespacePrefix,
    ReservedNamespacePrefix,
    ReservedNamespaceUri,
    EmptyNamespaceUri,
};

/// Metadata from an optional leading `<?xml ... ?>` declaration.
pub const XmlDecl = struct {
    version: []const u8,
    encoding: ?[]const u8 = null,
    standalone: ?bool = null,
};

/// A namespace declaration (`xmlns="..."` or `xmlns:prefix="..."`) on an element.
pub const Namespace = struct {
    /// `null` for the default namespace (`xmlns="..."`), or the declared prefix.
    prefix: ?[]const u8,
    /// Decoded namespace URI. An empty string (`""`) unbinds the default namespace.
    uri: []const u8,
};

/// An attribute on a start or empty-element tag (excluding `xmlns` / `xmlns:*` declarations).
pub const Attribute = struct {
    /// Original qualified attribute name as written in the XML source.
    raw_name: []const u8,
    /// Namespace prefix if present, or `null` if unprefixed.
    prefix: ?[]const u8,
    /// Local name without prefix.
    local_name: []const u8,
    /// Resolved namespace URI for prefixed attributes, or `null` for unprefixed attributes
    /// (default namespaces never apply to attributes per Namespaces in XML 1.0).
    namespace_uri: ?[]const u8,
    /// Decoded and normalized UTF-8 attribute value.
    value: []const u8,
};

/// View of a start tag or empty-element tag yielded by `Parser.next()`.
/// Slices owned by the parser (`attributes`, `namespaces`, decoded values and URIs)
/// remain valid until the next call to `Parser.next()` or `Parser.deinit()`.
pub const Element = struct {
    /// Original qualified element name as written in the XML source.
    raw_name: []const u8,
    /// Namespace prefix if present, or `null` if unprefixed.
    prefix: ?[]const u8,
    /// Local name without prefix.
    local_name: []const u8,
    /// Resolved namespace URI, or `null` when in no namespace.
    namespace_uri: ?[]const u8,
    /// 1-based nesting depth of this element (root element is depth 1).
    depth: usize,
    /// True if written as `<tag/>`. `Parser.next()` still yields a matching `.end_element` next.
    is_empty: bool,
    /// Non-`xmlns` attributes on this element.
    attributes: []const Attribute,
    /// Namespace declarations (`xmlns` / `xmlns:*`) declared on this element.
    namespaces: []const Namespace,

    /// Find the first attribute with matching `local_name`, ignoring namespace.
    pub fn attr(self: Element, local_name: []const u8) ?[]const u8 {
        for (self.attributes) |a| {
            if (std.mem.eql(u8, a.local_name, local_name)) return a.value;
        }
        return null;
    }

    /// Find an attribute matching exact `(namespace_uri, local_name)`.
    pub fn attrNs(self: Element, namespace_uri: ?[]const u8, local_name: []const u8) ?[]const u8 {
        for (self.attributes) |a| {
            if (!std.mem.eql(u8, a.local_name, local_name)) continue;
            if (optEql(a.namespace_uri, namespace_uri)) return a.value;
        }
        return null;
    }

    /// Find an attribute matching its exact raw qualified name.
    pub fn attrRaw(self: Element, raw_name: []const u8) ?[]const u8 {
        for (self.attributes) |a| {
            if (std.mem.eql(u8, a.raw_name, raw_name)) return a.value;
        }
        return null;
    }
};

/// View of an end tag (or closing half of an empty-element tag) yielded by `Parser.next()`.
/// `namespace_uri` remains valid until the next call to `Parser.next()` or `Parser.deinit()`.
pub const EndElement = struct {
    /// Original qualified element name as written in the XML source.
    raw_name: []const u8,
    /// Namespace prefix if present, or `null` if unprefixed.
    prefix: ?[]const u8,
    /// Local name without prefix.
    local_name: []const u8,
    /// Resolved namespace URI of the element that just ended, or `null`.
    namespace_uri: ?[]const u8,
    /// 1-based nesting depth of the element that just ended (root element is depth 1).
    depth: usize,
};

/// Streaming event returned by `Parser.next()`.
pub const Event = union(enum) {
    start_element: Element,
    end_element: EndElement,
    /// Decoded UTF-8 character data (from normal text or CDATA sections).
    /// Valid until the next call to `Parser.next()` or `Parser.deinit()`.
    text: []const u8,
};

const Range = struct {
    start: usize,
    len: usize,

    fn slice(self: Range, buf: []const u8) []const u8 {
        return buf[self.start .. self.start + self.len];
    }
};

const QName = struct {
    raw: []const u8,
    prefix: ?[]const u8,
    local: []const u8,
};

const ValueRef = union(enum) {
    input: Range,
    decoded: Range,
};

const RawAttr = struct {
    qname: QName,
    value: ValueRef,
    is_xmlns: bool,
};

const NsUriRef = union(enum) {
    none,
    borrowed: []const u8, // comptime literal or slice into Parser.input
    stack: Range, // offset into Parser.ns_bytes
};

const NsBinding = struct {
    prefix: ?[]const u8,
    uri: NsUriRef,
};

const StackFrame = struct {
    raw_name: []const u8,
    prefix: ?[]const u8,
    local_name: []const u8,
    namespace_uri: NsUriRef,
    ns_binding_mark: usize,
    ns_bytes_mark: usize,
};

const State = enum {
    initial,
    prolog,
    content,
    epilog,
    done,
    failed,
};

const BomKind = enum {
    none,
    utf8,
    utf16le,
    utf16be,
};

/// Streaming XML 1.0 + Namespaces pull parser.
pub const Parser = struct {
    allocator: std.mem.Allocator,
    input: []const u8,
    owned_utf8: ?[]u8 = null,
    options: Options,
    pos: usize = 0,
    steps: usize = 0,
    ascii_only: bool = false,
    state: State = .initial,
    last_error: ?Error = null,
    pending_self_close: bool = false,
    pending_ns_bytes_truncate: ?usize = null,
    xml_decl: ?XmlDecl = null,

    stack: std.ArrayList(StackFrame) = .empty,
    ns_bindings: std.ArrayList(NsBinding) = .empty,
    ns_bytes: std.ArrayList(u8) = .empty,

    // Per-event reusable scratch buffers.
    text_buf: std.ArrayList(u8) = .empty,
    attr_value_buf: std.ArrayList(u8) = .empty,
    raw_attrs: std.ArrayList(RawAttr) = .empty,
    attrs: std.ArrayList(Attribute) = .empty,
    ns_decls: std.ArrayList(Namespace) = .empty,

    /// Create a pull parser over a complete XML byte slice (UTF-8, US-ASCII, ISO-8859-1,
    /// UTF-16LE/BE with BOM, or a custom single-byte encoding resolved via `Options.encoding_resolver`).
    /// Does not allocate; all validation, transcoding, and allocation occurs lazily in `next()`.
    /// Always pair with `defer parser.deinit()`.
    pub fn init(allocator: std.mem.Allocator, input: []const u8, options: Options) Parser {
        return .{
            .allocator = allocator,
            .input = input,
            .options = options,
        };
    }

    /// Free all internal parser buffers.
    pub fn deinit(self: *Parser) void {
        if (self.owned_utf8) |buf| self.allocator.free(buf);
        self.stack.deinit(self.allocator);
        self.ns_bindings.deinit(self.allocator);
        self.ns_bytes.deinit(self.allocator);
        self.text_buf.deinit(self.allocator);
        self.attr_value_buf.deinit(self.allocator);
        self.raw_attrs.deinit(self.allocator);
        self.attrs.deinit(self.allocator);
        self.ns_decls.deinit(self.allocator);
        self.* = undefined;
    }

    /// Return the next XML event, or `null` at clean end-of-document.
    /// After returning an error, subsequent calls fail closed with the same error.
    pub fn next(self: *Parser) Error!?Event {
        if (self.last_error) |err| return err;
        if (self.state == .done) return null;
        return self.nextInner() catch |err| {
            self.last_error = err;
            self.state = .failed;
            return err;
        };
    }

    /// Current open element nesting depth (`0` before root or after root closes).
    pub fn depth(self: *const Parser) usize {
        return self.stack.items.len;
    }

    /// Byte offset into the active UTF-8 stream (equal to the input byte offset when no transcoding occurred).
    pub fn byteOffset(self: *const Parser) usize {
        return self.pos;
    }

    /// Metadata parsed from the leading `<?xml ... ?>` declaration, if present.
    pub fn xmlDecl(self: *const Parser) ?XmlDecl {
        return self.xml_decl;
    }

    /// Resolve a namespace prefix (`null` for default namespace) in the current scope.
    pub fn resolveNamespace(self: *const Parser, prefix: ?[]const u8) ?[]const u8 {
        return self.uriSlice(self.resolveNamespaceRef(prefix) orelse return null);
    }

    inline fn checkCancel(self: *const Parser) Error!void {
        if (self.options.io) |io| {
            try io.checkCancel();
        }
    }

    inline fn tickCancel(self: *Parser) Error!void {
        self.steps +%= 1;
        if ((self.steps & 255) == 0) {
            try self.checkCancel();
        }
    }

    fn decodeChar(self: *const Parser, pos: usize) chars.DecodeError!chars.DecodedChar {
        if (self.ascii_only and self.input[pos] >= 0x80) return error.InvalidCharacter;
        return chars.decodeXmlChar(self.input, pos);
    }

    fn decodeCharSlice(self: *const Parser, slice: []const u8, pos: usize) chars.DecodeError!chars.DecodedChar {
        if (self.ascii_only and slice[pos] >= 0x80) return error.InvalidCharacter;
        return chars.decodeXmlChar(slice, pos);
    }

    fn nextInner(self: *Parser) Error!?Event {
        if (self.pending_ns_bytes_truncate) |mark| {
            self.ns_bytes.shrinkRetainingCapacity(mark);
            self.pending_ns_bytes_truncate = null;
        }
        self.text_buf.clearRetainingCapacity();
        self.attr_value_buf.clearRetainingCapacity();
        self.raw_attrs.clearRetainingCapacity();
        self.attrs.clearRetainingCapacity();
        self.ns_decls.clearRetainingCapacity();

        if (self.pending_self_close) {
            self.pending_self_close = false;
            return self.popElement();
        }

        if (self.state == .initial) {
            try self.initDocument();
        }

        while (true) {
            try self.tickCancel();
            switch (self.state) {
                .prolog => {
                    _ = try self.skipWhitespace();
                    if (self.pos >= self.input.len) return error.EmptyDocument;
                    if (self.input[self.pos] != '<') {
                        _ = try self.decodeChar(self.pos);
                        return error.UnexpectedContent;
                    }
                    if (self.pos + 1 >= self.input.len) return error.UnexpectedEof;
                    switch (self.input[self.pos + 1]) {
                        '?' => {
                            try self.parseProcessingInstruction();
                            continue;
                        },
                        '!' => {
                            try self.parseBangMarkup(false);
                            continue;
                        },
                        '/' => return error.UnexpectedEndTag,
                        else => {
                            const ev = try self.parseStartTag();
                            self.state = .content;
                            return ev;
                        },
                    }
                },
                .content => {
                    if (self.pos >= self.input.len) return error.UnclosedElement;
                    if (self.input[self.pos] == '<') {
                        if (self.pos + 1 >= self.input.len) return error.UnexpectedEof;
                        switch (self.input[self.pos + 1]) {
                            '/' => return try self.parseEndTag(),
                            '?' => {
                                try self.parseProcessingInstruction();
                                continue;
                            },
                            '!' => {
                                if (std.mem.startsWith(u8, self.input[self.pos..], "<![CDATA[")) {
                                    const text = try self.parseCdata();
                                    if (text.len > 0) return .{ .text = text };
                                    continue;
                                }
                                try self.parseBangMarkup(false);
                                continue;
                            },
                            else => return try self.parseStartTag(),
                        }
                    } else {
                        const text = try self.parseText();
                        if (text.len > 0) return .{ .text = text };
                        continue;
                    }
                },
                .epilog => {
                    _ = try self.skipWhitespace();
                    if (self.pos >= self.input.len) {
                        self.state = .done;
                        return null;
                    }
                    if (self.input[self.pos] != '<') {
                        _ = try self.decodeChar(self.pos);
                        return error.TrailingContent;
                    }
                    if (self.pos + 1 >= self.input.len) return error.UnexpectedEof;
                    switch (self.input[self.pos + 1]) {
                        '?' => {
                            try self.parseProcessingInstruction();
                            continue;
                        },
                        '!' => {
                            try self.parseBangMarkup(true);
                            continue;
                        },
                        '/' => return error.UnexpectedEndTag,
                        else => return error.MultipleRootElements,
                    }
                },
                .done => return null,
                .initial, .failed => unreachable,
            }
        }
    }

    fn initDocument(self: *Parser) Error!void {
        try self.checkCancel();
        if (self.input.len > self.options.max_input_bytes) return error.InputTooLarge;

        var bom: BomKind = .none;
        if (self.input.len >= 2 and self.input[0] == 0xFF and self.input[1] == 0xFE) {
            bom = .utf16le;
        } else if (self.input.len >= 2 and self.input[0] == 0xFE and self.input[1] == 0xFF) {
            bom = .utf16be;
        } else if (std.mem.startsWith(u8, self.input, "\xEF\xBB\xBF")) {
            bom = .utf8;
        }

        switch (bom) {
            .utf16le, .utf16be => {
                const endian: std.builtin.Endian = if (bom == .utf16le) .little else .big;
                const raw = self.input[2..];
                if (raw.len == 0) {
                    self.input = "";
                    self.pos = 0;
                } else {
                    const utf8_buf = try encoding.transcodeUtf16(
                        self.allocator,
                        raw,
                        endian,
                        self.options.max_input_bytes,
                        self.options.io,
                    );
                    self.owned_utf8 = utf8_buf;
                    self.input = utf8_buf;
                    self.pos = 0;
                }

                try self.maybeParseXmlDecl();
                if (self.xml_decl) |decl| {
                    if (decl.encoding) |enc| {
                        const ok = std.ascii.eqlIgnoreCase(enc, "UTF-16") or
                            (bom == .utf16le and std.ascii.eqlIgnoreCase(enc, "UTF-16LE")) or
                            (bom == .utf16be and std.ascii.eqlIgnoreCase(enc, "UTF-16BE"));
                        if (!ok) return error.UnsupportedEncoding;
                    }
                }
            },
            .none, .utf8 => {
                if (std.mem.indexOfScalar(u8, self.input, 0) != null) return error.NullByte;
                if (bom == .utf8) self.pos = 3;

                try self.maybeParseXmlDecl();
                if (self.xml_decl) |decl| {
                    if (decl.encoding) |enc| {
                        try self.applyDeclaredEncoding(enc);
                    }
                }
            },
        }

        self.state = .prolog;
    }

    fn maybeParseXmlDecl(self: *Parser) Error!void {
        // Optional XML declaration MUST appear immediately at document start (after optional BOM).
        if (self.pos + 5 <= self.input.len and std.ascii.startsWithIgnoreCase(self.input[self.pos..], "<?xml")) {
            if (self.pos + 5 == self.input.len) return error.InvalidXmlDeclaration;
            const after = self.input[self.pos + 5];
            if (chars.isWhitespace(after) or after == '?') {
                if (!std.mem.startsWith(u8, self.input[self.pos..], "<?xml") or !chars.isWhitespace(after)) {
                    return error.InvalidXmlDeclaration;
                }
                try self.parseXmlDecl();
            }
        }
    }

    fn applyDeclaredEncoding(self: *Parser, enc: []const u8) Error!void {
        if (std.ascii.eqlIgnoreCase(enc, "UTF-8")) {
            return;
        }
        if (std.ascii.eqlIgnoreCase(enc, "US-ASCII") or std.ascii.eqlIgnoreCase(enc, "ASCII")) {
            self.ascii_only = true;
            try encoding.validateAscii(self.input[self.pos..], self.options.io);
            return;
        }
        if (std.ascii.eqlIgnoreCase(enc, "ISO-8859-1")) {
            const rest = self.input[self.pos..];
            if (rest.len == 0) {
                self.input = "";
                self.pos = 0;
                return;
            }
            const utf8_buf = try encoding.transcodeLatin1(
                self.allocator,
                rest,
                self.options.max_input_bytes,
                self.options.io,
            );
            self.owned_utf8 = utf8_buf;
            self.input = utf8_buf;
            self.pos = 0;
            return;
        }
        if (std.ascii.eqlIgnoreCase(enc, "UTF-16") or
            std.ascii.eqlIgnoreCase(enc, "UTF-16LE") or
            std.ascii.eqlIgnoreCase(enc, "UTF-16BE"))
        {
            return error.UnsupportedEncoding;
        }

        const resolver = self.options.encoding_resolver orelse return error.UnsupportedEncoding;
        switch (resolver.resolve(resolver.context, enc)) {
            .unknown => return error.UnknownEncoding,
            .unsupported => return error.UnsupportedEncoding,
            .single_byte => |map| {
                if (!encoding.isXmlAsciiCompatible(map)) return error.UnsupportedEncoding;
                const rest = self.input[self.pos..];
                if (rest.len == 0) {
                    self.input = "";
                    self.pos = 0;
                    return;
                }
                const utf8_buf = try encoding.transcodeSingleByte(
                    self.allocator,
                    rest,
                    map,
                    self.options.max_input_bytes,
                    self.options.io,
                );
                self.owned_utf8 = utf8_buf;
                self.input = utf8_buf;
                self.pos = 0;
            },
        }
    }

    fn parseXmlDecl(self: *Parser) Error!void {
        // Starts at "<?xml" followed by whitespace.
        self.pos += 5;
        if (!try self.skipWhitespace()) return error.InvalidXmlDeclaration;

        // Required: version = '1.' [0-9]+
        if (!std.mem.startsWith(u8, self.input[self.pos..], "version")) return error.InvalidXmlDeclaration;
        self.pos += "version".len;
        const version = try self.parseDeclAttrValue();
        if (version.len < 3 or !std.mem.startsWith(u8, version, "1.")) return error.InvalidXmlDeclaration;
        for (version[2..]) |c| {
            if (c < '0' or c > '9') return error.InvalidXmlDeclaration;
        }

        var declared_encoding: ?[]const u8 = null;
        var standalone: ?bool = null;

        var had_ws = try self.skipWhitespace();
        if (self.consumeStr("?>")) {
            self.xml_decl = .{ .version = version };
            return;
        }
        if (!had_ws) return error.InvalidXmlDeclaration;

        // Optional: encoding = EncName
        if (std.mem.startsWith(u8, self.input[self.pos..], "encoding")) {
            self.pos += "encoding".len;
            const enc = try self.parseDeclAttrValue();
            if (enc.len == 0 or !chars.isEncNameStart(enc[0])) return error.InvalidXmlDeclaration;
            for (enc[1..]) |c| {
                if (!chars.isEncNameChar(c)) return error.InvalidXmlDeclaration;
            }
            declared_encoding = enc;

            had_ws = try self.skipWhitespace();
            if (self.consumeStr("?>")) {
                self.xml_decl = .{ .version = version, .encoding = declared_encoding };
                return;
            }
            if (!had_ws) return error.InvalidXmlDeclaration;
        }

        // Optional: standalone = ('yes' | 'no')
        if (std.mem.startsWith(u8, self.input[self.pos..], "standalone")) {
            self.pos += "standalone".len;
            const sd = try self.parseDeclAttrValue();
            if (std.mem.eql(u8, sd, "yes")) {
                standalone = true;
            } else if (std.mem.eql(u8, sd, "no")) {
                standalone = false;
            } else {
                return error.InvalidXmlDeclaration;
            }
            _ = try self.skipWhitespace();
            if (!self.consumeStr("?>")) return error.InvalidXmlDeclaration;
            self.xml_decl = .{ .version = version, .encoding = declared_encoding, .standalone = standalone };
            return;
        }

        return error.InvalidXmlDeclaration;
    }

    fn parseDeclAttrValue(self: *Parser) Error![]const u8 {
        _ = try self.skipWhitespace();
        if (self.pos >= self.input.len or self.input[self.pos] != '=') return error.InvalidXmlDeclaration;
        self.pos += 1;
        _ = try self.skipWhitespace();
        if (self.pos >= self.input.len) return error.InvalidXmlDeclaration;
        const quote = self.input[self.pos];
        if (quote != '"' and quote != '\'') return error.InvalidXmlDeclaration;
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.input.len and self.input[self.pos] != quote) {
            try self.tickCancel();
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        if (self.pos >= self.input.len) return error.InvalidXmlDeclaration;
        const value = self.input[start..self.pos];
        self.pos += 1; // closing quote
        return value;
    }

    fn parseProcessingInstruction(self: *Parser) Error!void {
        // Consume "<?"
        self.pos += 2;
        const target = try self.parseName(!self.options.strict_namespaces);
        if (self.options.strict_namespaces and self.pos < self.input.len and self.input[self.pos] == ':') {
            return error.InvalidProcessingInstruction;
        }
        if (std.ascii.eqlIgnoreCase(target, "xml")) {
            return error.InvalidXmlDeclaration;
        }
        if (self.consumeStr("?>")) return;
        if (!try self.skipWhitespace()) {
            if (self.pos >= self.input.len) return error.UnterminatedProcessingInstruction;
            return error.InvalidProcessingInstruction;
        }
        while (self.pos < self.input.len) {
            try self.tickCancel();
            if (self.input[self.pos] == '?' and self.pos + 1 < self.input.len and self.input[self.pos + 1] == '>') {
                self.pos += 2;
                return;
            }
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        return error.UnterminatedProcessingInstruction;
    }

    fn parseBangMarkup(self: *Parser, in_epilog: bool) Error!void {
        // Starts at "<!"
        const rest = self.input[self.pos + 2 ..];
        if (std.mem.startsWith(u8, rest, "--")) {
            try self.parseComment();
            return;
        }
        if (std.mem.startsWith(u8, rest, "[CDATA[")) {
            return if (in_epilog) error.TrailingContent else error.UnexpectedContent;
        }
        if (std.ascii.startsWithIgnoreCase(rest, "doctype")) {
            return error.DoctypeNotAllowed;
        }
        if (std.ascii.startsWithIgnoreCase(rest, "entity")) {
            return error.EntityDeclarationNotAllowed;
        }
        if (rest.len == 0) return error.UnexpectedEof;
        return error.UnsupportedDeclaration;
    }

    fn parseComment(self: *Parser) Error!void {
        // Consume "<!--"
        self.pos += 4;
        while (self.pos < self.input.len) {
            try self.tickCancel();
            if (self.input[self.pos] == '-' and self.pos + 1 < self.input.len and self.input[self.pos + 1] == '-') {
                if (self.pos + 2 < self.input.len and self.input[self.pos + 2] == '>') {
                    self.pos += 3;
                    return;
                }
                return error.InvalidComment;
            }
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        return error.UnterminatedComment;
    }

    fn parseCdata(self: *Parser) Error![]const u8 {
        // Consume "<![CDATA["
        self.pos += 9;
        const start = self.pos;

        // Fast zero-copy path when no CR normalization is needed.
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == ']' and self.pos + 2 < self.input.len and self.input[self.pos + 1] == ']' and self.input[self.pos + 2] == '>') {
                const slice = self.input[start..self.pos];
                self.pos += 3;
                return slice;
            }
            if (b == '\r') {
                try self.text_buf.appendSlice(self.allocator, self.input[start..self.pos]);
                return try self.parseCdataBuffered();
            }
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        return error.UnterminatedCdata;
    }

    fn parseCdataBuffered(self: *Parser) Error![]const u8 {
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == ']' and self.pos + 2 < self.input.len and self.input[self.pos + 1] == ']' and self.input[self.pos + 2] == '>') {
                self.pos += 3;
                return self.text_buf.items;
            }
            if (b == '\r') {
                self.pos += 1;
                if (self.pos < self.input.len and self.input[self.pos] == '\n') self.pos += 1;
                try self.text_buf.append(self.allocator, '\n');
                continue;
            }
            const ch = try self.decodeChar(self.pos);
            try self.text_buf.appendSlice(self.allocator, self.input[self.pos .. self.pos + ch.len]);
            self.pos += ch.len;
        }
        return error.UnterminatedCdata;
    }

    fn parseText(self: *Parser) Error![]const u8 {
        const start = self.pos;

        // Fast zero-copy path when no '&' entity decoding or '\r' normalization is needed.
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == '<') break;
            if (b == '&' or b == '\r') {
                try self.text_buf.appendSlice(self.allocator, self.input[start..self.pos]);
                return try self.parseTextBuffered();
            }
            if (b == ']' and self.pos + 2 < self.input.len and self.input[self.pos + 1] == ']' and self.input[self.pos + 2] == '>') {
                return error.InvalidCharacterData;
            }
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        return self.input[start..self.pos];
    }

    fn parseTextBuffered(self: *Parser) Error![]const u8 {
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == '<') break;
            if (b == '&') {
                self.pos += 1;
                try self.decodeReference(&self.text_buf);
                continue;
            }
            if (b == '\r') {
                self.pos += 1;
                if (self.pos < self.input.len and self.input[self.pos] == '\n') self.pos += 1;
                try self.text_buf.append(self.allocator, '\n');
                continue;
            }
            if (b == ']' and self.pos + 2 < self.input.len and self.input[self.pos + 1] == ']' and self.input[self.pos + 2] == '>') {
                return error.InvalidCharacterData;
            }
            const ch = try self.decodeChar(self.pos);
            try self.text_buf.appendSlice(self.allocator, self.input[self.pos .. self.pos + ch.len]);
            self.pos += ch.len;
        }
        return self.text_buf.items;
    }

    fn parseStartTag(self: *Parser) Error!Event {
        // Consume '<'
        self.pos += 1;
        if (self.stack.items.len >= self.options.max_depth) return error.MaxDepthExceeded;

        const elem_qname = try self.parseQName();
        var is_empty = false;

        // Parse attributes up to '>' or '/>'.
        while (true) {
            try self.tickCancel();
            const had_ws = try self.skipWhitespace();
            if (self.pos >= self.input.len) return error.UnexpectedEof;
            if (self.input[self.pos] == '>') {
                self.pos += 1;
                is_empty = false;
                break;
            }
            if (self.input[self.pos] == '/') {
                if (self.pos + 1 >= self.input.len) return error.UnexpectedEof;
                if (self.input[self.pos + 1] != '>') return error.InvalidTag;
                self.pos += 2;
                is_empty = true;
                break;
            }
            if (!had_ws) return error.InvalidTag;

            if (self.raw_attrs.items.len >= self.options.max_attributes) return error.TooManyAttributes;

            const attr_qname = try self.parseQName();

            // Duplicate raw attribute name check (XML 1.0 WFC: Unique Att Spec).
            for (self.raw_attrs.items) |existing| {
                if (std.mem.eql(u8, existing.qname.raw, attr_qname.raw)) {
                    return error.DuplicateAttribute;
                }
            }

            _ = try self.skipWhitespace();
            if (self.pos >= self.input.len) return error.UnexpectedEof;
            if (self.input[self.pos] != '=') return error.InvalidAttribute;
            self.pos += 1;
            _ = try self.skipWhitespace();

            const val_ref = try self.parseAttrValue();
            const is_xmlns = (attr_qname.prefix == null and std.mem.eql(u8, attr_qname.local, "xmlns")) or
                (attr_qname.prefix != null and std.mem.eql(u8, attr_qname.prefix.?, "xmlns"));

            try self.raw_attrs.append(self.allocator, .{
                .qname = attr_qname,
                .value = val_ref,
                .is_xmlns = is_xmlns,
            });
        }

        // Process namespace declarations first so they apply to the element and all its attributes.
        const ns_binding_mark = self.ns_bindings.items.len;
        const ns_bytes_mark = self.ns_bytes.items.len;

        for (self.raw_attrs.items) |ra| {
            if (!ra.is_xmlns) continue;
            const uri_str = self.resolveValueRef(ra.value);
            if (ra.qname.prefix == null) {
                // Default namespace declaration: xmlns="..."
                if (self.options.strict_namespaces) {
                    if (std.mem.eql(u8, uri_str, xml_namespace) or std.mem.eql(u8, uri_str, xmlns_namespace)) {
                        return error.ReservedNamespaceUri;
                    }
                }
                const uri_ref: NsUriRef = if (uri_str.len == 0)
                    .none
                else
                    try self.storeNamespaceUri(ra.value, uri_str);
                try self.ns_bindings.append(self.allocator, .{
                    .prefix = null,
                    .uri = uri_ref,
                });
            } else {
                // Prefixed namespace declaration: xmlns:p="..."
                const bind_prefix = ra.qname.local;
                if (self.options.strict_namespaces) {
                    if (std.mem.eql(u8, bind_prefix, "xmlns")) return error.ReservedNamespacePrefix;
                    if (uri_str.len == 0) return error.EmptyNamespaceUri;
                    if (std.mem.eql(u8, bind_prefix, "xml")) {
                        if (!std.mem.eql(u8, uri_str, xml_namespace)) return error.ReservedNamespacePrefix;
                        continue;
                    }
                    if (std.mem.eql(u8, uri_str, xml_namespace) or std.mem.eql(u8, uri_str, xmlns_namespace)) {
                        return error.ReservedNamespaceUri;
                    }
                } else {
                    if (std.mem.eql(u8, bind_prefix, "xml") and std.mem.eql(u8, uri_str, xml_namespace)) {
                        continue;
                    }
                }
                const uri_ref: NsUriRef = if (uri_str.len == 0)
                    .none
                else
                    try self.storeNamespaceUri(ra.value, uri_str);
                try self.ns_bindings.append(self.allocator, .{
                    .prefix = bind_prefix,
                    .uri = uri_ref,
                });
            }
        }

        // self.ns_bytes is now frozen for this element; slices into it are stable until next().
        const elem_ns_ref: NsUriRef = if (elem_qname.prefix) |pfx| blk: {
            if (self.options.strict_namespaces and std.mem.eql(u8, pfx, "xmlns")) {
                return error.ReservedNamespacePrefix;
            }
            if (self.resolveNamespaceRef(pfx)) |ref| {
                break :blk ref;
            }
            if (self.options.strict_namespaces) return error.UnboundNamespacePrefix;
            break :blk .none;
        } else self.resolveNamespaceRef(null) orelse .none;

        // Materialize Element.namespaces and Element.attributes.
        for (self.raw_attrs.items) |ra| {
            const val_str = self.resolveValueRef(ra.value);
            if (ra.is_xmlns) {
                try self.ns_decls.append(self.allocator, .{
                    .prefix = if (ra.qname.prefix == null) null else ra.qname.local,
                    .uri = val_str,
                });
            } else {
                const attr_ns_uri: ?[]const u8 = if (ra.qname.prefix) |pfx| blk: {
                    if (self.resolveNamespaceRef(pfx)) |ref| {
                        break :blk self.uriSlice(ref);
                    }
                    if (self.options.strict_namespaces) return error.UnboundNamespacePrefix;
                    break :blk null;
                } else null;

                try self.attrs.append(self.allocator, .{
                    .raw_name = ra.qname.raw,
                    .prefix = ra.qname.prefix,
                    .local_name = ra.qname.local,
                    .namespace_uri = attr_ns_uri,
                    .value = val_str,
                });
            }
        }

        // Namespaces in XML 1.0 §6.3: No two attributes may share (namespace_uri, local_name).
        if (self.options.strict_namespaces and self.attrs.items.len > 1) {
            for (self.attrs.items, 0..) |a, i| {
                for (self.attrs.items[i + 1 ..]) |b| {
                    if (a.local_name.len == b.local_name.len and
                        std.mem.eql(u8, a.local_name, b.local_name) and
                        optEql(a.namespace_uri, b.namespace_uri))
                    {
                        return error.DuplicateAttribute;
                    }
                }
            }
        }

        try self.stack.append(self.allocator, .{
            .raw_name = elem_qname.raw,
            .prefix = elem_qname.prefix,
            .local_name = elem_qname.local,
            .namespace_uri = elem_ns_ref,
            .ns_binding_mark = ns_binding_mark,
            .ns_bytes_mark = ns_bytes_mark,
        });

        if (is_empty) {
            self.pending_self_close = true;
        }

        return .{
            .start_element = .{
                .raw_name = elem_qname.raw,
                .prefix = elem_qname.prefix,
                .local_name = elem_qname.local,
                .namespace_uri = self.uriSlice(elem_ns_ref),
                .depth = self.stack.items.len,
                .is_empty = is_empty,
                .attributes = self.attrs.items,
                .namespaces = self.ns_decls.items,
            },
        };
    }

    fn parseEndTag(self: *Parser) Error!Event {
        // Consume "</"
        self.pos += 2;
        const end_qname = try self.parseQName();
        _ = try self.skipWhitespace();
        if (self.pos >= self.input.len) return error.UnexpectedEof;
        if (self.input[self.pos] != '>') return error.InvalidTag;
        self.pos += 1;

        if (self.stack.items.len == 0) return error.UnexpectedEndTag;
        const top = self.stack.items[self.stack.items.len - 1];
        if (!std.mem.eql(u8, top.raw_name, end_qname.raw)) {
            return error.MismatchedEndTag;
        }
        return self.popElement();
    }

    fn popElement(self: *Parser) Event {
        const frame = self.stack.pop().?;
        const ended_depth = self.stack.items.len + 1;
        const ns_uri = self.uriSlice(frame.namespace_uri);

        // Immediately restore namespace bindings for parent scope, but defer shrinking
        // ns_bytes until the next `next()` call so `ns_uri` stays valid for the caller.
        self.ns_bindings.shrinkRetainingCapacity(frame.ns_binding_mark);
        self.pending_ns_bytes_truncate = frame.ns_bytes_mark;

        if (self.stack.items.len == 0) {
            self.state = .epilog;
        }

        return .{
            .end_element = .{
                .raw_name = frame.raw_name,
                .prefix = frame.prefix,
                .local_name = frame.local_name,
                .namespace_uri = ns_uri,
                .depth = ended_depth,
            },
        };
    }

    fn parseAttrValue(self: *Parser) Error!ValueRef {
        if (self.pos >= self.input.len) return error.UnexpectedEof;
        const quote = self.input[self.pos];
        if (quote != '"' and quote != '\'') return error.InvalidAttribute;
        self.pos += 1;

        const start = self.pos;
        // Fast zero-copy path when no '&' or whitespace normalization is needed.
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == quote) {
                const len = self.pos - start;
                self.pos += 1;
                return .{ .input = .{ .start = start, .len = len } };
            }
            if (b == '<') return error.InvalidAttribute;
            if (b == '&' or b == '\r' or b == '\n' or b == '\t') {
                const buf_start = self.attr_value_buf.items.len;
                try self.attr_value_buf.appendSlice(self.allocator, self.input[start..self.pos]);
                return try self.parseAttrValueBuffered(quote, buf_start);
            }
            const ch = try self.decodeChar(self.pos);
            self.pos += ch.len;
        }
        return error.UnexpectedEof;
    }

    fn parseAttrValueBuffered(self: *Parser, quote: u8, buf_start: usize) Error!ValueRef {
        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b == quote) {
                self.pos += 1;
                return .{
                    .decoded = .{
                        .start = buf_start,
                        .len = self.attr_value_buf.items.len - buf_start,
                    },
                };
            }
            if (b == '<') return error.InvalidAttribute;
            if (b == '&') {
                self.pos += 1;
                try self.decodeReference(&self.attr_value_buf);
                continue;
            }
            if (b == '\r') {
                self.pos += 1;
                if (self.pos < self.input.len and self.input[self.pos] == '\n') self.pos += 1;
                try self.attr_value_buf.append(self.allocator, ' ');
                continue;
            }
            if (b == '\n' or b == '\t') {
                self.pos += 1;
                try self.attr_value_buf.append(self.allocator, ' ');
                continue;
            }
            const ch = try self.decodeChar(self.pos);
            try self.attr_value_buf.appendSlice(self.allocator, self.input[self.pos .. self.pos + ch.len]);
            self.pos += ch.len;
        }
        return error.UnexpectedEof;
    }

    fn decodeReference(self: *Parser, out: *std.ArrayList(u8)) Error!void {
        if (self.pos >= self.input.len) return error.InvalidEntityReference;
        if (self.input[self.pos] == '#') {
            self.pos += 1;
            if (self.pos >= self.input.len) return error.InvalidCharacterReference;

            var cp_val: u32 = 0;
            var has_digits = false;

            if (self.input[self.pos] == 'x') {
                self.pos += 1;
                while (self.pos < self.input.len and self.input[self.pos] != ';') : (self.pos += 1) {
                    try self.tickCancel();
                    const digit: u32 = switch (self.input[self.pos]) {
                        '0'...'9' => |c| c - '0',
                        'a'...'f' => |c| c - 'a' + 10,
                        'A'...'F' => |c| c - 'A' + 10,
                        else => return error.InvalidCharacterReference,
                    };
                    has_digits = true;
                    if (cp_val <= 0x10FFFF) {
                        cp_val = (cp_val << 4) | digit;
                    }
                }
            } else {
                while (self.pos < self.input.len and self.input[self.pos] != ';') : (self.pos += 1) {
                    try self.tickCancel();
                    const c = self.input[self.pos];
                    if (c < '0' or c > '9') return error.InvalidCharacterReference;
                    has_digits = true;
                    if (cp_val <= 0x10FFFF) {
                        cp_val = cp_val * 10 + (c - '0');
                    }
                }
            }

            if (!has_digits or self.pos >= self.input.len or self.input[self.pos] != ';') {
                return error.InvalidCharacterReference;
            }
            self.pos += 1; // consume ';'

            if (cp_val > 0x10FFFF) return error.InvalidCharacterReference;
            const cp: u21 = @intCast(cp_val);
            if (!chars.isValidXmlChar(cp)) return error.InvalidCharacterReference;

            var utf8_buf: [4]u8 = undefined;
            const encoded_len = std.unicode.utf8Encode(cp, &utf8_buf) catch return error.InvalidCharacterReference;
            try out.appendSlice(self.allocator, utf8_buf[0..encoded_len]);
            return;
        }

        // Predefined XML entity reference.
        const allow_colon = !self.options.strict_namespaces;
        const entity_limit = @max(self.options.max_name_bytes, 4);
        const name_start = self.pos;
        const first = try self.decodeChar(self.pos);
        if (!chars.isNameStartChar(first.cp, allow_colon)) return error.InvalidEntityReference;
        self.pos += first.len;
        if (self.pos - name_start > entity_limit) return error.NameTooLong;

        while (self.pos < self.input.len and self.input[self.pos] != ';') {
            try self.tickCancel();
            const ch = try self.decodeChar(self.pos);
            if (!chars.isNameChar(ch.cp, allow_colon)) return error.InvalidEntityReference;
            self.pos += ch.len;
            if (self.pos - name_start > entity_limit) return error.NameTooLong;
        }
        if (self.pos >= self.input.len or self.input[self.pos] != ';') {
            return error.InvalidEntityReference;
        }
        const entity_name = self.input[name_start..self.pos];
        self.pos += 1; // consume ';'

        const replacement: u8 = if (std.mem.eql(u8, entity_name, "amp"))
            '&'
        else if (std.mem.eql(u8, entity_name, "lt"))
            '<'
        else if (std.mem.eql(u8, entity_name, "gt"))
            '>'
        else if (std.mem.eql(u8, entity_name, "quot"))
            '"'
        else if (std.mem.eql(u8, entity_name, "apos"))
            '\''
        else
            return error.UnknownEntity;

        try out.append(self.allocator, replacement);
    }

    fn parseName(self: *Parser, allow_colon: bool) Error![]const u8 {
        if (self.pos >= self.input.len) return error.UnexpectedEof;
        const start = self.pos;
        const first = try self.decodeChar(self.pos);
        if (!chars.isNameStartChar(first.cp, allow_colon)) return error.InvalidName;
        self.pos += first.len;
        if (self.pos - start > self.options.max_name_bytes) return error.NameTooLong;

        while (self.pos < self.input.len) {
            try self.tickCancel();
            const b = self.input[self.pos];
            if (b < 0x80) {
                if (!chars.isNameChar(b, allow_colon)) break;
                self.pos += 1;
                if (self.pos - start > self.options.max_name_bytes) return error.NameTooLong;
            } else {
                const ch = try self.decodeChar(self.pos);
                if (!chars.isNameChar(ch.cp, allow_colon)) break;
                self.pos += ch.len;
                if (self.pos - start > self.options.max_name_bytes) return error.NameTooLong;
            }
        }
        return self.input[start..self.pos];
    }

    fn parseQName(self: *Parser) Error!QName {
        const raw = try self.parseName(true);
        const first_colon = std.mem.indexOfScalar(u8, raw, ':') orelse {
            return .{ .raw = raw, .prefix = null, .local = raw };
        };

        if (self.options.strict_namespaces) {
            if (first_colon == 0 or first_colon + 1 >= raw.len) return error.InvalidName;
            if (std.mem.indexOfScalarPos(u8, raw, first_colon + 1, ':') != null) return error.InvalidName;
            const local = raw[first_colon + 1 ..];
            const local_first = try self.decodeCharSlice(local, 0);
            if (!chars.isNameStartChar(local_first.cp, false)) return error.InvalidName;
            return .{
                .raw = raw,
                .prefix = raw[0..first_colon],
                .local = local,
            };
        }

        if (first_colon > 0 and first_colon + 1 < raw.len and
            std.mem.indexOfScalarPos(u8, raw, first_colon + 1, ':') == null)
        {
            const local = raw[first_colon + 1 ..];
            const local_first = try self.decodeCharSlice(local, 0);
            if (chars.isNameStartChar(local_first.cp, false)) {
                return .{
                    .raw = raw,
                    .prefix = raw[0..first_colon],
                    .local = local,
                };
            }
        }
        return .{ .raw = raw, .prefix = null, .local = raw };
    }

    fn storeNamespaceUri(self: *Parser, val_ref: ValueRef, uri_str: []const u8) Error!NsUriRef {
        return switch (val_ref) {
            .input => .{ .borrowed = uri_str },
            .decoded => blk: {
                const start = self.ns_bytes.items.len;
                try self.ns_bytes.appendSlice(self.allocator, uri_str);
                break :blk .{ .stack = .{ .start = start, .len = uri_str.len } };
            },
        };
    }

    fn resolveNamespaceRef(self: *const Parser, prefix: ?[]const u8) ?NsUriRef {
        if (prefix) |pfx| {
            if (std.mem.eql(u8, pfx, "xml")) return .{ .borrowed = xml_namespace };
            var i = self.ns_bindings.items.len;
            while (i > 0) {
                i -= 1;
                const b = self.ns_bindings.items[i];
                if (b.prefix) |bp| {
                    if (std.mem.eql(u8, bp, pfx)) {
                        return if (b.uri == .none) null else b.uri;
                    }
                }
            }
            return null;
        }
        var i = self.ns_bindings.items.len;
        while (i > 0) {
            i -= 1;
            const b = self.ns_bindings.items[i];
            if (b.prefix == null) {
                return if (b.uri == .none) null else b.uri;
            }
        }
        return null;
    }

    fn uriSlice(self: *const Parser, ref: NsUriRef) ?[]const u8 {
        return switch (ref) {
            .none => null,
            .borrowed => |s| s,
            .stack => |r| r.slice(self.ns_bytes.items),
        };
    }

    fn resolveValueRef(self: *const Parser, ref: ValueRef) []const u8 {
        return switch (ref) {
            .input => |r| r.slice(self.input),
            .decoded => |r| r.slice(self.attr_value_buf.items),
        };
    }

    fn skipWhitespace(self: *Parser) Error!bool {
        const start = self.pos;
        while (self.pos < self.input.len and chars.isWhitespace(self.input[self.pos])) {
            try self.tickCancel();
            self.pos += 1;
        }
        return self.pos > start;
    }

    fn consumeStr(self: *Parser, literal: []const u8) bool {
        if (std.mem.startsWith(u8, self.input[self.pos..], literal)) {
            self.pos += literal.len;
            return true;
        }
        return false;
    }
};

fn optEql(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    return std.mem.eql(u8, a.?, b.?);
}
