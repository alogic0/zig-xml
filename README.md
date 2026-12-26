# zig-xml

A clean, independent, zero-`libc`, pure-Zig 0.17.1 bounded XML 1.0 + Namespaces streaming pull parser library (`xml`).

## Features

- **Zero C / zero `libc` / zero external dependencies** (`std` only, `.link_libc = false`).
- **Bounded & fail-closed security policy**:
  - Rejects NUL bytes (`\x00` / U+0000), illegal XML 1.0 control/non-character codepoints, and invalid UTF-8 / UTF-16 sequences.
  - Rejects `<!DOCTYPE` and `<!ENTITY` declarations (case-insensitive) across all encodings to prevent XXE and entity-expansion attacks.
  - Configurable `Options`:
    - `max_input_bytes` (default 8 MiB; also bounds transcoded UTF-8 output)
    - `max_depth` (default 64)
    - `max_attributes` (default 64)
    - `max_name_bytes` (default 1024)
    - `strict_namespaces` (default `true`)
    - `encoding_resolver` (default `null`)
    - `io` (default `null`)
- **Character encoding support & pluggable single-byte resolver**:
  - Built-in encodings:
    - `UTF-8` (with optional UTF-8 BOM `\xEF\xBB\xBF`).
    - `US-ASCII` / `ASCII` (strict 7-bit enforcement; rejects any raw byte `>= 0x80` after encoding resolution with `error.InvalidCharacter`, while allowing numeric character references such as `&#x20AC;`).
    - `ISO-8859-1` (Latin-1 transcoding to UTF-8 with XML 1.0 `Char` validation).
    - `UTF-16` / `UTF-16LE` / `UTF-16BE` (auto-detected via UTF-16LE `\xFF\xFE` or UTF-16BE `\xFE\xFF` BOM with full surrogate-pair decoding, odd-byte / unpaired-surrogate / NUL rejection, and BOM-vs-declaration consistency checks; UTF-16 declarations without a UTF-16 BOM fail with `error.UnsupportedEncoding`).
  - Pluggable custom single-byte encodings via `Options.encoding_resolver: ?EncodingResolver`:
    - Non-built-in encodings return `error.UnsupportedEncoding` when `encoding_resolver == null`.
    - When provided, `resolve(context, encoding_name)` returns `EncodingResolution` (`.unknown` -> `error.UnknownEncoding`, `.unsupported` -> `error.UnsupportedEncoding`, `.single_byte: *const [256]i32` -> verified XML-ASCII-compatible, else `error.UnsupportedEncoding`, then transcoded to UTF-8 rejecting negative/out-of-range/non-XML-`Char` entries with `error.InvalidCharacter`).
- **Optional cooperative cancellation**:
  - Pass `Options.io = io` to periodically call `io.checkCancel()` during transcoding (every 4096 bytes) and event scanning (every 256 iterations), returning `error.Canceled` cleanly with zero leaks.
- **XML 1.0 (Fifth Edition) + Namespaces in XML 1.0**:
  - `<?xml ... ?>` declaration validation and processing instructions.
  - Comments `<!-- ... -->` (rejecting `--` inside comments, `--->`, and unterminated comments).
  - CDATA sections `<![CDATA[ ... ]]>`, line-ending normalization (`\r\n` / `\r` -> `\n`), and attribute whitespace normalization.
  - Start tags, end tags, and self-closing empty-element tags (`<foo/>` yields `.start_element` followed by `.end_element`), with strict stack matching and single-root enforcement.
  - Full namespace prefix scoping (`xmlns="..."`, `xmlns:p="..."`), shadowing, unbinding (`xmlns=""`), built-in `xml:` namespace, and expanded-name attribute uniqueness checks.
  - Predefined entity references (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`) and decimal/hex character references (`&#NNN;`, `&#xHHH;`) with full Unicode scalar and XML 1.0 `Char` validation.
- **High-level helpers built on `Parser`**:
  - `visit(allocator, input, options, visitor)` dispatches `startElement(Element)`, `text([]const u8)`, and `endElement(EndElement)` hooks (detected via `@hasDecl`, supporting pointer `*T`/`*const T` or value `T` visitors and `void`/`!void` hooks).
  - `scanTexts(allocator, input, names, options)` and `scanTextsWithin(allocator, input, names, scope, options)` return an owned `ScanResult` of `ElementText` records using case-insensitive local-name matching, first-occurrence ElementTree text-before-first-child semantics, XML whitespace (` \t\r\n`) trimming, `has_children`, and `occurrences`.

## Usage

### Streaming pull parser

```zig
const std = @import("std");
const xml = @import("xml");

pub fn parseExample(allocator: std.mem.Allocator, input: []const u8) !void {
    var parser = xml.Parser.init(allocator, input, .{});
    defer parser.deinit();

    while (try parser.next()) |event| switch (event) {
        .start_element => |el| {
            // Inspect el.raw_name, el.prefix, el.local_name, el.namespace_uri,
            // el.depth, el.is_empty, el.attributes, el.namespaces, el.attr(...)
            _ = el;
        },
        .text => |chunk| {
            // Decoded UTF-8 text chunk (valid until next `parser.next()` or `deinit()`).
            _ = chunk;
        },
        .end_element => |el| {
            // Inspect el.raw_name, el.prefix, el.local_name, el.namespace_uri, el.depth
            _ = el;
        },
    };
}
```

### Visitor & scoped text extraction

```zig
const std = @import("std");
const xml = @import("xml");

pub fn extractFields(allocator: std.mem.Allocator, soap_xml: []const u8, io: std.Io) !void {
    const res = try xml.scanTextsWithin(
        allocator,
        soap_xml,
        &.{ "QueueID", "Status" },
        "GetResult",
        .{ .io = io },
    );
    defer res.deinit(allocator);

    if (res.items[0].found) {
        // res.items[0].text is trimmed UTF-8 text before any child element.
        _ = res.items[0].text;
    }
}
```

### Custom single-byte encoding resolver

```zig
const xml = @import("xml");

fn myResolve(_: ?*const anyopaque, encoding_name: []const u8) xml.EncodingResolution {
    _ = encoding_name;
    return .unknown; // or .unsupported or .{ .single_byte = &my_256_entry_table }
}

const opts: xml.Options = .{
    .encoding_resolver = .{ .resolve = myResolve },
};
```

## Build & Test

Requires Zig `0.17.1` (see `.zigversion`).

```sh
zig fmt --check build.zig build.zig.zon src
zig build
zig build test -j2
zig build test -Doptimize=ReleaseSafe -j2
```

## License

MIT — see [LICENSE](LICENSE).
