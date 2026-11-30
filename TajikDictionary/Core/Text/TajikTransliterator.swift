import Foundation

/// Deterministic Cyrillic-to-Latin pronunciation guide for Tajik words and example sentences.
enum TajikTransliterator {
    private static let vowelOrBoundary: Set<Character> = [
        "а", "е", "ё", "и", "ӣ", "о", "у", "ӯ", "э", "ю", "я", "ъ", "ь",
    ]

    static func toLatin(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let scalars = Array(trimmed.lowercased())
        var out = String()
        out.reserveCapacity(scalars.count + 8)

        for i in scalars.indices {
            let ch = scalars[i]
            let prev: Character = i > 0 ? scalars[i - 1] : " "
            let atWordStart = i == 0 || !prev.isLetter
            switch ch {
            case "а": out.append("a")
            case "б": out.append("b")
            case "в": out.append("v")
            case "г": out.append("g")
            case "ғ": out.append("gh")
            case "д": out.append("d")
            case "е": out.append((atWordStart || vowelOrBoundary.contains(prev)) ? "ye" : "e")
            case "ё": out.append("yo")
            case "ж": out.append("zh")
            case "з": out.append("z")
            case "и": out.append("i")
            case "ӣ": out.append("ī")
            case "й": out.append("y")
            case "к": out.append("k")
            case "қ": out.append("q")
            case "л": out.append("l")
            case "м": out.append("m")
            case "н": out.append("n")
            case "о": out.append("o")
            case "п": out.append("p")
            case "р": out.append("r")
            case "с": out.append("s")
            case "т": out.append("t")
            case "у": out.append("u")
            case "ӯ": out.append("ū")
            case "ф": out.append("f")
            case "х": out.append("kh")
            case "ҳ": out.append("h")
            case "ч": out.append("ch")
            case "ҷ": out.append("j")
            case "ш": out.append("sh")
            case "ъ": out.append("’")
            case "ы": out.append("i")
            case "ь": break
            case "э": out.append("e")
            case "ю": out.append("yu")
            case "я": out.append("ya")
            case "ц": out.append("ts")
            case "щ": out.append("shch")
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - Latin -> Tajik (inverse of `toLatin`, for keyboard-less search)

    private static let latinDigraphs: [String: String] = [
        "sh": "ш", "ch": "ч", "kh": "х", "gh": "ғ", "zh": "ж",
        "yo": "ё", "yu": "ю", "ya": "я", "ye": "е",
    ]

    private static let latinSingles: [Character: String] = [
        "a": "а", "b": "б", "v": "в", "w": "в", "g": "г", "d": "д", "e": "е",
        "z": "з", "i": "и", "ī": "ӣ", "y": "й", "k": "к", "q": "қ", "l": "л",
        "m": "м", "n": "н", "o": "о", "p": "п", "r": "р", "s": "с", "t": "т",
        "u": "у", "ū": "ӯ", "f": "ф", "x": "х", "h": "ҳ", "j": "ҷ", "c": "ч",
        "ǧ": "ғ", "ğ": "ғ", "š": "ш", "č": "ч", "ž": "ж", "ç": "ч",
        "'": "ъ", "’": "ъ", "ʼ": "ъ",
    ]

    /// Reads Latin-script Tajik ("salom", "khona", "dūst") as Cyrillic so learners without a Tajik
    /// keyboard can still search. Inverse of `toLatin`, plus informal spellings (x = х, h = ҳ,
    /// j = ҷ, q = қ). Word-initial "e" becomes "э".
    static func fromLatin(_ text: String) -> String {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let chars = Array(lower)
        guard !chars.isEmpty else { return "" }
        var out = String()
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let atWordStart = i == 0 || !chars[i - 1].isLetter
            if i + 1 < chars.count,
               let digraph = latinDigraphs[String(chars[i]) + String(chars[i + 1])] {
                out += digraph
                i += 2
            } else {
                out += (ch == "e" && atWordStart) ? "э" : (latinSingles[ch] ?? String(ch))
                i += 1
            }
        }
        return out
    }

    /// True when `text` contains ASCII Latin letters that `fromLatin` can read as Tajik.
    static func looksLatin(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
        }
    }
}
