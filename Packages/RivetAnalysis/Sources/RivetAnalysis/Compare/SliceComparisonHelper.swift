import Foundation

struct IndexedBinarySlice {
    let relativePath: String
    let digest: String
    let slice: MachOSliceReport

    var coordinate: EvidenceCoordinate {
        EvidenceCoordinate(
            artifactDigest: digest,
            relativePath: relativePath,
            architecture: slice.architecture,
            fileOffset: slice.sliceOffset,
            certainty: .observed
        )
    }
}

/// Internal per-slice delta comparator for matched `(relativePath, architecture)` pairs.
enum SliceComparisonHelper {
    static func compareMatchedSlices(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        dependencyDeltas: inout [DependencyDelta],
        sectionDeltas: inout [SectionDelta],
        symbolDeltas: inout [SymbolDelta],
        entitlementDrift: inout [EntitlementDrift],
        warnings: inout [AnalysisWarning]
    ) {
        compareDependencies(baseline: baseline, candidate: candidate, into: &dependencyDeltas)
        compareSections(baseline: baseline, candidate: candidate, into: &sectionDeltas)
        compareSymbols(baseline: baseline, candidate: candidate, into: &symbolDeltas, warnings: &warnings)
        compareEntitlements(baseline: baseline, candidate: candidate, into: &entitlementDrift)
    }

    private static func compareDependencies(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [DependencyDelta]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let baseDeps = Dictionary(baseline.slice.linkedLibraries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let candDeps = Dictionary(candidate.slice.linkedLibraries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })

        for libPath in Set(baseDeps.keys).union(candDeps.keys) {
            switch (baseDeps[libPath], candDeps[libPath]) {
            case let (b?, c?) where b.kind != c.kind:
                results.append(
                    DependencyDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        libraryPath: libPath,
                        changeKind: .modified,
                        baselineKind: b.kind,
                        candidateKind: c.kind,
                        certainty: .observed,
                        baselineCoordinate: baseline.coordinate,
                        candidateCoordinate: candidate.coordinate
                    )
                )
            case let (b?, nil):
                results.append(
                    DependencyDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        libraryPath: libPath,
                        changeKind: .removed,
                        baselineKind: b.kind,
                        candidateKind: nil,
                        certainty: .observed,
                        baselineCoordinate: baseline.coordinate,
                        candidateCoordinate: candidate.coordinate
                    )
                )
            case let (nil, c?):
                results.append(
                    DependencyDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        libraryPath: libPath,
                        changeKind: .added,
                        baselineKind: nil,
                        candidateKind: c.kind,
                        certainty: .observed,
                        baselineCoordinate: baseline.coordinate,
                        candidateCoordinate: candidate.coordinate
                    )
                )
            default:
                break
            }
        }
    }

    private static func compareSections(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [SectionDelta]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let baseSections = Dictionary(
            baseline.slice.segments.flatMap(\.sections).map { ($0.qualifiedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let candSections = Dictionary(
            candidate.slice.segments.flatMap(\.sections).map { ($0.qualifiedName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for secName in Set(baseSections.keys).union(candSections.keys) {
            let bSec = baseSections[secName]
            let cSec = candSections[secName]
            let bSize = bSec?.size ?? 0
            let cSize = cSec?.size ?? 0
            let delta = BuildComparisonEngine.signedDelta(candidate: cSize, baseline: bSize)
            if delta == 0 && bSec != nil && cSec != nil { continue }

            let kind: DeltaChangeKind = (bSec == nil) ? .added : ((cSec == nil) ? .removed : .modified)
            results.append(
                SectionDelta(
                    binaryRelativePath: path,
                    architecture: arch,
                    qualifiedSectionName: secName,
                    changeKind: kind,
                    baselineBytes: bSize,
                    candidateBytes: cSize,
                    deltaBytes: delta,
                    certainty: .observed,
                    baselineCoordinate: bSec.map {
                        EvidenceCoordinate(
                            artifactDigest: baseline.digest,
                            relativePath: path,
                            architecture: arch,
                            fileOffset: baseline.slice.sliceOffset.addingReportingOverflow($0.fileOffset).overflow
                                ? nil
                                : baseline.slice.sliceOffset + $0.fileOffset,
                            virtualAddress: $0.vmAddress
                        )
                    },
                    candidateCoordinate: cSec.map {
                        EvidenceCoordinate(
                            artifactDigest: candidate.digest,
                            relativePath: path,
                            architecture: arch,
                            fileOffset: candidate.slice.sliceOffset.addingReportingOverflow($0.fileOffset).overflow
                                ? nil
                                : candidate.slice.sliceOffset + $0.fileOffset,
                            virtualAddress: $0.vmAddress
                        )
                    }
                )
            )
        }
    }

    private static func compareSymbols(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [SymbolDelta],
        warnings: inout [AnalysisWarning]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let baseSyms = Dictionary(
            baseline.slice.symbols.filter { !$0.isDebugStab }.map { ($0.rawName, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let candSyms = Dictionary(
            candidate.slice.symbols.filter { !$0.isDebugStab }.map { ($0.rawName, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let candidateAppearsStripped = !baseSyms.isEmpty
            && candSyms.isEmpty
            && (!candidate.slice.hasSymtab || candidate.slice.declaredSymbolCount == 0)

        if candidateAppearsStripped {
            warnings.append(
                AnalysisWarning(
                    code: "compare.symbols-stripped",
                    relativePath: path,
                    message: "Candidate \(arch) slice has empty or absent LC_SYMTAB while baseline had \(baseSyms.count) symbols; classified as inferred strippedMetadata."
                )
            )
        }

        for rawName in Set(baseSyms.keys).union(candSyms.keys).sorted() {
            switch (baseSyms[rawName], candSyms[rawName]) {
            case let (b?, nil):
                let kind: SymbolDeltaKind = candidateAppearsStripped ? .strippedMetadata : .removed
                let certainty: EvidenceCertainty = candidateAppearsStripped ? .inferred : .observed
                results.append(
                    SymbolDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        rawName: b.rawName,
                        readableName: b.readableName,
                        changeKind: kind,
                        baselineAddress: b.address,
                        candidateAddress: nil,
                        baselineSection: b.sectionName,
                        candidateSection: nil,
                        certainty: certainty,
                        baselineCoordinate: EvidenceCoordinate(
                            artifactDigest: baseline.digest,
                            relativePath: path,
                            architecture: arch,
                            fileOffset: baseline.slice.absoluteFileOffset(forVMAddress: b.address),
                            virtualAddress: b.address,
                            certainty: .observed
                        ),
                        candidateCoordinate: candidate.coordinate
                    )
                )
            case let (nil, c?):
                results.append(
                    SymbolDelta(
                        binaryRelativePath: path,
                        architecture: arch,
                        rawName: c.rawName,
                        readableName: c.readableName,
                        changeKind: .added,
                        baselineAddress: nil,
                        candidateAddress: c.address,
                        baselineSection: nil,
                        candidateSection: c.sectionName,
                        certainty: .observed,
                        baselineCoordinate: baseline.coordinate,
                        candidateCoordinate: EvidenceCoordinate(
                            artifactDigest: candidate.digest,
                            relativePath: path,
                            architecture: arch,
                            fileOffset: candidate.slice.absoluteFileOffset(forVMAddress: c.address),
                            virtualAddress: c.address,
                            certainty: .observed
                        )
                    )
                )
            default:
                break
            }
        }
    }

    private static func compareEntitlements(
        baseline: IndexedBinarySlice,
        candidate: IndexedBinarySlice,
        into results: inout [EntitlementDrift]
    ) {
        let path = candidate.relativePath
        let arch = candidate.slice.architecture
        let baseEnts = baseline.slice.codeSignature?.entitlements ?? [:]
        let candEnts = candidate.slice.codeSignature?.entitlements ?? [:]

        for key in Set(baseEnts.keys).union(candEnts.keys).sorted() {
            let bVal = baseEnts[key]
            let cVal = candEnts[key]
            if bVal == cVal { continue }
            let kind: DeltaChangeKind = (bVal == nil) ? .added : ((cVal == nil) ? .removed : .modified)
            results.append(
                EntitlementDrift(
                    binaryRelativePath: path,
                    architecture: arch,
                    entitlementKey: key,
                    changeKind: kind,
                    baselineValue: bVal,
                    candidateValue: cVal,
                    certainty: .observed,
                    baselineCoordinate: baseline.coordinate,
                    candidateCoordinate: candidate.coordinate
                )
            )
        }
    }
}
