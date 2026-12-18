import Foundation

/// High-level capability need described by an agent or user task before provisioning any backend.
public enum AgentTaskRequirement: Hashable, Sendable {
    case staticMetadataAnalysis
    case linuxTooling(packages: [String], requiresNetwork: Bool)
    case appleTargetBuild(hasLocalToolchain: Bool, hasRemoteRunner: Bool)
    case firmwareMetadataComparison
}

/// Host environment inputs supplied to `EnvironmentPlanner` so decisions remain deterministic and testable.
public struct EnvironmentPlanContext: Codable, Hashable, Sendable {
    public let availableDiskBytes: UInt64
    public let overlappingJobsReservedBytes: UInt64
    public let networkAllowed: Bool
    public let remoteRunnerConfiguredAndApproved: Bool
    public let cachedBaseImageDigests: Set<String>
    public let preferredDistributionID: String?
    public let pinnedPackageVersions: [String: String]
    public let availablePackageVersions: [String: Set<String>]?
    public let requireExplicitPackagePins: Bool
    public let cloneFallbackPossible: Bool
    public let expectedWriteGrowthBytes: UInt64
    public let expectedOutputStagingBytes: UInt64
    public let safetyReserveBytes: UInt64
    public let requestedRetentionPolicy: RetentionPolicy
    public let supportsPartialFirmwareFetch: Bool
    public let firmwareComponentBytes: UInt64?
    public let firmwareFullArchiveBytes: UInt64?

    public init(
        availableDiskBytes: UInt64 = 10 * 1_073_741_824, // 10 GiB
        overlappingJobsReservedBytes: UInt64 = 0,
        networkAllowed: Bool = true,
        remoteRunnerConfiguredAndApproved: Bool = false,
        cachedBaseImageDigests: Set<String> = [],
        preferredDistributionID: String? = nil,
        pinnedPackageVersions: [String: String] = [:],
        availablePackageVersions: [String: Set<String>]? = nil,
        requireExplicitPackagePins: Bool = false,
        cloneFallbackPossible: Bool = true,
        expectedWriteGrowthBytes: UInt64 = 200 * 1_048_576, // 200 MiB
        expectedOutputStagingBytes: UInt64 = 50 * 1_048_576, // 50 MiB
        safetyReserveBytes: UInt64 = StorageBudgetInput.defaultSafetyReserveBytes,
        requestedRetentionPolicy: RetentionPolicy = .autoDeleteOS,
        supportsPartialFirmwareFetch: Bool = true,
        firmwareComponentBytes: UInt64? = nil,
        firmwareFullArchiveBytes: UInt64? = nil
    ) {
        self.availableDiskBytes = availableDiskBytes
        self.overlappingJobsReservedBytes = overlappingJobsReservedBytes
        self.networkAllowed = networkAllowed
        self.remoteRunnerConfiguredAndApproved = remoteRunnerConfiguredAndApproved
        self.cachedBaseImageDigests = Set(cachedBaseImageDigests.map { $0.lowercased() })
        self.preferredDistributionID = preferredDistributionID
        self.pinnedPackageVersions = pinnedPackageVersions
        self.availablePackageVersions = availablePackageVersions
        self.requireExplicitPackagePins = requireExplicitPackagePins
        self.cloneFallbackPossible = cloneFallbackPossible
        self.expectedWriteGrowthBytes = expectedWriteGrowthBytes
        self.expectedOutputStagingBytes = expectedOutputStagingBytes
        self.safetyReserveBytes = safetyReserveBytes
        self.requestedRetentionPolicy = requestedRetentionPolicy
        self.supportsPartialFirmwareFetch = supportsPartialFirmwareFetch
        self.firmwareComponentBytes = firmwareComponentBytes
        self.firmwareFullArchiveBytes = firmwareFullArchiveBytes
    }
}

/// Selects the smallest compatible backend for a task and surfaces every storage, network,
/// verification, or target-mismatch blocker up front without silent substitution.
public struct EnvironmentPlanner: Sendable {
    public let catalog: LinuxImageCatalog

    public init(catalog: LinuxImageCatalog = LinuxImageCatalog()) {
        self.catalog = catalog
    }

    public func plan(
        requirement: AgentTaskRequirement,
        context: EnvironmentPlanContext = EnvironmentPlanContext()
    ) -> EnvironmentPlanDecision {
        switch requirement {
        case .staticMetadataAnalysis:
            return planStaticMetadataAnalysis(context: context)
        case .linuxTooling(let packages, let requiresNetwork):
            return planLinuxTooling(
                packages: packages,
                requiresNetwork: requiresNetwork,
                context: context
            )
        case .appleTargetBuild(let hasLocalToolchain, let hasRemoteRunner):
            return planAppleTargetBuild(
                hasLocalToolchain: hasLocalToolchain,
                hasRemoteRunner: hasRemoteRunner,
                context: context
            )
        case .firmwareMetadataComparison:
            return planFirmwareMetadataComparison(context: context)
        }
    }

    // MARK: - Route Planners

    private func planStaticMetadataAnalysis(
        context: EnvironmentPlanContext
    ) -> EnvironmentPlanDecision {
        let budgetInput = StorageBudgetInput(
            remainingDownloadBytes: 0,
            expandedStagingBytes: 0,
            privateCopyBytes: 0,
            writeGrowthBytes: 0,
            cloneFallbackPossible: false,
            outputStagingBytes: context.expectedOutputStagingBytes,
            safetyReserveBytes: 0,
            overlappingJobsReservedBytes: context.overlappingJobsReservedBytes
        )
        let (breakdown, verdict) = StorageBudgetCalculator.evaluatePreflight(
            input: budgetInput,
            availableVolumeBytes: context.availableDiskBytes
        )
        var blockers: [String] = []
        if case .insufficient(_, let recommendation) = verdict {
            blockers.append("Insufficient disk space for report outputs: \(recommendation)")
        }

        return EnvironmentPlanDecision(
            selectedBackend: .nativeIOSWorkspace,
            oneSentenceRationale: "Uses the built-in native iOS workspace parser for read-only static metadata analysis without downloading a Linux image, Apple SDK, or IPSW.",
            requiresNetwork: false,
            requiredDownloadBytes: nil,
            estimatedPeakBytes: breakdown.peakBytes,
            pinnedImage: nil,
            blockers: blockers,
            retentionPolicy: context.requestedRetentionPolicy
        )
    }

    private func planLinuxTooling(
        packages: [String],
        requiresNetwork: Bool,
        context: EnvironmentPlanContext
    ) -> EnvironmentPlanDecision {
        var blockers: [String] = []

        let selectedImage: VerifiedLinuxImage?
        if let preferredID = context.preferredDistributionID {
            selectedImage = catalog.image(withID: preferredID)
            if selectedImage == nil {
                blockers.append(
                    "Requested Linux image '\(preferredID)' is not in the curated ARM64 catalog."
                )
            }
        } else {
            selectedImage = catalog.preferredImage(forPackages: packages)
            if selectedImage == nil {
                blockers.append("No verified ARM64 Linux image is available in the catalog.")
            }
        }

        var verifiedPinnedImage: VerifiedLinuxImage?
        if let candidate = selectedImage {
            if candidate.architecture.lowercased() != "arm64" {
                blockers.append(
                    "Image '\(candidate.id)' targets '\(candidate.architecture)' instead of arm64; Rivet never silently changes architecture."
                )
            } else if !candidate.hasValidExpectedSHA256 {
                blockers.append(
                    "Image '\(candidate.id)' is missing a valid pinned SHA-256 digest; unverified images are blocked and never substituted."
                )
            } else {
                verifiedPinnedImage = candidate
            }
        }

        let packageBlockers = LinuxImageCatalog.validatePinnedPackages(
            requestedPackages: packages,
            pinnedVersions: context.pinnedPackageVersions,
            availableVersions: context.availablePackageVersions,
            requireExplicitPins: context.requireExplicitPackagePins
        )
        blockers.append(contentsOf: packageBlockers)

        let hasCachedBase: Bool
        if let pinned = verifiedPinnedImage {
            hasCachedBase = context.cachedBaseImageDigests.contains(pinned.expectedSHA256.lowercased())
        } else {
            hasCachedBase = false
        }

        let needsBaseDownload = (verifiedPinnedImage != nil) && !hasCachedBase
        let effectiveRequiresNetwork = requiresNetwork || needsBaseDownload
        if effectiveRequiresNetwork && !context.networkAllowed {
            if needsBaseDownload {
                blockers.append(
                    "Network policy denies downloading the verified ARM64 base image, and no compatible cached base is available locally."
                )
            } else {
                blockers.append(
                    "Network policy denies network access required by the requested Linux task."
                )
            }
        }

        let remainingDownload: UInt64 = needsBaseDownload ? (verifiedPinnedImage?.downloadBytes ?? 0) : 0
        let expandedStaging: UInt64 = needsBaseDownload ? (verifiedPinnedImage?.expandedBytes ?? 0) : 0
        let privateCopy: UInt64 = verifiedPinnedImage?.expandedBytes ?? 0

        let budgetInput = StorageBudgetInput(
            remainingDownloadBytes: remainingDownload,
            expandedStagingBytes: expandedStaging,
            privateCopyBytes: privateCopy,
            writeGrowthBytes: context.expectedWriteGrowthBytes,
            cloneFallbackPossible: context.cloneFallbackPossible,
            outputStagingBytes: context.expectedOutputStagingBytes,
            safetyReserveBytes: context.safetyReserveBytes,
            overlappingJobsReservedBytes: context.overlappingJobsReservedBytes
        )
        let (breakdown, verdict) = StorageBudgetCalculator.evaluatePreflight(
            input: budgetInput,
            availableVolumeBytes: context.availableDiskBytes
        )
        if case .insufficient(_, let recommendation) = verdict {
            blockers.append("Insufficient disk budget for disposable ARM64 Linux environment: \(recommendation)")
        }

        let rationale: String
        if let pinned = verifiedPinnedImage, hasCachedBase {
            rationale = "Selects a disposable ARM64 Linux environment reusing the locally cached \(pinned.distributionName) \(pinned.release) base image for Linux tooling."
        } else if let pinned = verifiedPinnedImage {
            rationale = "Selects a disposable ARM64 Linux environment using the verified \(pinned.distributionName) \(pinned.release) image because the task requires Linux packages or scripts."
        } else {
            rationale = "Selects a disposable ARM64 Linux environment for Linux tooling, paused until the missing verified image or package blocker is resolved."
        }

        return EnvironmentPlanDecision(
            selectedBackend: .disposableARM64Linux,
            oneSentenceRationale: rationale,
            requiresNetwork: effectiveRequiresNetwork,
            requiredDownloadBytes: needsBaseDownload ? verifiedPinnedImage?.downloadBytes : nil,
            estimatedPeakBytes: breakdown.peakBytes,
            pinnedImage: verifiedPinnedImage,
            blockers: blockers,
            retentionPolicy: context.requestedRetentionPolicy
        )
    }

    private func planAppleTargetBuild(
        hasLocalToolchain: Bool,
        hasRemoteRunner: Bool,
        context: EnvironmentPlanContext
    ) -> EnvironmentPlanDecision {
        let budgetInput = StorageBudgetInput(
            remainingDownloadBytes: 0,
            expandedStagingBytes: 0,
            privateCopyBytes: 0,
            writeGrowthBytes: context.expectedWriteGrowthBytes,
            cloneFallbackPossible: false,
            outputStagingBytes: context.expectedOutputStagingBytes,
            safetyReserveBytes: context.safetyReserveBytes,
            overlappingJobsReservedBytes: context.overlappingJobsReservedBytes
        )
        let (breakdown, verdict) = StorageBudgetCalculator.evaluatePreflight(
            input: budgetInput,
            availableVolumeBytes: context.availableDiskBytes
        )

        var blockers: [String] = []
        if case .insufficient(_, let recommendation) = verdict {
            blockers.append("Insufficient local disk space for Apple target build staging: \(recommendation)")
        }

        if hasLocalToolchain {
            return EnvironmentPlanDecision(
                selectedBackend: .nativeIOSWorkspace,
                oneSentenceRationale: "Uses the proven local Apple-target toolchain inside the native iOS workspace without provisioning Linux or uploading workspace files.",
                requiresNetwork: false,
                requiredDownloadBytes: nil,
                estimatedPeakBytes: breakdown.peakBytes,
                pinnedImage: nil,
                blockers: blockers,
                retentionPolicy: context.requestedRetentionPolicy
            )
        }

        if hasRemoteRunner && context.remoteRunnerConfiguredAndApproved {
            if !context.networkAllowed {
                blockers.append(
                    "Network policy denies connecting to the explicitly approved remote Apple build runner."
                )
            }
            return EnvironmentPlanDecision(
                selectedBackend: .optionalRemoteRunner,
                oneSentenceRationale: "Routes the Apple target build to the explicitly configured and approved remote runner because no local Apple toolchain is present and Linux cannot build iOS targets.",
                requiresNetwork: true,
                requiredDownloadBytes: nil,
                estimatedPeakBytes: breakdown.peakBytes,
                pinnedImage: nil,
                blockers: blockers,
                retentionPolicy: context.requestedRetentionPolicy
            )
        }

        if hasRemoteRunner && !context.remoteRunnerConfiguredAndApproved {
            blockers.append(
                "Missing local Apple-target toolchain; remote runner requires explicit configuration and user approval before uploading workspace data (ARM64 Linux cannot substitute for an Apple target)."
            )
        } else {
            blockers.append(
                "Missing proven local Apple-target toolchain and no configured remote Apple runner (ARM64 Linux cannot substitute for an iOS or Apple target)."
            )
        }

        return EnvironmentPlanDecision(
            selectedBackend: .nativeIOSWorkspace,
            oneSentenceRationale: "Flags the missing Apple-target toolchain inside the native iOS workspace and refuses to substitute ARM64 Linux or an unapproved remote runner.",
            requiresNetwork: false,
            requiredDownloadBytes: nil,
            estimatedPeakBytes: breakdown.peakBytes,
            pinnedImage: nil,
            blockers: blockers,
            retentionPolicy: context.requestedRetentionPolicy
        )
    }

    private func planFirmwareMetadataComparison(
        context: EnvironmentPlanContext
    ) -> EnvironmentPlanDecision {
        var blockers: [String] = []
        let downloadBytes: UInt64?

        if context.supportsPartialFirmwareFetch {
            downloadBytes = context.firmwareComponentBytes
        } else {
            downloadBytes = context.firmwareFullArchiveBytes
            if context.firmwareFullArchiveBytes == nil {
                blockers.append(
                    "Partial firmware component fetch is unsupported and full archive size must be disclosed before downloading a complete firmware image."
                )
            }
        }

        let requiresNetwork = (downloadBytes ?? 0) > 0
        if requiresNetwork && !context.networkAllowed {
            blockers.append(
                "Network policy denies fetching the authorized firmware metadata components."
            )
        }

        let budgetInput = StorageBudgetInput(
            remainingDownloadBytes: downloadBytes ?? 0,
            expandedStagingBytes: 0,
            privateCopyBytes: 0,
            writeGrowthBytes: 0,
            cloneFallbackPossible: false,
            outputStagingBytes: context.expectedOutputStagingBytes,
            safetyReserveBytes: context.safetyReserveBytes,
            overlappingJobsReservedBytes: context.overlappingJobsReservedBytes
        )
        let (breakdown, verdict) = StorageBudgetCalculator.evaluatePreflight(
            input: budgetInput,
            availableVolumeBytes: context.availableDiskBytes
        )
        if case .insufficient(_, let recommendation) = verdict {
            blockers.append("Insufficient disk space for firmware metadata comparison: \(recommendation)")
        }

        return EnvironmentPlanDecision(
            selectedBackend: .nativeIOSWorkspace,
            oneSentenceRationale: "Uses the native iOS workspace for read-only firmware metadata component extraction without booting firmware or provisioning a Linux guest.",
            requiresNetwork: requiresNetwork,
            requiredDownloadBytes: downloadBytes,
            estimatedPeakBytes: breakdown.peakBytes,
            pinnedImage: nil,
            blockers: blockers,
            retentionPolicy: context.requestedRetentionPolicy
        )
    }
}
