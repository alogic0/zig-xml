const std = @import("std");
const xml = @import("xml");

fn drainAll(allocator: std.mem.Allocator, input: []const u8, options: xml.Options) xml.Error!usize {
    var parser = xml.Parser.init(allocator, input, options);
    defer parser.deinit();
    var count: usize = 0;
    while (try parser.next()) |ev| {
        switch (ev) {
            .start_element => count += 1,
            .end_element => count += 1,
            .text => count += 1,
        }
    }
    return count;
}

test "zero libc verification" {
    try std.testing.expect(!@import("builtin").link_libc);
}

test "Esendex ArrayOfPhoneReturn with default namespace and escaped carrier names" {
    const allocator = std.testing.allocator;
    const body =
        \\<?xml version="1.0" encoding="utf-8"?>
        \\<ArrayOfPhoneReturn xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
        \\                    xmlns:xsd="http://www.w3.org/2001/XMLSchema"
        \\                    xmlns="http://ws.cdyne.com/PhoneVerify/query">
        \\  <PhoneReturn>
        \\    <OriginalNumber>2025550100</OriginalNumber>
        \\    <CleanNumber>2025550100</CleanNumber>
        \\    <Valid>true</Valid>
        \\    <Company>A &amp; B &#38; &#x26; C</Company>
        \\    <OCN>002F</OCN>
        \\    <EmptyField/>
        \\  </PhoneReturn>
        \\</ArrayOfPhoneReturn>
    ;

    var parser = xml.Parser.init(allocator, body, .{ .max_depth = 32 });
    defer parser.deinit();

    var company_buf: std.ArrayList(u8) = .empty;
    defer company_buf.deinit(allocator);
    var ocn_buf: std.ArrayList(u8) = .empty;
    defer ocn_buf.deinit(allocator);

    var in_company = false;
    var in_ocn = false;
    var saw_empty_start = false;
    var saw_empty_end = false;
    var root_ns: ?[]const u8 = null;
    var root_ns_buf: std.ArrayList(u8) = .empty;
    defer root_ns_buf.deinit(allocator);

    while (try parser.next()) |ev| switch (ev) {
        .start_element => |el| {
            if (el.depth == 1) {
                try std.testing.expectEqualStrings("ArrayOfPhoneReturn", el.local_name);
                try std.testing.expectEqualStrings("ArrayOfPhoneReturn", el.raw_name);
                try std.testing.expect(el.prefix == null);
                try std.testing.expectEqualStrings("http://ws.cdyne.com/PhoneVerify/query", el.namespace_uri.?);
                try std.testing.expectEqual(@as(usize, 3), el.namespaces.len);
                try std.testing.expectEqual(@as(usize, 0), el.attributes.len);
                try std.testing.expectEqualStrings(
                    "http://www.w3.org/2001/XMLSchema-instance",
                    parser.resolveNamespace("xsi").?,
                );
                try std.testing.expectEqualStrings(
                    "http://ws.cdyne.com/PhoneVerify/query",
                    parser.resolveNamespace(null).?,
                );
                try root_ns_buf.appendSlice(allocator, el.namespace_uri.?);
                root_ns = root_ns_buf.items;
            } else if (el.depth == 3) {
                try std.testing.expectEqualStrings("http://ws.cdyne.com/PhoneVerify/query", el.namespace_uri.?);
                if (std.mem.eql(u8, el.local_name, "Company")) in_company = true;
                if (std.mem.eql(u8, el.local_name, "OCN")) in_ocn = true;
                if (std.mem.eql(u8, el.local_name, "EmptyField")) {
                    try std.testing.expect(el.is_empty);
                    saw_empty_start = true;
                }
            }
        },
        .text => |chunk| {
            if (in_company) try company_buf.appendSlice(allocator, chunk);
            if (in_ocn) try ocn_buf.appendSlice(allocator, chunk);
        },
        .end_element => |el| {
            if (el.depth == 3 and std.mem.eql(u8, el.local_name, "Company")) in_company = false;
            if (el.depth == 3 and std.mem.eql(u8, el.local_name, "OCN")) in_ocn = false;
            if (el.depth == 3 and std.mem.eql(u8, el.local_name, "EmptyField")) {
                try std.testing.expectEqualStrings("http://ws.cdyne.com/PhoneVerify/query", el.namespace_uri.?);
                saw_empty_end = true;
            }
        },
    };

    const decl = parser.xmlDecl().?;
    try std.testing.expectEqualStrings("1.0", decl.version);
    try std.testing.expectEqualStrings("utf-8", decl.encoding.?);
    try std.testing.expect(decl.standalone == null);
    try std.testing.expectEqual(@as(usize, 0), parser.depth());
    try std.testing.expectEqualStrings("A & B & & C", company_buf.items);
    try std.testing.expectEqualStrings("002F", ocn_buf.items);
    try std.testing.expect(saw_empty_start);
    try std.testing.expect(saw_empty_end);
    try std.testing.expectEqualStrings("http://ws.cdyne.com/PhoneVerify/query", root_ns.?);
    // Repeated next() at EOF stays null.
    try std.testing.expect((try parser.next()) == null);
}

test "SOAP envelope with prefixed namespaces, scoping, shadowing, and unbinding" {
    const allocator = std.testing.allocator;
    const doc =
        \\<?xml version="1.0" encoding="UTF-8" standalone="no"?>
        \\<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"
        \\               xmlns="urn:outer&amp;default">
        \\  <soap:Header>
        \\    <auth soap:mustUnderstand="1" plain="yes" xml:lang="en"/>
        \\  </soap:Header>
        \\  <soap:Body>
        \\    <ns:Resp xmlns:ns="urn:resp" xmlns="">
        \\      <unqualified/>
        \\      <soap:Override xmlns:soap="urn:inner&amp;soap" soap:k="v"/>
        \\      <soap:Restored/>
        \\    </ns:Resp>
        \\  </soap:Body>
        \\</soap:Envelope>
    ;

    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    var checked_auth = false;
    var checked_unqualified = false;
    var checked_override = false;
    var checked_override_end = false;
    var checked_restored = false;

    while (try parser.next()) |ev| switch (ev) {
        .start_element => |el| {
            if (std.mem.eql(u8, el.local_name, "auth")) {
                try std.testing.expectEqualStrings("urn:outer&default", el.namespace_uri.?);
                try std.testing.expectEqualStrings("1", el.attrNs("http://schemas.xmlsoap.org/soap/envelope/", "mustUnderstand").?);
                try std.testing.expectEqualStrings("1", el.attr("mustUnderstand").?);
                try std.testing.expectEqualStrings("1", el.attrRaw("soap:mustUnderstand").?);
                // Unprefixed attributes do NOT inherit default namespace.
                try std.testing.expectEqualStrings("yes", el.attrNs(null, "plain").?);
                try std.testing.expect(el.attrNs("urn:outer&default", "plain") == null);
                // Built-in xml: prefix.
                try std.testing.expectEqualStrings("en", el.attrNs(xml.xml_namespace, "lang").?);
                checked_auth = true;
            } else if (std.mem.eql(u8, el.local_name, "unqualified")) {
                // Default namespace was unbound with xmlns="".
                try std.testing.expect(el.namespace_uri == null);
                try std.testing.expect(parser.resolveNamespace(null) == null);
                checked_unqualified = true;
            } else if (std.mem.eql(u8, el.local_name, "Override")) {
                try std.testing.expectEqualStrings("soap", el.prefix.?);
                try std.testing.expectEqualStrings("urn:inner&soap", el.namespace_uri.?);
                try std.testing.expectEqualStrings("v", el.attrNs("urn:inner&soap", "k").?);
                checked_override = true;
            } else if (std.mem.eql(u8, el.local_name, "Restored")) {
                try std.testing.expectEqualStrings("http://schemas.xmlsoap.org/soap/envelope/", el.namespace_uri.?);
                try std.testing.expectEqualStrings("http://schemas.xmlsoap.org/soap/envelope/", parser.resolveNamespace("soap").?);
                checked_restored = true;
            }
        },
        .end_element => |el| {
            if (std.mem.eql(u8, el.local_name, "Override")) {
                // EndElement carries the decoded namespace URI of the element that just closed,
                // while parser.resolveNamespace() already reflects the restored outer scope.
                try std.testing.expectEqualStrings("urn:inner&soap", el.namespace_uri.?);
                try std.testing.expectEqualStrings("http://schemas.xmlsoap.org/soap/envelope/", parser.resolveNamespace("soap").?);
                checked_override_end = true;
            }
        },
        .text => {},
    };

    try std.testing.expect(checked_auth);
    try std.testing.expect(checked_unqualified);
    try std.testing.expect(checked_override);
    try std.testing.expect(checked_override_end);
    try std.testing.expect(checked_restored);
    try std.testing.expectEqual(false, parser.xmlDecl().?.standalone.?);
}

test "UTF-8 BOM, XML decl, processing instructions, comments, and CDATA" {
    const allocator = std.testing.allocator;
    const doc =
        "\xEF\xBB\xBF" ++
        "<?xml version='1.0' encoding='US-ASCII' standalone='yes'?>\r\n" ++
        "<?xml-stylesheet type=\"text/xsl\" href=\"style.xsl\"?>\n" ++
        "<!-- leading comment with - single hyphens -->\n" ++
        "<!---->\n" ++
        "<root>\n" ++
        "  <?target some data ? with ? marks?>\n" ++
        "  <?bare-pi?>\n" ++
        "  <!-- inner comment -->\n" ++
        "  <![CDATA[]]>" ++
        "  <![CDATA[literal <tag> &amp; ]] ] \r\nline2\rline3]]>" ++
        "  <![CDATA[trailing bracket]]]>" ++
        "</root>\n" ++
        "<!-- epilog comment -->\n" ++
        "<?epilog-pi ok?>\n";

    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    var collected: std.ArrayList(u8) = .empty;
    defer collected.deinit(allocator);

    while (try parser.next()) |ev| switch (ev) {
        .text => |t| try collected.appendSlice(allocator, t),
        else => {},
    };

    const decl = parser.xmlDecl().?;
    try std.testing.expectEqualStrings("1.0", decl.version);
    try std.testing.expectEqualStrings("US-ASCII", decl.encoding.?);
    try std.testing.expectEqual(true, decl.standalone.?);
    try std.testing.expect(std.mem.indexOf(u8, collected.items, "literal <tag> &amp; ]] ] \nline2\nline3") != null);
    try std.testing.expect(std.mem.indexOf(u8, collected.items, "trailing bracket]") != null);
}

test "entity and numeric character references in text and attributes" {
    const allocator = std.testing.allocator;
    const doc =
        "<root " ++
        "a=\"&amp;&lt;&gt;&quot;&apos;\" " ++
        "b='&#38;&#x26;&#x1F600;&#65;' " ++
        "c=\"line1\r\nline2\tline3\nline4\" " ++
        "d=\"keep&#13;&#10;&#9;refs\">" ++
        "&lt;tag&gt; &amp; &quot;hi&quot; &apos;ok&apos; &#38; &#x26; &#x00000041; &#128640; ]]&gt; a\r\nb\rc" ++
        "</root>";

    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    const start_ev = (try parser.next()).?;
    const el = start_ev.start_element;
    try std.testing.expectEqualStrings("&<>\"'", el.attr("a").?);
    try std.testing.expectEqualStrings("&&\xF0\x9F\x98\x80A", el.attr("b").?);
    try std.testing.expectEqualStrings("line1 line2 line3 line4", el.attr("c").?);
    try std.testing.expectEqualStrings("keep\r\n\trefs", el.attr("d").?);

    const text_ev = (try parser.next()).?;
    try std.testing.expectEqualStrings(
        "<tag> & \"hi\" 'ok' & & A \xF0\x9F\x9A\x80 ]]> a\nb\nc",
        text_ev.text,
    );

    const end_ev = (try parser.next()).?;
    try std.testing.expectEqualStrings("root", end_ev.end_element.local_name);
    try std.testing.expect((try parser.next()) == null);
}

test "nested and sibling elements with namespace declared after prefixed attribute" {
    const allocator = std.testing.allocator;
    const doc =
        \\<p:root p:id="1" xmlns:p="urn:p">
        \\  <a/><b/><c>text</c>
        \\  <d><e><f/></e></d>
        \\</p:root>
    ;

    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    var starts: usize = 0;
    var ends: usize = 0;
    while (try parser.next()) |ev| switch (ev) {
        .start_element => |el| {
            starts += 1;
            if (starts == 1) {
                try std.testing.expectEqualStrings("urn:p", el.namespace_uri.?);
                try std.testing.expectEqualStrings("1", el.attrNs("urn:p", "id").?);
            }
        },
        .end_element => ends += 1,
        .text => {},
    };
    try std.testing.expectEqual(@as(usize, 7), starts);
    try std.testing.expectEqual(@as(usize, 7), ends);
}

test "Unicode element and attribute names" {
    const allocator = std.testing.allocator;
    const doc = "<\xCE\xB1:\xE6\x97\xA5\xE6\x9C\xAC xmlns:\xCE\xB1=\"urn:unicode\" \xD0\xB8\xD0\xBC\xD1\x8F=\"\xD1\x82\xD0\xB5\xD1\x81\xD1\x82\"/>";
    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    const start = (try parser.next()).?.start_element;
    try std.testing.expectEqualStrings("\xCE\xB1", start.prefix.?);
    try std.testing.expectEqualStrings("\xE6\x97\xA5\xE6\x9C\xAC", start.local_name);
    try std.testing.expectEqualStrings("urn:unicode", start.namespace_uri.?);
    try std.testing.expectEqualStrings("\xD1\x82\xD0\xB5\xD1\x81\xD1\x82", start.attr("\xD0\xB8\xD0\xBC\xD1\x8F").?);
    _ = (try parser.next()).?; // end_element
    try std.testing.expect((try parser.next()) == null);
}

test "non-strict namespace mode allows unbound prefixes" {
    const allocator = std.testing.allocator;
    const doc = "<ns:root ns:attr=\"val\" xmlns:ok=\"urn:ok\" ok:k=\"1\"/>";
    var parser = xml.Parser.init(allocator, doc, .{ .strict_namespaces = false });
    defer parser.deinit();

    const el = (try parser.next()).?.start_element;
    try std.testing.expectEqualStrings("ns", el.prefix.?);
    try std.testing.expectEqualStrings("root", el.local_name);
    try std.testing.expect(el.namespace_uri == null);
    try std.testing.expectEqualStrings("val", el.attr("attr").?);
    try std.testing.expectEqualStrings("1", el.attrNs("urn:ok", "k").?);
    _ = (try parser.next()).?;
    try std.testing.expect((try parser.next()) == null);
}

test "XXE and DTD rejection: DOCTYPE and ENTITY case-insensitive" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<!DOCTYPE foo><root/>", .{}));
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<!doctype foo><root/>", .{}));
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<!DoCtYpE><root/>", .{}));
    try std.testing.expectError(
        error.DoctypeNotAllowed,
        drainAll(a, "<?xml version=\"1.0\"?><!DOCTYPE r [<!ENTITY lol \"lol\">]><r>&lol;</r>", .{}),
    );
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<root><!DOCTYPE x></root>", .{}));
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<root/><!doctype x>", .{}));

    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<!ENTITY a \"b\"><root/>", .{}));
    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<!entity a \"b\"><root/>", .{}));
    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<!EnTiTy><root/>", .{}));
    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<root><!ENTITY x \"y\"></root>", .{}));
    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<root/><!entity x \"y\">", .{}));
    try std.testing.expectError(error.UnsupportedDeclaration, drainAll(a, "<!ELEMENT root EMPTY><root/>", .{}));
}

test "NUL byte and illegal XML 1.0 control character rejection" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.NullByte, drainAll(a, "<root>\x00</root>", .{}));
    try std.testing.expectError(error.NullByte, drainAll(a, "\x00<root/>", .{}));
    try std.testing.expectError(error.NullByte, drainAll(a, "<root/><!-- \x00 -->", .{}));
    try std.testing.expectError(error.NullByte, drainAll(a, "<root><![CDATA[\x00]]></root>", .{}));

    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\x01</root>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\x0B</root>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\x0C</root>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\x1F</root>", .{}));
    // UTF-8 encoding of U+FFFE and U+FFFF (illegal XML 1.0 Chars).
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\xEF\xBF\xBE</root>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root>\xEF\xBF\xBF</root>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<root><!-- \x07 --></root>", .{}));
}

test "invalid UTF-8 rejection" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root>\xFF</root>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root>\xC0\xAF</root>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root>\xED\xA0\x80</root>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root>\xE2\x82</root>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root a=\"\x80\"/>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root><!-- \xFE --></root>", .{}));
    try std.testing.expectError(error.InvalidUtf8, drainAll(a, "<root><![CDATA[\xFF]]></root>", .{}));
}

test "invalid character and entity reference rejection" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.UnknownEntity, drainAll(a, "<r>&nbsp;</r>", .{}));
    try std.testing.expectError(error.UnknownEntity, drainAll(a, "<r>&foo;</r>", .{}));
    try std.testing.expectError(error.UnknownEntity, drainAll(a, "<r>&AMP;</r>", .{}));
    try std.testing.expectError(error.InvalidEntityReference, drainAll(a, "<r>&;</r>", .{}));
    try std.testing.expectError(error.InvalidEntityReference, drainAll(a, "<r>&amp</r>", .{}));
    try std.testing.expectError(error.InvalidEntityReference, drainAll(a, "<r>a & b</r>", .{}));
    try std.testing.expectError(error.InvalidEntityReference, drainAll(a, "<r a=\"&amp\"/>", .{}));

    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#x;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#X26;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#0;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#x0;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#1;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#x1F;</r>", .{}));
    // Surrogates
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#55296;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#xD800;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#xDFFF;</r>", .{}));
    // Non-characters & out-of-range
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#xFFFE;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#xFFFF;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#x110000;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#999999999999999999999999;</r>", .{}));
    try std.testing.expectError(error.InvalidCharacterReference, drainAll(a, "<r>&#xFFFFFFFFFFFFFFFF;</r>", .{}));
}

test "structural errors: mismatched, unclosed, multiple roots, trailing content, empty" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.EmptyDocument, drainAll(a, "", .{}));
    try std.testing.expectError(error.EmptyDocument, drainAll(a, "   \r\n\t <!-- comment --> ", .{}));
    try std.testing.expectError(error.UnexpectedContent, drainAll(a, "hello<root/>", .{}));
    try std.testing.expectError(error.UnexpectedContent, drainAll(a, "<![CDATA[hi]]><root/>", .{}));
    try std.testing.expectError(error.UnexpectedEndTag, drainAll(a, "</root>", .{}));
    try std.testing.expectError(error.UnclosedElement, drainAll(a, "<root>", .{}));
    try std.testing.expectError(error.UnclosedElement, drainAll(a, "<root><child></child>", .{}));
    try std.testing.expectError(error.UnclosedElement, drainAll(a, "<root>hello", .{}));
    try std.testing.expectError(error.MismatchedEndTag, drainAll(a, "<root></other>", .{}));
    try std.testing.expectError(error.MismatchedEndTag, drainAll(a, "<root><a></b></root>", .{}));
    // Prefix must match verbatim in end tag even when bound to the same namespace URI.
    try std.testing.expectError(
        error.MismatchedEndTag,
        drainAll(a, "<a:x xmlns:a=\"urn:1\" xmlns:b=\"urn:1\"></b:x>", .{}),
    );
    try std.testing.expectError(error.MultipleRootElements, drainAll(a, "<a/><b/>", .{}));
    try std.testing.expectError(error.TrailingContent, drainAll(a, "<a/>garbage", .{}));
    try std.testing.expectError(error.TrailingContent, drainAll(a, "<a/><![CDATA[x]]>", .{}));
    try std.testing.expectError(error.UnexpectedEndTag, drainAll(a, "<a/></a>", .{}));
    try std.testing.expectError(error.InvalidTag, drainAll(a, "<a]]>b</a>", .{}));
    try std.testing.expectError(error.InvalidCharacterData, drainAll(a, "<a>]]>b</a>", .{}));
    try std.testing.expectError(error.InvalidCharacterData, drainAll(a, "<a>x]]>y</a>", .{}));
    try std.testing.expectError(error.InvalidCharacterData, drainAll(a, "<a>&amp;x]]>y</a>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "<>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "< a/>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "<a></ a>", .{}));
    try std.testing.expectError(error.InvalidTag, drainAll(a, "<a / >", .{}));
    try std.testing.expectError(error.InvalidTag, drainAll(a, "<a></a extra>", .{}));
    try std.testing.expectError(error.UnexpectedEof, drainAll(a, "<", .{}));
    try std.testing.expectError(error.UnexpectedEof, drainAll(a, "<a", .{}));
    try std.testing.expectError(error.UnexpectedEof, drainAll(a, "<a></a", .{}));
    // Whitespace before '>' in end tag is valid per XML 1.0 ETag production.
    _ = try drainAll(a, "<a></a \t\n>", .{});
}

test "attribute, comment, CDATA, PI, and XML declaration errors" {
    const a = std.testing.allocator;
    // Duplicate attributes (raw and expanded namespace)
    try std.testing.expectError(error.DuplicateAttribute, drainAll(a, "<a x=\"1\" x=\"2\"/>", .{}));
    try std.testing.expectError(error.DuplicateAttribute, drainAll(a, "<a xmlns=\"urn:1\" xmlns=\"urn:2\"/>", .{}));
    try std.testing.expectError(
        error.DuplicateAttribute,
        drainAll(a, "<a xmlns:p=\"urn:1\" xmlns:q=\"urn:1\" p:x=\"1\" q:x=\"2\"/>", .{}),
    );
    // Attribute syntax
    try std.testing.expectError(error.InvalidTag, drainAll(a, "<a x=\"1\"y=\"2\"/>", .{}));
    try std.testing.expectError(error.InvalidAttribute, drainAll(a, "<a x=\"a<b\"/>", .{}));
    try std.testing.expectError(error.InvalidAttribute, drainAll(a, "<a x=1/>", .{}));
    try std.testing.expectError(error.UnexpectedEof, drainAll(a, "<a x=\"unterminated/>", .{}));

    // Comment syntax
    try std.testing.expectError(error.InvalidComment, drainAll(a, "<!-- a -- b --><r/>", .{}));
    try std.testing.expectError(error.InvalidComment, drainAll(a, "<!-- a ---><r/>", .{}));
    try std.testing.expectError(error.InvalidComment, drainAll(a, "<!-----><r/>", .{}));
    try std.testing.expectError(error.UnterminatedComment, drainAll(a, "<!---><r/>", .{}));
    try std.testing.expectError(error.UnterminatedComment, drainAll(a, "<r><!-- open</r>", .{}));

    // CDATA syntax
    try std.testing.expectError(error.UnterminatedCdata, drainAll(a, "<r><![CDATA[abc</r>", .{}));

    // XML decl & PI syntax
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, " <?xml version=\"1.0\"?><r/>", .{}));
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, "<?XML version=\"1.0\"?><r/>", .{}));
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, "<?xml?><r/>", .{}));
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, "<?xml version=\"2.0\"?><r/>", .{}));
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, "<?xml version=\"1.0\" standalone=\"maybe\"?><r/>", .{}));
    try std.testing.expectError(error.InvalidXmlDeclaration, drainAll(a, "<r><?xml version=\"1.0\"?></r>", .{}));
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><r/>", .{}));
    try std.testing.expectError(error.UnterminatedProcessingInstruction, drainAll(a, "<?pi open<r/>", .{}));
    try std.testing.expectError(error.InvalidProcessingInstruction, drainAll(a, "<?pi:ns data?><r/>", .{}));
    try std.testing.expectError(error.InvalidProcessingInstruction, drainAll(a, "<?xml:ns data?><r/>", .{}));
    // Predefined entities work even when max_name_bytes is smaller than 4.
    _ = try drainAll(a, "<a>&quot;&apos;</a>", .{ .max_name_bytes = 3 });
}

test "numeric character reference XML 1.0 boundary codepoints" {
    const a = std.testing.allocator;
    const doc = "<r>&#x9;&#xA;&#xD;&#x20;&#xD7FF;&#xE000;&#xFFFD;&#x10000;&#x10FFFF;</r>";
    var parser = xml.Parser.init(a, doc, .{});
    defer parser.deinit();
    _ = (try parser.next()).?; // start
    const text = (try parser.next()).?.text;
    try std.testing.expect(std.unicode.utf8ValidateSlice(text));
    try std.testing.expectEqual(@as(u8, '\t'), text[0]);
    try std.testing.expectEqual(@as(u8, '\n'), text[1]);
    try std.testing.expectEqual(@as(u8, '\r'), text[2]);
    try std.testing.expectEqual(@as(u8, ' '), text[3]);
    _ = (try parser.next()).?; // end
    try std.testing.expect((try parser.next()) == null);
}

test "nested decoded namespace URIs preserve EndElement lifetime and reclaim memory across siblings" {
    const a = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(a);
    try buf.appendSlice(a, "<root xmlns=\"urn:root&amp;0\">");
    for (0..200) |_| {
        try buf.appendSlice(a, "<item xmlns=\"urn:item&amp;1\"><sub xmlns=\"urn:sub&amp;2\"/></item>");
    }
    try buf.appendSlice(a, "</root>");

    var parser = xml.Parser.init(a, buf.items, .{});
    defer parser.deinit();

    var sub_ends: usize = 0;
    var item_ends: usize = 0;
    var root_ended = false;
    while (try parser.next()) |ev| switch (ev) {
        .end_element => |el| {
            if (std.mem.eql(u8, el.local_name, "sub")) {
                try std.testing.expectEqualStrings("urn:sub&2", el.namespace_uri.?);
                try std.testing.expectEqualStrings("urn:item&1", parser.resolveNamespace(null).?);
                sub_ends += 1;
            } else if (std.mem.eql(u8, el.local_name, "item")) {
                try std.testing.expectEqualStrings("urn:item&1", el.namespace_uri.?);
                try std.testing.expectEqualStrings("urn:root&0", parser.resolveNamespace(null).?);
                item_ends += 1;
            } else if (std.mem.eql(u8, el.local_name, "root")) {
                try std.testing.expectEqualStrings("urn:root&0", el.namespace_uri.?);
                try std.testing.expect(parser.resolveNamespace(null) == null);
                root_ended = true;
            }
        },
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 200), sub_ends);
    try std.testing.expectEqual(@as(usize, 200), item_ends);
    try std.testing.expect(root_ended);
}

test "strict namespace errors" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.UnboundNamespacePrefix, drainAll(a, "<p:root/>", .{}));
    try std.testing.expectError(error.UnboundNamespacePrefix, drainAll(a, "<root p:attr=\"1\"/>", .{}));
    try std.testing.expectError(error.EmptyNamespaceUri, drainAll(a, "<root xmlns:p=\"\"/>", .{}));
    try std.testing.expectError(error.ReservedNamespacePrefix, drainAll(a, "<root xmlns:xmlns=\"urn:x\"/>", .{}));
    try std.testing.expectError(error.ReservedNamespacePrefix, drainAll(a, "<root xmlns:xml=\"urn:wrong\"/>", .{}));
    try std.testing.expectError(error.ReservedNamespacePrefix, drainAll(a, "<xmlns:root/>", .{}));
    try std.testing.expectError(
        error.ReservedNamespaceUri,
        drainAll(a, "<root xmlns:p=\"http://www.w3.org/XML/1998/namespace\"/>", .{}),
    );
    try std.testing.expectError(
        error.ReservedNamespaceUri,
        drainAll(a, "<root xmlns=\"http://www.w3.org/2000/xmlns/\"/>", .{}),
    );
    try std.testing.expectError(error.InvalidName, drainAll(a, "<:root/>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "<root:/>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "<a:b:c/>", .{}));
    try std.testing.expectError(error.InvalidName, drainAll(a, "<a:1 xmlns:a=\"urn:1\"/>", .{}));
}

test "configurable limits: max_input_bytes, max_depth, max_attributes, max_name_bytes" {
    const a = std.testing.allocator;

    // max_input_bytes
    _ = try drainAll(a, "<a/>", .{ .max_input_bytes = 4 });
    try std.testing.expectError(error.InputTooLarge, drainAll(a, "<ab/>", .{ .max_input_bytes = 4 }));

    // max_depth
    _ = try drainAll(a, "<a><b><c/></b></a>", .{ .max_depth = 3 });
    try std.testing.expectError(error.MaxDepthExceeded, drainAll(a, "<a><b><c><d/></c></b></a>", .{ .max_depth = 3 }));
    try std.testing.expectError(error.MaxDepthExceeded, drainAll(a, "<a/>", .{ .max_depth = 0 }));

    // max_attributes (includes xmlns declarations)
    _ = try drainAll(a, "<a x=\"1\" y=\"2\"/>", .{ .max_attributes = 2 });
    try std.testing.expectError(error.TooManyAttributes, drainAll(a, "<a x=\"1\" y=\"2\" z=\"3\"/>", .{ .max_attributes = 2 }));
    try std.testing.expectError(
        error.TooManyAttributes,
        drainAll(a, "<a xmlns=\"urn:1\" xmlns:p=\"urn:2\" x=\"1\"/>", .{ .max_attributes = 2 }),
    );
    _ = try drainAll(a, "<a/>", .{ .max_attributes = 0 });
    try std.testing.expectError(error.TooManyAttributes, drainAll(a, "<a x=\"1\"/>", .{ .max_attributes = 0 }));

    // max_name_bytes
    _ = try drainAll(a, "<abc/>", .{ .max_name_bytes = 3 });
    try std.testing.expectError(error.NameTooLong, drainAll(a, "<abcd/>", .{ .max_name_bytes = 3 }));
    try std.testing.expectError(error.NameTooLong, drainAll(a, "<a abcd=\"1\"/>", .{ .max_name_bytes = 3 }));
    try std.testing.expectError(error.NameTooLong, drainAll(a, "<?abcd?><a/>", .{ .max_name_bytes = 3 }));
}

test "sticky error on subsequent next() calls" {
    var parser = xml.Parser.init(std.testing.allocator, "<root></wrong>", .{});
    defer parser.deinit();

    _ = (try parser.next()).?; // start root
    try std.testing.expectError(error.MismatchedEndTag, parser.next());
    try std.testing.expectError(error.MismatchedEndTag, parser.next());
}

fn parseUnderFailingAllocator(allocator: std.mem.Allocator) !void {
    const doc =
        \\<?xml version="1.0" encoding="utf-8"?>
        \\<soap:Envelope xmlns:soap="urn:soap&amp;env" xmlns="urn:default&amp;ns">
        \\  <soap:Body>
        \\    <Item id="1&amp;2" soap:flag="a&#10;b">Hello &amp; &#x1F600; <![CDATA[world\r\n!]]></Item>
        \\    <Empty xmlns="urn:inner&amp;empty"/>
        \\  </soap:Body>
        \\</soap:Envelope>
    ;
    var parser = xml.Parser.init(allocator, doc, .{});
    defer parser.deinit();

    var text_bytes: usize = 0;
    while (try parser.next()) |ev| switch (ev) {
        .start_element => |el| {
            for (el.attributes) |attr| text_bytes += attr.value.len;
            for (el.namespaces) |ns| text_bytes += ns.uri.len;
        },
        .end_element => |el| {
            if (el.namespace_uri) |u| text_bytes += u.len;
        },
        .text => |t| text_bytes += t.len,
    };
    try std.testing.expect(text_bytes > 0);
}

test "OOM safety with std.testing.checkAllAllocationFailures" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parseUnderFailingAllocator,
        .{},
    );
}

test "explicit FailingAllocator check at every allocation index" {
    var fail_index: usize = 0;
    while (fail_index < 64) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{
            .fail_index = fail_index,
        });
        parseUnderFailingAllocator(failing.allocator()) catch |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
            continue;
        };
        break;
    }
    try std.testing.expect(fail_index > 0 and fail_index < 64);
}
