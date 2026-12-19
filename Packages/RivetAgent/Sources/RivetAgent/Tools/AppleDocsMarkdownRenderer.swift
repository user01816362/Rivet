import Foundation

/// Internal deterministic renderer translating Apple Developer DocC JSON structures
/// (declarations, parameters, discussion blocks, inline content, and topics) into
/// bounded UTF-8 Markdown.
enum AppleDocsMarkdownRenderer {
    static func renderDeclarations(_ section: [String: Any]) -> String {
        guard let declarations = section["declarations"] as? [[String: Any]] else { return "" }
        var chunks: [String] = []
        for decl in declarations {
            guard let tokens = decl["tokens"] as? [[String: Any]] else { continue }
            let code = tokens.compactMap { $0["text"] as? String }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !code.isEmpty {
                chunks.append("```swift\n\(code)\n```")
            }
        }
        return chunks.joined(separator: "\n\n")
    }

    static func renderParameters(
        _ section: [String: Any],
        references: [String: [String: Any]]
    ) -> String {
        guard let params = section["parameters"] as? [[String: Any]] else { return "" }
        var lines: [String] = []
        for param in params {
            guard let name = param["name"] as? String else { continue }
            let contentBlocks = param["content"] as? [[String: Any]] ?? []
            let desc = renderContentBlocks(contentBlocks, references: references)
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("- `\(name)`: \(desc)")
        }
        return lines.joined(separator: "\n")
    }

    static func renderContentBlocks(
        _ blocks: [[String: Any]],
        references: [String: [String: Any]]
    ) -> String {
        var rendered: [String] = []
        for block in blocks {
            let type = block["type"] as? String ?? ""
            switch type {
            case "heading":
                let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let level = min(6, max(2, (block["level"] as? Int ?? 3) + 1))
                if !text.isEmpty {
                    rendered.append("\(String(repeating: "#", count: level)) \(text)")
                }
            case "paragraph":
                let text = renderInlineContent(block["inlineContent"] as? [[String: Any]] ?? [], references: references)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { rendered.append(text) }
            case "codeListing":
                let lang = (block["syntax"] as? String ?? "swift").trimmingCharacters(in: .whitespacesAndNewlines)
                let codeLines = block["code"] as? [String] ?? []
                if !codeLines.isEmpty {
                    rendered.append("```\(lang)\n\(codeLines.joined(separator: "\n"))\n```")
                }
            case "unorderedList", "orderedList":
                let items = block["items"] as? [[String: Any]] ?? []
                var listLines: [String] = []
                for (idx, item) in items.enumerated() {
                    let sub = renderContentBlocks(item["content"] as? [[String: Any]] ?? [], references: references)
                        .replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !sub.isEmpty else { continue }
                    let bullet = (type == "orderedList") ? "\(idx + 1)." : "-"
                    listLines.append("\(bullet) \(sub)")
                }
                if !listLines.isEmpty { rendered.append(listLines.joined(separator: "\n")) }
            case "aside":
                let style = (block["style"] as? String ?? "Note").capitalized
                let sub = renderContentBlocks(block["content"] as? [[String: Any]] ?? [], references: references)
                if !sub.isEmpty {
                    rendered.append("> **\(style):** \(sub.replacingOccurrences(of: "\n", with: "\n> "))")
                }
            default:
                break
            }
        }
        return rendered.joined(separator: "\n\n")
    }

    static func renderInlineContent(
        _ items: [[String: Any]],
        references: [String: [String: Any]]
    ) -> String {
        var out = ""
        for item in items {
            let type = item["type"] as? String ?? ""
            switch type {
            case "text":
                out.append(item["text"] as? String ?? "")
            case "codeVoice":
                let code = item["code"] as? String ?? ""
                if !code.isEmpty { out.append("`\(code)`") }
            case "emphasis":
                let inner = renderInlineContent(item["inlineContent"] as? [[String: Any]] ?? [], references: references)
                if !inner.isEmpty { out.append("*\(inner)*") }
            case "strong":
                let inner = renderInlineContent(item["inlineContent"] as? [[String: Any]] ?? [], references: references)
                if !inner.isEmpty { out.append("**\(inner)**") }
            case "reference":
                if let identifier = item["identifier"] as? String,
                   let ref = references[identifier],
                   let refTitle = ref["title"] as? String {
                    out.append("`\(refTitle)`")
                } else if let overridden = item["overridingTitle"] as? String {
                    out.append("`\(overridden)`")
                }
            default:
                if let text = item["text"] as? String {
                    out.append(text)
                }
            }
        }
        return out
    }

    static func renderTopics(
        _ topics: [[String: Any]],
        references: [String: [String: Any]]
    ) -> String {
        var sections: [String] = []
        for topic in topics.prefix(12) {
            let title = (topic["title"] as? String ?? "Related").trimmingCharacters(in: .whitespacesAndNewlines)
            let identifiers = topic["identifiers"] as? [String] ?? []
            var lines: [String] = ["### \(title)"]
            for identifier in identifiers.prefix(15) {
                if let ref = references[identifier] {
                    let refTitle = (ref["title"] as? String) ?? identifier
                    let abs = renderInlineContent(ref["abstract"] as? [[String: Any]] ?? [], references: references)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if abs.isEmpty {
                        lines.append("- `\(refTitle)`")
                    } else {
                        lines.append("- `\(refTitle)`: \(abs)")
                    }
                } else {
                    lines.append("- `\(identifier)`")
                }
            }
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    static func truncateUTF8(_ text: String, maxBytes: Int) -> (String, Bool) {
        if text.utf8.count <= maxBytes {
            return (text, false)
        }
        let suffix = "\n\n...[truncated to \(maxBytes) bytes]"
        let budget = max(64, maxBytes - suffix.utf8.count)
        var out = ""
        var used = 0
        for scalar in text.unicodeScalars {
            let scalarSize = String(scalar).utf8.count
            if used + scalarSize > budget { break }
            out.unicodeScalars.append(scalar)
            used += scalarSize
        }
        return (out + suffix, true)
    }
}
