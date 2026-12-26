# zig-xml

A clean, independent, zero-`libc`, pure-Zig 0.17.1 bounded XML 1.0 + Namespaces streaming pull parser library (`xml`).

## Features

- **Zero C / zero `libc` / zero external dependencies** (`std` only, `.link_libc = false`).
- **Bounded & fail-closed security policy**:
  - Rejects NUL bytes (`\x00`), illegal XML 1.0 control/non-character codepoints, and invalid UTF-8.
  - Rejects `<!DOCTYPE` and `<!ENTITY` declarations (case-insensitive) to prevent XXE and entity-expansion attacks.
  - Configurable `Options`: `max_input_bytes` (default 8 MiB), `max_depth` (default 64), `max_attributes` (default 64), `max_name_bytes` (default 1024), and `strict_namespaces` (default `true`).
- **XML 1.0 (Fifth Edition) + Namespaces in XML 1.0**:
  - Optional UTF-8 BOM, `<?xml ... ?>` declaration validation, and processing instructions.
  - Comments `<!-- ... -->` (rejecting `--` inside comments, `--->`, and unterminated comments).
  - CDATA sections `<![CDATA[ ... ]]>`, line-ending normalization (`\r\n` / `\r` -> `\n`), and attribute whitespace normalization.
  - Start tags, end tags, and self-closing empty-element tags (`<foo/>` yields `.start_element` followed by `.end_element`), with strict stack matching and single-root enforcement.
  - Full namespace prefix scoping (`xmlns="..."`, `xmlns:p="..."`), shadowing, unbinding (`xmlns=""`), built-in `xml:` namespace, and expanded-name attribute uniqueness checks.
  - Predefined entity references (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`) and decimal/hex character references (`&#NNN;`, `&#xHHH;`) with full Unicode scalar and XML 1.0 `Char` validation.

## Usage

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

## Build & Test

Requires Zig `0.17.1` (see `.zigversion`).

```sh
zig fmt --check build.zig build.zig.zon src
zig build test -j2
zig build test -Doptimize=ReleaseSafe -j2
```

## License

MIT — see [LICENSE](LICENSE).
