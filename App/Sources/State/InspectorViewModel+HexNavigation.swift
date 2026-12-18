import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

extension InspectorViewModel {
    // MARK: - Hex Navigation, Symbolic ARM64 Loading, Pattern & XRef Scans (Seam Contract)

    /// Opens a hex/disassembly location, pushing the current location onto Back/Forward history
    /// and loading Mach-O symbols/strings for `ARM64SymbolicAnnotator`.
    func openHexAt(
        relativePath: String,
        offset: UInt64,
        vmAddress: UInt64?,
        includeARM64: Bool
    ) async {
        let trimmedPath = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return }

        if !hexRelativePath.isEmpty,
           (hexRelativePath != trimmedPath || hexOffset != offset || hexIncludeARM64 != includeARM64) {
            pushHexBackEntry(
                HexNavigationEntry(
                    relativePath: hexRelativePath,
                    offset: hexOffset,
                    vmAddress: hexPage?.baseVMAddress,
                    includeARM64: hexIncludeARM64
                )
            )
            hexForwardStack.removeAll()
            syncHexNavigationFlags()
        }

        hexIncludeARM64 = includeARM64
        await loadHexPageInternal(
            relativePath: trimmedPath,
            offset: offset,
            preferredVMAddress: vmAddress,
            length: 256,
            includeARM64: includeARM64
        )
    }

    /// Navigates backward through the Hex & Disassembly address history stack.
    func navigateHexBack() async {
        guard let previous = hexBackStack.popLast() else {
            syncHexNavigationFlags()
            return
        }
        if !hexRelativePath.isEmpty {
            hexForwardStack.append(
                HexNavigationEntry(
                    relativePath: hexRelativePath,
                    offset: hexOffset,
                    vmAddress: hexPage?.baseVMAddress,
                    includeARM64: hexIncludeARM64
                )
            )
        }
        syncHexNavigationFlags()
        hexIncludeARM64 = previous.includeARM64
        await loadHexPageInternal(
            relativePath: previous.relativePath,
            offset: previous.offset,
            preferredVMAddress: previous.vmAddress,
            length: 256,
            includeARM64: previous.includeARM64
        )
    }

    /// Navigates forward through the Hex & Disassembly address history stack.
    func navigateHexForward() async {
        guard let next = hexForwardStack.popLast() else {
            syncHexNavigationFlags()
            return
        }
        if !hexRelativePath.isEmpty {
            pushHexBackEntry(
                HexNavigationEntry(
                    relativePath: hexRelativePath,
                    offset: hexOffset,
                    vmAddress: hexPage?.baseVMAddress,
                    includeARM64: hexIncludeARM64
                )
            )
        }
        syncHexNavigationFlags()
        hexIncludeARM64 = next.includeARM64
        await loadHexPageInternal(
            relativePath: next.relativePath,
            offset: next.offset,
            preferredVMAddress: next.vmAddress,
            length: 256,
            includeARM64: next.includeARM64
        )
    }

    /// Scans a binary off `@MainActor` using `BinaryPatternScanner` (supports `??` wildcards).
    func runHexPatternSearch(relativePath: String, patternHex: String) async {
        guard let layout = boundLayout else { return }
        let trimmedPattern = patternHex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else {
            hexPatternMatches = []
            return
        }

        activePatternSearchTask?.cancel()
        patternSearchGeneration &+= 1
        let generation = patternSearchGeneration
        let existingCache = cachedAnnotationTables
        isSearchingPattern = true
        lastError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (matches, updatedCache) = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let fileURL = try Self.resolveInspectableBinaryURL(path: relativePath, layout: layout)
                    let reader = try BoundedFileReader(url: fileURL)
                    let tables = Self.loadOrReuseAnnotationTables(
                        fileURL: fileURL,
                        relativePath: relativePath,
                        fileSize: reader.fileSize,
                        existing: existingCache
                    )
                    var collected: [BinaryPatternMatch] = []
                    if let tables {
                        for slice in tables.report.slices {
                            try Task.checkCancellation()
                            let sliceMatches = try BinaryPatternScanner.scan(
                                reader: reader,
                                slice: slice,
                                pattern: trimmedPattern,
                                segmentName: nil,
                                sectionName: nil,
                                maxMatches: 256
                            )
                            collected.append(contentsOf: sliceMatches)
                            if collected.count >= 256 { break }
                        }
                    } else {
                        let compiled = try BinaryPatternScanner.parsePattern(trimmedPattern)
                        if compiled.allSatisfy({ $0 != nil }) {
                            let literal = Data(compiled.compactMap { $0 })
                            let offsets = try ReversibleBinaryEditor.findBytes(
                                in: fileURL,
                                pattern: literal,
                                maxMatches: 256
                            )
                            let hexLabel = literal.map { String(format: "%02X", $0) }.joined(separator: " ")
                            collected = offsets.map {
                                BinaryPatternMatch(fileOffset: $0, virtualAddress: nil, sectionName: nil, matchedHex: hexLabel)
                            }
                        }
                    }
                    return (Array(collected.prefix(256)), tables)
                }.value

                guard !Task.isCancelled, self.patternSearchGeneration == generation else { return }
                if let updatedCache { self.cachedAnnotationTables = updatedCache }
                self.hexPatternMatches = matches
                self.isSearchingPattern = false
                self.lastStatusMessage = "Found \(matches.count) pattern match(es) for '\(trimmedPattern)'."
            } catch is CancellationError {
                if self.patternSearchGeneration == generation {
                    self.isSearchingPattern = false
                }
            } catch {
                guard self.patternSearchGeneration == generation else { return }
                self.hexPatternMatches = []
                self.isSearchingPattern = false
                self.lastError = error.localizedDescription
            }
        }
        activePatternSearchTask = task
        await task.value
    }

    /// Scans `__TEXT,__text` off `@MainActor` via `ARM64XRefScanner` for callers and `ADRP+ADD/LDR` references.
    func runARM64XRefSearch(relativePath: String, targetVMAddress: UInt64) async {
        guard let layout = boundLayout else { return }

        activePatternSearchTask?.cancel()
        patternSearchGeneration &+= 1
        let generation = patternSearchGeneration
        let existingCache = cachedAnnotationTables
        isSearchingPattern = true
        lastError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (matches, updatedCache) = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let fileURL = try Self.resolveInspectableBinaryURL(path: relativePath, layout: layout)
                    let reader = try BoundedFileReader(url: fileURL)
                    guard let tables = Self.loadOrReuseAnnotationTables(
                        fileURL: fileURL,
                        relativePath: relativePath,
                        fileSize: reader.fileSize,
                        existing: existingCache
                    ) else {
                        return ([ARM64XRefMatch](), nil as CachedMachOAnnotationTables?)
                    }
                    var collected: [ARM64XRefMatch] = []
                    for slice in tables.report.slices {
                        try Task.checkCancellation()
                        let sliceMatches = try ARM64XRefScanner.scan(
                            reader: reader,
                            slice: slice,
                            targetVMAddresses: [targetVMAddress],
                            maxMatches: 512
                        )
                        collected.append(contentsOf: sliceMatches)
                        if collected.count >= 512 { break }
                    }
                    return (Array(collected.prefix(512)), tables)
                }.value

                guard !Task.isCancelled, self.patternSearchGeneration == generation else { return }
                if let updatedCache { self.cachedAnnotationTables = updatedCache }
                self.arm64XRefMatches = matches
                self.isSearchingPattern = false
                let vmHex = "0x\(String(targetVMAddress, radix: 16))"
                self.lastStatusMessage = "Found \(matches.count) ARM64 cross-reference(s) to \(vmHex)."
            } catch is CancellationError {
                if self.patternSearchGeneration == generation {
                    self.isSearchingPattern = false
                }
            } catch {
                guard self.patternSearchGeneration == generation else { return }
                self.arm64XRefMatches = []
                self.isSearchingPattern = false
                self.lastError = error.localizedDescription
            }
        }
        activePatternSearchTask = task
        await task.value
    }

    // MARK: - Internal Shared Hex Page Loader & Path/Symbol Resolution

    func loadHexPageInternal(
        relativePath: String,
        offset: UInt64,
        preferredVMAddress: UInt64?,
        length: Int,
        includeARM64: Bool
    ) async {
        guard let layout = boundLayout, !relativePath.isEmpty else { return }

        activeHexLoadTask?.cancel()
        hexLoadGeneration &+= 1
        let generation = hexLoadGeneration
        let existingCache = cachedAnnotationTables

        hexRelativePath = relativePath
        hexOffset = offset

        let loadTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let fileURL = try Self.resolveInspectableBinaryURL(path: relativePath, layout: layout)
            let reader = try BoundedFileReader(url: fileURL)
            let tables = includeARM64 || preferredVMAddress != nil
                ? Self.loadOrReuseAnnotationTables(
                    fileURL: fileURL,
                    relativePath: relativePath,
                    fileSize: reader.fileSize,
                    existing: existingCache
                )
                : nil

            var effectiveOffset = offset
            if let targetVM = preferredVMAddress, offset == 0, let tables {
                for slice in tables.report.slices {
                    if let mapped = slice.absoluteFileOffset(forVMAddress: targetVM) {
                        effectiveOffset = mapped
                        break
                    }
                }
            }

            try Task.checkCancellation()
            let page = try ReversibleBinaryEditor.readHexPage(
                at: fileURL,
                offset: effectiveOffset,
                length: min(max(16, length), ReversibleBinaryEditor.maxHexPageBytes),
                includeARM64: includeARM64,
                symbols: tables?.symbols ?? [:],
                strings: tables?.strings ?? [:]
            )
            return (page, effectiveOffset, tables)
        }

        activeHexLoadTask = loadTask

        do {
            let (page, resolvedOffset, tables) = try await loadTask.value
            guard generation == hexLoadGeneration, !Task.isCancelled else { return }
            hexOffset = resolvedOffset
            hexPage = page
            if let tables { cachedAnnotationTables = tables }
            lastError = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == hexLoadGeneration else { return }
            hexPage = nil
            lastError = error.localizedDescription
        }
    }

    func clearHexNavigationHistory() {
        hexBackStack.removeAll()
        hexForwardStack.removeAll()
        syncHexNavigationFlags()
    }

    private func pushHexBackEntry(_ entry: HexNavigationEntry) {
        hexBackStack.append(entry)
        if hexBackStack.count > 64 {
            hexBackStack.removeFirst(hexBackStack.count - 64)
        }
    }

    private func syncHexNavigationFlags() {
        canNavigateHexBack = !hexBackStack.isEmpty
        canNavigateHexForward = !hexForwardStack.isEmpty
    }

    nonisolated static func resolveInspectableBinaryURL(
        path: String,
        layout: ProjectWorkspaceLayout
    ) throws -> URL {
        if path.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: path)
            if let validatedCache = try? SafePath.validateInsideRoot(
                candidate,
                root: RivetStorageDirectories.unpackedBinariesRootURL
            ) {
                return validatedCache
            }
            return try SafePath.validateInsideRoot(candidate, root: layout.rootURL)
        }
        return try SafePath.resolve(relativePath: path, inside: layout.rootURL)
    }

    nonisolated static func loadOrReuseAnnotationTables(
        fileURL: URL,
        relativePath: String,
        fileSize: UInt64,
        existing: CachedMachOAnnotationTables?
    ) -> CachedMachOAnnotationTables? {
        if let existing, existing.filePath == fileURL.path, existing.fileSize == fileSize {
            return existing
        }
        guard let reader = try? BoundedFileReader(url: fileURL),
              let report = try? MachOBinaryParser.parse(reader: reader, relativePath: relativePath) else {
            return nil
        }

        var symbols: [UInt64: String] = [:]
        var strings: [UInt64: String] = [:]
        for slice in report.slices {
            for sym in slice.symbols where sym.isDefined && !sym.isDebugStab && sym.address > 0 {
                symbols[sym.address] = sym.demangledName ?? sym.readableName
            }
            for exp in slice.exportedSymbols {
                if let vm = exp.vmAddress, symbols[vm] == nil {
                    symbols[vm] = exp.readableName
                }
            }
            for item in slice.extractedStrings {
                strings[item.virtualAddress] = item.value
            }
        }
        return CachedMachOAnnotationTables(
            filePath: fileURL.path,
            fileSize: fileSize,
            report: report,
            symbols: symbols,
            strings: strings
        )
    }
}
