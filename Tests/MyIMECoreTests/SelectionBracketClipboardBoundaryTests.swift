import Foundation
import Testing
@testable import MyIMECore

/// Copies laid out as Google Docs writes them, with made-up text
@Suite
struct SelectionBracketClipboardBoundaryTests {
    private typealias Clipboard = SelectionBracketClipboard

    private static let paragraphStyle =
        "line-height:1.38;margin-top:0pt;margin-bottom:0pt;"

    private func paragraph(_ content: String) -> String {
        "<p dir=\"ltr\" style=\"\(Self.paragraphStyle)\">\(content)</p>"
    }

    private func docsHTML(_ paragraphs: [String], marker: Bool = true) -> String {
        "<meta charset=\"utf-8\"><b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\">"
            + paragraphs.map(paragraph).joined() + "</b>"
            + (marker ? "<br class=\"Apple-interchange-newline\">" : "")
    }

    private let one = "<span style=\"font-weight:400;\">one</span>"
    private let two = "<span style=\"font-weight:700;\">two</span>"

    private func record(_ text: String, spacings: Set<Double> = [1.15]) -> Clipboard.SelectionRecord {
        Clipboard.SelectionRecord(text: text, lineSpacings: spacings)
    }

    /// Chromium's pickle of the given entries
    private func customData(_ entries: [(String, String)]) -> Data {
        var body = Data()
        func int(_ value: Int) {
            withUnsafeBytes(of: UInt32(value).littleEndian) { body.append(contentsOf: $0) }
        }
        func string(_ text: String) {
            let units = Array(text.utf16)
            int(units.count)
            for unit in units {
                withUnsafeBytes(of: unit.littleEndian) { body.append(contentsOf: $0) }
            }
            while body.count % 4 != 0 { body.append(0) }
        }
        int(entries.count)
        for (key, value) in entries {
            string(key)
            string(value)
        }
        var data = Data()
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { data.append(contentsOf: $0) }
        return data + body
    }

    private func slice(text: String, spacings: [Double?]) throws -> String {
        let styles: [Any] = spacings.map { spacing -> Any in
            spacing.map { ["ps_ls": $0, "ps_sb": 0] } ?? NSNull()
        }
        let resolved: [String: Any] = [
            "dsl_spacers": text,
            "dsl_styleslices": [
                ["stsl_type": "text", "stsl_styles": [NSNull()]],
                ["stsl_type": "paragraph", "stsl_styles": styles]
            ]
        ]
        let inner = String(decoding: try JSONSerialization.data(
            withJSONObject: ["resolved": resolved, "autotext_content": [:]]
        ), as: UTF8.self)
        return String(decoding: try JSONSerialization.data(
            withJSONObject: ["dih": 1, "data": inner, "ds": false]
        ), as: UTF8.self)
    }

    // MARK: Reading the record

    @Test
    func theRecordIsReadFromChromiumCustomData() throws {
        let data = customData([
            ("application/x-vnd.google-docs-document-slice-clip+wrapped",
             try slice(text: "一\ntwo", spacings: [nil, nil, 1.15])),
            ("application/x-vnd.google-docs-internal-clip-id", "id")
        ])
        #expect(Clipboard.selectionRecord(fromCustomData: data)
            == record("一\ntwo", spacings: [1.15]))
    }

    @Test
    func customDataWithoutARecordGivesNone() {
        #expect(Clipboard.selectionRecord(fromCustomData: customData([
            ("text/plain", "one")
        ])) == nil)
        #expect(Clipboard.selectionRecord(fromCustomData: Data([1, 2, 3])) == nil)
    }

    // MARK: The break at the end

    @Test
    func aBreakAddedByTheCopyIsLeftOut() throws {
        // Selected from the start of one paragraph to the end of the text
        // of the next, without the break after it
        let source = try #require(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\ntwo")
        ))
        #expect(source.plainText == "one\ntwo")
        let html = try #require(source.html)
        #expect(!html.contains("Apple-interchange-newline"))
        #expect(html.hasSuffix("\(two)</b>"))
        #expect(html.components(separatedBy: "<p ").count - 1 == 1)
    }

    @Test
    func aSelectedBreakIsNotPastedAgain() throws {
        // Google Docs keeps a selected break at the end when it is pasted
        // over, so the paste goes without it as well
        let source = try #require(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\ntwo\n")
        ))
        #expect(source.plainText == "one\ntwo")
        #expect(source.html?.contains("Apple-interchange-newline") == false)
    }

    @Test
    func aWholeParagraphTakesNoBreakWithIt() throws {
        // Three clicks select a paragraph with its break
        let source = try #require(Clipboard.pasteSource(
            plainText: "one\n",
            html: docsHTML([one]),
            hasRTF: false,
            record: record("one\n")
        ))
        #expect(source.plainText == "one")
        #expect(source.html?.contains("<p") == false)
        #expect(source.html?.contains(one) == true)
    }

    @Test
    func bracketsGoRightAfterTheLastCharacter() throws {
        let source = try #require(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\ntwo")
        ))
        let plain = try #require(Clipboard.wrappedPlainText(source.plainText, in: .standard))
        let sourceHTML = try #require(source.html)
        let html = try #require(Clipboard.wrappedHTML(
            sourceHTML,
            plainText: source.plainText,
            in: .standard
        ))
        #expect(plain == "「one\ntwo」")
        // The closing bracket keeps the bold of the last word, and no
        // paragraph or break follows it
        #expect(html.hasSuffix("<span style=\"font-weight:700;\">two」</span></b>"))
        #expect(!html.contains("id="))
    }

    @Test
    func aSelectionInOneParagraphIsLeftAsItIs() throws {
        let html = "<meta charset=\"utf-8\"><b style=\"font-weight:normal;\">\(two)</b>"
        #expect(Clipboard.pasteSource(
            plainText: "two",
            html: html,
            hasRTF: false,
            record: record("two")
        ) == Clipboard.PasteSource(plainText: "two", html: html))
    }

    @Test
    func aCopyWithoutARecordIsLeftAsItIs() {
        // Applications that give no record of the selection, as a field in
        // a web page, copy what was selected
        let html = docsHTML([one, two])
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: html,
            hasRTF: false,
            record: nil
        ) == Clipboard.PasteSource(plainText: "one\ntwo\n", html: html))
    }

    // MARK: What cannot be told

    @Test
    func aRecordOfOtherTextStopsThePaste() {
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\nthree")
        ) == nil)
    }

    @Test
    func anEndOtherThanAParagraphStopsThePaste() {
        let list = "<meta charset=\"utf-8\"><b><ul><li><p>one</p></li><li>two</li></ul></b>"
            + "<br class=\"Apple-interchange-newline\">"
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: list,
            hasRTF: false,
            record: record("one\ntwo")
        ) == nil)
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two], marker: false),
            hasRTF: false,
            record: record("one\ntwo")
        ) == nil)
    }

    @Test
    func anEmptyParagraphAtTheEndStopsThePaste() {
        // Selected into an empty paragraph, which the HTML writes as
        // `<br />`; Google Docs copies it the same at the end of the
        // document as in its middle but pastes it back differently
        let html = "<meta charset=\"utf-8\"><b style=\"font-weight:normal;\">"
            + paragraph(one) + "<br /></b>"
        #expect(Clipboard.pasteSource(
            plainText: "one\n\n",
            html: html,
            hasRTF: false,
            record: record("one\n\n")
        ) == nil)
        #expect(Clipboard.pasteSource(
            plainText: "one\n\n",
            html: html + "<br class=\"Apple-interchange-newline\">",
            hasRTF: false,
            record: record("one\n\n")
        ) == nil)
    }

    @Test
    func rtfBesideARecordStopsThePaste() {
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: true,
            record: record("one\ntwo")
        ) == nil)
    }

    // MARK: Line spacing

    @Test
    func paragraphsTakeTheLineSpacingOfTheRecord() throws {
        // Google Docs writes a spacing of 1.15 as `line-height:1.38` and
        // reads that back as 1.38
        let source = try #require(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\ntwo", spacings: [1.15])
        ))
        #expect(source.html?.contains("line-height:1.15;margin-top:0pt") == true)
        #expect(source.html?.contains("line-height:1.38") == false)
    }

    @Test
    func mixedLineSpacingStopsThePaste() {
        #expect(Clipboard.pasteSource(
            plainText: "one\ntwo\n",
            html: docsHTML([one, two]),
            hasRTF: false,
            record: record("one\ntwo", spacings: [1.15, 2])
        ) == nil)
        // No paragraph is left to take a spacing
        #expect(Clipboard.pasteSource(
            plainText: "one\n",
            html: docsHTML([one]),
            hasRTF: false,
            record: record("one\n", spacings: [1.15, 2])
        ) != nil)
    }
}
