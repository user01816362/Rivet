import Foundation

/// Pure-Swift Text-Based Dylib (`.tbd`) normalizer for modern iOS SDKs (e.g. iOS 27.2+).
/// Strips unsupported `arm64e.x1-*` target triples and ensures `arm64-ios` is present
/// alongside `arm64e-ios` (and `arm64e-maccatalyst`) for both TBD v5 JSON and TBD v3/v4 YAML.
public enum SDKTBDNormalizer: Sendable {
    private static let openBracket = UInt8(ascii: "[")
    private static let closeBracket = UInt8(ascii: "]")
    private static let iosNeedle = Array("-ios".utf8)

    /// Normalizes a single `.tbd` document (TBD v5 JSON or TBD v3/v4 YAML).
    /// Returns the original text with `changed == false` if no modifications were required.
    public static func normalizeTBDText(_ text: String) -> (output: String, changed: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (text, false) }

        if trimmed.hasPrefix("{") || trimmed.contains("\"tapi_tbd_version\"") {
            return transformJSONTBD(text)
        }

        if trimmed.hasPrefix("--- !tapi-tbd")
            || trimmed.contains("\n--- !tapi-tbd")
            || trimmed.contains("\r\n--- !tapi-tbd")
            || trimmed.contains("tbd-version:")
            || trimmed.contains("targets:") {
            return transformYAMLTBD(text)
        }

        return (text, false)
    }

    /// Exact byte-preserving `[ ... -ios ... ]` target-list rewriter matching pinned
    /// official Apple `.xip` SDK index per-file SHA-256 digests (`transform == "tbd-arm64"`).
    /// Returns `nil` if a matched bracket list is not valid UTF-8.
    public static func normalizeForXIPIndex(_ input: Data) -> Data? {
        input.withUnsafeBytes { raw -> Data? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var out = Data(capacity: bytes.count + bytes.count / 16)
            var pos = 0
            var copied = 0
            while pos < bytes.count {
                guard bytes[pos] == openBracket, let end = bracketListEnd(bytes, from: pos + 1) else {
                    pos += 1
                    continue
                }
                let body = UnsafeBufferPointer(rebasing: bytes[(pos + 1)..<end])
                guard bufferContains(body, iosNeedle) else {
                    pos += 1
                    continue
                }
                guard let text = String(bytes: body, encoding: .utf8) else { return nil }
                out.append(UnsafeBufferPointer(rebasing: bytes[copied..<pos]))
                out.append(contentsOf: rewriteBracketList(text).utf8)
                pos = end + 1
                copied = pos
            }
            out.append(UnsafeBufferPointer(rebasing: bytes[copied..<bytes.count]))
            return out
        }
    }

    /// Recursively normalizes all non-symlink `.tbd` files under `sdkURL`.
    /// Writes modified files atomically, respects task cancellation, and returns modified count.
    public static func normalizeDirectory(at sdkURL: URL) throws -> Int {
        try Task.checkCancellation()
        let fm = FileManager()
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        guard let enumerator = fm.enumerator(
            at: sdkURL,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else {
            return 0
        }

        var modifiedCount = 0
        for case let fileURL as URL in enumerator {
            try Task.checkCancellation()
            guard fileURL.pathExtension.lowercased() == "tbd" else { continue }
            let values = try? fileURL.resourceValues(forKeys: keys)
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) else {
                continue
            }
            let (output, changed) = normalizeTBDText(text)
            if changed {
                try Data(output.utf8).write(to: fileURL, options: [.atomic])
                modifiedCount += 1
            }
        }
        return modifiedCount
    }

    // MARK: - XIP Bracket-List Helpers

    private static func bracketListEnd(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Int? {
        var i = start
        while i < bytes.count {
            if bytes[i] == closeBracket { return i }
            if bytes[i] == openBracket { return nil }
            i += 1
        }
        return nil
    }

    private static func bufferContains(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        var start = 0
        while start <= limit {
            var matched = true
            for j in 0..<needle.count where haystack[start + j] != needle[j] {
                matched = false
                break
            }
            if matched { return true }
            start += 1
        }
        return false
    }

    private static func rewriteBracketList(_ body: String) -> String {
        var tokens = body
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { stripUnicodeWhitespace(String($0)) }
            .filter { !$0.isEmpty && !$0.hasPrefix("arm64e.x1-") }
        if tokens.contains("arm64e-ios") && !tokens.contains("arm64-ios") {
            tokens.insert("arm64-ios", at: 0)
        }
        return "[ " + tokens.joined(separator: ", ") + " ]"
    }

    private static func stripUnicodeWhitespace(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else {
            return ""
        }
        return String(scalars[first...last])
    }

    // MARK: - Shared Target Normalization

    private static func cleanTargetToken(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            .lowercased()
    }

    internal static func isUnsupportedArm64eX1(_ raw: String) -> Bool {
        let cleaned = cleanTargetToken(raw)
        return cleaned == "arm64e.x1" || cleaned.hasPrefix("arm64e.x1-")
    }

    internal static func normalizeTargetsArray(_ targets: [String]) -> (targets: [String], changed: Bool) {
        var result: [String] = []
        result.reserveCapacity(targets.count + 1)
        var changed = false

        for target in targets {
            if isUnsupportedArm64eX1(target) {
                changed = true
                continue
            }
            result.append(target)
        }

        let cleaned = Set(result.map(cleanTargetToken))
        let hasArm64eTrigger = cleaned.contains("arm64e-ios") || cleaned.contains("arm64e-maccatalyst")
        if hasArm64eTrigger && !cleaned.contains("arm64-ios") {
            let quote = detectQuoteStyle(in: result)
            let inserted = "\(quote)arm64-ios\(quote)"
            if let insertIdx = result.firstIndex(where: {
                let c = cleanTargetToken($0)
                return c == "arm64e-ios" || c == "arm64e-maccatalyst"
            }) {
                result.insert(inserted, at: insertIdx)
            } else {
                result.append(inserted)
            }
            changed = true
        }
        return (result, changed)
    }

    private static func detectQuoteStyle(in items: [String]) -> String {
        guard let sample = items.first(where: {
            let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.hasPrefix("'") || t.hasPrefix("\"")
        }) else {
            return ""
        }
        return sample.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("'") ? "'" : "\""
    }

    // MARK: - TBD v5 JSON

    private static func transformJSONTBD(_ text: String) -> (output: String, changed: Bool) {
        guard let data = text.data(using: .utf8),
              let jsonObj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let rootDict = jsonObj as? [String: Any] else {
            return (text, false)
        }
        var changed = false
        let transformed = transformJSONDict(rootDict, changed: &changed)
        guard changed else { return (text, false) }

        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let outData = try? JSONSerialization.data(withJSONObject: transformed, options: options),
              var outText = String(data: outData, encoding: .utf8) else {
            return (text, false)
        }
        if text.hasSuffix("\r\n") {
            outText = outText.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
        } else if text.hasSuffix("\n") {
            outText += "\n"
        }
        return (outText, true)
    }

    private static func transformJSONDict(_ dict: [String: Any], changed: inout Bool) -> [String: Any] {
        var result = dict
        for (key, value) in dict {
            if key == "targets", let targets = value as? [String] {
                let (normalized, didChange) = normalizeTargetsArray(targets)
                if didChange {
                    result[key] = normalized
                    changed = true
                }
            } else if key == "target_info", let entries = value as? [[String: Any]] {
                let (normalized, didChange) = normalizeJSONTargetInfo(entries)
                if didChange {
                    result[key] = normalized
                    changed = true
                }
            } else if key == "uuids", let entries = value as? [[String: Any]] {
                let filtered = entries.filter { entry in
                    guard let target = entry["target"] as? String else { return true }
                    return !isUnsupportedArm64eX1(target)
                }
                if filtered.count != entries.count {
                    result[key] = filtered
                    changed = true
                }
            } else if let nested = value as? [String: Any] {
                result[key] = transformJSONDict(nested, changed: &changed)
            } else if let nestedArray = value as? [Any] {
                result[key] = transformJSONArray(nestedArray, changed: &changed)
            }
        }
        return result
    }

    private static func transformJSONArray(_ array: [Any], changed: inout Bool) -> [Any] {
        var result: [Any] = []
        result.reserveCapacity(array.count)
        for element in array {
            if let dict = element as? [String: Any] {
                let hadTargets = (dict["targets"] as? [String]).map { !$0.isEmpty } ?? false
                let transformed = transformJSONDict(dict, changed: &changed)
                if hadTargets, let updated = transformed["targets"] as? [String], updated.isEmpty {
                    changed = true
                    continue
                }
                result.append(transformed)
            } else if let nested = element as? [Any] {
                result.append(transformJSONArray(nested, changed: &changed))
            } else {
                result.append(element)
            }
        }
        return result
    }

    private static func normalizeJSONTargetInfo(
        _ entries: [[String: Any]]
    ) -> (entries: [[String: Any]], changed: Bool) {
        var result: [[String: Any]] = []
        result.reserveCapacity(entries.count + 1)
        var changed = false

        for entry in entries {
            if let target = entry["target"] as? String, isUnsupportedArm64eX1(target) {
                changed = true
                continue
            }
            result.append(entry)
        }

        let names = Set(result.compactMap { ($0["target"] as? String).map(cleanTargetToken) })
        let needsArm64 = (names.contains("arm64e-ios") || names.contains("arm64e-maccatalyst")) && !names.contains("arm64-ios")
        if needsArm64, let idx = result.firstIndex(where: {
            guard let t = $0["target"] as? String else { return false }
            let c = cleanTargetToken(t)
            return c == "arm64e-ios" || c == "arm64e-maccatalyst"
        }) {
            var cloned = result[idx]
            cloned["target"] = "arm64-ios"
            result.insert(cloned, at: idx)
            changed = true
        }
        return (result, changed)
    }
}
