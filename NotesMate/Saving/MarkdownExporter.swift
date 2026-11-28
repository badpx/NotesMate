import Foundation

/// Semantic Markdown export shared by file-based backends.
enum MarkdownExporter {
    /// `image` receives the asset ID and its occurrence index and returns the Markdown to embed.
    static func export(_ document: EditorDocument, image: (UUID, Int) -> String) -> String {
        var imageIndex = 0
        func inline(_ runs: [InlineRun], code: Bool = false) -> String {
            renderRuns(runs, code: code) { id in
                defer { imageIndex += 1 }
                return image(id, imageIndex)
            }
        }
        let lists = ListResolver.resolve(document)
        var blocks: [String] = []
        var bodyLines: [String] = []
        func flushBody() {
            // Each editor paragraph is its own line; with Obsidian's strict line breaks a bare newline
            // would join them, so end lines with `\` (a hard break) unless a blank line follows.
            let lines = bodyLines.indices.map { i in
                i + 1 < bodyLines.count && !bodyLines[i].isEmpty && !bodyLines[i + 1].isEmpty ? bodyLines[i] + "\\" : bodyLines[i]
            }
            if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }
            bodyLines.removeAll()
        }
        var index = 0
        while index < document.paragraphs.count {
            let paragraph = document.paragraphs[index]
            if lists[index] != nil {
                flushBody()
                var lines: [String] = []
                // Per level: the item's indent and where its content starts. A child must reach the
                // parent's content column (wide markers like `100. `) to stay nested.
                var levels: [(indent: Int, content: Int)] = []
                while index < document.paragraphs.count, let item = lists[index] {
                    levels.removeLast(max(0, levels.count - (item.exportDepth - 1)))
                    let indent = levels.last.map { max($0.indent + 4, $0.content) } ?? 0
                    let marker = item.kind == .ordered ? "\(item.number). " : "- "
                    levels.append((indent, indent + marker.count))
                    lines.append(String(repeating: " ", count: indent) + marker + lineStartEscaped(inline(document.paragraphs[index].runs)))
                    index += 1
                }
                blocks.append(lines.joined(separator: "\n"))
                continue
            }
            if paragraph.kind.isCode {
                flushBody()
                // Images cannot render inside a fence: close it around each image and reopen after.
                var lines: [String] = []
                func flushCode() {
                    guard !lines.isEmpty else { return }
                    let fence = codeFence(for: lines.joined(separator: "\n"), minimum: 3)
                    blocks.append(([fence] + lines + [fence]).joined(separator: "\n"))
                    lines.removeAll()
                }
                while index < document.paragraphs.count, document.paragraphs[index].kind.isCode {
                    let runs = document.paragraphs[index].runs
                    var text = ""
                    for run in runs {
                        if let id = run.assetID {
                            if !text.isEmpty { lines.append(text); text = "" }
                            flushCode()
                            blocks.append(image(id, imageIndex)); imageIndex += 1
                        } else {
                            text += run.text.replacingOccurrences(of: "\u{2028}", with: "\n")
                        }
                    }
                    if !text.isEmpty || !runs.contains(where: { $0.assetID != nil }) { lines.append(text) }
                    index += 1
                }
                flushCode()
                continue
            }
            switch paragraph.kind {
            case .heading(let level):
                flushBody()
                blocks.append(String(repeating: "#", count: min(max(level, 1), 3)) + " " + inline(paragraph.runs))
            default:
                bodyLines.append(lineStartEscaped(inline(paragraph.runs)))
            }
            index += 1
        }
        flushBody()
        while blocks.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { blocks.removeLast() }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private struct Piece {
        var text: String
        let marks: InlineMarks
        let code: Bool
        let assetID: UUID?
    }

    static func renderRuns(_ runs: [InlineRun], code: Bool, image: (UUID) -> String) -> String {
        if code {
            return runs.map { run in run.assetID.map(image) ?? run.text.replacingOccurrences(of: "\u{2028}", with: "\n") }.joined()
        }
        // Runs differing only in what Markdown cannot express (size, color) export as one span;
        // separate spans would emit touching delimiters such as `**a****b**`.
        var pieces: [Piece] = []
        for run in runs where run.assetID != nil || !run.text.isEmpty {
            let marks = run.style.marks.intersection([.bold, .italic, .strike, .underline])
            let code = run.style.marks.contains(.code) || run.style.font?.monospaced == true
            if run.assetID == nil, let last = pieces.last, last.assetID == nil, last.marks == marks, last.code == code {
                pieces[pieces.count - 1].text += run.text
            } else {
                pieces.append(Piece(text: run.text, marks: marks, code: code, assetID: run.assetID))
            }
        }
        func edge(_ i: Int, last: Bool) -> Character? {
            guard pieces.indices.contains(i) else { return nil }
            if pieces[i].assetID != nil { return last ? ")" : "!" }
            return last ? pieces[i].text.last : pieces[i].text.first
        }
        // Whether the output so far ends in a space, carried across pieces so `"a "` + `" b"`
        // keeps both spaces instead of letting Markdown collapse them.
        var afterSpace = Array(repeating: false, count: pieces.count + 1)
        func render(_ i: Int, html: Bool) -> String {
            let piece = pieces[i]
            var state = afterSpace[i]
            defer { afterSpace[i + 1] = state }
            if let id = piece.assetID { state = false; return image(id) }
            return styled(piece.text, marks: piece.marks, monospaced: piece.code,
                          before: edge(i - 1, last: true), after: edge(i + 1, last: false), html: html, afterSpace: &state)
        }
        var output = pieces.indices.map { render($0, html: false) }
        // Different styles can still touch (`**a***b*`); switch one side to HTML tags there.
        func clash(_ i: Int) -> Bool { isDelimiter(output[i - 1].last) && isDelimiter(output[i].first) }
        for i in output.indices.dropFirst() where clash(i) {
            output[i] = render(i, html: true)
            if clash(i) { output[i - 1] = render(i - 1, html: true) }
        }
        return output.joined()
    }

    private static func isDelimiter(_ character: Character?) -> Bool {
        character.map { "*_~`".contains($0) } ?? false
    }

    private static func styled(_ text: String, marks: InlineMarks, monospaced: Bool,
                               before: Character?, after: Character?, html: Bool, afterSpace: inout Bool) -> String {
        guard !text.isEmpty else { return "" }
        let segments = text.components(separatedBy: "\u{2028}")
        return segments.enumerated().map { index, segment -> String in
            if index > 0 { afterSpace = false }
            // Emphasis delimiters cannot be adjacent to whitespace; keep it outside.
            let leading = String(segment.prefix(while: isWhitespace))
            guard leading.count < segment.count else { return preservingSpaces(segment, afterSpace: &afterSpace) }
            let trailing = String(segment.reversed().prefix(while: isWhitespace).reversed())
            let core = String(segment.dropFirst(leading.count).dropLast(trailing.count))
            var body: String
            if marks.contains(.code) || monospaced {
                let fence = codeFence(for: core, minimum: 1)
                let pad = core.hasPrefix("`") || core.hasSuffix("`") ? " " : ""
                body = fence + pad + core + pad + fence
            } else {
                body = escape(core)
            }
            let outerBefore = leading.isEmpty ? (index == 0 ? before : ">") : " "
            let outerAfter = trailing.isEmpty ? (index == segments.count - 1 ? after : "<") : " "
            // `**`/`*`/`~~` only parse when not wedged between a word character and punctuation; use HTML there.
            func wrap(_ delimiter: String, _ tag: String) {
                let blocked = html || (isWord(outerBefore) && body.first.map(isPunctuation) == true)
                    || (isWord(outerAfter) && body.last.map(isPunctuation) == true)
                body = blocked ? "<\(tag)>\(body)</\(tag)>" : delimiter + body + delimiter
            }
            if marks.contains(.strike) { wrap("~~", "del") }
            if marks.contains(.underline) { body = "<u>\(body)</u>" }
            if marks.contains(.italic) { wrap("*", "em") }
            if marks.contains(.bold) { wrap("**", "strong") }
            let prefix = preservingSpaces(leading, afterSpace: &afterSpace)
            afterSpace = false
            return prefix + body + preservingSpaces(trailing, afterSpace: &afterSpace)
        }.joined(separator: "<br>")
    }

    /// Markdown collapses runs of spaces and treats leading indentation as code.
    /// Keeps every whitespace character: the first ASCII space stays a breakable space,
    /// repeated spaces, tabs and no-break spaces become `&nbsp;`, others (such as U+3000) stay literal.
    private static func preservingSpaces(_ text: String, afterSpace: inout Bool) -> String {
        var result = ""
        for character in text {
            switch character {
            case " ": result += afterSpace ? "&nbsp;" : " "; afterSpace = true; continue
            case "\t": result += String(repeating: "&nbsp;", count: 4)
            case "\u{00A0}": result += "&nbsp;"
            default: result.append(character)
            }
            afterSpace = false
        }
        return result
    }

    private static func isPunctuation(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.contains($0) || CharacterSet.symbols.contains($0) }
    }

    private static func isWord(_ character: Character?) -> Bool {
        guard let character else { return false }
        return !isWhitespace(character) && !character.isNewline && !isPunctuation(character)
    }

    private static func isWhitespace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains)
    }

    static func escape(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            switch character {
            case "\\", "`", "*", "_", "[", "]", "<", ">", "~", "|", "$", "=", "%", "#", "^":
                result.append("\\"); result.append(character)
            case "&":
                result.append("&amp;")
            case " " where previous == " ":
                result.append("&nbsp;")
            case "\t":
                result.append("&nbsp;&nbsp;&nbsp;&nbsp;")
            default:
                result.append(character)
            }
            previous = character
        }
        return result
    }

    /// A body line must not be read as a heading, list, quote or indented code.
    private static func lineStartEscaped(_ line: String) -> String {
        if let first = line.first, first == " " {
            let count = line.prefix { $0 == " " }.count
            return String(repeating: "&nbsp;", count: count) + line.dropFirst(count)
        }
        if line.hasPrefix("#") || line.hasPrefix("-") || line.hasPrefix("+") || line.hasPrefix(">") {
            return "\\" + line
        }
        if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
           !line[..<dot].isEmpty, line[..<dot].allSatisfy(\.isNumber) {
            return line[..<dot] + "\\" + line[dot...]
        }
        return line
    }

    private static func codeFence(for text: String, minimum: Int) -> String {
        var longest = 0, current = 0
        for character in text {
            if character == "`" { current += 1; longest = max(longest, current) } else { current = 0 }
        }
        return String(repeating: "`", count: max(minimum, longest + 1))
    }
}
