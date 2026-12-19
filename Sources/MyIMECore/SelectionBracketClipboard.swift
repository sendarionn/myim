import Foundation

/// Brackets put around a selection that the application copies and pastes,
/// for applications such as Google Docs that do not give input methods the
/// selected text. The copy is only read and rewritten here, as strings: HTML
/// is never loaded, so nothing it refers to is fetched
public enum SelectionBracketClipboard {
    public enum Rejection: Error, Equatable, Sendable {
        /// The copy holds no text, or white space alone
        case noText
        /// Several items, or images, files, tables and the like
        case unsupportedContent
        /// Formatting that could not be kept with the brackets added
        case unreadableFormatting
        /// Where the selection ends could not be told from the copy, so the
        /// paste could add or take away a paragraph break
        case unclearBoundary
    }

    /// The parts of a copy that decide whether it can be wrapped
    public struct Copy: Equatable, Sendable {
        public let itemCount: Int
        public let types: [String]
        public let plainText: String?
        public let html: String?

        public init(itemCount: Int, types: [String], plainText: String?, html: String?) {
            self.itemCount = itemCount
            self.types = types
            self.plainText = plainText
            self.html = html
        }
    }

    public static let plainTextTypes: Set<String> = [
        "public.utf8-plain-text",
        "public.utf16-plain-text",
        "public.utf16-external-plain-text",
        "NSStringPboardType",
        "com.apple.traditional-mac-plain-text"
    ]
    public static let htmlType = "public.html"
    public static let rtfType = "public.rtf"

    /// Whether the selection the application tells accessibility is not the
    /// one it gave the input method. Google Docs gives the input method the
    /// text copied last or the text without its formatting while
    /// accessibility has a single space, so the selection is copied instead.
    /// A selection accessibility cannot read says nothing, and neither does
    /// a field that tells accessibility it has no text, as VS Code does
    public static func selectionDiffers(
        inputMethodText: String,
        accessibilityText: String?,
        accessibilityCharacterCount: Int?
    ) -> Bool {
        guard let accessibilityText, accessibilityCharacterCount != 0 else {
            return false
        }
        return lineEndingsUnified(accessibilityText)
            != lineEndingsUnified(inputMethodText)
    }

    /// Where a reconversion reads the selection from
    public enum SelectionSource: Equatable, Sendable {
        /// The text the input method was given, which accessibility agrees
        /// with or cannot tell
        case inputMethod(String)
        /// The selection is copied instead
        case clipboard
        /// Accessibility reads no selection in the field
        case noSelection
    }

    /// The input method's selection is used unless it is missing, white
    /// space alone, or not the one accessibility reads; a missing one is
    /// copied. Nothing is selected only when the input method is told an
    /// empty selection and accessibility reads none either: an empty
    /// selection read by accessibility alone is not trusted, as Google Docs
    /// tells it an empty selection or a single space while text is selected
    public static func reconversionSource(
        inputMethodText: String?,
        inputMethodSelectionIsEmpty: Bool,
        accessibilityText: String?,
        accessibilityCharacterCount: Int?
    ) -> SelectionSource {
        if let inputMethodText, SelectionBracketWrapper.canWrap(inputMethodText) {
            return selectionDiffers(
                inputMethodText: inputMethodText,
                accessibilityText: accessibilityText,
                accessibilityCharacterCount: accessibilityCharacterCount
            ) ? .clipboard : .inputMethod(inputMethodText)
        }
        if inputMethodSelectionIsEmpty,
           accessibilityText.map({ !SelectionBracketWrapper.canWrap($0) }) ?? true {
            return .noSelection
        }
        return .clipboard
    }

    private static func lineEndingsUnified(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// A selection is wrapped only when the copy is one item of text; the
    /// formats it is rewritten in are its plain text, and its HTML and RTF
    /// where present. Anything else the application added, such as its own
    /// format, is left out rather than pasted back unchanged
    public static func rejection(of copy: Copy) -> Rejection? {
        guard copy.itemCount == 1 else { return .unsupportedContent }
        if copy.types.contains(where: isUnsupportedType) {
            return .unsupportedContent
        }
        guard let plainText = copy.plainText,
              SelectionBracketWrapper.canWrap(plainText) else {
            return .noText
        }
        let hasFormatting = copy.html != nil || copy.types.contains(rtfType)
        let hasOtherFormats = copy.types.contains {
            !plainTextTypes.contains($0) && !isMarkerType($0)
        }
        // A format of the application's own alone keeps formatting that
        // plain text would lose
        if !hasFormatting && hasOtherFormats {
            return .unreadableFormatting
        }
        return nil
    }

    /// The text with the brackets around all of it but the white space at
    /// either end, as the HTML puts them
    public static func wrappedPlainText(
        _ text: String,
        in pair: SelectionBracketPair
    ) -> String? {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else {
            return nil
        }
        let end = text.index(after: last)
        return String(text[..<first]) + pair.opening
            + String(text[first..<end]) + pair.closing
            + String(text[end...])
    }

    /// The selection with the brackets around its text: the opening one
    /// right before the first character and the closing one right after the
    /// last, inside their elements, so each takes their formatting. Nil when
    /// the HTML holds what is not text, such as images and tables, or its
    /// text is not the plain text copied with it
    public static func wrappedHTML(
        _ html: String,
        plainText: String,
        in pair: SelectionBracketPair
    ) -> String? {
        let characters = Array(html)
        guard let units = textUnits(in: characters) else { return nil }
        let text = units.map(\.text).joined()
        guard withoutWhiteSpace(text) == withoutWhiteSpace(plainText),
              let first = units.first(where: { !isWhiteSpace($0.text) }),
              let last = units.last(where: { !isWhiteSpace($0.text) }) else {
            return nil
        }
        return withoutIdentifiers(
            String(characters[..<first.start]) + pair.opening
                + String(characters[first.start..<last.end]) + pair.closing
                + String(characters[last.end...])
        )
    }

    /// The HTML without the `id` attributes of its tags. They carry no
    /// formatting, and an application can take one as its own copy and
    /// paste that instead, as Google Docs does with the text it copied
    /// before the brackets were added
    static func withoutIdentifiers(_ html: String) -> String {
        let characters = Array(html)
        var result = ""
        var index = 0
        while index < characters.count {
            if characters[index] == "<", index + 1 < characters.count,
               characters[index + 1].isLetter,
               let end = tagEnd(in: characters, from: index) {
                result += tagWithoutIdentifier(characters[index...end])
                index = end + 1
                continue
            }
            result.append(characters[index])
            index += 1
        }
        return result
    }

    /// One tag with its `id` attribute left out; quoted values are kept
    /// whole, so an `id=` inside another attribute's value stays
    private static func tagWithoutIdentifier(_ tag: ArraySlice<Character>) -> String {
        let characters = Array(tag)
        var result = ""
        var index = 0
        var quote: Character?
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == open { quote = nil }
                result.append(character)
                index += 1
                continue
            }
            if character == "\"" || character == "'" {
                quote = character
                result.append(character)
                index += 1
                continue
            }
            if character.isWhitespace,
               let skipped = identifierAttributeEnd(in: characters, from: index + 1) {
                index = skipped
                continue
            }
            result.append(character)
            index += 1
        }
        return result
    }

    /// Where an `id` attribute starting at `start` ends, or nil when no `id`
    /// attribute starts there
    private static func identifierAttributeEnd(in characters: [Character], from start: Int) -> Int? {
        var index = start
        while index < characters.count, characters[index].isWhitespace { index += 1 }
        guard index + 2 <= characters.count,
              String(characters[index..<(index + 2)]).lowercased() == "id" else { return nil }
        index += 2
        while index < characters.count, characters[index].isWhitespace { index += 1 }
        guard index < characters.count, characters[index] == "=" else { return nil }
        index += 1
        while index < characters.count, characters[index].isWhitespace { index += 1 }
        guard index < characters.count else { return nil }
        if characters[index] == "\"" || characters[index] == "'" {
            let open = characters[index]
            index += 1
            while index < characters.count, characters[index] != open { index += 1 }
            return index < characters.count ? index + 1 : nil
        }
        while index < characters.count,
              !characters[index].isWhitespace,
              characters[index] != ">",
              characters[index] != "/" {
            index += 1
        }
        return index
    }

    /// The formatted text with the brackets around all of it but the white
    /// space at either end, each taking the formatting of the character
    /// next to it
    public static func wrappedAttributedText(
        _ text: NSAttributedString,
        plainText: String,
        in pair: SelectionBracketPair
    ) -> NSAttributedString? {
        let string = text.string as NSString
        guard withoutWhiteSpace(text.string) == withoutWhiteSpace(plainText),
              !containsAttachment(text) else { return nil }
        let whiteSpace = CharacterSet.whitespacesAndNewlines.inverted
        let first = string.rangeOfCharacter(from: whiteSpace)
        let last = string.rangeOfCharacter(from: whiteSpace, options: .backwards)
        guard first.location != NSNotFound, last.location != NSNotFound else {
            return nil
        }
        let result = NSMutableAttributedString(attributedString: text)
        result.insert(
            NSAttributedString(
                string: pair.closing,
                attributes: text.attributes(at: last.location, effectiveRange: nil)
            ),
            at: NSMaxRange(last)
        )
        result.insert(
            NSAttributedString(
                string: pair.opening,
                attributes: text.attributes(at: first.location, effectiveRange: nil)
            ),
            at: first.location
        )
        return result
    }

    // MARK: Replacing

    /// What is pasted in place of a copied selection: the selection in
    /// brackets, or other text such as a reconverted candidate
    public enum Edit: Equatable, Sendable {
        case wrap(SelectionBracketPair)
        case replace(String)
    }

    public static func editedPlainText(_ text: String, by edit: Edit) -> String? {
        switch edit {
        case let .wrap(pair): wrappedPlainText(text, in: pair)
        case let .replace(replacement): replacedPlainText(text, with: replacement)
        }
    }

    public static func editedHTML(_ html: String, plainText: String, by edit: Edit) -> String? {
        switch edit {
        case let .wrap(pair): wrappedHTML(html, plainText: plainText, in: pair)
        case let .replace(replacement):
            replacedHTML(html, plainText: plainText, with: replacement)
        }
    }

    public static func editedAttributedText(
        _ text: NSAttributedString,
        plainText: String,
        by edit: Edit
    ) -> NSAttributedString? {
        switch edit {
        case let .wrap(pair):
            wrappedAttributedText(text, plainText: plainText, in: pair)
        case let .replace(replacement):
            replacedAttributedText(text, plainText: plainText, with: replacement)
        }
    }

    /// The text with all of it but the white space at either end replaced
    public static func replacedPlainText(
        _ text: String,
        with replacement: String
    ) -> String? {
        guard !replacement.isEmpty,
              let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else {
            return nil
        }
        return String(text[..<first]) + replacement
            + String(text[text.index(after: last)...])
    }

    /// The selection with its text replaced inside the element holding it,
    /// so the replacement takes its formatting. Nil when the text is not in
    /// one run of characters, as when part of it has other formatting, or
    /// the HTML is not what `wrappedHTML` reads
    public static func replacedHTML(
        _ html: String,
        plainText: String,
        with replacement: String
    ) -> String? {
        let characters = Array(html)
        guard !replacement.isEmpty,
              let units = textUnits(in: characters) else { return nil }
        let text = units.map(\.text).joined()
        guard withoutWhiteSpace(text) == withoutWhiteSpace(plainText),
              let first = units.firstIndex(where: { !isWhiteSpace($0.text) }),
              let last = units.lastIndex(where: { !isWhiteSpace($0.text) }) else {
            return nil
        }
        // A tag or comment inside the text would be lost with it
        for index in first..<last where units[index].end != units[index + 1].start {
            return nil
        }
        return withoutIdentifiers(
            String(characters[..<units[first].start]) + escapedHTML(replacement)
                + String(characters[units[last].end...])
        )
    }

    /// The formatted text with its text replaced, taking the formatting it
    /// had; nil when that formatting changes partway
    public static func replacedAttributedText(
        _ text: NSAttributedString,
        plainText: String,
        with replacement: String
    ) -> NSAttributedString? {
        let string = text.string as NSString
        guard !replacement.isEmpty,
              withoutWhiteSpace(text.string) == withoutWhiteSpace(plainText),
              !containsAttachment(text) else { return nil }
        let whiteSpace = CharacterSet.whitespacesAndNewlines.inverted
        let first = string.rangeOfCharacter(from: whiteSpace)
        let last = string.rangeOfCharacter(from: whiteSpace, options: .backwards)
        guard first.location != NSNotFound, last.location != NSNotFound else {
            return nil
        }
        let range = NSRange(
            location: first.location,
            length: NSMaxRange(last) - first.location
        )
        var effective = NSRange(location: NSNotFound, length: 0)
        let attributes = text.attributes(
            at: range.location,
            longestEffectiveRange: &effective,
            in: range
        )
        guard effective == range else { return nil }
        let result = NSMutableAttributedString(attributedString: text)
        result.replaceCharacters(
            in: range,
            with: NSAttributedString(string: replacement, attributes: attributes)
        )
        return result
    }

    private static func escapedHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: Types

    private static let unsupportedTypes: Set<String> = [
        "public.file-url",
        "public.url",
        "NSFilenamesPboardType",
        "com.apple.flat-rtfd",
        "public.rtfd",
        "NeXT RTFD pasteboard type",
        "com.apple.pict",
        "com.adobe.pdf",
        "Apple PDF pasteboard type",
        "NeXT TIFF v4.0 pasteboard type"
    ]

    private static func isUnsupportedType(_ type: String) -> Bool {
        unsupportedTypes.contains(type)
            || type.hasPrefix("public.") && [
                "png", "jpeg", "tiff", "heic", "heif", "svg-image", "image",
                "movie", "audio"
            ].contains(String(type.dropFirst("public.".count)))
            || type == "com.compuserve.gif"
    }

    /// Markers such as `org.nspasteboard.TransientType`, telling clipboard
    /// managers how to treat a copy, carry no text
    private static func isMarkerType(_ type: String) -> Bool {
        type.hasPrefix("org.nspasteboard.") || type == "org.chromium.source-url"
    }

    // MARK: HTML

    private struct TextUnit {
        let start: Int
        let end: Int
        let text: String
    }

    private static let unsupportedElements: Set<String> = [
        "img", "table", "svg", "video", "audio", "iframe", "object", "embed",
        "canvas", "math", "input", "textarea", "select", "picture", "frame"
    ]
    /// Elements whose content is not text shown in the document
    private static let skippedElements: Set<String> = [
        "script", "style", "title", "template", "noscript"
    ]

    /// The characters shown as text, each with where it is written in the
    /// HTML; nil for HTML that cannot be read or holds what is not text
    private static func textUnits(in characters: [Character]) -> [TextUnit]? {
        var units: [TextUnit] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "<", index + 1 < characters.count,
               characters[index + 1].isLetter
                || "/!?".contains(characters[index + 1]) {
                if hasPrefix("<!--", in: characters, at: index) {
                    guard let close = find("-->", in: characters, from: index + 4) else {
                        return nil
                    }
                    index = close + 3
                    continue
                }
                guard let end = tagEnd(in: characters, from: index) else {
                    return nil
                }
                let (name, isClosing) = tagName(characters[(index + 1)..<end])
                index = end + 1
                guard !isClosing else { continue }
                if unsupportedElements.contains(name) { return nil }
                if skippedElements.contains(name) {
                    guard let close = find(
                        "</" + name,
                        in: characters,
                        from: index,
                        caseInsensitive: true
                    ), let closeEnd = tagEnd(in: characters, from: close) else {
                        return nil
                    }
                    index = closeEnd + 1
                }
                continue
            }
            if character == "&",
               let semicolon = characters[index...].prefix(12).firstIndex(of: ";"),
               let decoded = entity(String(characters[(index + 1)..<semicolon])) {
                units.append(TextUnit(start: index, end: semicolon + 1, text: decoded))
                index = semicolon + 1
                continue
            }
            units.append(TextUnit(start: index, end: index + 1, text: String(character)))
            index += 1
        }
        return units
    }

    private static func tagEnd(in characters: [Character], from start: Int) -> Int? {
        var quote: Character?
        var index = start + 1
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func tagName(_ tag: ArraySlice<Character>) -> (String, Bool) {
        var body = tag[...]
        let isClosing = body.first == "/"
        if isClosing { body = body.dropFirst() }
        let name = body.prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        return (String(name).lowercased(), isClosing)
    }

    private static func hasPrefix(
        _ prefix: String,
        in characters: [Character],
        at index: Int
    ) -> Bool {
        let prefix = Array(prefix)
        guard index + prefix.count <= characters.count else { return false }
        return Array(characters[index..<(index + prefix.count)]) == prefix
    }

    private static func find(
        _ target: String,
        in characters: [Character],
        from start: Int,
        caseInsensitive: Bool = false
    ) -> Int? {
        let target = Array(caseInsensitive ? target.lowercased() : target)
        guard !target.isEmpty, characters.count >= target.count else { return nil }
        var index = start
        while index + target.count <= characters.count {
            let slice = characters[index..<(index + target.count)]
            let matches = caseInsensitive
                ? slice.map { Character($0.lowercased()) } == target
                : Array(slice) == target
            if matches { return index }
            index += 1
        }
        return nil
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{00A0}"
    ]

    /// The text of a character reference; other named references are left
    /// as written, which then does not match the plain text
    private static func entity(_ name: String) -> String? {
        if let named = namedEntities[name] { return named }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let value = digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16)
            : UInt32(digits, radix: 10)
        return value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }

    private static func isWhiteSpace(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    private static func withoutWhiteSpace(_ text: String) -> String {
        text.filter { !$0.isWhitespace }
    }

    private static func containsAttachment(_ text: NSAttributedString) -> Bool {
        var found = false
        // NSTextAttachment, named here as Foundation alone does not
        text.enumerateAttribute(
            NSAttributedString.Key("NSAttachment"),
            in: NSRange(location: 0, length: text.length)
        ) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}
