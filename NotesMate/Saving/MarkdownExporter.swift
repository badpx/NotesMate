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
            if !bodyLines.isEmpty { blocks.append(bodyLines.joined(separator: "\n")) }
            bodyLines.removeAll()
        }
        var index = 0
        while index < document.paragraphs.count {
            let paragraph = document.paragraphs[index]
            if lists[index] != nil {
                flushBody()
                var lines: [String] = []
                while index < document.paragraphs.count, let item = lists[index] {
                    let indent = String(repeating: "    ", count: item.exportDepth - 1)
                    let marker = item.kind == .ordered ? "\(item.number). " : "- "
                    lines.append(indent + marker + inline(document.paragraphs[index].runs))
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

    static func renderRuns(_ runs: [InlineRun], code: Bool, image: (UUID) -> String) -> String {
        runs.map { run in
            if let id = run.assetID { return image(id) }
            if code { return run.text.replacingOccurrences(of: "\u{2028}", with: "\n") }
            return styled(run.text, marks: run.style.marks, monospaced: run.style.font?.monospaced == true)
        }.joined()
    }

    private static func styled(_ text: String, marks: InlineMarks, monospaced: Bool) -> String {
        guard !text.isEmpty else { return "" }
        let segments = text.components(separatedBy: "\u{2028}")
        return segments.map { segment -> String in
            // Emphasis delimiters cannot be adjacent to whitespace; keep it outside.
            let leading = String(segment.prefix(while: isWhitespace))
            guard leading.count < segment.count else { return preservingSpaces(segment) }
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
            if marks.contains(.strike) { body = "~~\(body)~~" }
            if marks.contains(.underline) { body = "<u>\(body)</u>" }
            if marks.contains(.italic) { body = "*\(body)*" }
            if marks.contains(.bold) { body = "**\(body)**" }
            return preservingSpaces(leading) + body + preservingSpaces(trailing)
        }.joined(separator: "<br>")
    }

    /// Markdown collapses runs of spaces and treats leading indentation as code.
    /// Keeps every whitespace character: the first ASCII space stays a breakable space,
    /// repeated spaces, tabs and no-break spaces become `&nbsp;`, others (such as U+3000) stay literal.
    private static func preservingSpaces(_ text: String) -> String {
        var result = ""
        var afterSpace = false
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

    private static func isWhitespace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains)
    }

    static func escape(_ text: String) -> String {
        var result = ""
        var previous: Character?
        for character in text {
            switch character {
            case "\\", "`", "*", "_", "[", "]", "<", ">", "~", "|", "$", "=", "%":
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
