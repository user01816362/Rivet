import Foundation

/// Compares a baseline `ArtifactInventory` against a candidate `ArtifactInventory`,
/// reporting separate compressed & expanded size deltas, `(relativePath, architecture)`
/// binary pairings with explicit ambiguity flags, and coordinate-linked evidence deltas.
public enum BuildComparisonEngine {
    private struct BinarySliceKey: Hashable {
        let relativePath: String
        let architecture: String
    }

    /// Runs a deterministic, side-by-side comparison between `baseline` and `candidate`.
    public static func compare(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory
    ) -> BuildComparisonReport {
        let sizeDelta = SizeDeltaSummary(
            baselineCompressedBytes: baseline.compressedBytes,
            candidateCompressedBytes: candidate.compressedBytes,
            compressedDeltaBytes: signedDelta(candidate: candidate.compressedBytes, baseline: baseline.compressedBytes),
            baselineExpandedBytes: baseline.expandedBytes,
            candidateExpandedBytes: candidate.expandedBytes,
            expandedDeltaBytes: signedDelta(candidate: candidate.expandedBytes, baseline: baseline.expandedBytes),
            certainty: .observed
        )

        let resourceDeltas = computeResourceDeltas(baseline: baseline, candidate: candidate)

        var ambiguousMatches: [AmbiguousBinaryMatch] = []
        var warnings: [AnalysisWarning] = []
        var architectureChanges: [ArchitectureChange] = []
        var dependencyDeltas: [DependencyDelta] = []
        var sectionDeltas: [SectionDelta] = []
        var symbolDeltas: [SymbolDelta] = []
        var entitlementDrift: [EntitlementDrift] = []
        var objcAPIDeltas: [ObjCAPIDelta] = []
        var swiftTypeDeltas: [SwiftTypeDelta] = []
        var hardeningDeltas: [HardeningDelta] = []

        let baseMap = indexSlices(from: baseline, side: "baseline", ambiguous: &ambiguousMatches)
        let candMap = indexSlices(from: candidate, side: "candidate", ambiguous: &ambiguousMatches)

        let allKeys = Set(baseMap.keys).union(candMap.keys).sorted { lhs, rhs in
            if lhs.relativePath != rhs.relativePath { return lhs.relativePath < rhs.relativePath }
            return lhs.architecture < rhs.architecture
        }

        var matchedPairCount = 0
        var unmatchedBase: [IndexedBinarySlice] = []
        var unmatchedCand: [IndexedBinarySlice] = []

        for key in allKeys {
            switch (baseMap[key], candMap[key]) {
            case let (b?, c?):
                matchedPairCount += 1
                SliceComparisonHelper.compareMatchedSlices(
                    baseline: b,
                    candidate: c,
                    dependencyDeltas: &dependencyDeltas,
                    sectionDeltas: &sectionDeltas,
                    symbolDeltas: &symbolDeltas,
                    entitlementDrift: &entitlementDrift,
                    warnings: &warnings
                )
                StructuralSliceComparator.compareObjCAPI(baseline: b, candidate: c, into: &objcAPIDeltas)
                StructuralSliceComparator.compareSwiftTypes(baseline: b, candidate: c, into: &swiftTypeDeltas)
                StructuralSliceComparator.compareHardening(baseline: b, candidate: c, into: &hardeningDeltas)

            case let (b?, nil):
                unmatchedBase.append(b)
                architectureChanges.append(
                    ArchitectureChange(
                        relativePath: b.relativePath,
                        architecture: b.slice.architecture,
                        changeKind: .removed,
                        certainty: .observed,
                        baselineCoordinate: b.coordinate,
                        candidateCoordinate: nil
                    )
                )

            case let (nil, c?):
                unmatchedCand.append(c)
                architectureChanges.append(
                    ArchitectureChange(
                        relativePath: c.relativePath,
                        architecture: c.slice.architecture,
                        changeKind: .added,
                        certainty: .observed,
                        baselineCoordinate: nil,
                        candidateCoordinate: c.coordinate
                    )
                )

            case (nil, nil):
                break
            }
        }

        detectAmbiguousRenames(
            unmatchedBase: unmatchedBase,
            unmatchedCand: unmatchedCand,
            ambiguousMatches: &ambiguousMatches
        )

        let plistDrift = StructuralSliceComparator.compareBundlePlists(
            baseline: baseline,
            candidate: candidate
        )

        return BuildComparisonReport(
            baselineName: baseline.artifactName,
            candidateName: candidate.artifactName,
            baselineDigest: baseline.artifactDigest,
            candidateDigest: candidate.artifactDigest,
            parserVersion: RivetAnalysisConstants.parserVersion,
            sizeDelta: sizeDelta,
            matchedBinaryPairs: matchedPairCount,
            ambiguousMatches: ambiguousMatches,
            resourceDeltas: resourceDeltas,
            architectureChanges: architectureChanges,
            dependencyDeltas: dependencyDeltas.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.libraryPath) <
                    ($1.binaryRelativePath, $1.architecture, $1.libraryPath)
            },
            sectionDeltas: sectionDeltas.sorted {
                if $0.deltaBytes.magnitude != $1.deltaBytes.magnitude {
                    return $0.deltaBytes.magnitude > $1.deltaBytes.magnitude
                }
                return ($0.binaryRelativePath, $0.architecture, $0.qualifiedSectionName) <
                    ($1.binaryRelativePath, $1.architecture, $1.qualifiedSectionName)
            },
            symbolDeltas: symbolDeltas.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.rawName) <
                    ($1.binaryRelativePath, $1.architecture, $1.rawName)
            },
            entitlementDrift: entitlementDrift.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.entitlementKey) <
                    ($1.binaryRelativePath, $1.architecture, $1.entitlementKey)
            },
            warnings: warnings,
            objcAPIDeltas: objcAPIDeltas.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.identifier) <
                    ($1.binaryRelativePath, $1.architecture, $1.identifier)
            },
            swiftTypeDeltas: swiftTypeDeltas.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.typeName) <
                    ($1.binaryRelativePath, $1.architecture, $1.typeName)
            },
            plistDrift: plistDrift,
            hardeningDeltas: hardeningDeltas.sorted {
                ($0.binaryRelativePath, $0.architecture, $0.attribute) <
                    ($1.binaryRelativePath, $1.architecture, $1.attribute)
            }
        )
    }

    /// Overflow-safe signed difference `candidate - baseline`.
    public static func signedDelta(candidate: UInt64, baseline: UInt64) -> Int64 {
        if candidate >= baseline {
            let diff = candidate - baseline
            return diff <= UInt64(Int64.max) ? Int64(diff) : Int64.max
        } else {
            let diff = baseline - candidate
            if diff == UInt64(Int64.max) + 1 {
                return Int64.min
            }
            return diff <= UInt64(Int64.max) ? -Int64(diff) : Int64.min
        }
    }

    // MARK: - Private Helpers

    private static func computeResourceDeltas(
        baseline: ArtifactInventory,
        candidate: ArtifactInventory
    ) -> [ResourceDelta] {
        let baseByPath = Dictionary(
            baseline.entries.map { ($0.relativePath, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let candByPath = Dictionary(
            candidate.entries.map { ($0.relativePath, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let allPaths = Set(baseByPath.keys).union(candByPath.keys)

        var deltas: [ResourceDelta] = []
        for path in allPaths {
            switch (baseByPath[path], candByPath[path]) {
            case let (b?, c?):
                let compDelta = signedDelta(candidate: c.compressedBytes, baseline: b.compressedBytes)
                let expDelta = signedDelta(candidate: c.expandedBytes, baseline: b.expandedBytes)
                if compDelta != 0 || expDelta != 0 || b.fileKind != c.fileKind {
                    deltas.append(
                        ResourceDelta(
                            relativePath: path,
                            category: c.category,
                            changeKind: .modified,
                            baselineCompressedBytes: b.compressedBytes,
                            candidateCompressedBytes: c.compressedBytes,
                            compressedDeltaBytes: compDelta,
                            baselineExpandedBytes: b.expandedBytes,
                            candidateExpandedBytes: c.expandedBytes,
                            expandedDeltaBytes: expDelta,
                            certainty: .observed,
                            baselineCoordinate: b.coordinate,
                            candidateCoordinate: c.coordinate
                        )
                    )
                }
            case let (b?, nil):
                deltas.append(
                    ResourceDelta(
                        relativePath: path,
                        category: b.category,
                        changeKind: .removed,
                        baselineCompressedBytes: b.compressedBytes,
                        candidateCompressedBytes: 0,
                        compressedDeltaBytes: signedDelta(candidate: 0, baseline: b.compressedBytes),
                        baselineExpandedBytes: b.expandedBytes,
                        candidateExpandedBytes: 0,
                        expandedDeltaBytes: signedDelta(candidate: 0, baseline: b.expandedBytes),
                        certainty: .observed,
                        baselineCoordinate: b.coordinate,
                        candidateCoordinate: nil
                    )
                )
            case let (nil, c?):
                deltas.append(
                    ResourceDelta(
                        relativePath: path,
                        category: c.category,
                        changeKind: .added,
                        baselineCompressedBytes: 0,
                        candidateCompressedBytes: c.compressedBytes,
                        compressedDeltaBytes: signedDelta(candidate: c.compressedBytes, baseline: 0),
                        baselineExpandedBytes: 0,
                        candidateExpandedBytes: c.expandedBytes,
                        expandedDeltaBytes: signedDelta(candidate: c.expandedBytes, baseline: 0),
                        certainty: .observed,
                        baselineCoordinate: nil,
                        candidateCoordinate: c.coordinate
                    )
                )
            case (nil, nil):
                break
            }
        }

        return deltas.sorted { lhs, rhs in
            if lhs.expandedDeltaBytes.magnitude != rhs.expandedDeltaBytes.magnitude {
                return lhs.expandedDeltaBytes.magnitude > rhs.expandedDeltaBytes.magnitude
            }
            return lhs.relativePath < rhs.relativePath
        }
    }

    private static func indexSlices(
        from inventory: ArtifactInventory,
        side: String,
        ambiguous: inout [AmbiguousBinaryMatch]
    ) -> [BinarySliceKey: IndexedBinarySlice] {
        var grouped: [BinarySliceKey: [IndexedBinarySlice]] = [:]
        for binary in inventory.binaries {
            for slice in binary.slices {
                let key = BinarySliceKey(relativePath: binary.relativePath, architecture: slice.architecture)
                grouped[key, default: []].append(
                    IndexedBinarySlice(relativePath: binary.relativePath, digest: inventory.artifactDigest, slice: slice)
                )
            }
        }

        var uniqueMap: [BinarySliceKey: IndexedBinarySlice] = [:]
        for (key, list) in grouped {
            if list.count > 1 {
                let firstCoord = list.first?.coordinate
                ambiguous.append(
                    AmbiguousBinaryMatch(
                        architecture: key.architecture,
                        baselinePaths: side == "baseline" ? list.map(\.relativePath) : [],
                        candidatePaths: side == "candidate" ? list.map(\.relativePath) : [],
                        reason: "Duplicate (\(key.relativePath), \(key.architecture)) slices (\(list.count)) in \(side) artifact",
                        certainty: .observed,
                        baselineCoordinate: side == "baseline" ? firstCoord : nil,
                        candidateCoordinate: side == "candidate" ? firstCoord : nil
                    )
                )
            } else if let only = list.first {
                uniqueMap[key] = only
            }
        }
        return uniqueMap
    }

    private static func detectAmbiguousRenames(
        unmatchedBase: [IndexedBinarySlice],
        unmatchedCand: [IndexedBinarySlice],
        ambiguousMatches: inout [AmbiguousBinaryMatch]
    ) {
        let baseByArch = Dictionary(grouping: unmatchedBase, by: { $0.slice.architecture })
        let candByArch = Dictionary(grouping: unmatchedCand, by: { $0.slice.architecture })

        for arch in Set(baseByArch.keys).intersection(candByArch.keys).sorted() {
            let bases = (baseByArch[arch] ?? []).sorted { $0.relativePath < $1.relativePath }
            let cands = (candByArch[arch] ?? []).sorted { $0.relativePath < $1.relativePath }
            guard !bases.isEmpty, !cands.isEmpty else { continue }

            ambiguousMatches.append(
                AmbiguousBinaryMatch(
                    architecture: arch,
                    baselinePaths: bases.map(\.relativePath),
                    candidatePaths: cands.map(\.relativePath),
                    reason: "Unmatched \(arch) binaries differ in relativePath; manual pairing required rather than guessing rename",
                    certainty: .inferred,
                    baselineCoordinate: bases.first?.coordinate,
                    candidateCoordinate: cands.first?.coordinate
                )
            )
        }
    }
}
