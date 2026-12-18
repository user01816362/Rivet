import Darwin
import Foundation

/// Outcome of an APFS-first copy operation.
public enum CloneOutcome: String, Codable, Hashable, Sendable {
    case clonedAPFS
    case copiedFallback
}

/// Separate logical, allocated, and volume-available storage measurements.
/// Reported as an estimate because APFS copy-on-write clones share extents.
public struct StorageMeasurement: Codable, Hashable, Sendable {
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let volumeAvailableBytes: Int64?
    public let isEstimate: Bool

    public init(
        logicalBytes: UInt64,
        allocatedBytes: UInt64,
        volumeAvailableBytes: Int64?,
        isEstimate: Bool = true
    ) {
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.volumeAvailableBytes = volumeAvailableBytes
        self.isEstimate = isEstimate
    }
}

/// APFS clone-first file operations, backup exclusions, and logical vs. allocated storage measurement.
public enum APFSStorageHelper {
    /// Attempts a zero-copy APFS `clonefile(2)` first.
    /// Falls back to `FileManager.default.copyItem` ONLY when the filesystem reports
    /// `ENOTSUP`, `EXDEV`, or `EOPNOTSUPP`. Permission, I/O, space, and existence errors
    /// (`EACCES`, `EPERM`, `EIO`, `ENOSPC`, `EEXIST`, `ENOENT`, etc.) are surfaced directly
    /// and never masked by a fallback copy.
    public static func cloneOrCopy(from source: URL, to destination: URL) throws -> CloneOutcome {
        let rc: Int32 = source.path.withCString { srcPath in
            destination.path.withCString { dstPath in
                Darwin.clonefile(srcPath, dstPath, 0)
            }
        }

        if rc == 0 {
            return .clonedAPFS
        }

        let err = errno
        if err == ENOTSUP || err == EXDEV || err == EOPNOTSUPP {
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                return .copiedFallback
            } catch {
                let nsError = error as NSError
                let fallbackCode: Int32 = nsError.domain == NSPOSIXErrorDomain
                    ? Int32(nsError.code)
                    : err
                throw RivetCoreError.cloneOrCopyFailed(
                    source: source.path,
                    destination: destination.path,
                    errnoCode: fallbackCode,
                    message: error.localizedDescription
                )
            }
        }

        let message: String
        if let cStr = Darwin.strerror(err) {
            message = String(cString: cStr)
        } else {
            message = "POSIX error \(err)"
        }
        throw RivetCoreError.cloneOrCopyFailed(
            source: source.path,
            destination: destination.path,
            errnoCode: err,
            message: message
        )
    }

    /// Marks or unmarks `url` as excluded from iCloud/device backups (`isExcludedFromBackup`).
    public static func setExcludedFromBackup(_ excluded: Bool, at url: URL) throws {
        do {
            var mutableURL = url
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = excluded
            try mutableURL.setResourceValues(resourceValues)
        } catch {
            throw RivetCoreError.backupExclusionFailed(
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }

    /// Measures logical bytes (`fileSizeKey`), physical allocated bytes (`fileAllocatedSizeKey`),
    /// and volume available capacity for important usage separately.
    public static func measureDirectory(at url: URL) -> StorageMeasurement {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .fileAllocatedSizeKey,
            .totalFileAllocatedSizeKey
        ]

        var logicalTotal: UInt64 = 0
        var allocatedTotal: UInt64 = 0

        let rootValues = try? url.resourceValues(forKeys: keys)
        if rootValues?.isRegularFile == true && rootValues?.isSymbolicLink != true {
            accumulateSizes(from: rootValues, logical: &logicalTotal, allocated: &allocatedTotal)
        } else if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) {
            while let item = enumerator.nextObject() as? URL {
                guard let values = try? item.resourceValues(forKeys: keys) else {
                    continue
                }
                // Skip symlinks so targets are never double-counted or followed outside the tree.
                if values.isSymbolicLink == true {
                    continue
                }
                guard values.isRegularFile == true else {
                    continue
                }
                accumulateSizes(from: values, logical: &logicalTotal, allocated: &allocatedTotal)
            }
        }

        let volumeAvailable = queryVolumeAvailableBytes(near: url)
        return StorageMeasurement(
            logicalBytes: logicalTotal,
            allocatedBytes: allocatedTotal,
            volumeAvailableBytes: volumeAvailable,
            isEstimate: true
        )
    }

    // MARK: - Private Helpers

    private static func accumulateSizes(
        from values: URLResourceValues?,
        logical: inout UInt64,
        allocated: inout UInt64
    ) {
        if let fileSize = values?.fileSize, fileSize > 0 {
            let (next, overflow) = logical.addingReportingOverflow(UInt64(fileSize))
            logical = overflow ? UInt64.max : next
        }
        let allocValue = values?.fileAllocatedSize ?? values?.totalFileAllocatedSize
        if let allocSize = allocValue, allocSize > 0 {
            let (next, overflow) = allocated.addingReportingOverflow(UInt64(allocSize))
            allocated = overflow ? UInt64.max : next
        }
    }

    private static func queryVolumeAvailableBytes(near url: URL) -> Int64? {
        var probe = url
        for _ in 0..<8 {
            if let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let available = values.volumeAvailableCapacityForImportantUsage {
                return available
            }
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path {
                break
            }
            probe = parent
        }
        return nil
    }
}
