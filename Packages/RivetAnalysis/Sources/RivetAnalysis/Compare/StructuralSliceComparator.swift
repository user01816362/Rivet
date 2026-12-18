import Foundation

/// Compares Objective-C metadata, Swift nominal types, binary hardening posture, and bundle
/// `Info.plist` key/value drift between baseline and candidate snapshots.
enum StructuralSliceComparator {
    static func compareObjCAPI(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [ObjCAPIDelta]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let bDump = baseline.slice.objcMetadata ?? .empty
        let cDump = candidate.slice.objcMetadata ?? .empty

        let bClasses = Dictionary(bDump.classes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let cClasses = Dictionary(cDump.classes.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        for className in Set(bClasses.keys).union(cClasses.keys).sorted() {
            switch (bClasses[className], cClasses[className]) {
            case let (nil, c?):
                results.append(ObjCAPIDelta(
                    binaryRelativePath: path,
                    architecture: arch,
                    symbolKind: "class",
                    identifier: c.name,
                    changeKind: .added,
                    detail: c.superclassName.map { "superclass: \($0)" },
                    baselineCoordinate: baseline.coordinate,
                    candidateCoordinate: candidate.coordinate
                ))
            case let (b?, nil):
                results.append(ObjCAPIDelta(
                    binaryRelativePath: path,
                    architecture: arch,
                    symbolKind: "class",
                    identifier: b.name,
                    changeKind: .removed,
                    detail: b.superclassName.map { "superclass: \($0)" },
                    baselineCoordinate: baseline.coordinate,
                    candidateCoordinate: candidate.coordinate
                ))
            case let (b?, c?):
                compareClassMembers(
                    className: className,
                    baselineClass: b,
                    candidateClass: c,
                    baseline: baseline,
                    candidate: candidate,
                    into: &results
                )
            case (nil, nil):
                break
            }
        }

        let bProtos = Set(bDump.protocols.map(\.name))
        let cProtos = Set(cDump.protocols.map(\.name))
        for p in cProtos.subtracting(bProtos).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "protocol",
                identifier: p,
                changeKind: .added,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
        for p in bProtos.subtracting(cProtos).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "protocol",
                identifier: p,
                changeKind: .removed,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
    }

    static func compareSwiftTypes(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [SwiftTypeDelta]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let bTypes = Dictionary(
            (baseline.slice.swiftMetadata?.types ?? []).map { ($0.qualifiedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let cTypes = Dictionary(
            (candidate.slice.swiftMetadata?.types ?? []).map { ($0.qualifiedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for name in Set(bTypes.keys).union(cTypes.keys).sorted() {
            switch (bTypes[name], cTypes[name]) {
            case let (nil, c?):
                results.append(SwiftTypeDelta(
                    binaryRelativePath: path,
                    architecture: arch,
                    typeName: c.qualifiedName,
                    kind: c.kind,
                    changeKind: .added,
                    fieldChanges: c.fields.map { "+\($0.name)" },
                    baselineCoordinate: baseline.coordinate,
                    candidateCoordinate: candidate.coordinate
                ))
            case let (b?, nil):
                results.append(SwiftTypeDelta(
                    binaryRelativePath: path,
                    architecture: arch,
                    typeName: b.qualifiedName,
                    kind: b.kind,
                    changeKind: .removed,
                    fieldChanges: b.fields.map { "-\($0.name)" },
                    baselineCoordinate: baseline.coordinate,
                    candidateCoordinate: candidate.coordinate
                ))
            case let (b?, c?):
                let bFieldSet = Set(b.fields.map { "\($0.name):\($0.readableTypeName ?? "")" })
                let cFieldSet = Set(c.fields.map { "\($0.name):\($0.readableTypeName ?? "")" })
                let addedFields = cFieldSet.subtracting(bFieldSet).sorted().map { "+\($0)" }
                let removedFields = bFieldSet.subtracting(cFieldSet).sorted().map { "-\($0)" }
                let fieldDiff = addedFields + removedFields
                if !fieldDiff.isEmpty || b.kind != c.kind {
                    results.append(SwiftTypeDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        typeName: c.qualifiedName,
                        kind: c.kind,
                        changeKind: .modified,
                        fieldChanges: fieldDiff,
                        baselineCoordinate: baseline.coordinate,
                        candidateCoordinate: candidate.coordinate
                    ))
                }
            case (nil, nil):
                break
            }
        }
    }

    static func compareHardening(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [HardeningDelta]
    ) {
        guard let bH = baseline.slice.hardening, let cH = candidate.slice.hardening else { return }
        let path = candidate.relativePath
        let arch = candidate.slice.architecture

        func checkBool(_ attr: String, _ bVal: Bool, _ cVal: Bool, higherIsSafer: Bool = true) {
            guard bVal != cVal else { return }
            let isRegression = higherIsSafer ? (bVal && !cVal) : (!bVal && cVal)
            results.append(HardeningDelta(
                binaryRelativePath: path,
                architecture: arch,
                attribute: attr,
                baselineValue: bVal ? "true" : "false",
                candidateValue: cVal ? "true" : "false",
                isRegression: isRegression,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }

        checkBool("isPIE", bH.isPIE, cH.isPIE)
        checkBool("isTwoLevelNamespace", bH.isTwoLevelNamespace, cH.isTwoLevelNamespace)
        checkBool("hasStackCanary", bH.hasStackCanary, cH.hasStackCanary)
        checkBool("usesARC", bH.usesARC, cH.usesARC)
        checkBool("hasRestrictSegment", bH.hasRestrictSegment, cH.hasRestrictSegment)

        if bH.teamIdentifier != cH.teamIdentifier {
            results.append(HardeningDelta(
                binaryRelativePath: path,
                architecture: arch,
                attribute: "teamIdentifier",
                baselineValue: bH.teamIdentifier ?? "none",
                candidateValue: cH.teamIdentifier ?? "none",
                isRegression: bH.teamIdentifier != nil && cH.teamIdentifier == nil,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
    }

    static func compareBundlePlists(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory
    ) -> [PlistDrift] {
        var baseMap: [String: [String: String]] = [:]
        var candMap: [String: [String: String]] = [:]

        if let b = baseline.bundle {
            let key = b.rootPath.isEmpty ? "Info.plist" : "\(b.rootPath)/Info.plist"
            baseMap[key] = b.rawInfoPlist
        }
        if let c = candidate.bundle {
            let key = c.rootPath.isEmpty ? "Info.plist" : "\(c.rootPath)/Info.plist"
            candMap[key] = c.rawInfoPlist
        }
        for fw in baseline.frameworks {
            let key = fw.rootPath.isEmpty ? "Info.plist" : "\(fw.rootPath)/Info.plist"
            baseMap[key] = fw.rawInfoPlist
        }
        for fw in candidate.frameworks {
            let key = fw.rootPath.isEmpty ? "Info.plist" : "\(fw.rootPath)/Info.plist"
            candMap[key] = fw.rawInfoPlist
        }

        var drift: [PlistDrift] = []
        for plistPath in Set(baseMap.keys).union(candMap.keys).sorted() {
            let bDict = baseMap[plistPath] ?? [:]
            let cDict = candMap[plistPath] ?? [:]
            let bCoord = EvidenceCoordinate(artifactDigest: baseline.artifactDigest, relativePath: plistPath)
            let cCoord = EvidenceCoordinate(artifactDigest: candidate.artifactDigest, relativePath: plistPath)

            for key in Set(bDict.keys).union(cDict.keys).sorted() {
                let bVal = bDict[key]
                let cVal = cDict[key]
                if bVal == cVal { continue }
                let kind: DeltaChangeKind = (bVal == nil) ? .added : ((cVal == nil) ? .removed : .modified)
                drift.append(PlistDrift(
                    plistPath: plistPath,
                    key: key,
                    changeKind: kind,
                    baselineValue: bVal,
                    candidateValue: cVal,
                    baselineCoordinate: bVal != nil ? bCoord : nil,
                    candidateCoordinate: cVal != nil ? cCoord : nil
                ))
            }
        }
        return drift
    }

    // MARK: - Private Helpers

    private static func compareClassMembers(
        className: String,
        baselineClass: ObjCClassInfo,
        candidateClass: ObjCClassInfo,
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [ObjCAPIDelta]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture

        let bMethods = Set(
            baselineClass.instanceMethods.map { "-[\(className) \($0.name)]" }
            + baselineClass.classMethods.map { "+[\(className) \($0.name)]" }
        )
        let cMethods = Set(
            candidateClass.instanceMethods.map { "-[\(className) \($0.name)]" }
            + candidateClass.classMethods.map { "+[\(className) \($0.name)]" }
        )

        for added in cMethods.subtracting(bMethods).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "method",
                identifier: added,
                changeKind: .added,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
        for removed in bMethods.subtracting(cMethods).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "method",
                identifier: removed,
                changeKind: .removed,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }

        let bProps = Set(baselineClass.properties.map(\.name))
        let cProps = Set(candidateClass.properties.map(\.name))
        for added in cProps.subtracting(bProps).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "property",
                identifier: "\(className).\(added)",
                changeKind: .added,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
        for removed in bProps.subtracting(cProps).sorted() {
            results.append(ObjCAPIDelta(
                binaryRelativePath: path,
                architecture: arch,
                symbolKind: "property",
                identifier: "\(className).\(removed)",
                changeKind: .removed,
                baselineCoordinate: baseline.coordinate,
                candidateCoordinate: candidate.coordinate
            ))
        }
    }
}
