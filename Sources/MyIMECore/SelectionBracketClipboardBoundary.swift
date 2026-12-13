import Foundation

/// The end of a selection copied from an application that writes, beside
/// the formats it pastes, its own record of the selected text. Google Docs
/// writes one: its copy of a selection over several paragraphs ends its
/// plain text with a line break and its HTML with Chromium's
/// `Apple-interchange-newline` whether or not the break at the end was
/// selected, and its paste reads both the last `</p>` and that marker as
/// breaks, so the selection pasted back gains empty paragraphs
extension SelectionBracketClipboard {
    /// What the application recorded of the selection, kept only in memory
    public struct SelectionRecord: Equatable, Sendable {
        /// The selected text, a paragraph break written as a line feed
        public let text: String
        /// The line spacings of the paragraphs in the selection
        public let lineSpacings: Set<Double>

        public init(text: String, lineSpacings: Set<Double>) {
            self.text = text
            self.lineSpacings = lineSpacings
        }
    }

    /// The formats to put the brackets in, before they are added
    public struct PasteSource: Equatable, Sendable {
        public let plainText: String
        public let html: String?
    }

    /// Where Chromium puts the data a page copies in its own types
    public static let chromiumCustomDataType = "org.chromium.web-custom-data"
    /// The type Google Docs writes its record of the copied range in
    static let documentSliceType =
        "application/x-vnd.google-docs-document-slice-clip+wrapped"
    static let interchangeNewline = "<br class=\"Apple-interchange-newline\">"

    /// The record of the selection in Chromium's custom data; nil when it
    /// holds none or cannot be read
    public static func selectionRecord(fromCustomData data: Data) -> SelectionRecord? {
        guard let entries = chromiumCustomData(data),
              let wrapped = entries[documentSliceType],
              let outer = jsonObject(wrapped) as? [String: Any],
              let inner = (outer["data"] as? String).flatMap(jsonObject)
                as? [String: Any],
              let resolved = inner["resolved"] as? [String: Any],
              let text = resolved["dsl_spacers"] as? String else {
            return nil
        }
        var lineSpacings = Set<Double>()
        for slice in resolved["dsl_styleslices"] as? [[String: Any]] ?? []
        where slice["stsl_type"] as? String == "paragraph" {
            for style in slice["stsl_styles"] as? [Any] ?? [] {
                if let spacing = (style as? [String: Any])?["ps_ls"] as? Double {
                    lineSpacings.insert(spacing)
                }
            }
        }
        return SelectionRecord(text: text, lineSpacings: lineSpacings)
    }

    /// The copy to put the brackets in, with the break at its end matched
    /// to the record. Without a record the copy is used as it is. Nil when
    /// the end of the selection or the spacing of its paragraphs cannot be
    /// told, so nothing is pasted
    public static func pasteSource(
        plainText: String,
        html: String?,
        hasRTF: Bool,
        record: SelectionRecord?
    ) -> PasteSource? {
        guard let record else {
            return PasteSource(plainText: plainText, html: html)
        }
        // Only the HTML and plain text are written with the record
        guard !hasRTF else { return nil }
        var plainText = plainText
        var html = html
        if plainText.hasSuffix("\n") {
            // The record tells the break at the end added by the copy from
            // one selected. Google Docs keeps the break at the end of what
            // it pastes over, so either way the paste goes without it. An
            // empty paragraph at the end leaves where it ends unknown
            let body = String(plainText.dropLast())
            guard !body.hasSuffix("\n"),
                  record.text == plainText || record.text == body else {
                return nil
            }
            plainText = body
            if let current = html {
                guard let trimmed = withoutTrailingParagraph(current) else {
                    return nil
                }
                html = trimmed
            }
        }
        if let current = html {
            guard let spaced = withLineSpacing(current, from: record) else {
                return nil
            }
            html = spaced
        }
        return PasteSource(plainText: plainText, html: html)
    }

    /// The HTML without the interchange newline at its end and with the
    /// content of its last paragraph no longer in a `<p>`, so a paste adds
    /// no break after it. Nil when it ends otherwise: in a list item or a
    /// heading, or in an empty paragraph written as `<br>`. Google Docs
    /// copies a selection ending in an empty paragraph the same in the
    /// middle of a document as at its end, but pastes it back with one
    /// break fewer in the middle, so where it ends cannot be told
    static func withoutTrailingParagraph(_ html: String) -> String? {
        var body = Substring(html)
        func trimSpace() {
            while body.last?.isWhitespace == true { body = body.dropLast() }
        }
        trimSpace()
        guard body.hasSuffix(interchangeNewline) else { return nil }
        body = body.dropLast(interchangeNewline.count)
        var closing = ""
        while true {
            trimSpace()
            guard let tag = closingInlineTags.first(where: {
                body.lowercased().hasSuffix($0)
            }) else { break }
            closing = String(body.suffix(tag.count)) + closing
            body = body.dropLast(tag.count)
        }
        guard body.hasSuffix("</p>") else { return nil }
        let close = body.index(body.endIndex, offsetBy: -4)
        guard let open = lastParagraphStart(in: body[..<close]),
              let openEnd = body[open...].firstIndex(of: ">") else {
            return nil
        }
        let content = body[body.index(after: openEnd)..<close]
        // A paragraph holds no block of its own
        guard !content.contains("<p"), !content.contains("</p") else { return nil }
        return String(body[..<open]) + content + closing
    }

    private static let closingInlineTags = [
        "</b>", "</span>", "</i>", "</u>", "</em>", "</strong>", "</font>"
    ]

    /// The line spacing of every remaining paragraph set to the one the
    /// record gives, as the application reads it when pasted. Nil when the
    /// paragraphs give theirs but the record holds none or several
    static func withLineSpacing(_ html: String, from record: SelectionRecord) -> String? {
        guard let expression = try? NSRegularExpression(
            pattern: "<p\\b[^>]*>",
            options: [.caseInsensitive]
        ), let spacing = try? NSRegularExpression(
            pattern: "line-height:\\s*[0-9.]+",
            options: [.caseInsensitive]
        ) else { return nil }
        let source = html as NSString
        let tags = expression.matches(
            in: html,
            range: NSRange(location: 0, length: source.length)
        )
        let spaced = tags.filter {
            spacing.firstMatch(in: html, range: $0.range) != nil
        }
        guard !spaced.isEmpty else { return html }
        guard record.lineSpacings.count == 1,
              let value = record.lineSpacings.first else {
            return nil
        }
        let text = String(format: "%g", value)
        let result = NSMutableString(string: html)
        for tag in spaced.reversed() {
            let tagText = source.substring(with: tag.range)
            let replaced = spacing.stringByReplacingMatches(
                in: tagText,
                range: NSRange(location: 0, length: (tagText as NSString).length),
                withTemplate: "line-height:\(text)"
            )
            result.replaceCharacters(in: tag.range, with: replaced)
        }
        return result as String
    }

    // MARK: Reading

    /// Chromium's custom data: a pickle of a count and pairs of UTF-16
    /// strings, each with its length before it and padded to 4 bytes
    static func chromiumCustomData(_ data: Data) -> [String: String]? {
        let bytes = [UInt8](data)
        var offset = 4
        func readInt() -> Int? {
            guard offset + 4 <= bytes.count else { return nil }
            let value = Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
                | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
            offset += 4
            return value
        }
        func readString() -> String? {
            guard let length = readInt(), length >= 0,
                  offset + length * 2 <= bytes.count else { return nil }
            let units = (0..<length).map {
                UInt16(bytes[offset + 2 * $0]) | UInt16(bytes[offset + 2 * $0 + 1]) << 8
            }
            offset += length * 2
            offset += (4 - offset % 4) % 4
            return String(decoding: units, as: UTF16.self)
        }
        guard bytes.count >= 8, let count = readInt(), count >= 0, count < 1000 else {
            return nil
        }
        var entries: [String: String] = [:]
        for _ in 0..<count {
            guard let key = readString(), let value = readString() else { return nil }
            entries[key] = value
        }
        return entries
    }

    private static func jsonObject(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    private static func lastParagraphStart(in text: Substring) -> String.Index? {
        var search = text.endIndex
        while let found = text.range(of: "<p", options: .backwards, range: text.startIndex..<search) {
            let next = text.index(found.lowerBound, offsetBy: 2)
            if next < text.endIndex, text[next] == ">" || text[next].isWhitespace {
                return found.lowerBound
            }
            search = found.lowerBound
        }
        return nil
    }
}
