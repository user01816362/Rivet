import Foundation
import RivetCore

/// Parsed metadata and entitlements extracted from an Apple CMS-signed `.mobileprovision` profile.
public struct MobileProvisionSummary: Codable, Hashable, Sendable {
    public let name: String?
    public let appIDName: String?
    public let teamName: String?
    public let teamIdentifiers: [String]
    public let uuid: String?
    public let creationDate: Date?
    public let expirationDate: Date?
    public let provisionsAllDevices: Bool
    public let provisionedDeviceCount: Int
    public let entitlements: [String: String]
    public let relativePath: String?

    public var primaryTeamIdentifier: String? {
        teamIdentifiers.first
    }

    public func isExpired(asOf referenceDate: Date = Date()) -> Bool {
        guard let expirationDate else { return false }
        return expirationDate < referenceDate
    }

    public init(
        name: String?,
        appIDName: String?,
        teamName: String?,
        teamIdentifiers: [String],
        uuid: String?,
        creationDate: Date?,
        expirationDate: Date?,
        provisionsAllDevices: Bool,
        provisionedDeviceCount: Int,
        entitlements: [String: String],
        relativePath: String? = nil
    ) {
        self.name = name
        self.appIDName = appIDName
        self.teamName = teamName
        self.teamIdentifiers = teamIdentifiers
        self.uuid = uuid
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.provisionsAllDevices = provisionsAllDevices
        self.provisionedDeviceCount = provisionedDeviceCount
        self.entitlements = entitlements
        self.relativePath = relativePath
    }
}

/// Entitlement difference between a `.mobileprovision` profile and a signed Mach-O binary.
public struct ProvisioningEntitlementDrift: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(entitlementKey):\(changeKind.rawValue)" }
    public let entitlementKey: String
    public let changeKind: DeltaChangeKind
    public let provisionedValue: String?
    public let signedValue: String?

    public init(
        entitlementKey: String,
        changeKind: DeltaChangeKind,
        provisionedValue: String?,
        signedValue: String?
    ) {
        self.entitlementKey = entitlementKey
        self.changeKind = changeKind
        self.provisionedValue = provisionedValue
        self.signedValue = signedValue
    }
}

/// Extracts CMS-wrapped XML property lists from Apple `.mobileprovision` files and
/// compares provisioned entitlements against signed Mach-O binary entitlements.
public enum MobileProvisionParser {
    private static let maxProfileBytes = 4 * 1024 * 1024

    /// Reads and parses a `.mobileprovision` file on disk using bounded POSIX `pread(2)`.
    public static func parse(url: URL, relativePath: String? = nil) throws -> MobileProvisionSummary {
        let reader = try BoundedFileReader(url: url)
        guard reader.fileSize <= UInt64(maxProfileBytes) else {
            throw RivetAnalysisError.invalidProvisioningProfile(
                reason: "Profile exceeds \(maxProfileBytes) byte safety cap (\(reader.fileSize) bytes)"
            )
        }
        let data = try reader.readData(offset: 0, count: Int(reader.fileSize))
        return try parse(data: data, relativePath: relativePath ?? url.lastPathComponent)
    }

    /// Extracts the embedded XML plist from a CMS/PKCS#7 `.mobileprovision` blob (slice-safe).
    public static func parse(data: Data, relativePath: String? = nil) throws -> MobileProvisionSummary {
        guard data.count <= maxProfileBytes else {
            throw RivetAnalysisError.invalidProvisioningProfile(
                reason: "Profile exceeds \(maxProfileBytes) byte safety cap (\(data.count) bytes)"
            )
        }
        let normalized = Data(data)
        let xmlData = try extractEmbeddedPlistXML(from: normalized)

        guard let obj = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            throw RivetAnalysisError.invalidProvisioningProfile(
                reason: "Embedded XML plist could not be decoded as a dictionary"
            )
        }

        let teamIdentifiers: [String] = {
            if let arr = dict["TeamIdentifier"] as? [String] {
                return arr
            }
            if let single = dict["TeamIdentifier"] as? String {
                return [single]
            }
            return []
        }()

        let provisionedDevices = (dict["ProvisionedDevices"] as? [Any]) ?? []
        var flatEntitlements: [String: String] = [:]
        if let rawEntitlements = dict["Entitlements"] as? [String: Any] {
            for (key, value) in rawEntitlements {
                flatEntitlements[key] = MachODetailExtractors.stringifyPlistValue(value)
            }
        }

        return MobileProvisionSummary(
            name: dict["Name"] as? String,
            appIDName: dict["AppIDName"] as? String,
            teamName: dict["TeamName"] as? String,
            teamIdentifiers: teamIdentifiers,
            uuid: dict["UUID"] as? String,
            creationDate: dict["CreationDate"] as? Date,
            expirationDate: dict["ExpirationDate"] as? Date,
            provisionsAllDevices: (dict["ProvisionsAllDevices"] as? Bool) ?? false,
            provisionedDeviceCount: provisionedDevices.count,
            entitlements: flatEntitlements,
            relativePath: relativePath
        )
    }

    /// Compares entitlements granted by a `.mobileprovision` profile against entitlements signed into a Mach-O slice.
    public static func compareEntitlements(
        profile: MobileProvisionSummary,
        signedEntitlements: [String: String]
    ) -> [ProvisioningEntitlementDrift] {
        var drift: [ProvisioningEntitlementDrift] = []
        let allKeys = Set(profile.entitlements.keys).union(signedEntitlements.keys).sorted()
        for key in allKeys {
            let provVal = profile.entitlements[key]
            let signVal = signedEntitlements[key]
            if provVal == signVal { continue }
            let kind: DeltaChangeKind = (provVal == nil) ? .added : ((signVal == nil) ? .removed : .modified)
            drift.append(
                ProvisioningEntitlementDrift(
                    entitlementKey: key,
                    changeKind: kind,
                    provisionedValue: provVal,
                    signedValue: signVal
                )
            )
        }
        return drift
    }

    private static func extractEmbeddedPlistXML(from data: Data) throws -> Data {
        let xmlStartMarker = Data("<?xml".utf8)
        let plistStartMarker = Data("<plist".utf8)
        let plistEndMarker = Data("</plist>".utf8)

        let startIndex: Data.Index
        if let xmlRange = data.range(of: xmlStartMarker) {
            startIndex = xmlRange.lowerBound
        } else if let plistRange = data.range(of: plistStartMarker) {
            startIndex = plistRange.lowerBound
        } else {
            throw RivetAnalysisError.invalidProvisioningProfile(
                reason: "No embedded XML property list header found inside CMS container"
            )
        }

        guard let endRange = data.range(of: plistEndMarker, in: startIndex..<data.endIndex) else {
            throw RivetAnalysisError.invalidProvisioningProfile(
                reason: "Missing closing </plist> marker inside CMS container"
            )
        }
        return Data(data[startIndex..<endRange.upperBound])
    }
}
