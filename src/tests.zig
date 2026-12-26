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
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version=\"1.0\" encoding=\"Shift_JIS\"?><r/>", .{}));
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version=\"1.0\" encoding=\"Windows-1252\"?><r/>", .{}));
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

fn encodeUtf16WithBom(
    allocator: std.mem.Allocator,
    utf8: []const u8,
    endian: std.builtin.Endian,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var bom: [2]u8 = undefined;
    std.mem.writeInt(u16, &bom, 0xFEFF, endian);
    try out.appendSlice(allocator, &bom);

    var it = (try std.unicode.Utf8View.init(utf8)).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x10000) {
            var unit: [2]u8 = undefined;
            std.mem.writeInt(u16, &unit, @intCast(cp), endian);
            try out.appendSlice(allocator, &unit);
        } else {
            const v = cp - 0x10000;
            const hi: u16 = @intCast(0xD800 | (v >> 10));
            const lo: u16 = @intCast(0xDC00 | (v & 0x3FF));
            var pair: [4]u8 = undefined;
            std.mem.writeInt(u16, pair[0..2], hi, endian);
            std.mem.writeInt(u16, pair[2..4], lo, endian);
            try out.appendSlice(allocator, &pair);
        }
    }
    return out.toOwnedSlice(allocator);
}

fn collectText(allocator: std.mem.Allocator, input: []const u8, options: xml.Options) xml.Error![]u8 {
    var parser = xml.Parser.init(allocator, input, options);
    defer parser.deinit();

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    while (try parser.next()) |ev| switch (ev) {
        .text => |chunk| try out.appendSlice(allocator, chunk),
        else => {},
    };
    return out.toOwnedSlice(allocator);
}

test "US-ASCII and ASCII strict 7-bit enforcement" {
    const a = std.testing.allocator;

    // Valid pure ASCII with numeric character references > 0x7F.
    for ([_][]const u8{ "US-ASCII", "us-ascii", "ASCII", "ascii" }) |enc| {
        const doc = try std.fmt.allocPrint(
            a,
            "<?xml version='1.0' encoding='{s}'?><root a='&#x20AC;'>hello &#233; &#x1F600;</root>",
            .{enc},
        );
        defer a.free(doc);

        var parser = xml.Parser.init(a, doc, .{});
        defer parser.deinit();
        const start = (try parser.next()).?.start_element;
        try std.testing.expectEqualStrings("\xE2\x82\xAC", start.attr("a").?);
        const text = (try parser.next()).?.text;
        try std.testing.expectEqualStrings("hello \xC3\xA9 \xF0\x9F\x98\x80", text);
        _ = (try parser.next()).?;
        try std.testing.expect((try parser.next()) == null);
        try std.testing.expectEqualStrings(enc, parser.xmlDecl().?.encoding.?);
    }

    // Raw bytes >= 0x80 rejected everywhere after encoding resolution (even valid UTF-8).
    const invalid_ascii = [_][]const u8{
        "<?xml version='1.0' encoding='US-ASCII'?><r>\x80</r>",
        "<?xml version='1.0' encoding='ASCII'?><r>\xC3\xA9</r>",
        "<?xml version='1.0' encoding='US-ASCII'?><r a='\xC3\xA9'/>",
        "<?xml version='1.0' encoding='US-ASCII'?><!-- \x80 --><r/>",
        "<?xml version='1.0' encoding='US-ASCII'?><r><![CDATA[\x80]]></r>",
        "<?xml version='1.0' encoding='US-ASCII'?><?pi \x80?><r/>",
        "<?xml version='1.0' encoding='US-ASCII'?><\xC3\xA9/>",
        "<?xml version='1.0' encoding='US-ASCII'?><r/>\x80",
        "<?xml version='1.0' encoding='US-ASCII'?>\x80<r/>",
        "\xEF\xBB\xBF<?xml version='1.0' encoding='US-ASCII'?><r>\xC3\xA9</r>",
    };
    for (invalid_ascii) |doc| {
        try std.testing.expectError(error.InvalidCharacter, drainAll(a, doc, .{}));
    }

    // Empty body after US-ASCII declaration.
    try std.testing.expectError(error.EmptyDocument, drainAll(a, "<?xml version='1.0' encoding='US-ASCII'?>", .{}));
}

test "ISO-8859-1 built-in encoding support and validation" {
    const a = std.testing.allocator;

    const doc =
        "<?xml version=\"1.0\" encoding=\"ISO-8859-1\" standalone=\"no\"?>" ++
        "<caf\xE9 attr=\"na\xEFve\">\x80\xA3\xE9\xFF &amp; &#x20AC;</caf\xE9>";

    var parser = xml.Parser.init(a, doc, .{});
    defer parser.deinit();

    const start = (try parser.next()).?.start_element;
    try std.testing.expectEqualStrings("caf\xC3\xA9", start.local_name);
    try std.testing.expectEqualStrings("na\xC3\xAFve", start.attr("attr").?);
    const text = (try parser.next()).?.text;
    try std.testing.expectEqualStrings("\xC2\x80\xC2\xA3\xC3\xA9\xC3\xBF & \xE2\x82\xAC", text);
    const end = (try parser.next()).?.end_element;
    try std.testing.expectEqualStrings("caf\xC3\xA9", end.local_name);
    try std.testing.expect((try parser.next()) == null);

    // xmlDecl slices remain valid for Parser lifetime.
    const decl = parser.xmlDecl().?;
    try std.testing.expectEqualStrings("1.0", decl.version);
    try std.testing.expectEqualStrings("ISO-8859-1", decl.encoding.?);
    try std.testing.expectEqual(false, decl.standalone.?);

    // Case-insensitive encoding name.
    const lower = try collectText(a, "<?xml version='1.0' encoding='iso-8859-1'?><r>\xE9</r>", .{});
    defer a.free(lower);
    try std.testing.expectEqualStrings("\xC3\xA9", lower);

    // Reject NUL, illegal XML 1.0 control bytes, DOCTYPE, ENTITY, and empty body.
    try std.testing.expectError(error.NullByte, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><r>\x00</r>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><r>\x01</r>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><r>\x0B</r>", .{}));
    try std.testing.expectError(error.InvalidCharacter, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><r>\x1F</r>", .{}));
    try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><!DOCTYPE r><r/>", .{}));
    try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><!ENTITY a 'b'><r/>", .{}));
    try std.testing.expectError(error.EmptyDocument, drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?>", .{}));

    // max_input_bytes bounds expanded UTF-8 output (raw len 100 <= 100, transcoded rest 107 > 100).
    const expanded = "<?xml version='1.0' encoding='ISO-8859-1'?><r>" ++ @as([50]u8, @splat(0xE9)) ++ "</r>";
    try std.testing.expectEqual(@as(usize, 100), expanded.len);
    try std.testing.expectError(error.InputTooLarge, drainAll(a, expanded, .{ .max_input_bytes = 100 }));
    _ = try drainAll(a, expanded, .{ .max_input_bytes = 107 });
}

test "UTF-16LE and UTF-16BE with BOM, surrogate pairs, declaration validation, and errors" {
    const a = std.testing.allocator;

    const endians = [_]std.builtin.Endian{ .little, .big };
    for (endians) |endian| {
        const matching_enc = if (endian == .little) "UTF-16LE" else "UTF-16BE";
        const wrong_enc = if (endian == .little) "UTF-16BE" else "UTF-16LE";

        // 1. Valid XML with explicit UTF-16 declaration, BMP, and supplementary surrogate pairs.
        const utf8_doc =
            "<?xml version=\"1.0\" encoding=\"UTF-16\" standalone=\"yes\"?>" ++
            "<r a=\"caf\xC3\xA9\">hello \xE2\x82\xAC \xF0\x90\x80\x80 \xF0\x9F\x98\x80 \xF4\x8F\xBF\xBF &amp;</r>";
        const encoded = try encodeUtf16WithBom(a, utf8_doc, endian);
        defer a.free(encoded);

        var parser = xml.Parser.init(a, encoded, .{});
        defer parser.deinit();

        const start = (try parser.next()).?.start_element;
        try std.testing.expectEqualStrings("caf\xC3\xA9", start.attr("a").?);
        const text = (try parser.next()).?.text;
        try std.testing.expectEqualStrings("hello \xE2\x82\xAC \xF0\x90\x80\x80 \xF0\x9F\x98\x80 \xF4\x8F\xBF\xBF &", text);
        _ = (try parser.next()).?;
        try std.testing.expect((try parser.next()) == null);
        const decl = parser.xmlDecl().?;
        try std.testing.expectEqualStrings("1.0", decl.version);
        try std.testing.expectEqualStrings("UTF-16", decl.encoding.?);
        try std.testing.expectEqual(true, decl.standalone.?);

        // 2. Explicit matching UTF-16LE / UTF-16BE declaration.
        const matching_utf8 = try std.fmt.allocPrint(a, "<?xml version='1.0' encoding='{s}'?><ok>yes</ok>", .{matching_enc});
        defer a.free(matching_utf8);
        const matching_buf = try encodeUtf16WithBom(a, matching_utf8, endian);
        defer a.free(matching_buf);
        const matching_text = try collectText(a, matching_buf, .{});
        defer a.free(matching_text);
        try std.testing.expectEqualStrings("yes", matching_text);

        // 3. No XML declaration and XML declaration without encoding attribute both succeed.
        const no_decl = try encodeUtf16WithBom(a, "<r>plain</r>", endian);
        defer a.free(no_decl);
        const no_decl_text = try collectText(a, no_decl, .{});
        defer a.free(no_decl_text);
        try std.testing.expectEqualStrings("plain", no_decl_text);

        const no_enc_decl = try encodeUtf16WithBom(a, "<?xml version='1.0'?><r>ok</r>", endian);
        defer a.free(no_enc_decl);
        const no_enc_text = try collectText(a, no_enc_decl, .{});
        defer a.free(no_enc_text);
        try std.testing.expectEqualStrings("ok", no_enc_text);

        // 4. Conflicting encoding declarations must fail with error.UnsupportedEncoding.
        for ([_][]const u8{ wrong_enc, "UTF-8", "US-ASCII", "ISO-8859-1", "windows-1252" }) |bad_enc| {
            const conflict_utf8 = try std.fmt.allocPrint(a, "<?xml version='1.0' encoding='{s}'?><r/>", .{bad_enc});
            defer a.free(conflict_utf8);
            const conflict_buf = try encodeUtf16WithBom(a, conflict_utf8, endian);
            defer a.free(conflict_buf);
            try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, conflict_buf, .{}));
        }

        // 5. DOCTYPE and ENTITY rejection works on transcoded UTF-16.
        const dtd = try encodeUtf16WithBom(a, "<?xml version='1.0' encoding='UTF-16'?><!DOCTYPE r><r/>", endian);
        defer a.free(dtd);
        try std.testing.expectError(error.DoctypeNotAllowed, drainAll(a, dtd, .{}));

        const ent = try encodeUtf16WithBom(a, "<!ENTITY a 'b'><r/>", endian);
        defer a.free(ent);
        try std.testing.expectError(error.EntityDeclarationNotAllowed, drainAll(a, ent, .{}));

        // 6. Odd trailing byte rejected.
        var odd = try a.alloc(u8, no_decl.len + 1);
        defer a.free(odd);
        @memcpy(odd[0..no_decl.len], no_decl);
        odd[no_decl.len] = 0x20;
        try std.testing.expectError(error.InvalidCharacter, drainAll(a, odd, .{}));

        // 7. BOM alone -> EmptyDocument.
        var bom_only: [2]u8 = undefined;
        std.mem.writeInt(u16, &bom_only, 0xFEFF, endian);
        try std.testing.expectError(error.EmptyDocument, drainAll(a, &bom_only, .{}));

        // 8. U+0000 -> NullByte.
        var with_nul: [4]u8 = undefined;
        std.mem.writeInt(u16, with_nul[0..2], 0xFEFF, endian);
        std.mem.writeInt(u16, with_nul[2..4], 0x0000, endian);
        try std.testing.expectError(error.NullByte, drainAll(a, &with_nul, .{}));

        // 9. Illegal XML 1.0 Chars and unpaired surrogates -> InvalidCharacter.
        const bad_units = [_][]const u16{
            &.{ 0xFEFF, 0x0001 },
            &.{ 0xFEFF, 0x001F },
            &.{ 0xFEFF, 0xFFFE },
            &.{ 0xFEFF, 0xFFFF },
            &.{ 0xFEFF, 0xD800 }, // lone high surrogate at EOF
            &.{ 0xFEFF, 0xD800, 0x0041 }, // high surrogate followed by non-low
            &.{ 0xFEFF, 0xDC00 }, // lone low surrogate
            &.{ 0xFEFF, 0xDFFF, 0xD800 }, // reversed surrogates
        };
        for (bad_units) |units| {
            const raw = try a.alloc(u8, units.len * 2);
            defer a.free(raw);
            for (units, 0..) |u, idx| {
                std.mem.writeInt(u16, raw[idx * 2 ..][0..2], u, endian);
            }
            try std.testing.expectError(error.InvalidCharacter, drainAll(a, raw, .{}));
        }

        // 10. max_input_bytes bounds expanded UTF-8 output (e.g. U+20AC expands 2 -> 3 bytes).
        const euro_utf8 = "<r>" ++ ("\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++
            "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC" ++ "\xE2\x82\xAC") ++ "</r>";
        const euro_doc = try encodeUtf16WithBom(a, euro_utf8, endian);
        defer a.free(euro_doc);
        // Raw length is 2 + (3 + 10 + 4) * 2 = 36; UTF-8 length is 3 + 30 + 4 = 37.
        try std.testing.expectEqual(@as(usize, 36), euro_doc.len);
        try std.testing.expectError(error.InputTooLarge, drainAll(a, euro_doc, .{ .max_input_bytes = 36 }));
        _ = try drainAll(a, euro_doc, .{ .max_input_bytes = 37 });
    }

    // 8-bit input without UTF-16 BOM declaring UTF-16* must fail with error.UnsupportedEncoding.
    for ([_][]const u8{ "UTF-16", "utf-16", "UTF-16LE", "UTF-16BE" }) |enc| {
        const doc = try std.fmt.allocPrint(a, "<?xml version='1.0' encoding='{s}'?><r/>", .{enc});
        defer a.free(doc);
        try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, doc, .{}));
    }
    try std.testing.expectError(
        error.UnsupportedEncoding,
        drainAll(a, "\xEF\xBB\xBF<?xml version='1.0' encoding='UTF-16'?><r/>", .{}),
    );
}

fn makeSyntheticSingleByteMap() [256]i32 {
    var map: [256]i32 = undefined;
    for (0..128) |i| map[i] = @intCast(i);
    for (128..256) |i| map[i] = @intCast(i);
    map[0x7E] = -1; // '~' unmapped (allowed since '~' is not XML syntax ASCII)
    map[0x80] = 0x20AC; // Euro sign
    map[0x81] = -1; // unmapped byte
    map[0x82] = 0x0000; // NUL codepoint (invalid XML char)
    map[0x83] = 0xD800; // surrogate (invalid XML char)
    map[0x84] = 0xFFFE; // non-character (invalid XML char)
    map[0x85] = 0x110000; // out of Unicode range
    map[0x86] = 0x0007; // illegal control char
    map[0x90] = 0x041F; // Cyrillic Pe
    map[0x91] = 0x0440; // Cyrillic er
    return map;
}

const synthetic_map = makeSyntheticSingleByteMap();

const incompatible_lt_map = blk: {
    var map = makeSyntheticSingleByteMap();
    map['<'] = 'X';
    break :blk map;
};

const incompatible_high_smuggle_map = blk: {
    var map = makeSyntheticSingleByteMap();
    map[0xA0] = '<';
    break :blk map;
};

const incompatible_low_smuggle_map = blk: {
    var map = makeSyntheticSingleByteMap();
    map['~'] = '<';
    break :blk map;
};

const ResolverCtx = struct {
    calls: usize = 0,
    last_name: []const u8 = "",
};

fn testEncodingResolve(ctx_opaque: ?*const anyopaque, encoding_name: []const u8) xml.EncodingResolution {
    if (ctx_opaque) |ptr| {
        const ctx: *ResolverCtx = @ptrCast(@alignCast(@constCast(ptr)));
        ctx.calls += 1;
        ctx.last_name = encoding_name;
    }
    if (std.ascii.eqlIgnoreCase(encoding_name, "x-synthetic")) {
        return .{ .single_byte = &synthetic_map };
    }
    if (std.ascii.eqlIgnoreCase(encoding_name, "x-bad-lt")) {
        return .{ .single_byte = &incompatible_lt_map };
    }
    if (std.ascii.eqlIgnoreCase(encoding_name, "x-bad-high")) {
        return .{ .single_byte = &incompatible_high_smuggle_map };
    }
    if (std.ascii.eqlIgnoreCase(encoding_name, "x-bad-low")) {
        return .{ .single_byte = &incompatible_low_smuggle_map };
    }
    if (std.ascii.eqlIgnoreCase(encoding_name, "x-multibyte")) {
        return .unsupported;
    }
    return .unknown;
}

test "pluggable EncodingResolver: custom single-byte, unknown, unsupported, and ASCII-compatibility" {
    const a = std.testing.allocator;

    var ctx: ResolverCtx = .{};
    const opts: xml.Options = .{
        .encoding_resolver = .{
            .context = &ctx,
            .resolve = testEncodingResolve,
        },
    };

    // Valid custom single-byte encoding with context verification.
    const doc = "<?xml version='1.0' encoding='X-Synthetic'?><r a='\x80'>\x90\x91 \x80 \xE9</r>";
    var parser = xml.Parser.init(a, doc, opts);
    defer parser.deinit();

    const start = (try parser.next()).?.start_element;
    try std.testing.expectEqualStrings("\xE2\x82\xAC", start.attr("a").?);
    const text = (try parser.next()).?.text;
    try std.testing.expectEqualStrings("\xD0\x9F\xD1\x80 \xE2\x82\xAC \xC3\xA9", text);
    _ = (try parser.next()).?;
    try std.testing.expect((try parser.next()) == null);
    try std.testing.expectEqual(@as(usize, 1), ctx.calls);
    try std.testing.expectEqualStrings("X-Synthetic", ctx.last_name);
    try std.testing.expectEqualStrings("X-Synthetic", parser.xmlDecl().?.encoding.?);

    // Without encoding_resolver, custom encoding returns UnsupportedEncoding.
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, doc, .{}));

    // Built-in encodings do NOT invoke the custom resolver (even UTF-16 conflict without BOM).
    ctx.calls = 0;
    _ = try drainAll(a, "<?xml version='1.0' encoding='UTF-8'?><r/>", opts);
    _ = try drainAll(a, "<?xml version='1.0' encoding='US-ASCII'?><r/>", opts);
    _ = try drainAll(a, "<?xml version='1.0' encoding='ISO-8859-1'?><r/>", opts);
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version='1.0' encoding='UTF-16'?><r/>", opts));
    try std.testing.expectEqual(@as(usize, 0), ctx.calls);

    // Invalid XMLDecl syntax fails BEFORE invoking resolver.
    try std.testing.expectError(
        error.InvalidXmlDeclaration,
        drainAll(a, "<?xml version='1.0' encoding='not-a-codec' extra='1'?><r/>", opts),
    );
    try std.testing.expectError(
        error.InvalidXmlDeclaration,
        drainAll(a, "<?xml version='1.0' encoding='123bad'?><r/>", opts),
    );
    try std.testing.expectEqual(@as(usize, 0), ctx.calls);

    // .unknown -> UnknownEncoding, .unsupported -> UnsupportedEncoding.
    try std.testing.expectError(error.UnknownEncoding, drainAll(a, "<?xml version='1.0' encoding='no-such-enc'?><r/>", opts));
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version='1.0' encoding='x-multibyte'?><r/>", opts));

    // ASCII-incompatible single-byte tables rejected with UnsupportedEncoding.
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version='1.0' encoding='x-bad-lt'?><r/>", opts));
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version='1.0' encoding='x-bad-high'?><r/>", opts));
    try std.testing.expectError(error.UnsupportedEncoding, drainAll(a, "<?xml version='1.0' encoding='x-bad-low'?><r/>", opts));

    // Unmapped / negative / surrogate / non-XML-Char entries rejected with InvalidCharacter.
    const bad_bytes = [_][]const u8{
        "<?xml version='1.0' encoding='x-synthetic'?><r>~</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x81</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x82</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x83</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x84</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x85</r>",
        "<?xml version='1.0' encoding='x-synthetic'?><r>\x86</r>",
    };
    for (bad_bytes) |bad_doc| {
        try std.testing.expectError(error.InvalidCharacter, drainAll(a, bad_doc, opts));
    }

    // DOCTYPE/ENTITY rejection and max_input_bytes amplification bound on custom single-byte encoding.
    try std.testing.expectError(
        error.DoctypeNotAllowed,
        drainAll(a, "<?xml version='1.0' encoding='x-synthetic'?><!DOCTYPE r><r/>", opts),
    );
    try std.testing.expectError(
        error.EntityDeclarationNotAllowed,
        drainAll(a, "<?xml version='1.0' encoding='x-synthetic'?><!ENTITY x 'y'><r/>", opts),
    );
    const amp_doc = "<?xml version='1.0' encoding='x-synthetic'?><r>" ++ @as([25]u8, @splat(0x80)) ++ "</r>";
    // Raw length is 44 + 3 + 25 + 4 = 76; transcoded rest is 3 + 75 + 4 = 82 > 80.
    var amp_opts = opts;
    amp_opts.max_input_bytes = 80;
    try std.testing.expectError(error.InputTooLarge, drainAll(a, amp_doc, amp_opts));
    amp_opts.max_input_bytes = 82;
    _ = try drainAll(a, amp_doc, amp_opts);
}

const CancelState = struct {
    checks: usize = 0,
    cancel_after: usize = 0,
    vtable: std.Io.VTable = undefined,

    fn init(cancel_after: usize) CancelState {
        var s: CancelState = .{
            .cancel_after = cancel_after,
            .vtable = std.testing.io.vtable.*,
        };
        s.vtable.checkCancel = checkCancelImpl;
        return s;
    }

    fn io(self: *CancelState) std.Io {
        return .{
            .userdata = self,
            .vtable = &self.vtable,
        };
    }

    fn checkCancelImpl(userdata: ?*anyopaque) std.Io.Cancelable!void {
        const self: *CancelState = @ptrCast(@alignCast(userdata.?));
        if (self.checks >= self.cancel_after) return error.Canceled;
        self.checks += 1;
    }
};

test "cooperative cancellation via Options.io during parsing and transcoding" {
    const a = std.testing.allocator;

    // 1. Non-canceling std.testing.io succeeds normally.
    _ = try drainAll(a, "<root>hello</root>", .{ .io = std.testing.io });

    // 2. Immediate cancellation (cancel_after = 0) fails closed and is sticky.
    var immediate = CancelState.init(0);
    var p = xml.Parser.init(a, "<root>hello</root>", .{ .io = immediate.io() });
    defer p.deinit();
    try std.testing.expectError(error.Canceled, p.next());
    try std.testing.expectError(error.Canceled, p.next());

    // 3. Cancellation mid-parsing inside long text (> 256 iterations).
    var long_text: std.ArrayList(u8) = .empty;
    defer long_text.deinit(a);
    try long_text.appendSlice(a, "<root>");
    try long_text.appendNTimes(a, 'a', 4096);
    try long_text.appendSlice(a, "</root>");

    var mid_parse = CancelState.init(2);
    try std.testing.expectError(error.Canceled, drainAll(a, long_text.items, .{ .io = mid_parse.io() }));
    try std.testing.expectEqual(@as(usize, 2), mid_parse.checks);

    // 4. Cancellation mid-transcoding for ISO-8859-1 (> 4096 bytes) with zero leaks.
    var long_latin1: std.ArrayList(u8) = .empty;
    defer long_latin1.deinit(a);
    try long_latin1.appendSlice(a, "<?xml version='1.0' encoding='ISO-8859-1'?><root>");
    try long_latin1.appendNTimes(a, 0xE9, 10000);
    try long_latin1.appendSlice(a, "</root>");

    var mid_latin1 = CancelState.init(2);
    try std.testing.expectError(error.Canceled, drainAll(a, long_latin1.items, .{ .io = mid_latin1.io() }));
    try std.testing.expectEqual(@as(usize, 2), mid_latin1.checks);

    // 5. Cancellation mid-transcoding for UTF-16LE (> 4096 bytes) with zero leaks.
    const long_utf16 = try encodeUtf16WithBom(a, long_text.items, .little);
    defer a.free(long_utf16);
    var mid_utf16 = CancelState.init(2);
    try std.testing.expectError(error.Canceled, drainAll(a, long_utf16, .{ .io = mid_utf16.io() }));
    try std.testing.expectEqual(@as(usize, 2), mid_utf16.checks);

    // 6. Cancellation mid-transcoding for custom single-byte encoding (> 4096 bytes).
    var long_custom: std.ArrayList(u8) = .empty;
    defer long_custom.deinit(a);
    try long_custom.appendSlice(a, "<?xml version='1.0' encoding='x-synthetic'?><root>");
    try long_custom.appendNTimes(a, 0x80, 10000);
    try long_custom.appendSlice(a, "</root>");

    var mid_custom = CancelState.init(2);
    try std.testing.expectError(error.Canceled, drainAll(a, long_custom.items, .{
        .io = mid_custom.io(),
        .encoding_resolver = .{ .resolve = testEncodingResolve },
    }));
    try std.testing.expectEqual(@as(usize, 2), mid_custom.checks);

    // 7. Cancellation mid-validation for US-ASCII (> 4096 bytes).
    var long_ascii: std.ArrayList(u8) = .empty;
    defer long_ascii.deinit(a);
    try long_ascii.appendSlice(a, "<?xml version='1.0' encoding='US-ASCII'?><root>");
    try long_ascii.appendNTimes(a, 'x', 10000);
    try long_ascii.appendSlice(a, "</root>");

    var mid_ascii = CancelState.init(2);
    try std.testing.expectError(error.Canceled, drainAll(a, long_ascii.items, .{ .io = mid_ascii.io() }));
    try std.testing.expectEqual(@as(usize, 2), mid_ascii.checks);
}

test "visit helper: pointer/value visitors, optional hooks, void/!void, and error propagation" {
    const a = std.testing.allocator;
    const doc = "<ns:root xmlns:ns='urn:t' k='v'><child>hi &amp; bye</child><empty/></ns:root>";

    // 1. Pointer visitor with all 3 fallible hooks.
    const FullRecorder = struct {
        allocator: std.mem.Allocator,
        log: std.ArrayList(u8) = .empty,
        fail_on: ?enum { start, text, end } = null,

        fn deinit(self: *@This()) void {
            self.log.deinit(self.allocator);
        }

        pub fn startElement(self: *@This(), el: xml.Element) !void {
            if (self.fail_on == .start) return error.StopVisitor;
            try self.log.append(self.allocator, '<');
            try self.log.appendSlice(self.allocator, el.local_name);
            try self.log.append(self.allocator, '>');
        }

        pub fn text(self: *@This(), chunk: []const u8) !void {
            if (self.fail_on == .text) return error.StopVisitor;
            try self.log.appendSlice(self.allocator, chunk);
        }

        pub fn endElement(self: *@This(), el: xml.EndElement) !void {
            if (self.fail_on == .end) return error.StopVisitor;
            try self.log.appendSlice(self.allocator, "</");
            try self.log.appendSlice(self.allocator, el.local_name);
            try self.log.append(self.allocator, '>');
        }
    };

    var rec: FullRecorder = .{ .allocator = a };
    defer rec.deinit();
    try xml.visit(a, doc, .{}, &rec);
    try std.testing.expectEqualStrings("<root><child>hi & bye</child><empty></empty></root>", rec.log.items);

    // 2. Immediate error propagation from each hook without leaks.
    inline for (.{ .start, .text, .end }) |stage| {
        var failing_rec: FullRecorder = .{ .allocator = a, .fail_on = stage };
        defer failing_rec.deinit();
        try std.testing.expectError(error.StopVisitor, xml.visit(a, doc, .{}, &failing_rec));
    }

    // 3. Value visitor with void hooks and partial hooks (only startElement + text).
    var count: usize = 0;
    var text_len: usize = 0;
    const ValueVisitor = struct {
        count_ptr: *usize,
        text_len_ptr: *usize,

        pub fn startElement(self: @This(), _: xml.Element) void {
            self.count_ptr.* += 1;
        }

        pub fn text(self: @This(), chunk: []const u8) void {
            self.text_len_ptr.* += chunk.len;
        }
    };
    const vv: ValueVisitor = .{ .count_ptr = &count, .text_len_ptr = &text_len };
    try xml.visit(a, doc, .{}, vv);
    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expectEqual(@as(usize, "hi & bye".len), text_len);

    // 4. Const pointer visitor with only endElement hook.
    var ends: usize = 0;
    const ConstEndVisitor = struct {
        ends_ptr: *usize,
        pub fn endElement(self: *const @This(), _: xml.EndElement) void {
            self.ends_ptr.* += 1;
        }
    };
    const cev: ConstEndVisitor = .{ .ends_ptr = &ends };
    try xml.visit(a, doc, .{}, &cev);
    try std.testing.expectEqual(@as(usize, 3), ends);

    // 5. Empty visitor acts as pure document validator.
    try xml.visit(a, doc, .{}, struct {}{});
    try std.testing.expectError(error.MismatchedEndTag, xml.visit(a, "<a></b>", .{}, struct {}{}));
}

test "scanTexts and scanTextsWithin semantics" {
    const a = std.testing.allocator;
    const soap =
        "<soap:Envelope xmlns:soap=\"http://schemas.xmlsoap.org/soap/envelope/\">\n" ++
        "  <soap:Body>\n" ++
        "    <GetResult>\n" ++
        "      <QueueID>  \t1717\r\n </QueueID>\n" ++
        "      <CallComplete>  tr<!-- c -->ue  <Nested>ignored</Nested>tail</CallComplete>\n" ++
        "      <OnlyAfterChild><Sub>x</Sub>trailing</OnlyAfterChild>\n" ++
        "      <Empty/>\n" ++
        "      <Blank>   &#x9;  </Blank>\n" ++
        "    </GetResult>\n" ++
        "    <Outside><QueueID>9999</QueueID></Outside>\n" ++
        "  </soap:Body>\n" ++
        "</soap:Envelope>\n";

    const all = try xml.scanTexts(
        a,
        soap,
        &.{ "queueid", "CallComplete", "OnlyAfterChild", "Empty", "Blank", "Missing" },
        .{},
    );
    defer all.deinit(a);

    try std.testing.expect(all.items[0].found and all.items[0].occurrences == 2 and !all.items[0].has_children);
    try std.testing.expectEqualStrings("1717", all.items[0].text);

    try std.testing.expect(all.items[1].found and all.items[1].occurrences == 1 and all.items[1].has_children);
    try std.testing.expectEqualStrings("true", all.items[1].text);

    try std.testing.expect(all.items[2].found and all.items[2].occurrences == 1 and all.items[2].has_children);
    try std.testing.expectEqualStrings("", all.items[2].text);

    try std.testing.expect(all.items[3].found and all.items[3].occurrences == 1 and !all.items[3].has_children);
    try std.testing.expectEqualStrings("", all.items[3].text);

    try std.testing.expect(all.items[4].found and all.items[4].occurrences == 1 and !all.items[4].has_children);
    try std.testing.expectEqualStrings("", all.items[4].text);

    try std.testing.expect(!all.items[5].found and all.items[5].occurrences == 0 and !all.items[5].has_children);
    try std.testing.expectEqualStrings("", all.items[5].text);

    // Scoped scan: direct children of GetResult only (case-insensitive scope & names).
    const scoped = try xml.scanTextsWithin(
        a,
        soap,
        &.{ "QueueID", "CallComplete", "Nested" },
        "getresult",
        .{},
    );
    defer scoped.deinit(a);

    try std.testing.expect(scoped.items[0].found and scoped.items[0].occurrences == 1 and !scoped.items[0].has_children);
    try std.testing.expectEqualStrings("1717", scoped.items[0].text);
    try std.testing.expect(scoped.items[1].found and scoped.items[1].occurrences == 1 and scoped.items[1].has_children);
    try std.testing.expectEqualStrings("true", scoped.items[1].text);
    try std.testing.expect(!scoped.items[2].found and scoped.items[2].occurrences == 0);

    // Nested scopes preserve outer scope when inner scope closes.
    const nested_doc = "<Scope><A>1</A><Scope><B>2</B></Scope><C>3</C><A>4<Sub/></A></Scope>";
    const nested = try xml.scanTextsWithin(a, nested_doc, &.{ "a", "b", "c" }, "scope", .{});
    defer nested.deinit(a);
    try std.testing.expect(nested.items[0].found and nested.items[0].occurrences == 2 and !nested.items[0].has_children);
    try std.testing.expectEqualStrings("1", nested.items[0].text);
    try std.testing.expect(nested.items[1].found and nested.items[1].occurrences == 1);
    try std.testing.expectEqualStrings("2", nested.items[1].text);
    try std.testing.expect(nested.items[2].found and nested.items[2].occurrences == 1);
    try std.testing.expectEqualStrings("3", nested.items[2].text);

    // Parent and child both requested simultaneously in scanTexts.
    const pc = try xml.scanTexts(a, "<Root><Parent>p<Child>c</Child>tail</Parent></Root>", &.{ "Parent", "Child" }, .{});
    defer pc.deinit(a);
    try std.testing.expect(pc.items[0].found and pc.items[0].has_children and pc.items[0].occurrences == 1);
    try std.testing.expectEqualStrings("p", pc.items[0].text);
    try std.testing.expect(pc.items[1].found and !pc.items[1].has_children and pc.items[1].occurrences == 1);
    try std.testing.expectEqualStrings("c", pc.items[1].text);

    // Works over UTF-16LE and custom encodings too.
    const utf16_soap = try encodeUtf16WithBom(a, soap, .little);
    defer a.free(utf16_soap);
    const utf16_res = try xml.scanTextsWithin(a, utf16_soap, &.{"QueueID"}, "GetResult", .{ .io = std.testing.io });
    defer utf16_res.deinit(a);
    try std.testing.expectEqualStrings("1717", utf16_res.items[0].text);

    // Empty names still validates the document.
    const empty_names = try xml.scanTexts(a, "<r/>", &.{}, .{});
    defer empty_names.deinit(a);
    try std.testing.expectEqual(@as(usize, 0), empty_names.items.len);
    try std.testing.expectError(error.UnclosedElement, xml.scanTexts(a, "<r>", &.{}, .{}));

    // Cancellation propagates through scanTexts.
    var canceled = CancelState.init(0);
    try std.testing.expectError(
        error.Canceled,
        xml.scanTexts(a, soap, &.{"QueueID"}, .{ .io = canceled.io() }),
    );
}

test "OOM safety across transcoding, visit, and scanTextsWithin" {
    const Case = struct {
        fn runLatin1(allocator: std.mem.Allocator) !void {
            const text = try collectText(
                allocator,
                "<?xml version='1.0' encoding='ISO-8859-1'?><caf\xE9 a='\xE9'>na\xEFve</caf\xE9>",
                .{},
            );
            defer allocator.free(text);
            try std.testing.expectEqualStrings("na\xC3\xAFve", text);
        }

        fn runCustom(allocator: std.mem.Allocator) !void {
            const text = try collectText(
                allocator,
                "<?xml version='1.0' encoding='x-synthetic'?><r a='\x80'>\x90\x91 \x80</r>",
                .{ .encoding_resolver = .{ .resolve = testEncodingResolve } },
            );
            defer allocator.free(text);
            try std.testing.expectEqualStrings("\xD0\x9F\xD1\x80 \xE2\x82\xAC", text);
        }

        fn runUtf16(allocator: std.mem.Allocator, utf16_doc: []const u8) !void {
            const text = try collectText(allocator, utf16_doc, .{});
            defer allocator.free(text);
            try std.testing.expectEqualStrings("hi \xE2\x82\xAC \xF0\x9F\x98\x80", text);
        }

        fn runScan(allocator: std.mem.Allocator) !void {
            const res = try xml.scanTextsWithin(
                allocator,
                "<Env><Res><A> 1&amp;2 </A><B>3</B><Res><C>4</C></Res></Res></Env>",
                &.{ "A", "B", "C", "D" },
                "Res",
                .{},
            );
            defer res.deinit(allocator);
            try std.testing.expectEqualStrings("1&2", res.items[0].text);
            try std.testing.expectEqualStrings("3", res.items[1].text);
            try std.testing.expectEqualStrings("4", res.items[2].text);
            try std.testing.expect(!res.items[3].found);
        }
    };

    const utf16_doc = try encodeUtf16WithBom(
        std.testing.allocator,
        "<?xml version='1.0' encoding='UTF-16'?><r>hi \xE2\x82\xAC \xF0\x9F\x98\x80</r>",
        .big,
    );
    defer std.testing.allocator.free(utf16_doc);

    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.runLatin1, .{});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.runCustom, .{});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.runUtf16, .{utf16_doc});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.runScan, .{});
}
