import Foundation
import RivetCore

/// Inputs for peak storage demand estimation before provisioning or modifying a task environment.
/// Implements `AGENT-OS.md`'s exact worst-case formula and explicitly budgets a full copy whenever
/// APFS clone fallback is possible.
public struct StorageBudgetInput: Codable, Hashable, Sendable {
    public static let defaultSafetyReserveBytes: UInt64 = 200 * 1_048_576 // 200 MiB

    public let remainingDownloadBytes: UInt64
    public let expandedStagingBytes: UInt64
    public let privateCopyBytes: UInt64
    public let writeGrowthBytes: UInt64
    public let cloneFallbackPossible: Bool
    public let outputStagingBytes: UInt64
    public let safetyReserveBytes: UInt64
    public let overlappingJobsReservedBytes: UInt64

    public init(
        remainingDownloadBytes: UInt64,
        expandedStagingBytes: UInt64,
        privateCopyBytes: UInt64,
        writeGrowthBytes: UInt64,
        cloneFallbackPossible: Bool = true,
        outputStagingBytes: UInt64,
        safetyReserveBytes: UInt64 = StorageBudgetInput.defaultSafetyReserveBytes,
        overlappingJobsReservedBytes: UInt64 = 0
    ) {
        self.remainingDownloadBytes = remainingDownloadBytes
        self.expandedStagingBytes = expandedStagingBytes
        self.privateCopyBytes = privateCopyBytes
        self.writeGrowthBytes = writeGrowthBytes
        self.cloneFallbackPossible = cloneFallbackPossible
        self.outputStagingBytes = outputStagingBytes
        self.safetyReserveBytes = safetyReserveBytes
        self.overlappingJobsReservedBytes = overlappingJobsReservedBytes
    }
}

/// Transparent breakdown of every term contributing to worst-case peak disk demand.
public struct StoragePeakBreakdown: Codable, Hashable, Sendable {
    public let remainingDownloadBytes: UInt64
    public let expandedStagingBytes: UInt64
    public let privateCopyOrWriteGrowthBytes: UInt64
    public let includesFullCopyFallback: Bool
    public let outputStagingBytes: UInt64
    public let safetyReserveBytes: UInt64
    public let overlappingJobsReservedBytes: UInt64
    public let peakBytes: UInt64
    public let didOverflow: Bool

    public init(
        remainingDownloadBytes: UInt64,
        expandedStagingBytes: UInt64,
        privateCopyOrWriteGrowthBytes: UInt64,
        includesFullCopyFallback: Bool,
        outputStagingBytes: UInt64,
        safetyReserveBytes: UInt64,
        overlappingJobsReservedBytes: UInt64,
        peakBytes: UInt64,
        didOverflow: Bool
    ) {
        self.remainingDownloadBytes = remainingDownloadBytes
        self.expandedStagingBytes = expandedStagingBytes
        self.privateCopyOrWriteGrowthBytes = privateCopyOrWriteGrowthBytes
        self.includesFullCopyFallback = includesFullCopyFallback
        self.outputStagingBytes = outputStagingBytes
        self.safetyReserveBytes = safetyReserveBytes
        self.overlappingJobsReservedBytes = overlappingJobsReservedBytes
        self.peakBytes = peakBytes
        self.didOverflow = didOverflow
    }
}

/// Outcome of comparing worst-case peak demand against available volume capacity.
public enum StoragePreflightVerdict: Codable, Hashable, Sendable {
    case sufficient
    case insufficient(shortfallBytes: UInt64, recommendation: String)

    public var isSufficient: Bool {
        if case .sufficient = self {
            return true
        }
        return false
    }
}

/// Honest post-operation storage report distinguishing logical bytes, allocated bytes,
/// and observed volume free-space change. Always marked `isEstimate = true` because APFS
/// copy-on-write clones share extents.
public struct StorageDeltaReport: Codable, Hashable, Sendable {
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let observedVolumeDeltaBytes: Int64?
    public let sharedReferencesRemaining: Int
    public let isEstimate: Bool
    public let explanation: String

    public init(
        logicalBytes: UInt64,
        allocatedBytes: UInt64,
        observedVolumeDeltaBytes: Int64?,
        sharedReferencesRemaining: Int = 0,
        isEstimate: Bool = true,
        explanation: String? = nil
    ) {
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.observedVolumeDeltaBytes = observedVolumeDeltaBytes
        self.sharedReferencesRemaining = sharedReferencesRemaining
        self.isEstimate = isEstimate
        if let explanation {
            self.explanation = explanation
        } else if sharedReferencesRemaining > 0 {
            self.explanation = "Estimated storage only: APFS copy-on-write extents are still shared by \(sharedReferencesRemaining) remaining reference(s), so reclaimed disk space may be smaller than logical size."
        } else {
            self.explanation = "Estimated storage only: logical size, allocated blocks, and volume free-space delta can differ on APFS volumes."
        }
    }
}

/// Overflow-safe peak storage budget calculator and APFS-honest delta reporter.
public enum StorageBudgetCalculator {
    private static let bytesPerMiB: UInt64 = 1_048_576

    /// Calculates worst-case peak demand using `AGENT-OS.md`'s exact formula:
    /// `peakBytes = remainingDownload + expandedStaging + privateCopyOrWriteGrowth + outputStaging + safetyReserve + overlappingJobsReservedBytes`
    /// where `privateCopyOrWriteGrowth` budgets the full copy whenever `cloneFallbackPossible` is true.
    public static func calculatePeakDemand(_ input: StorageBudgetInput) -> StoragePeakBreakdown {
        var overflowed = false

        let privateCopyBudget: UInt64 = input.cloneFallbackPossible ? input.privateCopyBytes : 0
        let (privateCopyOrWriteGrowth, growthOverflow) = privateCopyBudget
            .addingReportingOverflow(input.writeGrowthBytes)
        if growthOverflow {
            overflowed = true
        }

        let effectivePrivateTerm = growthOverflow ? UInt64.max : privateCopyOrWriteGrowth
        let terms: [UInt64] = [
            input.remainingDownloadBytes,
            input.expandedStagingBytes,
            effectivePrivateTerm,
            input.outputStagingBytes,
            input.safetyReserveBytes,
            input.overlappingJobsReservedBytes
        ]

        var total: UInt64 = 0
        for term in terms {
            let (next, stepOverflow) = total.addingReportingOverflow(term)
            if stepOverflow {
                overflowed = true
                total = UInt64.max
            } else {
                total = next
            }
        }

        return StoragePeakBreakdown(
            remainingDownloadBytes: input.remainingDownloadBytes,
            expandedStagingBytes: input.expandedStagingBytes,
            privateCopyOrWriteGrowthBytes: effectivePrivateTerm,
            includesFullCopyFallback: input.cloneFallbackPossible && input.privateCopyBytes > 0,
            outputStagingBytes: input.outputStagingBytes,
            safetyReserveBytes: input.safetyReserveBytes,
            overlappingJobsReservedBytes: input.overlappingJobsReservedBytes,
            peakBytes: total,
            didOverflow: overflowed
        )
    }

    /// Evaluates whether `availableVolumeBytes` can safely absorb worst-case peak demand.
    public static func evaluatePreflight(
        input: StorageBudgetInput,
        availableVolumeBytes: UInt64
    ) -> (breakdown: StoragePeakBreakdown, verdict: StoragePreflightVerdict) {
        let breakdown = calculatePeakDemand(input)

        if breakdown.didOverflow {
            return (
                breakdown,
                .insufficient(
                    shortfallBytes: UInt64.max,
                    recommendation: "Storage budget overflowed 64-bit bounds; verify image and archive sizes before proceeding."
                )
            )
        }

        if availableVolumeBytes >= breakdown.peakBytes {
            return (breakdown, .sufficient)
        }

        let shortfall = breakdown.peakBytes - availableVolumeBytes
        let shortfallMiB = max(1, (shortfall + bytesPerMiB - 1) / bytesPerMiB)
        let recommendation: String
        if breakdown.includesFullCopyFallback {
            recommendation = "Free at least \(shortfallMiB) MiB (full copy fallback is budgeted), evict unused cached bases, or pause overlapping tasks before continuing."
        } else {
            recommendation = "Free at least \(shortfallMiB) MiB, evict unused cached bases, or pause overlapping tasks before continuing."
        }

        return (breakdown, .insufficient(shortfallBytes: shortfall, recommendation: recommendation))
    }

    /// Captures a live logical, allocated, and volume-available snapshot via `APFSStorageHelper`.
    public static func measureSnapshot(at url: URL) -> StorageMeasurement {
        APFSStorageHelper.measureDirectory(at: url)
    }

    /// Builds an honest post-change `StorageDeltaReport` distinguishing logical size,
    /// allocated size, and observed volume free-space delta (`isEstimate = true`).
    public static func computeDeltaReport(
        before: StorageMeasurement,
        after: StorageMeasurement,
        sharedReferencesRemaining: Int = 0
    ) -> StorageDeltaReport {
        var observedDelta: Int64?
        if let beforeAvail = before.volumeAvailableBytes,
           let afterAvail = after.volumeAvailableBytes {
            let (delta, overflow) = afterAvail.subtractingReportingOverflow(beforeAvail)
            if !overflow {
                observedDelta = delta
            }
        }

        return StorageDeltaReport(
            logicalBytes: after.logicalBytes,
            allocatedBytes: after.allocatedBytes,
            observedVolumeDeltaBytes: observedDelta,
            sharedReferencesRemaining: max(0, sharedReferencesRemaining),
            isEstimate: true
        )
    }
}
