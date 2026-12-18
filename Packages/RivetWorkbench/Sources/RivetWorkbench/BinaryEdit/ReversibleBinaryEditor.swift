import Darwin
import Foundation
import RivetCore

/// Bounded hex reader and strictly reversible scratch-copy binary patcher.
/// Never mutates original files, rejects stale/overlapping/size-changing/encrypted inputs,
/// and always surfaces code-signature invalidation warnings.
public enum ReversibleBinaryEditor {
    public static let maxHexPageBytes: Int = 4_096

    public static let signatureInvalidationWarning =
        "Modifying bytes in a signed binary invalidates its original code signature. "
        + "A patched binary never retains its original signature; rebuild from source when available or re-sign explicitly."

    /// Reads a bounded hex page (max 4,096 bytes) via `BoundedFileReader`.
    public static func readHexPage(
        at url: URL,
        offset: UInt64,
        length: Int = 256,
        includeARM64: Bool = false
    ) throws -> HexPage {
        guard length >= 0 else {
            throw RivetCoreError.offsetOutOfBounds(offset: offset, requested: length, fileSize: 0)
        }
        guard length <= maxHexPageBytes else {
            throw RivetWorkbenchError.binaryPageTooLarge(requested: length, limit: maxHexPageBytes)
        }

        let reader = try BoundedFileReader(url: url)
        let data = try reader.readUpTo(offset: offset, maxCount: length)
        let formattedLines = formatHexLines(bytes: data, baseOffset: offset)
        let arm64Lines = includeARM64 ? ARM64DecoderSummary.summarize(bytes: data, baseOffset: offset) : []

        return HexPage(
            offset: offset,
            totalFileSize: reader.fileSize,
            bytes: data,
            formattedLines: formattedLines,
            arm64Summary: arm64Lines
        )
    }

    /// Validates a fixed-size patch plan against the file on disk without mutating any bytes.
    public static func previewPatch(
        at url: URL,
        expectedOriginalSHA256: String?,
        entries: [BinaryPatchEntry],
        requiresUnencrypted: Bool = true
    ) throws -> BinaryPatchPreview {
        let reader = try BoundedFileReader(url: url)
        let actualSHA256 = try StreamingHasher.sha256Hex(ofFileAt: url)
        let machO = MachOPatchInspector.inspect(reader: reader)

        func rejected(_ reason: String) -> BinaryPatchPreview {
            BinaryPatchPreview(
                targetPath: url.path,
                architecture: machO.architecture,
                originalSHA256: actualSHA256,
                entries: entries,
                signatureImpactWarning: signatureInvalidationWarning,
                isValid: false,
                rejectionReason: reason
            )
        }

        if requiresUnencrypted && machO.isEncrypted {
            return rejected(
                "Encrypted Mach-O slice detected (cryptid != 0). Protected binaries are an explicit analysis boundary and cannot be patched."
            )
        }

        guard !entries.isEmpty else {
            return rejected("No patch entries were provided.")
        }

        if let expectedDigest = expectedOriginalSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expectedDigest.isEmpty,
           expectedDigest.lowercased() != actualSHA256.lowercased() {
            return rejected(
                "Stale input rejected: expected SHA-256 \(expectedDigest.lowercased()) does not match current file SHA-256 \(actualSHA256)."
            )
        }

        struct ByteSpan {
            let start: UInt64
            let end: UInt64
            let label: String
        }
        var spans: [ByteSpan] = []
        spans.reserveCapacity(entries.count)

        for entry in entries {
            let expected = Data(entry.expectedBytes)
            let replacement = Data(entry.replacementBytes)

            guard !expected.isEmpty, !replacement.isEmpty else {
                return rejected("Patch entry '\(entry.label)' must specify non-empty expected and replacement bytes.")
            }

            guard expected.count == replacement.count else {
                return rejected(
                    "Size change rejected for '\(entry.label)': expected \(expected.count) bytes, replacement has \(replacement.count) bytes. Fixed-size in-place editing cannot represent size shifts."
                )
            }

            let (endOffset, overflow) = entry.fileOffset.addingReportingOverflow(UInt64(expected.count))
            guard !overflow, endOffset <= reader.fileSize else {
                return rejected(
                    "Out-of-bounds range for '\(entry.label)': offset \(entry.fileOffset) + \(expected.count) exceeds file size \(reader.fileSize)."
                )
            }

            spans.append(ByteSpan(start: entry.fileOffset, end: endOffset, label: entry.label))
        }

        let sortedSpans = spans.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
        if sortedSpans.count > 1 {
            for idx in 1..<sortedSpans.count {
                let prev = sortedSpans[idx - 1]
                let curr = sortedSpans[idx]
                if curr.start < prev.end {
                    return rejected(
                        "Overlapping patch ranges rejected between '\(prev.label)' and '\(curr.label)'."
                    )
                }
            }
        }

        for entry in entries {
            let expected = Data(entry.expectedBytes)
            let onDisk = try reader.readData(offset: entry.fileOffset, count: expected.count)
            if onDisk != expected {
                return rejected(
                    "Stale bytes rejected for '\(entry.label)' at offset 0x\(String(entry.fileOffset, radix: 16)): file bytes no longer match expected bytes."
                )
            }
        }

        return BinaryPatchPreview(
            targetPath: url.path,
            architecture: machO.architecture,
            originalSHA256: actualSHA256,
            entries: entries,
            signatureImpactWarning: signatureInvalidationWarning,
            isValid: true,
            rejectionReason: nil
        )
    }

    /// Applies a validated patch strictly inside a new scratch copy while preserving an immutable
    /// `.rivet_backup` and leaving `sourceURL` completely untouched.
    public static func applyPatchInScratchCopy(
        sourceURL: URL,
        scratchDirectory: URL,
        expectedOriginalSHA256: String?,
        entries: [BinaryPatchEntry]
    ) throws -> BinaryPatchReceipt {
        let preview = try previewPatch(
            at: sourceURL,
            expectedOriginalSHA256: expectedOriginalSHA256,
            entries: entries,
            requiresUnencrypted: true
        )
        guard preview.isValid else {
            throw RivetWorkbenchError.binaryPatchRejected(
                reason: preview.rejectionReason ?? "Patch preview validation failed."
            )
        }

        do {
            try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        } catch {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "scratch-prepare",
                reason: error.localizedDescription
            )
        }

        let runID = String(UUID().uuidString.lowercased().prefix(8))
        let safeFilename = SafePath.sanitizedFilename(sourceURL.lastPathComponent, fallback: "artifact.bin")
        let runDir = try SafePath.resolve(relativePath: "patch-\(runID)", inside: scratchDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

        let scratchFileURL = try SafePath.resolve(relativePath: safeFilename, inside: runDir)
        let backupFileURL = try SafePath.resolve(relativePath: "\(safeFilename).rivet_backup", inside: runDir)
        let tempFileURL = try SafePath.resolve(relativePath: ".\(safeFilename).tmp-\(runID)", inside: runDir)

        var movedTemp = false
        defer {
            if !movedTemp, FileManager.default.fileExists(atPath: tempFileURL.path) {
                try? FileManager.default.removeItem(at: tempFileURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: backupFileURL)
        _ = backupFileURL.path.withCString { Darwin.chmod($0, mode_t(0o444)) }

        let backupSHA256 = try StreamingHasher.sha256Hex(ofFileAt: backupFileURL)
        guard backupSHA256 == preview.originalSHA256 else {
            throw RivetWorkbenchError.binaryPatchVerificationFailed(
                expectedSHA256: preview.originalSHA256,
                actualSHA256: backupSHA256
            )
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: tempFileURL)
        _ = tempFileURL.path.withCString { Darwin.chmod($0, mode_t(0o644)) }

        try writePatchEntries(entries, to: tempFileURL)

        do {
            try FileManager.default.moveItem(at: tempFileURL, to: scratchFileURL)
            movedTemp = true
        } catch {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "patch-atomic-replace",
                reason: error.localizedDescription
            )
        }

        // Re-read every patched range and verify original remained immutable.
        let verifyReader = try BoundedFileReader(url: scratchFileURL)
        for entry in entries {
            let expectedAfter = Data(entry.replacementBytes)
            let actualAfter = try verifyReader.readData(offset: entry.fileOffset, count: expectedAfter.count)
            guard actualAfter == expectedAfter else {
                throw RivetWorkbenchError.binaryIOFailed(
                    stage: "patch-post-verify",
                    reason: "Written bytes at offset 0x\(String(entry.fileOffset, radix: 16)) did not match replacement bytes."
                )
            }
        }

        let patchedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: scratchFileURL)
        let sourceAfterSHA256 = try StreamingHasher.sha256Hex(ofFileAt: sourceURL)
        guard sourceAfterSHA256 == preview.originalSHA256 else {
            throw RivetWorkbenchError.binaryPatchVerificationFailed(
                expectedSHA256: preview.originalSHA256,
                actualSHA256: sourceAfterSHA256
            )
        }

        return BinaryPatchReceipt(
            scratchFileURL: scratchFileURL,
            backupFileURL: backupFileURL,
            originalSHA256: preview.originalSHA256,
            patchedSHA256: patchedSHA256,
            appliedEntries: entries,
            signatureInvalidated: true,
            verifiedAfterWrite: true
        )
    }

    /// Restores `receipt.scratchFileURL` from `receipt.backupFileURL` atomically and verifies
    /// that the restored SHA-256 digest matches `receipt.originalSHA256`.
    public static func restoreFromBackup(
        receipt: BinaryPatchReceipt
    ) throws -> (restoredSHA256: String, isByteIdentical: Bool) {
        guard FileManager.default.fileExists(atPath: receipt.backupFileURL.path) else {
            throw RivetWorkbenchError.binaryBackupMissing(path: receipt.backupFileURL.path)
        }

        let backupSHA256 = try StreamingHasher.sha256Hex(ofFileAt: receipt.backupFileURL)
        guard backupSHA256 == receipt.originalSHA256 else {
            throw RivetWorkbenchError.binaryPatchVerificationFailed(
                expectedSHA256: receipt.originalSHA256,
                actualSHA256: backupSHA256
            )
        }

        let parentDir = receipt.scratchFileURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(
            ".restore-\(UUID().uuidString.lowercased().prefix(8))",
            isDirectory: false
        )
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: receipt.backupFileURL, to: tempURL)
        _ = tempURL.path.withCString { Darwin.chmod($0, mode_t(0o644)) }

        do {
            if FileManager.default.fileExists(atPath: receipt.scratchFileURL.path) {
                _ = try FileManager.default.replaceItemAt(receipt.scratchFileURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: receipt.scratchFileURL)
            }
        } catch {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "patch-restore-swap",
                reason: error.localizedDescription
            )
        }

        let restoredSHA256 = try StreamingHasher.sha256Hex(ofFileAt: receipt.scratchFileURL)
        return (restoredSHA256: restoredSHA256, isByteIdentical: restoredSHA256 == receipt.originalSHA256)
    }

    // MARK: - Private Helpers

    private static func writePatchEntries(_ entries: [BinaryPatchEntry], to fileURL: URL) throws {
        let fd = fileURL.path.withCString { Darwin.open($0, O_RDWR | O_CLOEXEC) }
        guard fd >= 0 else {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "patch-open",
                reason: "open() failed with errno \(errno)"
            )
        }
        defer { Darwin.close(fd) }

        for entry in entries {
            let bytes = Data(entry.replacementBytes)
            let (endOffset, overflow) = entry.fileOffset.addingReportingOverflow(UInt64(bytes.count))
            guard !overflow, endOffset <= UInt64(Int64.max) else {
                throw RivetCoreError.arithmeticOverflow(context: "pwrite offset for \(entry.label)")
            }

            var written = 0
            try bytes.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                while written < bytes.count {
                    let offset = off_t(entry.fileOffset) + off_t(written)
                    let remaining = bytes.count - written
                    let rc = Darwin.pwrite(fd, baseAddress.advanced(by: written), remaining, offset)
                    if rc < 0 {
                        let err = errno
                        if err == EINTR { continue }
                        throw RivetWorkbenchError.binaryIOFailed(
                            stage: "patch-write",
                            reason: "pwrite() failed with errno \(err)"
                        )
                    }
                    if rc == 0 {
                        throw RivetWorkbenchError.binaryIOFailed(
                            stage: "patch-write",
                            reason: "pwrite() wrote 0 bytes for '\(entry.label)'"
                        )
                    }
                    written += rc
                }
            }
        }

        if Darwin.fsync(fd) != 0 {
            throw RivetWorkbenchError.binaryIOFailed(
                stage: "patch-fsync",
                reason: "fsync() failed with errno \(errno)"
            )
        }
    }

    private static func formatHexLines(bytes: Data, baseOffset: UInt64) -> [String] {
        guard !bytes.isEmpty else { return [] }
        var lines: [String] = []
        lines.reserveCapacity((bytes.count + 15) / 16)

        var rowOffset = 0
        while rowOffset < bytes.count {
            let (addr, overflow) = baseOffset.addingReportingOverflow(UInt64(rowOffset))
            let rowAddr = overflow ? baseOffset : addr
            let addrHex = hexPadded(rowAddr, width: 8)
            let rowCount = min(16, bytes.count - rowOffset)

            var hexPart = ""
            hexPart.reserveCapacity(49)
            var asciiPart = ""
            asciiPart.reserveCapacity(16)

            for col in 0..<16 {
                if col == 8 {
                    hexPart.append(" ")
                }
                if col < rowCount, let byte = bytes.rivetReadUInt8(at: rowOffset + col) {
                    hexPart.append(hexByte(byte))
                    hexPart.append(col == 15 ? "" : " ")
                    if byte >= 0x20 && byte <= 0x7E {
                        asciiPart.append(Character(UnicodeScalar(byte)))
                    } else {
                        asciiPart.append(".")
                    }
                } else {
                    hexPart.append(col == 15 ? "  " : "   ")
                }
            }

            lines.append("\(addrHex)  \(hexPart)  |\(asciiPart)|")
            rowOffset += 16
        }
        return lines
    }

    private static func hexByte(_ byte: UInt8) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: [digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]], as: UTF8.self)
    }

    private static func hexPadded(_ value: UInt64, width: Int) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }
}
