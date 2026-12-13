import Foundation
import Testing
@testable import MyIMECore

@Suite
struct SelectionBracketClipboardTests {
    private typealias Clipboard = SelectionBracketClipboard

    private func copy(
        types: [String] = ["public.html", "public.utf8-plain-text"],
        plainText: String? = "文章",
        html: String? = "<span>文章</span>",
        itemCount: Int = 1
    ) -> Clipboard.Copy {
        Clipboard.Copy(itemCount: itemCount, types: types, plainText: plainText, html: html)
    }

    // MARK: Which selection is trusted

    @Test
    func googleDocsSelectionDiffersFromAccessibility() {
        // Docs gave the input method the two lines copied last while
        // accessibility had a single space selected
        #expect(Clipboard.selectionDiffers(
            inputMethodText: "plain bold link end\n\nsecond line\n\n",
            accessibilityText: " ",
            accessibilityCharacterCount: 1
        ))
        // The selection was gone, and accessibility had nothing selected
        #expect(Clipboard.selectionDiffers(
            inputMethodText: "plain bold link end\nsecond line",
            accessibilityText: "",
            accessibilityCharacterCount: 2
        ))
    }

    @Test
    func theSameSelectionIsTrusted() {
        #expect(!Clipboard.selectionDiffers(
            inputMethodText: "文章",
            accessibilityText: "文章",
            accessibilityCharacterCount: 5
        ))
        #expect(!Clipboard.selectionDiffers(
            inputMethodText: "一行目\n二行目",
            accessibilityText: "一行目\r\n二行目",
            accessibilityCharacterCount: 8
        ))
    }

    @Test
    func aSelectionAccessibilityCannotReadIsTrusted() {
        #expect(!Clipboard.selectionDiffers(
            inputMethodText: "文章",
            accessibilityText: nil,
            accessibilityCharacterCount: nil
        ))
    }

    @Test
    func aFieldWithoutTextForAccessibilityIsTrusted() {
        // VS Code told accessibility of an empty field with nothing selected
        // while it gave the input method the selection
        #expect(!Clipboard.selectionDiffers(
            inputMethodText: "文章",
            accessibilityText: "",
            accessibilityCharacterCount: 0
        ))
    }

    // MARK: What is wrapped

    @Test
    func textWithItsHTMLIsWrapped() {
        #expect(Clipboard.rejection(of: copy()) == nil)
    }

    @Test
    func plainTextAloneIsWrapped() {
        #expect(Clipboard.rejection(of: copy(
            types: ["public.utf8-plain-text"],
            html: nil
        )) == nil)
    }

    /// An application's own format is left out when HTML carries the
    /// formatting, as Google Docs adds its own beside its HTML
    @Test
    func ownFormatBesideHTMLIsLeftOut() {
        #expect(Clipboard.rejection(of: copy(
            types: ["public.html", "public.utf8-plain-text", "org.chromium.web-custom-data"]
        )) == nil)
    }

    @Test(arguments: [nil, "", " ", "\n\u{3000}"])
    func noTextIsNotWrapped(text: String?) {
        #expect(Clipboard.rejection(of: copy(plainText: text)) == .noText)
    }

    @Test(arguments: ["public.png", "public.tiff", "public.file-url", "com.apple.flat-rtfd"])
    func imagesAndFilesAreNotWrapped(type: String) {
        #expect(Clipboard.rejection(of: copy(
            types: ["public.html", "public.utf8-plain-text", type]
        )) == .unsupportedContent)
    }

    @Test
    func severalItemsAreNotWrapped() {
        #expect(Clipboard.rejection(of: copy(itemCount: 2)) == .unsupportedContent)
    }

    /// Formatting that only the application's own format keeps is not
    /// given up for plain text
    @Test
    func ownFormatAloneIsNotWrapped() {
        #expect(Clipboard.rejection(of: copy(
            types: ["public.utf8-plain-text", "com.example.private"],
            html: nil
        )) == .unreadableFormatting)
    }

    // MARK: Plain text

    @Test(arguments: [
        ("文章", "「文章」"),
        ("abc 123", "「abc 123」"),
        ("1行目\n2行目", "「1行目\n2行目」"),
        (" 文章\n", " 「文章」\n")
    ])
    func plainTextIsWrappedInsideOuterWhiteSpace(text: String, expected: String) {
        #expect(Clipboard.wrappedPlainText(text, in: .standard) == expected)
    }

    // MARK: HTML

    @Test
    func bracketsTakeTheFormattingOfTheTextNextToThem() {
        let html = #"<meta charset="utf-8"><b style="font-weight:normal;"><span style="font-weight:700;">太字</span><span>文章</span></b>"#
        #expect(
            Clipboard.wrappedHTML(html, plainText: "太字文章", in: .standard)
                == #"<meta charset="utf-8"><b style="font-weight:normal;"><span style="font-weight:700;">「太字</span><span>文章」</span></b>"#
        )
    }

    /// Google Docs pastes the text it copied itself for HTML carrying the
    /// id of its copy, which would leave the brackets out
    @Test
    func identifiersOfTheCopyAreLeftOut() {
        let html = #"<meta charset='utf-8'><b style="font-weight:normal;" id="docs-internal-guid-41e5e16d"><span style="white-space:pre;">文</span></b>"#
        #expect(
            Clipboard.wrappedHTML(html, plainText: "文", in: .standard)
                == #"<meta charset='utf-8'><b style="font-weight:normal;"><span style="white-space:pre;">「文」</span></b>"#
        )
    }

    @Test
    func onlyTheIdAttributeIsLeftOut() {
        #expect(
            Clipboard.withoutIdentifiers(#"<a ID=x title="id=y" data-id="z" href='/'>t</a><p id = 'p1'>u</p>"#)
                == #"<a title="id=y" data-id="z" href='/'>t</a><p>u</p>"#
        )
    }

    @Test
    func severalParagraphsAreWrappedOnce() {
        let html = "<p><span>1行目</span></p>\n<p><span>2行目</span></p>"
        #expect(
            Clipboard.wrappedHTML(html, plainText: "1行目\n2行目", in: .standard)
                == "<p><span>「1行目</span></p>\n<p><span>2行目」</span></p>"
        )
    }

    @Test
    func linkTextKeepsTheLink() {
        let html = #"<a href="https://example.com/?a=1&amp;b=2">link</a> text"#
        #expect(
            Clipboard.wrappedHTML(html, plainText: "link text", in: .standard)
                == #"<a href="https://example.com/?a=1&amp;b=2">「link</a> text」"#
        )
    }

    /// Markup, comments and the text of style elements are not text of the
    /// selection; a `>` in an attribute does not end the tag
    @Test
    func onlyShownTextIsWrapped() {
        let html = #"<html><head><style>p{color:red}</style></head><body><!--StartFragment--><span title="a>b">A &amp; B</span><!--EndFragment--></body></html>"#
        #expect(
            Clipboard.wrappedHTML(html, plainText: "A & B", in: .standard)
                == #"<html><head><style>p{color:red}</style></head><body><!--StartFragment--><span title="a>b">「A &amp; B」</span><!--EndFragment--></body></html>"#
        )
    }

    @Test
    func characterReferencesCountAsText() {
        #expect(
            Clipboard.wrappedHTML("&#x6587;&#31456;", plainText: "文章", in: .standard)
                == "「&#x6587;&#31456;」"
        )
    }

    @Test(arguments: [
        #"<span>文</span><img src="https://example.com/a.png"><span>章</span>"#,
        "<table><tr><td>文章</td></tr></table>",
        "<svg><text>文章</text></svg>"
    ])
    func imagesAndTablesAreNotWrapped(html: String) {
        #expect(Clipboard.wrappedHTML(html, plainText: "文章", in: .standard) == nil)
    }

    /// HTML whose text is not the plain text, such as a list whose markers
    /// only the plain text has, is not trusted to wrap the same selection
    @Test
    func htmlWithOtherTextIsNotWrapped() {
        #expect(Clipboard.wrappedHTML("<span>別</span>", plainText: "文章", in: .standard) == nil)
        #expect(Clipboard.wrappedHTML("<span>文章", plainText: "文章", in: .standard) != nil)
        #expect(Clipboard.wrappedHTML("<span title=\"x>文章", plainText: "文章", in: .standard) == nil)
    }

    // MARK: Formatted text

    @Test
    func formattedTextKeepsItsFormatting() throws {
        let bold = NSAttributedString.Key("bold")
        let text = NSMutableAttributedString(string: "太字", attributes: [bold: true])
        text.append(NSAttributedString(string: "文章\n"))
        let wrapped = try #require(
            Clipboard.wrappedAttributedText(text, plainText: "太字文章", in: .standard)
        )
        #expect(wrapped.string == "「太字文章」\n")
        #expect(wrapped.attribute(bold, at: 0, effectiveRange: nil) as? Bool == true)
        #expect(wrapped.attribute(bold, at: 5, effectiveRange: nil) == nil)
    }
}
