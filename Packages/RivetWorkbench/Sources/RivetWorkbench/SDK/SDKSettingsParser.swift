import Darwin
import Foundation
import RivetCore

/// Metadata summary for a single framework inside an installed iOS SDK.
public struct SDKFrameworkInfo: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { name }

    public let name: String
    public let hasTBD: Bool
    public let hasHeaders: Bool
    public let hasSwiftModule: Bool

    public init(name: String, hasTBD: Bool, hasHeaders: Bool, hasSwiftModule: Bool) {
        self.name = name
        self.hasTBD = hasTBD
        self.hasHeaders = hasHeaders
        self.hasSwiftModule = hasSwiftModule
    }
}

/// Auto-parsed metadata extracted from an `iPhoneOS*.sdk` directory.
public struct SDKParsedMetadata: Codable, Equatable, Hashable, Sendable {
    public let sdkRootURL: URL
    public let version: String
    public let displayName: String
    public let canonicalName: String
    public let platform: String
    public let productBuildVersion: String?
    public let minimumOS: String
    public let validDeploymentTargets: [String]
    public let hasSwiftTesting: Bool
    public let frameworkCount: Int
    public let usrLibStubCount: Int
    public let sdkSettings: [String: String]

    public init(
        sdkRootURL: URL,
        version: String,
        displayName: String,
        canonicalName: String,
        platform: String,
        productBuildVersion: String?,
        minimumOS: String,
        validDeploymentTargets: [String],
        hasSwiftTesting: Bool,
        frameworkCount: Int,
        usrLibStubCount: Int,
        sdkSettings: [String: String]
    ) {
        self.sdkRootURL = sdkRootURL
        self.version = version
        self.displayName = displayName
        self.canonicalName = canonicalName
        self.platform = platform
        self.productBuildVersion = productBuildVersion
        self.minimumOS = minimumOS
        self.validDeploymentTargets = validDeploymentTargets
        self.hasSwiftTesting = hasSwiftTesting
        self.frameworkCount = frameworkCount
        self.usrLibStubCount = usrLibStubCount
        self.sdkSettings = sdkSettings
    }
}

/// Detailed inspection summary for an installed SDK shown in Rivet's SDK Inspector.
public struct SDKInspectionSummary: Codable, Equatable, Hashable, Sendable {
    public let sdkID: String
    public let displayName: String
    public let canonicalName: String
    public let version: String
    public let productBuildVersion: String?
    public let validDeploymentTargets: [String]
    public let hasSwiftTesting: Bool
    public let frameworks: [SDKFrameworkInfo]
    public let usrLibStubCount: Int
    public let sdkSettings: [String: String]
    public let totalByteSize: UInt64

    public init(
        sdkID: String,
        displayName: String,
        canonicalName: String,
        version: String,
        productBuildVersion: String?,
        validDeploymentTargets: [String],
        hasSwiftTesting: Bool,
        frameworks: [SDKFrameworkInfo],
        usrLibStubCount: Int,
        sdkSettings: [String: String],
        totalByteSize: UInt64
    ) {
        self.sdkID = sdkID
        self.displayName = displayName
        self.canonicalName = canonicalName
        self.version = version
        self.productBuildVersion = productBuildVersion
        self.validDeploymentTargets = validDeploymentTargets
        self.hasSwiftTesting = hasSwiftTesting
        self.frameworks = frameworks
        self.usrLibStubCount = usrLibStubCount
        self.sdkSettings = sdkSettings
        self.totalByteSize = totalByteSize
    }
}

/// BFS SDK root locator, `SDKSettings.json`/`SDKSettings.plist` auto-parser, platform validator,
/// and framework/stub inspector for iOS device SDKs (`iPhoneOS`).
public enum SDKSettingsParser: Sendable {
    private static let maxSearchDepth = 6

    private static let forbiddenPlatformTokens: [String] = [
        "iphonesimulator",
        "macosx",
        "watchos",
        "watchsimulator",
        "appletvos",
        "appletvsimulator",
        "xros",
        "xrsimulator",
        "driverkit"
    ]

    /// Performs a breadth-first search (depth <= 6) under `searchRoot` to locate the best-scoring
    /// iOS device SDK root, rejects non-device platforms, and parses full metadata.
    public static func locateAndParseSDK(in searchRoot: URL) throws -> SDKParsedMetadata {
        let sdkRoot = try locateSDKRoot(in: searchRoot)
        let rawSettings = loadSDKSettingsDict(at: sdkRoot)
        try rejectNonDevicePlatform(sdkRoot: sdkRoot, settings: rawSettings)

        let version = extractVersion(sdkRoot: sdkRoot, settings: rawSettings)
        let canonical = extractCanonicalName(version: version, settings: rawSettings)
        let displayName = extractDisplayName(version: version, settings: rawSettings)
        let buildVersion = extractProductBuildVersion(sdkRoot: sdkRoot, settings: rawSettings)
        let validTargets = extractValidDeploymentTargets(settings: rawSettings, fallbackVersion: version)
        let minOS = extractMinimumOS(settings: rawSettings, validTargets: validTargets, fallbackVersion: version)
        let frameworks = listFrameworks(at: sdkRoot)
        let stubCount = countUsrLibStubs(at: sdkRoot)
        let hasTesting = detectSwiftTesting(at: sdkRoot, frameworks: frameworks)
        let flatSettings = flattenSettings(rawSettings)

        return SDKParsedMetadata(
            sdkRootURL: sdkRoot,
            version: version,
            displayName: displayName,
            canonicalName: canonical,
            platform: "iPhoneOS",
            productBuildVersion: buildVersion,
            minimumOS: minOS,
            validDeploymentTargets: validTargets,
            hasSwiftTesting: hasTesting,
            frameworkCount: frameworks.count,
            usrLibStubCount: stubCount,
            sdkSettings: flatSettings
        )
    }

    /// Generates a full `SDKInspectionSummary` for an already-installed SDK directory.
    public static func inspectInstalledSDK(at sdkRootURL: URL, sdkID: String) throws -> SDKInspectionSummary {
        let parsed = try locateAndParseSDK(in: sdkRootURL)
        let frameworks = listFrameworks(at: parsed.sdkRootURL)
        let measurement = APFSStorageHelper.measureDirectory(at: sdkRootURL)

        return SDKInspectionSummary(
            sdkID: sdkID,
            displayName: parsed.displayName,
            canonicalName: parsed.canonicalName,
            version: parsed.version,
            productBuildVersion: parsed.productBuildVersion,
            validDeploymentTargets: parsed.validDeploymentTargets,
            hasSwiftTesting: parsed.hasSwiftTesting,
            frameworks: frameworks,
            usrLibStubCount: parsed.usrLibStubCount,
            sdkSettings: parsed.sdkSettings,
            totalByteSize: measurement.logicalBytes
        )
    }

    // MARK: - BFS Root Discovery

    private static func locateSDKRoot(in searchRoot: URL) throws -> URL {
        let fm = FileManager.default
        var queue: [(url: URL, depth: Int)] = [(searchRoot, 0)]
        var head = 0
        var bestURL: URL?
        var bestScore = 0

        while head < queue.count {
            let (dir, depth) = queue[head]
            head += 1

            let score = scoreCandidateSDKDirectory(dir)
            if score > bestScore {
                bestScore = score
                bestURL = dir
            }

            guard depth < maxSearchDepth else { continue }
            guard let children = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in children.sorted() {
                if name.hasPrefix(".") || name == "__MACOSX" { continue }
                let child = dir.appendingPathComponent(name)
                var st = stat()
                guard child.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    queue.append((child, depth + 1))
                }
            }
        }

        guard let bestURL, bestScore >= 30 else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "No valid iOS SDK root (SDKSettings.json/plist or usr/lib/libSystem.tbd) found within depth \(maxSearchDepth)."
            )
        }
        return bestURL
    }

    private static func scoreCandidateSDKDirectory(_ dir: URL) -> Int {
        let fm = FileManager.default
        var score = 0
        if fm.fileExists(atPath: dir.appendingPathComponent("SDKSettings.json").path) { score += 50 }
        if fm.fileExists(atPath: dir.appendingPathComponent("SDKSettings.plist").path) { score += 40 }
        let libSystem = dir.appendingPathComponent("usr/lib/libSystem.tbd").path
        let libSystemB = dir.appendingPathComponent("usr/lib/libSystem.B.tbd").path
        if fm.fileExists(atPath: libSystem) || fm.fileExists(atPath: libSystemB) { score += 30 }
        if fm.fileExists(atPath: dir.appendingPathComponent("System/Library/Frameworks").path) { score += 15 }
        if dir.lastPathComponent.lowercased().hasSuffix(".sdk") { score += 5 }
        return score
    }

    // MARK: - Platform Guard & Metadata Extraction

    private static func loadSDKSettingsDict(at sdkRoot: URL) -> [String: Any] {
        let jsonURL = sdkRoot.appendingPathComponent("SDKSettings.json")
        if let data = try? Data(contentsOf: jsonURL),
           let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return dict
        }
        let plistURL = sdkRoot.appendingPathComponent("SDKSettings.plist")
        if let data = try? Data(contentsOf: plistURL),
           let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            return dict
        }
        return [:]
    }

    private static func rejectNonDevicePlatform(sdkRoot: URL, settings: [String: Any]) throws {
        var signals: [String] = [sdkRoot.lastPathComponent.lowercased()]
        if let canonical = settings["CanonicalName"] as? String { signals.append(canonical.lowercased()) }
        if let display = settings["DisplayName"] as? String { signals.append(display.lowercased()) }
        if let defaultProps = settings["DefaultProperties"] as? [String: Any],
           let platformName = defaultProps["PLATFORM_NAME"] as? String {
            signals.append(platformName.lowercased())
        }
        if let supportedTargets = settings["SupportedTargets"] as? [String: Any] {
            for key in supportedTargets.keys {
                signals.append(key.lowercased())
            }
        }

        for signal in signals {
            for forbidden in forbiddenPlatformTokens where signal.contains(forbidden) {
                throw RivetWorkbenchError.sdkManifestInvalid(
                    reason: "Unsupported non-device SDK platform detected ('\(signal)'). Only iPhoneOS device SDKs are supported."
                )
            }
            if signal.contains("simulator") {
                throw RivetWorkbenchError.sdkManifestInvalid(
                    reason: "Simulator SDK ('\(signal)') cannot be used for iPhoneOS device builds."
                )
            }
        }
    }

    private static func extractVersion(sdkRoot: URL, settings: [String: Any]) -> String {
        if let version = settings["Version"] as? String, !version.isEmpty {
            return version
        }
        if let canonical = settings["CanonicalName"] as? String {
            let stripped = canonical.lowercased().replacingOccurrences(of: "iphoneos", with: "")
            if !stripped.isEmpty { return stripped }
        }
        let folder = sdkRoot.lastPathComponent
        let digits = folder
            .replacingOccurrences(of: "iPhoneOS", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".sdk", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-_ "))
        return digits.isEmpty ? "unknown" : digits
    }

    private static func extractCanonicalName(version: String, settings: [String: Any]) -> String {
        if let canonical = settings["CanonicalName"] as? String, !canonical.isEmpty {
            return canonical
        }
        return "iphoneos\(version)"
    }

    private static func extractDisplayName(version: String, settings: [String: Any]) -> String {
        if let display = settings["DisplayName"] as? String, !display.isEmpty {
            return display
        }
        return "iOS \(version)"
    }

    private static func extractProductBuildVersion(sdkRoot: URL, settings: [String: Any]) -> String? {
        if let direct = settings["ProductBuildVersion"] as? String, !direct.isEmpty {
            return direct
        }
        let sysVersionURL = sdkRoot.appendingPathComponent("System/Library/CoreServices/SystemVersion.plist")
        if let data = try? Data(contentsOf: sysVersionURL),
           let dict = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
           let build = dict["ProductBuildVersion"] as? String, !build.isEmpty {
            return build
        }
        return nil
    }

    private static func extractValidDeploymentTargets(settings: [String: Any], fallbackVersion: String) -> [String] {
        if let supported = settings["SupportedTargets"] as? [String: Any],
           let iosTarget = supported["iphoneos"] as? [String: Any],
           let targets = iosTarget["ValidDeploymentTargets"] as? [String],
           !targets.isEmpty {
            return targets
        }
        if let defaultTarget = settings["DefaultDeploymentTarget"] as? String, !defaultTarget.isEmpty {
            return [defaultTarget]
        }
        return fallbackVersion == "unknown" ? [] : [fallbackVersion]
    }

    private static func extractMinimumOS(settings: [String: Any], validTargets: [String], fallbackVersion: String) -> String {
        if let minVal = settings["MinimalDisplayName"] as? String, !minVal.isEmpty {
            return minVal
        }
        if let supported = settings["SupportedTargets"] as? [String: Any],
           let iosTarget = supported["iphoneos"] as? [String: Any],
           let minTarget = iosTarget["MinimumDeploymentTarget"] as? String, !minTarget.isEmpty {
            return minTarget
        }
        return validTargets.first ?? fallbackVersion
    }

    // MARK: - Framework & Stub Inspection

    private static func listFrameworks(at sdkRoot: URL) -> [SDKFrameworkInfo] {
        let fm = FileManager.default
        let searchRoots = [
            sdkRoot.appendingPathComponent("System/Library/Frameworks"),
            sdkRoot.appendingPathComponent("Developer/Library/Frameworks")
        ]
        var seen = Set<String>()
        var results: [SDKFrameworkInfo] = []

        for frameworksDir in searchRoots {
            guard let items = try? fm.contentsOfDirectory(atPath: frameworksDir.path) else { continue }
            for item in items where item.hasSuffix(".framework") {
                let name = String(item.dropLast(".framework".count))
                guard seen.insert(name).inserted else { continue }
                let fwURL = frameworksDir.appendingPathComponent(item)
                let hasTBD = fm.fileExists(atPath: fwURL.appendingPathComponent("\(name).tbd").path)
                let hasHeaders = fm.fileExists(atPath: fwURL.appendingPathComponent("Headers").path)
                    || fm.fileExists(atPath: fwURL.appendingPathComponent("Modules").path)
                let hasSwiftMod = fm.fileExists(atPath: fwURL.appendingPathComponent("Modules/\(name).swiftmodule").path)
                    || fm.fileExists(atPath: sdkRoot.appendingPathComponent("usr/lib/swift/\(name).swiftmodule").path)
                results.append(SDKFrameworkInfo(
                    name: name,
                    hasTBD: hasTBD,
                    hasHeaders: hasHeaders,
                    hasSwiftModule: hasSwiftMod
                ))
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func countUsrLibStubs(at sdkRoot: URL) -> Int {
        let usrLib = sdkRoot.appendingPathComponent("usr/lib")
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: usrLib.path) else { return 0 }
        return items.filter { $0.lowercased().hasSuffix(".tbd") }.count
    }

    private static func detectSwiftTesting(at sdkRoot: URL, frameworks: [SDKFrameworkInfo]) -> Bool {
        if frameworks.contains(where: { $0.name == "Testing" }) { return true }
        let fm = FileManager.default
        let probes = [
            "Developer/Library/Frameworks/Testing.framework",
            "usr/lib/swift/Testing.swiftmodule",
            "System/Library/Frameworks/Testing.framework"
        ]
        return probes.contains { fm.fileExists(atPath: sdkRoot.appendingPathComponent($0).path) }
    }

    private static func flattenSettings(_ dict: [String: Any]) -> [String: String] {
        var flat: [String: String] = [:]
        for (key, value) in dict {
            switch value {
            case let str as String:
                flat[key] = str
            case let num as NSNumber:
                flat[key] = num.stringValue
            case let arr as [String]:
                flat[key] = arr.joined(separator: ", ")
            default:
                break
            }
        }
        return flat
    }
}
