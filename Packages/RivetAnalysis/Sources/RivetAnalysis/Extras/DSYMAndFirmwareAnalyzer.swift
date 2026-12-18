import Foundation
import RivetCore

/// Correlates `.dSYM` / Mach-O UUIDs with Apple `.ips` JSON crash reports (without overclaiming
/// full DWARF line-table symbolication) and compares read-only IPSW `BuildManifest.plist` files.
public enum DSYMAndFirmwareAnalyzer {
    // MARK: - .ips Crash Report Parsing & dSYM UUID Correlation

    /// Parses an Apple `.ips` v2 (two-part JSON) or single-object JSON crash report.
    public static func parseIPSReport(data: Data) throws -> CrashCorrelationReport {
        let (header, body) = try decodeIPSJSONObjects(data: Data(data))

        let incidentID = (header["incident_id"] as? String) ?? (body["incident"] as? String)
        let appName = (header["app_name"] as? String) ?? (body["procName"] as? String)
        let osVersion: String? = {
            if let str = header["os_version"] as? String { return str }
            if let osDict = body["osVersion"] as? [String: Any] {
                let train = osDict["train"] as? String ?? ""
                let build = osDict["build"] as? String ?? ""
                let combined = [train, build].filter { !$0.isEmpty }.joined(separator: " ")
                return combined.isEmpty ? nil : combined
            }
            return nil
        }()

        let rawImages = (body["usedImages"] as? [[String: Any]]) ?? []
        let usedImages: [CrashBinaryImage] = rawImages.map { img in
            let rawUUID = (img["uuid"] as? String) ?? ""
            return CrashBinaryImage(
                name: (img["name"] as? String) ?? "unknown",
                path: img["path"] as? String,
                uuid: normalizeUUID(rawUUID),
                architecture: img["arch"] as? String,
                baseAddress: unsignedInt64(img["base"]),
                size: unsignedInt64(img["size"])
            )
        }

        let threads = (body["threads"] as? [[String: Any]]) ?? []
        var crashingThreadIndex: Int? = (body["faultingThread"] as? Int)
        if crashingThreadIndex == nil {
            crashingThreadIndex = threads.firstIndex { ($0["triggered"] as? Bool) == true }
        }

        var crashingFrames: [CrashFrameRecord] = []
        if let tIdx = crashingThreadIndex, tIdx >= 0, tIdx < threads.count {
            let frames = (threads[tIdx]["frames"] as? [[String: Any]]) ?? []
            for (fIdx, frame) in frames.enumerated() {
                let imgIdx = frame["imageIndex"] as? Int
                let image = imgIdx.flatMap { ($0 >= 0 && $0 < usedImages.count) ? usedImages[$0] : nil }
                crashingFrames.append(
                    CrashFrameRecord(
                        frameIndex: fIdx,
                        imageIndex: imgIdx,
                        imageName: image?.name,
                        imageUUID: image?.uuid,
                        imageOffset: unsignedInt64(frame["imageOffset"]),
                        symbol: frame["symbol"] as? String,
                        symbolLocation: unsignedInt64(frame["symbolLocation"])
                    )
                )
            }
        }

        return CrashCorrelationReport(
            incidentID: incidentID,
            appName: appName,
            osVersion: osVersion,
            crashingThreadIndex: crashingThreadIndex,
            crashingFrames: crashingFrames,
            usedImages: usedImages,
            matches: [],
            warnings: []
        )
    }

    /// Correlates an `.ips` crash report on disk against `.dSYM` bundles or Mach-O binaries on disk.
    public static func matchCrashReport(
        ipsURL: URL,
        dsymOrBinaryURLs: [URL]
    ) throws -> CrashCorrelationReport {
        let ipsData = try Data(contentsOf: ipsURL)
        var reports: [MachOBinaryReport] = []
        var warnings: [AnalysisWarning] = []

        for url in dsymOrBinaryURLs {
            let candidates = collectMachOCandidates(from: url)
            for candidateURL in candidates {
                do {
                    let reader = try BoundedFileReader(url: candidateURL)
                    let parsed = try MachOBinaryParser.parse(reader: reader, relativePath: candidateURL.path)
                    reports.append(parsed)
                } catch {
                    warnings.append(
                        AnalysisWarning(
                            code: "dsym.parse-failed",
                            relativePath: candidateURL.path,
                            message: "Unable to parse Mach-O candidate '\(candidateURL.lastPathComponent)': \(error.localizedDescription)"
                        )
                    )
                }
            }
        }

        return try matchCrashReport(ipsData: ipsData, machOReports: reports, extraWarnings: warnings)
    }

    /// Correlates parsed `.ips` crash data against in-memory `MachOBinaryReport`s by UUID + slice.
    public static func matchCrashReport(
        ipsData: Data,
        machOReports: [MachOBinaryReport],
        extraWarnings: [AnalysisWarning] = []
    ) throws -> CrashCorrelationReport {
        let baseReport = try parseIPSReport(data: ipsData)

        var sliceLookup: [String: [(path: String, slice: MachOSliceReport)]] = [:]
        for report in machOReports {
            for slice in report.slices {
                if let uuid = slice.uuid, !uuid.isEmpty {
                    sliceLookup[normalizeUUID(uuid), default: []].append((report.relativePath, slice))
                }
            }
        }

        var matches: [CrashUUIDMatch] = []
        for image in baseReport.usedImages where !image.uuid.isEmpty {
            let normalized = normalizeUUID(image.uuid)
            let candidates = sliceLookup[normalized] ?? []

            let selected: (path: String, slice: MachOSliceReport)? = {
                if let targetArch = image.architecture {
                    if let exact = candidates.first(where: { $0.slice.architecture == targetArch }) {
                        return exact
                    }
                }
                return candidates.first
            }()

            if let hit = selected {
                let hasDWARF = hit.slice.hasDWARFSections
                let note = hasDWARF
                    ? "Matched UUID and \(hit.slice.architecture) slice; __DWARF sections detected, but full DWARF line-table symbolication is not claimed."
                    : "Matched UUID and \(hit.slice.architecture) slice only; no __DWARF debug sections present."
                matches.append(
                    CrashUUIDMatch(
                        imageName: image.name,
                        uuid: normalized,
                        architecture: hit.slice.architecture,
                        matchedPath: hit.path,
                        matchedSliceOffset: hit.slice.sliceOffset,
                        isMatched: true,
                        hasDWARFSections: hasDWARF,
                        limitationNote: note,
                        certainty: .observed
                    )
                )
            } else {
                matches.append(
                    CrashUUIDMatch(
                        imageName: image.name,
                        uuid: normalized,
                        architecture: image.architecture,
                        matchedPath: nil,
                        matchedSliceOffset: nil,
                        isMatched: false,
                        hasDWARFSections: false,
                        limitationNote: "No matching .dSYM or Mach-O binary found for UUID \(normalized).",
                        certainty: .observed
                    )
                )
            }
        }

        return CrashCorrelationReport(
            incidentID: baseReport.incidentID,
            appName: baseReport.appName,
            osVersion: baseReport.osVersion,
            crashingThreadIndex: baseReport.crashingThreadIndex,
            crashingFrames: baseReport.crashingFrames,
            usedImages: baseReport.usedImages,
            matches: matches,
            warnings: baseReport.warnings + extraWarnings
        )
    }

    // MARK: - Read-Only Firmware BuildManifest.plist Parsing & Comparison

    /// Parses a read-only IPSW `BuildManifest.plist` or firmware metadata plist from disk.
    public static func parseFirmwareManifest(url: URL) throws -> FirmwareManifestSummary {
        let digest = try StreamingHasher.sha256Hex(ofFileAt: url)
        let data = try Data(contentsOf: url)
        return try parseFirmwareManifest(data: data, sourceDigest: digest)
    }

    /// Parses a read-only IPSW `BuildManifest.plist` from in-memory `Data`.
    public static func parseFirmwareManifest(
        data: Data,
        sourceDigest: String = ""
    ) throws -> FirmwareManifestSummary {
        let normalized = Data(data)
        let resolvedDigest = sourceDigest.isEmpty ? StreamingHasher.sha256Hex(of: normalized) : sourceDigest

        guard let obj = try? PropertyListSerialization.propertyList(from: normalized, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            throw RivetAnalysisError.invalidFirmwareManifest(reason: "Root object is not a property list dictionary")
        }

        let productVersion = dict["ProductVersion"] as? String
        let productBuildVersion = dict["ProductBuildVersion"] as? String
        let supportedProducts = ((dict["SupportedProductTypes"] as? [String]) ?? []).sorted()

        var boardSet: Set<String> = []
        var components: [FirmwareComponentRecord] = []

        if let identities = dict["BuildIdentities"] as? [[String: Any]] {
            for identity in identities {
                let info = identity["Info"] as? [String: Any]
                let boardConfig = (info?["DeviceClass"] as? String)
                    ?? (identity["ApBoardID"] as? String)
                if let boardConfig, !boardConfig.isEmpty {
                    boardSet.insert(boardConfig)
                }

                if let manifest = identity["Manifest"] as? [String: [String: Any]] {
                    for compName in manifest.keys.sorted() {
                        let entry = manifest[compName] ?? [:]
                        let entryInfo = entry["Info"] as? [String: Any]
                        let path = entryInfo?["Path"] as? String
                        let digestHex = (entry["Digest"] as? Data).map(hexString(from:))
                            ?? (entry["Digest"] as? String)?.lowercased()
                        let size = unsignedInt64(entry["Size"]) ?? unsignedInt64(entryInfo?["Size"])
                        components.append(
                            FirmwareComponentRecord(
                                name: compName,
                                boardConfig: boardConfig,
                                path: path,
                                digestHex: digestHex,
                                byteSize: size
                            )
                        )
                    }
                }
            }
        }

        let sortedComponents = components.sorted { ($0.boardConfig ?? "", $0.name) < ($1.boardConfig ?? "", $1.name) }
        return FirmwareManifestSummary(
            productVersion: productVersion,
            productBuildVersion: productBuildVersion,
            supportedProductTypes: supportedProducts,
            boardConfigs: boardSet.sorted(),
            components: sortedComponents,
            isReadOnlyComparisonInput: true,
            sourceDigest: resolvedDigest,
            parserVersion: RivetAnalysisConstants.parserVersion
        )
    }

    /// Compares two read-only `FirmwareManifestSummary` snapshots across builds.
    public static func compareFirmwareManifests(
        baseline: FirmwareManifestSummary,
        candidate: FirmwareManifestSummary
    ) -> FirmwareManifestComparison {
        let baseProducts = Set(baseline.supportedProductTypes)
        let candProducts = Set(candidate.supportedProductTypes)
        let baseBoards = Set(baseline.boardConfigs)
        let candBoards = Set(candidate.boardConfigs)

        let baseByID = Dictionary(baseline.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candByID = Dictionary(candidate.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var deltas: [FirmwareComponentDelta] = []
        for id in Set(baseByID.keys).union(candByID.keys).sorted() {
            switch (baseByID[id], candByID[id]) {
            case let (b?, c?):
                if b.path != c.path || b.digestHex != c.digestHex || b.byteSize != c.byteSize {
                    deltas.append(
                        FirmwareComponentDelta(
                            name: c.name,
                            boardConfig: c.boardConfig,
                            changeKind: .modified,
                            baselinePath: b.path,
                            candidatePath: c.path,
                            baselineDigest: b.digestHex,
                            candidateDigest: c.digestHex,
                            baselineBytes: b.byteSize,
                            candidateBytes: c.byteSize
                        )
                    )
                }
            case let (b?, nil):
                deltas.append(
                    FirmwareComponentDelta(
                        name: b.name,
                        boardConfig: b.boardConfig,
                        changeKind: .removed,
                        baselinePath: b.path,
                        candidatePath: nil,
                        baselineDigest: b.digestHex,
                        candidateDigest: nil,
                        baselineBytes: b.byteSize,
                        candidateBytes: nil
                    )
                )
            case let (nil, c?):
                deltas.append(
                    FirmwareComponentDelta(
                        name: c.name,
                        boardConfig: c.boardConfig,
                        changeKind: .added,
                        baselinePath: nil,
                        candidatePath: c.path,
                        baselineDigest: nil,
                        candidateDigest: c.digestHex,
                        baselineBytes: nil,
                        candidateBytes: c.byteSize
                    )
                )
            case (nil, nil):
                break
            }
        }

        return FirmwareManifestComparison(
            baseline: baseline,
            candidate: candidate,
            addedProductTypes: candProducts.subtracting(baseProducts).sorted(),
            removedProductTypes: baseProducts.subtracting(candProducts).sorted(),
            addedBoardConfigs: candBoards.subtracting(baseBoards).sorted(),
            removedBoardConfigs: baseBoards.subtracting(candBoards).sorted(),
            componentDeltas: deltas,
            isReadOnlyComparisonInput: true
        )
    }

    // MARK: - Private Helpers

    private static func decodeIPSJSONObjects(data: Data) throws -> (header: [String: Any], body: [String: Any]) {
        if let single = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return (single, single)
        }
        guard let nlIndex = data.firstIndex(of: 0x0A) else {
            throw RivetAnalysisError.invalidCrashReport(reason: "Payload is not valid JSON or two-part .ips JSON")
        }
        let headerData = Data(data[data.startIndex..<nlIndex])
        let bodyData = Data(data[data.index(after: nlIndex)..<data.endIndex])
        guard let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else {
            throw RivetAnalysisError.invalidCrashReport(reason: "Unable to decode .ips header and body JSON objects")
        }
        return (header, body)
    }

    private static func collectMachOCandidates(from url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return [url]
        }
        let dwarfDir = url
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("DWARF", isDirectory: true)
        let targetDir = FileManager.default.fileExists(atPath: dwarfDir.path) ? dwarfDir : url
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: targetDir.path)) ?? []).sorted()
        return names.compactMap { name in
            guard SafePath.isSafeSingleComponent(name) else { return nil }
            let child = targetDir.appendingPathComponent(name, isDirectory: false)
            return BoundedFileReader.isMachOFile(at: child) ? child : nil
        }
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let hex = raw.uppercased().filter { $0.isHexDigit }
        guard hex.count == 32 else { return raw.uppercased() }
        let chars = Array(hex)
        return "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
    }

    private static func unsignedInt64(_ raw: Any?) -> UInt64? {
        switch raw {
        case let u as UInt64: return u
        case let i as Int where i >= 0: return UInt64(i)
        case let n as NSNumber where n.int64Value >= 0: return n.uint64Value
        default: return nil
        }
    }

    private static func hexString(from data: Data) -> String {
        let hexChars = Array("0123456789abcdef".utf8)
        var output: [UInt8] = []
        output.reserveCapacity(data.count * 2)
        for byte in data {
            output.append(hexChars[Int(byte >> 4)])
            output.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
