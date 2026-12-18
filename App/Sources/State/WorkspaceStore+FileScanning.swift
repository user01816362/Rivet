import Darwin
import Foundation
import RivetAnalysis
import RivetCore

extension WorkspaceStore {
    private nonisolated static let maxScannedFilesPerFolder = 400

    nonisolated static func scanExportedReports(in layout: ProjectWorkspaceLayout) -> [ReproducibleReportBundle] {
        let reportsRoot = layout.url(for: .reports)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: reportsRoot.path) else {
            return []
        }
        let decoder = makeJSONDecoder()
        var bundles: [ReproducibleReportBundle] = []

        for entry in entries.sorted() {
            guard SafePath.isSafeSingleComponent(entry), !entry.hasPrefix(".") else { continue }
            guard let dirURL = try? SafePath.resolve(relativePath: entry, inside: reportsRoot) else { continue }
            let mdURL = dirURL.appendingPathComponent("report.md", isDirectory: false)
            let jsonlURL = dirURL.appendingPathComponent("evidence.jsonl", isDirectory: false)
            let manifestURL = dirURL.appendingPathComponent("manifest.json", isDirectory: false)
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(ReportManifest.self, from: manifestData),
                  FileManager.default.fileExists(atPath: mdURL.path) else {
                continue
            }
            bundles.append(
                ReproducibleReportBundle(
                    directoryURL: dirURL,
                    markdownURL: mdURL,
                    evidenceJSONLURL: jsonlURL,
                    manifestURL: manifestURL,
                    manifest: manifest
                )
            )
        }
        return bundles.sorted { $0.manifest.generatedAt > $1.manifest.generatedAt }
    }

    nonisolated static func scanHandoffReceipts(in layout: ProjectWorkspaceLayout) -> [VelaHandoffReceipt] {
        let reportsRoot = layout.url(for: .reports)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: reportsRoot.path) else {
            return []
        }
        let decoder = makeJSONDecoder()
        var receipts: [VelaHandoffReceipt] = []

        for entry in entries.sorted() {
            guard SafePath.isSafeSingleComponent(entry), !entry.hasPrefix(".") else { continue }
            guard let dirURL = try? SafePath.resolve(relativePath: entry, inside: reportsRoot) else { continue }
            let summaryURL = dirURL.appendingPathComponent("HANDOFF-SUMMARY.json", isDirectory: false)
            let shaURL = dirURL.appendingPathComponent("SHA256.txt", isDirectory: false)
            guard let summaryData = try? Data(contentsOf: summaryURL),
                  let summary = try? decoder.decode(VelaHandoffSummary.self, from: summaryData),
                  SafePath.isSafeSingleComponent(summary.artifactFilename),
                  let copyURL = try? SafePath.resolve(relativePath: summary.artifactFilename, inside: dirURL) else {
                continue
            }
            receipts.append(
                VelaHandoffReceipt(
                    directoryURL: dirURL,
                    artifactCopyURL: copyURL,
                    summaryURL: summaryURL,
                    sha256URL: shaURL,
                    summary: summary,
                    cloneOutcome: .copiedFallback
                )
            )
        }
        return receipts.sorted { $0.summary.exportedAt > $1.summary.exportedAt }
    }

    nonisolated static func scanWorkspaceFiles(layout: ProjectWorkspaceLayout) -> [ProjectFileEntry] {
        var collected: [ProjectFileEntry] = []
        for folder in WorkspaceFolder.allCases {
            var count = 0
            collectEntries(
                in: layout.url(for: folder),
                folder: folder,
                relativePrefix: folder.rawValue,
                workspaceRoot: layout.rootURL,
                remaining: &count,
                into: &collected
            )
        }
        return collected
    }

    private nonisolated static func collectEntries(
        in directory: URL,
        folder: WorkspaceFolder,
        relativePrefix: String,
        workspaceRoot: URL,
        remaining count: inout Int,
        into results: inout [ProjectFileEntry]
    ) {
        guard count < maxScannedFilesPerFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names.sorted() {
            guard count < maxScannedFilesPerFolder else { break }
            if name == ".DS_Store" || name == ".git" || name.hasPrefix(".staging-") { continue }
            guard SafePath.isSafeSingleComponent(name) else { continue }
            let childURL = directory.appendingPathComponent(name)

            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                guard (try? SafePath.validateInsideRoot(childURL, root: workspaceRoot)) != nil else { continue }
            }

            let isDirectory = (fileType == S_IFDIR)
            let relPath = "\(relativePrefix)/\(name)"
            let byteSize: UInt64 = (fileType == S_IFREG && st.st_size > 0) ? UInt64(st.st_size) : 0
            let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))

            results.append(
                ProjectFileEntry(
                    folder: folder,
                    relativePath: relPath,
                    name: name,
                    byteSize: byteSize,
                    isDirectory: isDirectory,
                    modifiedAt: modDate
                )
            )
            count += 1
            if isDirectory {
                collectEntries(
                    in: childURL,
                    folder: folder,
                    relativePrefix: relPath,
                    workspaceRoot: workspaceRoot,
                    remaining: &count,
                    into: &results
                )
            }
        }
    }
}
