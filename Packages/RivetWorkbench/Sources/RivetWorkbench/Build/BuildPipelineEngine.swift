import Foundation
import RivetCore

/// Honest build preflight planner and Swift/Clang compiler diagnostic parser.
/// Never fakes a successful compile when a verified compiler or compatible SDK is absent,
/// distinguishes compile/link/package/sign/launch/test stages, blocks Linux `.so` substitution
/// for Apple/iOS `.dylib` targets, and explicitly labels remote runner builds.
public enum BuildPipelineEngine {
    /// Parses real Swift (`swiftc`) and Clang compiler diagnostic lines of the form
    /// `path/File.swift:42:13: error: message` (or without column: `path/File.c:12: warning: message`).
    public static func parseCompilerDiagnostics(from log: String) -> [CompilerDiagnostic] {
        let normalized = log.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var diagnostics: [CompilerDiagnostic] = []
        var counter = 0

        for rawLine in lines {
            let lineText = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !lineText.isEmpty,
                  let parsed = parseSingleDiagnosticLine(lineText, sequence: counter + 1) else {
                continue
            }
            counter += 1
            diagnostics.append(parsed)
        }
        return diagnostics
    }

    /// Validates whether an artifact file extension is platform-compatible with the target.
    /// Explicitly rejects Linux `.so` artifacts standing in for Apple/iOS `.dylib` or framework targets.
    public static func validateArtifactCompatibility(
        targetKind: BuildTargetKind,
        targetTriple: String,
        artifactFilename: String
    ) -> String? {
        let loweredTriple = targetTriple.lowercased()
        let loweredName = artifactFilename.lowercased()
        let isAppleTarget = targetKind == .swiftUIApp
            || targetKind == .framework
            || loweredTriple.contains("apple")
            || loweredTriple.contains("ios")
            || loweredTriple.contains("darwin")

        if isAppleTarget && (loweredName.hasSuffix(".so") || loweredName.contains(".so.")) {
            return "Rejected incompatible artifact '\(artifactFilename)': a Linux shared object (.so) cannot stand in for an Apple/iOS \(targetKind.rawValue) (\(targetTriple))."
        }

        if targetKind == .linuxCLI && loweredName.hasSuffix(".dylib") {
            return "Rejected incompatible artifact '\(artifactFilename)': a Mach-O .dylib cannot stand in for a Linux CLI executable."
        }
        return nil
    }

    /// Evaluates toolchain, SDK, target-platform, and execution-location prerequisites without
    /// ever faking a passed compilation or fabricated output digest.
    public static func preflightPlan(
        for spec: BuildConfigurationSpec,
        installedSDKs: [InstalledSDKRecord],
        hasLocalCompilerToolchain: Bool
    ) -> BuildRunResult {
        let isRemote = spec.executionLocation == .remoteRunner
        let runID = UUID().uuidString.lowercased()
        let createdAt = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        var logLines = buildHeaderLogLines(spec: spec, isRemote: isRemote)
        var blockingReason: String?

        let appleTarget = isAppleTarget(spec)
        let linuxTarget = isLinuxTarget(spec)
        let matchingSDK = findMatchingActiveSDK(for: spec, in: installedSDKs)

        // 1. Platform / binary compatibility guard (Linux .so / Linux guest cannot build iOS .dylib)
        if appleTarget && (spec.executionLocation == .linuxGuest || spec.sdkName.lowercased().contains("linux") || spec.sdkName.lowercased().hasSuffix(".so")) {
            blockingReason =
                "Blocked: A Linux guest, Linux SDK, or Linux shared object (.so) cannot stand in for an Apple/iOS target (\(spec.targetTriple)). Select a verified Apple SDK on a compatible Darwin toolchain or an explicitly approved remote macOS runner."
        } else if appleTarget, let sdk = matchingSDK, isLinuxSDK(sdk) {
            blockingReason =
                "Blocked: Installed SDK '\(sdk.name)' targets Linux (\(sdk.targetTriple)); a Linux .so toolchain cannot stand in for an Apple/iOS \(spec.targetKind.rawValue) (\(spec.targetTriple))."
        } else if spec.targetKind == .linuxCLI && spec.executionLocation == .localNative {
            blockingReason =
                "Blocked: Linux CLI target (\(spec.targetTriple)) cannot compile or run on local native iOS. Use a disposable ARM64 Linux guest or an explicit remote runner."
        } else if linuxTarget, let sdk = matchingSDK, !isLinuxSDK(sdk) {
            blockingReason =
                "Blocked: Installed SDK '\(sdk.name)' (\(sdk.targetTriple)) does not match Linux target '\(spec.targetTriple)'."
        }

        // 2. SDK verification check for non-remote executions (and mismatch checks)
        if blockingReason == nil && !isRemote {
            guard let sdk = matchingSDK else {
                blockingReason =
                    "Missing verified SDK '\(spec.sdkName)' for target triple '\(spec.targetTriple)'. Import or install a matching SDK in SDK Manager before compiling."
                logLines.append("preflight: error: \(blockingReason ?? "")")
                return makeBlockedResult(
                    id: runID,
                    spec: spec,
                    reason: blockingReason ?? "Missing SDK",
                    logLines: logLines,
                    isRemote: isRemote,
                    createdAt: createdAt
                )
            }
            logLines.append("preflight: verified SDK '\(sdk.name)' \(sdk.version) (\(sdk.targetTriple), sha256=\(sdk.sha256.prefix(12)))")
        }

        // 3. Local compiler toolchain availability check
        if blockingReason == nil && spec.executionLocation == .localNative && !hasLocalCompilerToolchain {
            blockingReason =
                "Missing verified local compiler toolchain for '\(spec.targetTriple)'. Static analysis and source editing remain available; attach a verified local compiler toolchain or select an explicitly labeled remote runner."
        }

        if let blockingReason {
            logLines.append("preflight: error: \(blockingReason)")
            return makeBlockedResult(
                id: runID,
                spec: spec,
                reason: blockingReason,
                logLines: logLines,
                isRemote: isRemote,
                createdAt: createdAt
            )
        }

        // Prerequisites passed — still NEVER mark compile/link/package as `.passed` during preflight!
        let executionLabel = isRemote ? "remote runner (explicit consent required)" : spec.executionLocation.rawValue
        let isStandaloneLaunchable = (spec.targetKind == .swiftUIApp || spec.targetKind == .linuxCLI)

        let signStage: BuildStageReceipt
        if spec.targetKind == .linuxCLI {
            signStage = BuildStageReceipt(
                id: "\(runID)-sign",
                stage: .sign,
                status: .skipped,
                detail: "Code signing is not required for Linux ELF CLI artifacts.",
                elapsedSeconds: 0
            )
        } else {
            signStage = BuildStageReceipt(
                id: "\(runID)-sign",
                stage: .sign,
                status: .pendingDevice,
                detail: "Signing state '\(spec.signingState)' queued separately after packaging (or explicit Files handoff to Vela).",
                elapsedSeconds: 0
            )
        }

        let launchStage = BuildStageReceipt(
            id: "\(runID)-launch",
            stage: .launch,
            status: isStandaloneLaunchable ? .pendingDevice : .skipped,
            detail: isStandaloneLaunchable
                ? "Launch verification is tracked separately from compile/link/package/sign on \(executionLabel)."
                : "Libraries and frameworks do not launch standalone; verify via a companion host harness app.",
            elapsedSeconds: 0
        )

        let stages: [BuildStageReceipt] = [
            BuildStageReceipt(
                id: "\(runID)-compile",
                stage: .compile,
                status: .pendingDevice,
                detail: "Preflight passed; ready to compile \(spec.languages.joined(separator: ", ")) for \(spec.targetTriple) on \(executionLabel).",
                elapsedSeconds: 0
            ),
            BuildStageReceipt(
                id: "\(runID)-link",
                stage: .link,
                status: .pendingDevice,
                detail: "Ready to link \(spec.targetKind.rawValue) (\(spec.architecture), min OS \(spec.minimumOS)).",
                elapsedSeconds: 0
            ),
            BuildStageReceipt(
                id: "\(runID)-package",
                stage: .package,
                status: .pendingDevice,
                detail: "Ready to package verified build output with SHA-256 receipt.",
                elapsedSeconds: 0
            ),
            signStage,
            launchStage,
            BuildStageReceipt(
                id: "\(runID)-test",
                stage: .test,
                status: .pendingDevice,
                detail: "Ready to execute pinned fixture tests after packaging.",
                elapsedSeconds: 0
            )
        ]

        logLines.append("preflight: ready (\(executionLabel)); no build output produced until execution runs.")
        return BuildRunResult(
            id: runID,
            spec: spec,
            stages: stages,
            diagnostics: [],
            logText: logLines.joined(separator: "\n"),
            outputDigest: nil,
            isRemote: isRemote,
            createdAt: createdAt
        )
    }

    // MARK: - Private Helpers

    private static func makeBlockedResult(
        id: String,
        spec: BuildConfigurationSpec,
        reason: String,
        logLines: [String],
        isRemote: Bool,
        createdAt: Date
    ) -> BuildRunResult {
        let stages: [BuildStageReceipt] = [
            BuildStageReceipt(id: "\(id)-compile", stage: .compile, status: .blocked, detail: reason, elapsedSeconds: 0),
            BuildStageReceipt(id: "\(id)-link", stage: .link, status: .blocked, detail: "Blocked by compile prerequisite.", elapsedSeconds: 0),
            BuildStageReceipt(id: "\(id)-package", stage: .package, status: .blocked, detail: "Blocked by link prerequisite.", elapsedSeconds: 0),
            BuildStageReceipt(id: "\(id)-sign", stage: .sign, status: .blocked, detail: "Blocked by package prerequisite.", elapsedSeconds: 0),
            BuildStageReceipt(id: "\(id)-launch", stage: .launch, status: .blocked, detail: "Blocked by prior build stages.", elapsedSeconds: 0),
            BuildStageReceipt(id: "\(id)-test", stage: .test, status: .blocked, detail: "Blocked by prior build stages.", elapsedSeconds: 0)
        ]

        return BuildRunResult(
            id: id,
            spec: spec,
            stages: stages,
            diagnostics: [],
            logText: logLines.joined(separator: "\n"),
            outputDigest: nil,
            isRemote: isRemote,
            createdAt: createdAt
        )
    }

    private static func buildHeaderLogLines(spec: BuildConfigurationSpec, isRemote: Bool) -> [String] {
        let remoteTag = isRemote ? "REMOTE" : "LOCAL"
        return [
            "[\(remoteTag)] target=\(spec.targetKind.rawValue) arch=\(spec.architecture) triple=\(spec.targetTriple)",
            "sdk=\(spec.sdkName) minOS=\(spec.minimumOS) config=\(spec.configuration.rawValue) signing=\(spec.signingState)",
            "languages=\(spec.languages.joined(separator: ",")) location=\(spec.executionLocation.rawValue)",
            "dependencies=\(spec.dependencyLockSummary.isEmpty ? "none" : spec.dependencyLockSummary.joined(separator: "; "))"
        ]
    }

    private static func isAppleTarget(_ spec: BuildConfigurationSpec) -> Bool {
        if spec.targetKind == .swiftUIApp || spec.targetKind == .framework {
            return true
        }
        let triple = spec.targetTriple.lowercased()
        let sdk = spec.sdkName.lowercased()
        return triple.contains("apple") || triple.contains("ios") || triple.contains("darwin")
            || sdk.contains("ios") || sdk.contains("iphone") || sdk.contains("darwin")
    }

    private static func isLinuxTarget(_ spec: BuildConfigurationSpec) -> Bool {
        spec.targetKind == .linuxCLI || spec.targetTriple.lowercased().contains("linux")
    }

    private static func isLinuxSDK(_ sdk: InstalledSDKRecord) -> Bool {
        let p = sdk.platform.lowercased()
        let t = sdk.targetTriple.lowercased()
        let n = sdk.name.lowercased()
        return p.contains("linux") || t.contains("linux") || n.contains("linux") || n.hasSuffix(".so")
    }

    private static func isIOSDeviceSDK(_ sdk: InstalledSDKRecord) -> Bool {
        guard !isLinuxSDK(sdk) else { return false }
        let combined = [sdk.platform, sdk.canonicalName, sdk.name, sdk.targetTriple]
            .joined(separator: " ")
            .lowercased()
        let forbidden = ["simulator", "macosx", "watchos", "appletvos", "xros", "driverkit"]
        if forbidden.contains(where: { combined.contains($0) }) {
            return false
        }
        return combined.contains("iphoneos") || combined.contains("ios")
    }

    private static func findMatchingActiveSDK(
        for spec: BuildConfigurationSpec,
        in sdks: [InstalledSDKRecord]
    ) -> InstalledSDKRecord? {
        if let exact = sdks.first(where: { sdk in
            guard sdk.isActive else { return false }
            let nameMatch = sdk.name.caseInsensitiveCompare(spec.sdkName) == .orderedSame
            let canonicalMatch = sdk.canonicalName.caseInsensitiveCompare(spec.sdkName) == .orderedSame
            let tripleMatch = sdk.targetTriple.caseInsensitiveCompare(spec.targetTriple) == .orderedSame
            return nameMatch || canonicalMatch || tripleMatch
        }) {
            return exact
        }

        if isAppleTarget(spec) && !isLinuxTarget(spec) {
            return sdks.first { sdk in
                sdk.isActive && isIOSDeviceSDK(sdk)
            }
        }
        return nil
    }

    private static func parseSingleDiagnosticLine(_ line: String, sequence: Int) -> CompilerDiagnostic? {
        let markers: [(token: String, severity: CompilerDiagnosticSeverity)] = [
            (": error: ", .error),
            (": warning: ", .warning),
            (": note: ", .note)
        ]

        var earliestRange: Range<String.Index>?
        var matchedSeverity: CompilerDiagnosticSeverity?

        for marker in markers {
            if let range = line.range(of: marker.token, options: [.caseInsensitive]) {
                if let currentEarliest = earliestRange {
                    if range.lowerBound < currentEarliest.lowerBound {
                        earliestRange = range
                        matchedSeverity = marker.severity
                    }
                } else {
                    earliestRange = range
                    matchedSeverity = marker.severity
                }
            }
        }

        guard let range = earliestRange, let severity = matchedSeverity else {
            return nil
        }

        let locationPart = String(line[..<range.lowerBound])
        let messagePart = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard !messagePart.isEmpty else { return nil }

        guard let lastColon = locationPart.lastIndex(of: ":") else {
            return nil
        }
        let trailingStr = String(locationPart[locationPart.index(after: lastColon)...])
        guard let trailingNumber = Int(trailingStr), trailingNumber >= 0 else {
            return nil
        }

        let beforeLastColon = String(locationPart[..<lastColon])
        let filePath: String
        let lineNum: Int
        let colNum: Int

        if let prevColon = beforeLastColon.lastIndex(of: ":"),
           let parsedLine = Int(beforeLastColon[beforeLastColon.index(after: prevColon)...]),
           parsedLine > 0 {
            filePath = String(beforeLastColon[..<prevColon])
            lineNum = parsedLine
            colNum = trailingNumber
        } else {
            guard trailingNumber > 0 else { return nil }
            filePath = beforeLastColon
            lineNum = trailingNumber
            colNum = 0
        }

        guard !filePath.isEmpty else { return nil }
        return CompilerDiagnostic(
            id: "diag-\(sequence)-\(lineNum)-\(colNum)-\(severity.rawValue)",
            filePath: filePath,
            line: lineNum,
            column: colNum,
            severity: severity,
            message: messagePart
        )
    }
}
