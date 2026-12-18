import Foundation
import SwiftUI

/// Severity classification detected for individual build/tool log lines.
public enum LogSeverity: String, Codable, Hashable, Sendable {
    case info
    case warning
    case error
}

/// Structured line model rendered inside `CollapsibleLogView`.
public struct LogLineItem: Identifiable, Codable, Hashable, Sendable {
    public let id: Int
    public let text: String
    public let severity: LogSeverity

    public init(id: Int, text: String, severity: LogSeverity) {
        self.id = id
        self.text = text
        self.severity = severity
    }
}

struct ParsedLogSummary: Sendable {
    let lines: [LogLineItem]
    let firstFailureLineID: Int?
    let errorCount: Int
    let warningCount: Int
}

enum CollapsibleLogParser {
    static func parse(_ rawLog: String) -> ParsedLogSummary {
        guard !rawLog.isEmpty else {
            return ParsedLogSummary(lines: [], firstFailureLineID: nil, errorCount: 0, warningCount: 0)
        }
        let rawLines = rawLog
            .replacing("\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var items: [LogLineItem] = []
        items.reserveCapacity(rawLines.count)
        var firstError: Int?
        var errors = 0
        var warnings = 0

        for (idx, text) in rawLines.enumerated() {
            let lineID = idx + 1
            let severity = classifySeverity(text)
            if severity == .error {
                errors += 1
                if firstError == nil {
                    firstError = lineID
                }
            } else if severity == .warning {
                warnings += 1
            }
            items.append(LogLineItem(id: lineID, text: text, severity: severity))
        }
        return ParsedLogSummary(
            lines: items,
            firstFailureLineID: firstError,
            errorCount: errors,
            warningCount: warnings
        )
    }

    static func classifySeverity(_ line: String) -> LogSeverity {
        let lower = line.lowercased()
        if lower.contains("fatal error:")
            || lower.contains("error:")
            || lower.contains("** build failed **")
            || lower.contains("ld: symbol(s) not found")
            || lower.hasPrefix("fail:")
            || lower.contains("command failed") {
            return .error
        }
        if lower.contains("warning:") || lower.hasPrefix("warn:") {
            return .warning
        }
        return .info
    }
}

struct CollapsibleLogLineRow: View {
    let line: LogLineItem
    let isHighlighted: Bool
    let lineNumberWidth: CGFloat
    let palette: RivetPalette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(line.id)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(palette.tertiaryText)
                .frame(minWidth: lineNumberWidth, alignment: .trailing)

            Text(verbatim: line.text)
                .font(.caption)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
        }
        .padding(.vertical, 1)
        .padding(.horizontal, 4)
        .background {
            rowBackground
        }
        .clipShape(.rect(cornerRadius: 4, style: .continuous))
    }

    private var textColor: Color {
        switch line.severity {
        case .error: return palette.statusError
        case .warning: return palette.statusWarning
        case .info: return palette.primaryText
        }
    }

    private var rowBackground: Color {
        if isHighlighted {
            return palette.diffRemoveBackground
        }
        if line.severity == .error {
            return palette.diffRemoveBackground.opacity(0.6)
        }
        return Color.clear
    }
}
