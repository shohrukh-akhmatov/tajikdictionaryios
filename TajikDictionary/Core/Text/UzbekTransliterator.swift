import Foundation

/// Bidirectional Uzbek Latin <-> Cyrillic transliterator and apostrophe canonicalizer.
enum UzbekTransliterator {
    static func looksLatin(_ text: String) -> Bool {
        let hasLatin = text.unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
        let hasCyr = text.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
        return hasLatin && !hasCyr
    }

    static func looksCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value >= 0x0400 && $0.value <= 0x04FF }
    }

    static func canonicalizeApostrophes(_ text: String) -> String {
        let chars = Array(text)
        let aposSet: Set<Character> = ["'", "\u{2018}", "\u{2019}", "\u{02BB}", "\u{02BC}", "`"]
        var out = String()
        out.reserveCapacity(chars.count)
        for (i, ch) in chars.enumerated() {
            if aposSet.contains(ch) {
                let prev = i > 0 ? chars[i - 1] : " "
                if prev == "o" || prev == "O" || prev == "g" || prev == "G" {
                    out.append("\u{02BB}")
                } else {
                    out.append("\u{02BC}")
                }
            } else {
                out.append(ch)
            }
        }
        return out
    }

    static func toCyrillic(_ raw: String) -> String {
        let s = Array(canonicalizeApostrophes(raw))
        var out = String()
        var i = 0
        while i < s.count {
            let c = s[i]
            let lower = c.lowercased()
            let isUpper = c.isUppercase
            let next = i + 1 < s.count ? s[i + 1].lowercased() : ""
            let two = lower + next
            let mapped: String
            switch two {
            case "o\u{02BB}": mapped = isUpper ? "Ў" : "ў"; i += 2
            case "g\u{02BB}": mapped = isUpper ? "Ғ" : "ғ"; i += 2
            case "sh": mapped = isUpper ? "Ш" : "ш"; i += 2
            case "ch": mapped = isUpper ? "Ч" : "ч"; i += 2
            case "yo": mapped = isUpper ? "Ё" : "ё"; i += 2
            case "yu": mapped = isUpper ? "Ю" : "ю"; i += 2
            case "ya": mapped = isUpper ? "Я" : "я"; i += 2
            case "ye": mapped = isUpper ? "Е" : "е"; i += 2
            default:
                let prevIsLetter = i > 0 && s[i - 1].isLetter
                i += 1
                let single: String
                switch lower {
                case "a": single = "а"; case "b": single = "б"; case "d": single = "д"; case "e": single = prevIsLetter ? "е" : "э"
                case "f": single = "ф"; case "g": single = "г"; case "h": single = "ҳ"; case "i": single = "и"
                case "j": single = "ж"; case "k": single = "к"; case "l": single = "л"; case "m": single = "м"
                case "n": single = "н"; case "o": single = "о"; case "p": single = "п"; case "q": single = "қ"
                case "r": single = "р"; case "s": single = "с"; case "t": single = "т"; case "u": single = "у"
                case "v": single = "в"; case "x": single = "х"; case "y": single = "й"; case "z": single = "з"
                case "\u{02BC}": single = "ъ"
                default: single = String(c)
                }
                mapped = (isUpper && single.count == 1) ? single.uppercased() : single
            }
            out.append(mapped)
        }
        return out
    }

    static func toLatin(_ raw: String) -> String {
        let chars = Array(raw)
        var out = String()
        for (i, c) in chars.enumerated() {
            let lower = c.lowercased()
            let isUpper = c.isUppercase
            let mapped: String
            switch lower {
            case "а": mapped = "a"; case "б": mapped = "b"; case "в": mapped = "v"; case "г": mapped = "g"
            case "д": mapped = "d"
            case "е": mapped = (i == 0 || !chars[i - 1].isLetter) ? "ye" : "e"
            case "ё": mapped = "yo"; case "ж": mapped = "j"; case "з": mapped = "z"; case "и": mapped = "i"
            case "й": mapped = "y"; case "к": mapped = "k"; case "л": mapped = "l"; case "м": mapped = "m"
            case "н": mapped = "n"; case "о": mapped = "o"; case "п": mapped = "p"; case "р": mapped = "r"
            case "с": mapped = "s"; case "т": mapped = "t"; case "у": mapped = "u"; case "ф": mapped = "f"
            case "х": mapped = "x"; case "ц": mapped = "ts"; case "ч": mapped = "ch"; case "ш": mapped = "sh"
            case "ъ": mapped = "\u{02BC}"; case "ь": mapped = ""; case "э": mapped = "e"; case "ю": mapped = "yu"
            case "я": mapped = "ya"; case "ў": mapped = "o\u{02BB}"; case "қ": mapped = "q"; case "ғ": mapped = "g\u{02BB}"
            case "ҳ": mapped = "h"
            default: mapped = String(c)
            }
            if isUpper, let first = mapped.first {
                out.append(String(first).uppercased() + mapped.dropFirst())
            } else {
                out.append(mapped)
            }
        }
        return out
    }
}
