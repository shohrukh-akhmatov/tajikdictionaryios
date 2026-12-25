import SwiftData
import SwiftUI

private enum MdBlock: Identifiable {
    case heading(id: Int, text: String)
    case quote(id: Int, lines: [String])
    case table(id: Int, headers: [String], rows: [[String]])
    case bullet(id: Int, raw: String, isCcq: Bool)
    case noticing(id: Int, number: Int, question: String, answer: String)
    case numbered(id: Int, number: Int, raw: String)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _): return id
        case .quote(let id, _): return id
        case .table(let id, _, _): return id
        case .bullet(let id, _, _): return id
        case .noticing(let id, _, _, _): return id
        case .numbered(let id, _, _): return id
        case .paragraph(let id, _): return id
        }
    }
}

private func parseNumberedLine(_ line: String) -> (Int, String)? {
    guard let dotIdx = line.firstIndex(of: "."), dotIdx > line.startIndex else { return nil }
    let numStr = String(line[..<dotIdx])
    guard let num = Int(numStr) else { return nil }
    let afterDot = line.index(after: dotIdx)
    guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
    let rest = String(line[afterDot...]).trimmingCharacters(in: .whitespaces)
    return rest.isEmpty ? nil : (num, rest)
}

private func splitArrowPair(_ text: String) -> (String, String)? {
    guard let range = text.range(of: "→") ?? text.range(of: "->") else { return nil }
    let q = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    let a = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    return a.isEmpty ? nil : (q, a)
}

private func stripLeadingArrow(_ line: String) -> String? {
    if line.hasPrefix("→") {
        return String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }
    if line.hasPrefix("->") {
        return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }
    return nil
}

private func parseMarkdownBlocks(_ markdown: String) -> [MdBlock] {
    let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var blocks: [MdBlock] = []
    var i = 0
    var nextId = 0

    func splitTableRow(_ line: String) -> [String] {
        line.trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    while i < lines.count {
        let line = lines[i].trimmingCharacters(in: .whitespaces)
        if line.isEmpty {
            i += 1
            continue
        }
        if line.hasPrefix("#") {
            let text = line.drop(while: { $0 == "#" || $0 == " " })
            blocks.append(.heading(id: nextId, text: String(text)))
            nextId += 1
            i += 1
            continue
        }
        if line.hasPrefix(">") {
            var qLines: [String] = []
            while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                let raw = lines[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
                qLines.append(raw)
                i += 1
            }
            blocks.append(.quote(id: nextId, lines: qLines))
            nextId += 1
            continue
        }
        if line.hasPrefix("|"),
           i + 1 < lines.count,
           lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("|"),
           lines[i + 1].contains("---") {
            let headers = splitTableRow(line)
            i += 2
            var rows: [[String]] = []
            while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                rows.append(splitTableRow(lines[i].trimmingCharacters(in: .whitespaces)))
                i += 1
            }
            blocks.append(.table(id: nextId, headers: headers, rows: rows))
            nextId += 1
            continue
        }
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            let raw = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            blocks.append(.bullet(id: nextId, raw: raw, isCcq: raw.lowercased().hasPrefix("ccq:")))
            nextId += 1
            i += 1
            continue
        }
        if let (num, body) = parseNumberedLine(line) {
            if let (q, a) = splitArrowPair(body) {
                blocks.append(.noticing(id: nextId, number: num, question: q, answer: a))
                nextId += 1
                i += 1
                continue
            }
            var j = i + 1
            while j < lines.count && lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                j += 1
            }
            if j < lines.count, let nextAns = stripLeadingArrow(lines[j].trimmingCharacters(in: .whitespaces)), !nextAns.isEmpty {
                blocks.append(.noticing(id: nextId, number: num, question: body, answer: nextAns))
                nextId += 1
                i = j + 1
                continue
            }
            blocks.append(.numbered(id: nextId, number: num, raw: body))
            nextId += 1
            i += 1
            continue
        }
        var para = [line]
        i += 1
        while i < lines.count {
            let next = lines[i].trimmingCharacters(in: .whitespaces)
            if next.isEmpty || next.hasPrefix("#") || next.hasPrefix(">") || next.hasPrefix("|") || next.hasPrefix("- ") || next.hasPrefix("* ") || parseNumberedLine(next) != nil || stripLeadingArrow(next) != nil {
                break
            }
            para.append(next)
            i += 1
        }
        blocks.append(.paragraph(id: nextId, text: para.joined(separator: " ")))
        nextId += 1
    }
    return blocks
}

private func inlineMarkdownAttributed(_ raw: String) -> AttributedString {
    let clean = raw.replacingOccurrences(of: "`", with: "")
    return (try? AttributedString(markdown: clean)) ?? AttributedString(clean)
}

struct GrammarMarkdownSectionView: View {
    let markdown: String
    var appLanguageCode: String = "en"
    var prioritizeL1Notes: Bool = false
    var onWordTap: ((String) -> Void)? = nil

    private var blocks: [MdBlock] {
        let raw = parseMarkdownBlocks(markdown)
        guard prioritizeL1Notes else { return raw }
        let keyword: String
        switch appLanguageCode.lowercased() {
        case "tg": keyword = "tajik"
        case "ru": keyword = "russian"
        case "uz": keyword = "uzbek"
        default: return raw
        }
        let preferred = raw.filter {
            if case .bullet(_, let text, _) = $0 {
                return text.lowercased().contains(keyword)
            }
            return false
        }
        let rest = raw.filter {
            if case .bullet(_, let text, _) = $0 {
                return !text.lowercased().contains(keyword)
            }
            return true
        }
        return preferred + rest
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let text):
                    Text(inlineMarkdownAttributed(text))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(AppTheme.accent)

                case .quote(_, let lines):
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            proseView(line)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(AppTheme.accentSoft.opacity(0.45), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                case .table(_, let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(Array(headers.enumerated()), id: \.offset) { _, header in
                                    Text(inlineMarkdownAttributed(header))
                                        .font(.caption.weight(.bold))
                                        .frame(width: 120, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 8)
                                }
                            }
                            .background(AppTheme.accentSoft.opacity(0.6))

                            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                                Divider()
                                HStack(spacing: 0) {
                                    ForEach(Array(headers.indices), id: \.self) { cIdx in
                                        let cell = cIdx < row.count ? row[cIdx] : ""
                                        Text(inlineMarkdownAttributed(cell))
                                            .font(.caption)
                                            .frame(width: 120, alignment: .leading)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 7)
                                    }
                                }
                                .background(rIdx % 2 == 1 ? AppTheme.cardSubtle : AppTheme.card)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(AppTheme.border, lineWidth: 1)
                        )
                    }

                case .bullet(_, let raw, let isCcq):
                    if isCcq {
                        CcqRevealCard(raw: raw)
                    } else if raw.contains("✗") && raw.contains("→") {
                        Text(inlineMarkdownAttributed(raw))
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(AppTheme.error.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            Text("•").bold().foregroundStyle(AppTheme.accent)
                            proseView(raw)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                case .noticing(_, let number, let question, let answer):
                    NoticingQuestionCardView(number: number, question: question, answer: answer, onWordTap: onWordTap)

                case .numbered(_, let number, let raw):
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(number).").bold().foregroundStyle(AppTheme.accent)
                        proseView(raw)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                case .paragraph(_, let text):
                    proseView(text)
                }
            }
        }
    }

    @ViewBuilder
    private func proseView(_ raw: String) -> some View {
        if let onWordTap {
            VStack(alignment: .leading, spacing: 6) {
                Text(inlineMarkdownAttributed(raw))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textPrimary)
                let tokens = extractLookupTokens(raw)
                if !tokens.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tokens.prefix(10), id: \.self) { token in
                                Button(token) {
                                    onWordTap(token)
                                }
                                .font(.caption2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(AppTheme.cardSubtle, in: Capsule())
                            }
                        }
                    }
                }
            }
        } else {
            Text(inlineMarkdownAttributed(raw))
                .font(.subheadline)
                .foregroundStyle(AppTheme.textPrimary)
        }
    }

    private func extractLookupTokens(_ raw: String) -> [String] {
        let stripped = raw.replacingOccurrences(of: "[*_`>]", with: "", options: .regularExpression)
        let parts = stripped.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 3 }
        var seen = Set<String>()
        return parts.filter { seen.insert($0.lowercased()).inserted }
    }
}

private struct NoticingQuestionCardView: View {
    let number: Int
    let question: String
    let answer: String
    var onWordTap: ((String) -> Void)? = nil
    @State private var revealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: AppLanguage.localized("Noticing Question %d"), number))
                .font(.caption2.weight(.bold))
                .foregroundStyle(AppTheme.accent)
            Text(inlineMarkdownAttributed(question))
                .font(.subheadline)
                .foregroundStyle(AppTheme.textPrimary)
            Button {
                revealed.toggle()
            } label: {
                Text(revealed ? AppLanguage.localized("Tap to hide answer") : AppLanguage.localized("Think first, then tap to reveal answer"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.secondary)
            }
            .buttonStyle(.adaptivePlain)
            if let onWordTap {
                let tokens = question
                    .replacingOccurrences(of: "[*_`>]", with: "", options: .regularExpression)
                    .components(separatedBy: CharacterSet.letters.inverted)
                    .filter { $0.count >= 3 }
                if !tokens.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(Set(tokens)).sorted().prefix(8), id: \.self) { token in
                                Button(token) { onWordTap(token) }
                                    .font(.caption2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.cardSubtle, in: Capsule())
                            }
                        }
                    }
                }
            }
            if revealed && !answer.isEmpty {
                Divider()
                Text(inlineMarkdownAttributed(answer))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(AppTheme.accentSoft.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct CcqRevealCard: View {
    let raw: String
    @State private var revealed = false

    private var splitParts: (String, String) {
        let trimmed = raw.replacingOccurrences(of: "CCQ:", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        if let range = trimmed.range(of: "→") ?? trimmed.range(of: "->") {
            let q = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let a = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (q, a)
        }
        return (trimmed, "")
    }

    var body: some View {
        Button {
            revealed.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(revealed ? AppLanguage.localized("Concept Check (tap to hide)") : AppLanguage.localized("Concept Check (tap to check)"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(AppTheme.secondary)
                Text(inlineMarkdownAttributed(splitParts.0))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textPrimary)
                if revealed && !splitParts.1.isEmpty {
                    Divider()
                    Text(inlineMarkdownAttributed(splitParts.1))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(AppTheme.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.adaptivePlain)
    }
}

struct IpaChipRowView: View {
    let markdown: String

    private var ipaTokens: [String] {
        guard let regex = try? NSRegularExpression(pattern: "/[^/\\s]{1,24}/") else { return [] }
        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        return matches.map { ns.substring(with: $0.range) }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        if !ipaTokens.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ipaTokens, id: \.self) { token in
                        Text(token)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(AppTheme.cardSubtle, in: Capsule())
                    }
                }
            }
        }
    }
}

/// One modal preview's original lesson/step, physical owner and dictionary
/// package. This receipt is read-only and grants no saved-word authority.
struct GrammarInlineLookupAdmission: Identifiable, Equatable {
    let id: UUID
    let word: String
    let owner: GrammarLessonVisitOrigin
    let parentVisit: UUID
    let retryGeneration: UUID
    let step: Int
    let stepNavigation: UUID
    let dictionaryRepositoryID: ObjectIdentifier

    func matches(active: Self?, owner: GrammarLessonVisitOrigin?, parentVisit: UUID,
                 retryGeneration: UUID, step: Int, stepNavigation: UUID,
                 repositoryID: ObjectIdentifier?, foreground: Bool) -> Bool {
        guard foreground, let active, let owner else { return false }
        return active == self && active.word.utf8.elementsEqual(word.utf8) &&
            self.owner == owner && self.owner.launch.owner.profileID.utf8.elementsEqual(owner.launch.owner.profileID.utf8) &&
            self.parentVisit == parentVisit &&
            self.retryGeneration == retryGeneration && self.step == step &&
            self.stepNavigation == stepNavigation && dictionaryRepositoryID == repositoryID
    }
}

@MainActor
struct InlineWordLookupSheet: View {
    let admission: GrammarInlineLookupAdmission
    let parentCurrent: @MainActor () -> Bool
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.dismiss) private var dismiss

    private enum LoadResult {
        case loading, unavailable, loaded([SearchResult])
    }

    @State private var result: LoadResult = .loading
    @State private var attempted = false

    private var current: Bool {
        parentCurrent() &&
            repository.map { ObjectIdentifier($0) } == admission.dictionaryRepositoryID
    }

    var body: some View {
        NavigationStack {
            List {
                if !current {
                    ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                } else {
                    switch result {
                    case .loading:
                        ProgressView()
                    case .unavailable:
                        ContentUnavailableView(AppLanguage.localized("Dictionary lookup unavailable."), systemImage: "exclamationmark.triangle")
                    case .loaded(let hits):
                        if hits.isEmpty {
                            Text(String(format: AppLanguage.localized("No exact dictionary match found for \"%@\"."), admission.word))
                                .foregroundStyle(AppTheme.textSecondary)
                        } else {
                            ForEach(Array(hits.prefix(5).enumerated()), id: \.offset) { _, hit in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.headword).font(.headline)
                                    Text(hit.preview).font(.caption).foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            Text(AppLanguage.localized("Open the dictionary to save words."))
                                .font(.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                    }
                }
            }
            .navigationTitle(String(format: AppLanguage.localized("Lookup: %@"), admission.word))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLanguage.localized("Close")) { dismiss() }
                }
            }
            .task(id: admission.id) {
                guard !attempted, !Task.isCancelled else { return }
                attempted = true
                guard current, let repository else {
                    result = .unavailable
                    return
                }
                do {
                    let outcome = try await repository.search(query: admission.word, mode: admission.owner.launch.mode, limit: 5)
                    guard current else { return }
                    result = Task.isCancelled ? .unavailable : .loaded(outcome.results)
                } catch {
                    guard current else { return }
                    result = .unavailable
                }
            }
        }
    }
}
