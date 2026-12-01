import Foundation

public enum InputForm: Sendable {
    case hiragana
    case fullWidthKatakana
    case halfWidthKatakana
    case fullWidthAlphanumeric
    case halfWidthAlphanumeric
    case halfWidthUppercaseAlphanumeric
}

public enum InputFormConverter {
    public static func convert(_ input: String, to form: InputForm) -> String? {
        guard !input.isEmpty else { return nil }
        switch form {
        case .hiragana:
            return RomajiConverter().hiragana(from: input, preservingUnconverted: true)
        case .fullWidthKatakana:
            return RomajiConverter().katakana(from: input, preservingUnconverted: true)
        case .halfWidthKatakana:
            return RomajiConverter().katakana(from: input, preservingUnconverted: true)?
                .map { character in
                    let text = String(character)
                    guard character.unicodeScalars.allSatisfy({
                        (0x30A1...0x30FE).contains($0.value)
                    }) else { return text }
                    return text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
                }.joined()
        case .fullWidthAlphanumeric:
            return input.applyingTransform(
                .fullwidthToHalfwidth,
                reverse: true
            )
        case .halfWidthAlphanumeric:
            return input
        case .halfWidthUppercaseAlphanumeric:
            return input.applyingTransform(
                .fullwidthToHalfwidth,
                reverse: false
            )?.uppercased()
        }
    }
}
