import Foundation

/// Supported block-level structures in Rivet's documented GitHub Flavored Markdown (GFM) subset.
///
/// Documented subset:
/// - ATX headings (`#` through `######` followed by space)
/// - Paragraphs (raw HTML is kept inert as plain text; remote images become inert references)
/// - Bulleted and numbered lists (preserving original numbering; indent capped at `maxListIndent`)
/// - Block quotes (`>`)
/// - Thematic breaks (`---`, `***`, `___`)
/// - Fenced code blocks (verbatim content, including unclosed streaming fences)
/// - GFM tables (preserving escaped pipes `\|` and pipes inside inline backtick code spans)
public enum MarkdownBlockKind: Codable, Hashable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(text: String, indent: Int)
    case numbered(number: Int, text: String, indent: Int)
    case quote(String)
    case rule
    case code(language: String?, code: String, isClosed: Bool)
    case table(headers: [String], rows: [[String]])
}

/// Stable, identifiable Markdown block suitable for cached rendering during streaming.
public struct MarkdownBlock: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let revision: Int
    public let kind: MarkdownBlockKind

    public init(id: String, revision: Int = 0, kind: MarkdownBlockKind) {
        self.id = id
        self.revision = revision
        self.kind = kind
    }

    /// Computes a deterministic, process-stable FNV-1a content revision for a block kind.
    ///
    /// Identical finalized blocks always yield the same revision whether parsed one-shot
    /// or assembled incrementally across arbitrary UTF-8 byte boundaries, while provisional
    /// mutations (such as a paragraph becoming a table or an open fence closing) produce a
    /// distinct revision automatically.
    public static func contentRevision(for kind: MarkdownBlockKind) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3

        func mix(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= prime
        }

        func mix(_ string: String) {
            for byte in string.utf8 {
                mix(byte)
            }
            mix(0xFF)
        }

        func mix(_ int: Int) {
            var value = UInt64(bitPattern: Int64(int))
            for _ in 0..<8 {
                mix(UInt8(truncatingIfNeeded: value))
                value >>= 8
            }
        }

        switch kind {
        case .heading(let level, let text):
            mix(1)
            mix(level)
            mix(text)
        case .paragraph(let text):
            mix(2)
            mix(text)
        case .bullet(let text, let indent):
            mix(3)
            mix(indent)
            mix(text)
        case .numbered(let number, let text, let indent):
            mix(4)
            mix(number)
            mix(indent)
            mix(text)
        case .quote(let text):
            mix(5)
            mix(text)
        case .rule:
            mix(6)
        case .code(let language, let code, let isClosed):
            mix(7)
            mix(language ?? "")
            mix(isClosed ? 1 : 0)
            mix(code)
        case .table(let headers, let rows):
            mix(8)
            mix(headers.count)
            for header in headers {
                mix(header)
            }
            mix(rows.count)
            for row in rows {
                mix(row.count)
                for cell in row {
                    mix(cell)
                }
            }
        }

        return Int(hash & 0x7FFF_FFFF_FFFF_FFFF)
    }
}

/// Safe inline spans parsed from Markdown block text without executing raw HTML or auto-fetching images.
public enum MarkdownInlineSpan: Codable, Hashable, Sendable {
    case text(String)
    case emphasis(String)
    case strong(String)
    case inlineCode(String)
    case link(label: String, destination: String, host: String?, isTrustedLocalRecord: Bool)
    case inertImageReference(alt: String, urlString: String, host: String?)
}
