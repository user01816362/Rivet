import Foundation
import RivetCore
import Testing
@testable import RivetWorkbench

@Suite("Apple XIP SDK Engine")
struct AppleXIPSDKEngineTests {

    // MARK: - AppleDownloadCookie & Session

    @Test("AppleDownloadCookie redacts name and value in descriptions and Mirror")
    func cookieRedaction() {
        let secretName = "ADCDownloadAuth"
        let secretValue = "super-secret-token-xyz-98765"
        let cookie = AppleDownloadCookie(name: secretName, value: secretValue)

        #expect(cookie.description == "<redacted>")
        #expect(cookie.debugDescription == "<redacted>")
        #expect("\(cookie)" == "<redacted>")
        #expect(String(reflecting: cookie) == "<redacted>")

        let mirror = Mirror(reflecting: cookie)
        for child in mirror.children {
            let rendered = "\(child.value)"
            #expect(!rendered.contains(secretValue))
            #expect(!rendered.contains(secretName))
            #expect(rendered == "<redacted>")
        }

        #expect(cookie.cookieHeaderValue == "\(secretName)=\(secretValue)")
        #expect(!cookie.isEmpty)
    }

    @Test("AppleDownloadCookie.isAppleDomain accepts apple.com subdomains and rejects lookalikes")
    func appleDomainValidation() {
        #expect(AppleDownloadCookie.isAppleDomain("apple.com"))
        #expect(AppleDownloadCookie.isAppleDomain("download.developer.apple.com"))
        #expect(AppleDownloadCookie.isAppleDomain("IDMSA.APPLE.COM"))
        #expect(!AppleDownloadCookie.isAppleDomain("notapple.com"))
        #expect(!AppleDownloadCookie.isAppleDomain("apple.com.evil.org"))
        #expect(!AppleDownloadCookie.isAppleDomain(""))
    }

    @Test("InMemoryAppleSession stores, returns, and clears cookies safely")
    func inMemorySessionLifecycle() async throws {
        let session = InMemoryAppleSession()
        #expect(!session.hasCookie)
        await #expect(throws: AppleXIPInstallError.sessionExpired) {
            _ = try await session.downloadCookie()
        }

        session.store(AppleDownloadCookie(value: "tok-123"))
        #expect(session.hasCookie)
        let fetched = try await session.downloadCookie()
        #expect(fetched.cookieHeaderValue == "ADCDownloadAuth=tok-123")

        session.clear()
        #expect(!session.hasCookie)
    }

    // MARK: - AppleHTTPResponseClassifier

    @Test("AppleHTTPResponseClassifier maps 206, 200, 401/403, 302 redirects, text/html, and offline")
    func httpResponseClassification() {
        let req = 100..<200
        let ok206 = AppleHTTPResponseInfo(status: 206, contentRange: "bytes 100-199/1000", location: nil, contentType: "application/octet-stream")
        #expect(AppleHTTPResponseClassifier.classify(ok206, requested: req) == nil)

        let badRange206 = AppleHTTPResponseInfo(status: 206, contentRange: "bytes 0-199/1000", location: nil, contentType: "application/octet-stream")
        #expect(AppleHTTPResponseClassifier.classify(badRange206, requested: req) == .unexpectedResponse(206))

        let full200 = AppleHTTPResponseInfo(status: 200, contentRange: nil, location: nil, contentType: "application/octet-stream")
        #expect(AppleHTTPResponseClassifier.classify(full200, requested: req) == .rangeUnsupported)

        let unauth401 = AppleHTTPResponseInfo(status: 401, contentRange: nil, location: nil, contentType: nil)
        #expect(AppleHTTPResponseClassifier.classify(unauth401, requested: req) == .sessionExpired)

        let idmsa302 = AppleHTTPResponseInfo(
            status: 302,
            contentRange: nil,
            location: URL(string: "https://idmsa.apple.com/IDMSWebAuth/signin?appIdKey=abc"),
            contentType: nil
        )
        #expect(AppleHTTPResponseClassifier.classify(idmsa302, requested: req) == .sessionExpired)

        let terms302 = AppleHTTPResponseInfo(
            status: 302,
            contentRange: nil,
            location: URL(string: "https://developer.apple.com/account/terms?foo=bar"),
            contentType: nil
        )
        #expect(AppleHTTPResponseClassifier.classify(terms302, requested: req) == .agreementRequired(URL(string: "https://developer.apple.com/account/terms")!))

        let htmlResp = AppleHTTPResponseInfo(status: 200, contentRange: nil, location: nil, contentType: "text/html; charset=utf-8")
        if case .agreementRequired = AppleHTTPResponseClassifier.classify(htmlResp, requested: req) {
            // Expected
        } else {
            Issue.record("Expected agreementRequired for text/html response")
        }

        #expect(AppleHTTPResponseClassifier.classifyError(URLError(.notConnectedToInternet)) == .offline)
    }

    // MARK: - AppleXIPSDKIndex Validation & Run Grouping

    @Test("AppleXIPSDKIndex validates invariants and rejects traversal, escaping symlinks, and uncovered files")
    func indexValidationAndGrouping() throws {
        let validSHA = String(repeating: "a", count: 64)
        let prefix = "Xcode.app/SDK"
        let headerLen = ODCHeader.length + ("./\(prefix)/usr/lib/a.tbd".utf8.count + 1)

        // Two consecutive chunks (0, 1) and a separate chunk (3)
        let c0 = AppleXIPSDKIndex.Chunk(i: 0, off: 100, clen: 50, ulen: 120, uoff: 0, raw: false)
        let c1 = AppleXIPSDKIndex.Chunk(i: 1, off: 100 + 50 + 16, clen: 40, ulen: 120, uoff: 120, raw: false)
        let c3 = AppleXIPSDKIndex.Chunk(i: 3, off: 500, clen: 60, ulen: 120, uoff: 300, raw: false)

        // File 1 spans across chunk 0 and chunk 1!
        let f1 = AppleXIPSDKIndex.Entry(path: "usr/lib/a.tbd", kind: .file, mode: 0o644, chunk: 0, hdr: 50, size: 100, sha256: validSHA)
        let f2 = AppleXIPSDKIndex.Entry(path: "usr/lib/b.tbd", kind: .file, mode: 0o644, chunk: 3, hdr: 300, size: 10, sha256: validSHA)
        let safeLink = AppleXIPSDKIndex.Entry(path: "usr/lib/link.tbd", kind: .symlink, target: "a.tbd")

        #expect(50 + headerLen + 100 <= 240)

        let index = AppleXIPSDKIndex(
            format: 1,
            sdkName: "iphoneos",
            sdkVersion: "27.3",
            xcodeBuild: "27C10",
            xip: .init(url: AppleSDKCatalog.iphoneos27_3.xipDownloadURL, size: 1000, contentOffset: 0, contentLength: 1000),
            sdkPrefix: prefix,
            totals: .init(downloadBytes: 166, installedBytes: 110, files: 2),
            chunks: [c0, c1, c3],
            entries: [f1, f2, safeLink]
        )
        try index.validate()

        let runs = index.groupedChunkRuns()
        #expect(runs.count == 2)
        #expect(runs[0].chunks.map(\.i) == [0, 1])
        #expect(runs[0].byteRange == 100..<(166 + 40))
        #expect(runs[0].files.map(\.path) == ["usr/lib/a.tbd"])
        #expect(runs[1].chunks.map(\.i) == [3])
        #expect(runs[1].files.map(\.path) == ["usr/lib/b.tbd"])

        // Excluding already-completed file skips its run
        let resumedRuns = index.groupedChunkRuns(excludingCompletedPaths: ["usr/lib/a.tbd"])
        #expect(resumedRuns.count == 1)
        #expect(resumedRuns[0].chunks.map(\.i) == [3])

        // Reject unsupported format
        let badFormat = AppleXIPSDKIndex(
            format: 2, sdkName: "iphoneos", sdkVersion: "27.3", xcodeBuild: "27C10",
            xip: index.xip, sdkPrefix: prefix, totals: index.totals, chunks: [c0], entries: []
        )
        #expect(throws: AppleXIPIndexError.unsupportedFormat(2)) { try badFormat.validate() }

        // Reject path traversal
        let badPath = AppleXIPSDKIndex(
            format: 1, sdkName: "iphoneos", sdkVersion: "27.3", xcodeBuild: "27C10",
            xip: index.xip, sdkPrefix: prefix, totals: index.totals, chunks: [c0],
            entries: [.init(path: "../etc/passwd", kind: .dir)]
        )
        #expect(throws: AppleXIPIndexError.unsafePath("../etc/passwd")) { try badPath.validate() }

        // Reject escaping symlink
        let badLink = AppleXIPSDKIndex(
            format: 1, sdkName: "iphoneos", sdkVersion: "27.3", xcodeBuild: "27C10",
            xip: index.xip, sdkPrefix: prefix, totals: index.totals, chunks: [c0],
            entries: [.init(path: "usr/lib/evil", kind: .symlink, target: "../../../../etc/passwd")]
        )
        #expect(throws: AppleXIPIndexError.escapingSymlink(path: "usr/lib/evil", target: "../../../../etc/passwd")) {
            try badLink.validate()
        }
    }

    // MARK: - StreamingXZDecoder + PBZXRunDecoder + CPIOODCExtractor + Installer

    @Test("StreamingXZDecoder, PBZXRunDecoder, and CPIOODCExtractor decode multi-chunk synthetic stream")
    func syntheticPBZXAndCPIOExtraction() throws {
        let prefix = "SDK"
        let file1Path = "SDKSettings.json"
        let file1Body = Data("""
        {"CanonicalName":"iphoneos27.3","DisplayName":"iOS 27.3","Version":"27.3"}
        """.utf8)
        let file2Path = "usr/lib/libSystem.tbd"
        let file2RawBody = Data("--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64e-ios, arm64e.x1-ios ]\n".utf8)
        let file2Transformed = try #require(SDKTBDNormalizer.normalizeForXIPIndex(file2RawBody))

        let cpioEntry1 = makeODCEntry(name: "./\(prefix)/\(file1Path)", data: file1Body)
        let cpioEntry2 = makeODCEntry(name: "./\(prefix)/\(file2Path)", data: file2RawBody)
        let fullCPIO = cpioEntry1 + cpioEntry2

        // Split decompressed cpio right in the middle of entry 2 so entry 2 spans chunk 0 -> chunk 1!
        let splitPoint = cpioEntry1.count + 40
        let rawChunk0 = Data(fullCPIO[..<splitPoint])
        let rawChunk1 = Data(fullCPIO[splitPoint...])

        let xzChunk0 = try StreamingXZDecoder.encodeAll(rawChunk0, algorithm: .xz)
        let xzChunk1 = try StreamingXZDecoder.encodeAll(rawChunk1, algorithm: .xz)

        // Verify round-trip of StreamingXZDecoder fed 7 bytes at a time
        let xzDec = try StreamingXZDecoder(algorithm: .xz)
        var roundTrip = Data()
        var cursor = 0
        while cursor < xzChunk0.count {
            let end = min(cursor + 7, xzChunk0.count)
            try xzDec.feed(Data(xzChunk0[cursor..<end])) { roundTrip.append($0) }
            cursor = end
        }
        try xzDec.finish { roundTrip.append($0) }
        #expect(roundTrip == rawChunk0)

        // Build pbzx run payload: chunk0 + 16-byte header(ulen1, clen1) + chunk1
        let interHeader = makePBZXHeader(usize: UInt64(rawChunk1.count), csize: UInt64(xzChunk1.count))
        let pbzxRunBytes = xzChunk0 + interHeader + xzChunk1

        let chunk0 = AppleXIPSDKIndex.Chunk(i: 0, off: 64, clen: xzChunk0.count, ulen: rawChunk0.count, uoff: 0, raw: false)
        let chunk1 = AppleXIPSDKIndex.Chunk(
            i: 1,
            off: 64 + xzChunk0.count + 16,
            clen: xzChunk1.count,
            ulen: rawChunk1.count,
            uoff: rawChunk0.count,
            raw: false
        )

        let entry1 = AppleXIPSDKIndex.Entry(
            path: file1Path,
            kind: .file,
            mode: 0o644,
            chunk: 0,
            hdr: 0,
            size: file1Body.count,
            sha256: StreamingHasher.sha256Hex(of: file1Body)
        )
        let entry2 = AppleXIPSDKIndex.Entry(
            path: file2Path,
            kind: .file,
            mode: 0o644,
            chunk: 0,
            hdr: cpioEntry1.count,
            size: file2RawBody.count,
            sha256: StreamingHasher.sha256Hex(of: file2Transformed),
            transform: .tbdArm64
        )

        let index = AppleXIPSDKIndex(
            format: 1,
            sdkName: "iphoneos",
            sdkVersion: "27.3",
            xcodeBuild: "27C55",
            xip: .init(url: AppleSDKCatalog.iphoneos27_3.xipDownloadURL, size: 64 + pbzxRunBytes.count + 64, contentOffset: 0, contentLength: 64 + pbzxRunBytes.count),
            sdkPrefix: prefix,
            totals: .init(downloadBytes: pbzxRunBytes.count, installedBytes: file1Body.count + file2Transformed.count, files: 2),
            chunks: [chunk0, chunk1],
            entries: [entry1, entry2]
        )
        try index.validate()

        let sink = InMemoryCPIOEntrySink()
        let pbzx = PBZXRunDecoder(chunks: [chunk0, chunk1])
        let extractor = CPIOODCExtractor(index: index, files: [entry1, entry2], sink: sink)

        // Feed pbzx payload in 13-byte slices to stress chunk/header boundary splitting
        var pos = 0
        while pos < pbzxRunBytes.count {
            let end = min(pos + 13, pbzxRunBytes.count)
            let slice = Data(pbzxRunBytes[pos..<end])
            try slice.withUnsafeBytes { raw in
                try pbzx.feed(raw) { event in
                    if case .data(let offset, let outBytes) = event {
                        try extractor.consume(offset: offset, bytes: outBytes)
                    }
                }
            }
            pos = end
        }
        try pbzx.finish()
        try extractor.finish()

        #expect(sink.files[file1Path] == file1Body)
        #expect(sink.files[file2Path] == file2RawBody)
    }

    @Test("AppleXIPSDKInstaller executes end-to-end download, TBD transform, SHA verification, and atomic install")
    func endToEndMockXIPInstall() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("rivet-xip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let prefix = "iPhoneOS27.3.sdk"
        let settingsData = Data("""
        {"CanonicalName":"iphoneos27.3","DisplayName":"iOS 27.3","Version":"27.3","SupportedTargets":{"iphoneos":{"ValidDeploymentTargets":["26.0","27.0","27.3"]}}}
        """.utf8)
        let rawTBD = Data("--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64e-ios, arm64e.x1-ios ]\n".utf8)
        let normTBD = try #require(SDKTBDNormalizer.normalizeForXIPIndex(rawTBD))

        let cpio1 = makeODCEntry(name: "./\(prefix)/SDKSettings.json", data: settingsData)
        let cpio2 = makeODCEntry(name: "./\(prefix)/usr/lib/libSystem.B.tbd", data: rawTBD)
        let stream = cpio1 + cpio2
        let xz = try StreamingXZDecoder.encodeAll(stream, algorithm: .xz)

        let chunk = AppleXIPSDKIndex.Chunk(i: 0, off: 128, clen: xz.count, ulen: stream.count, uoff: 0, raw: false)
        let index = AppleXIPSDKIndex(
            format: 1,
            sdkName: "iphoneos",
            sdkVersion: "27.3",
            xcodeBuild: "27C55",
            xip: .init(url: AppleSDKCatalog.iphoneos27_3.xipDownloadURL, size: 128 + xz.count + 16, contentOffset: 0, contentLength: 128 + xz.count),
            sdkPrefix: prefix,
            totals: .init(downloadBytes: xz.count, installedBytes: settingsData.count + normTBD.count, files: 2),
            chunks: [chunk],
            entries: [
                .init(path: "SDKSettings.json", kind: .file, mode: 0o644, chunk: 0, hdr: 0, size: settingsData.count, sha256: StreamingHasher.sha256Hex(of: settingsData)),
                .init(path: "usr/lib/libSystem.B.tbd", kind: .file, mode: 0o644, chunk: 0, hdr: cpio1.count, size: rawTBD.count, sha256: StreamingHasher.sha256Hex(of: normTBD), transform: .tbdArm64),
                .init(path: "usr/lib/libSystem.tbd", kind: .symlink, target: "libSystem.B.tbd")
            ]
        )

        let transport = MockRangeTransport(ranges: [128..<(128 + xz.count): xz])
        let session = InMemoryAppleSession(cookie: AppleDownloadCookie(value: "mock-cookie"))
        let manager = SDKManager(sdksRootURL: tempRoot)
        let installer = AppleXIPSDKInstaller(
            sdkManager: manager,
            transport: transport,
            freeSpaceProvider: { _ in 1_000_000_000 }
        )

        let record = try await installer.install(index: index, pin: AppleSDKCatalog.iphoneos27_3, session: session)
        #expect(record.version == "27.3")
        #expect(record.sourceKind == .appleOfficialXIP)
        #expect(record.tbdNormalizedForArm64)
        #expect(record.isActive)

        let installedTBD = try String(contentsOfFile: record.installedPath + "/usr/lib/libSystem.B.tbd", encoding: .utf8)
        #expect(installedTBD.contains("arm64-ios"))
        #expect(!installedTBD.contains("arm64e.x1-ios"))
    }

    // MARK: - Helpers

    private func makeODCEntry(name: String, data: Data) -> Data {
        let nameBytes = Array(name.utf8) + [0]
        let header = ODCHeader.encode(mode: 0o100644, nameSize: nameBytes.count, fileSize: data.count)
        var out = Data(header)
        out.append(contentsOf: nameBytes)
        out.append(data)
        return out
    }

    private func makePBZXHeader(usize: UInt64, csize: UInt64) -> Data {
        var bytes = [UInt8]()
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((usize >> shift) & 0xFF))
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((csize >> shift) & 0xFF))
        }
        return Data(bytes)
    }
}

private final class InMemoryCPIOEntrySink: CPIOEntrySink {
    var files: [String: Data] = [:]

    func open(_ entry: AppleXIPSDKIndex.Entry) throws -> any CPIOEntryOutput {
        InMemoryCPIOOutput(path: entry.path) { [weak self] data in
            self?.files[entry.path] = data
        }
    }
}

private final class InMemoryCPIOOutput: CPIOEntryOutput {
    let path: String
    var data = Data()
    let onClose: (Data) -> Void

    init(path: String, onClose: @escaping (Data) -> Void) {
        self.path = path
        self.onClose = onClose
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws {
        data.append(contentsOf: bytes)
    }

    func close() throws {
        onClose(data)
    }

    func discard() {
        data.removeAll()
    }
}

private final class MockRangeTransport: AppleRangeTransport, @unchecked Sendable {
    let ranges: [Range<Int>: Data]

    init(ranges: [Range<Int>: Data]) {
        self.ranges = ranges
    }

    func fetchRange(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) async throws -> AppleRangeStreamResponse {
        guard let payload = ranges[range] else {
            let info = AppleHTTPResponseInfo(status: 404, contentRange: nil, location: nil, contentType: nil)
            return AppleRangeStreamResponse(info: info, body: AsyncThrowingStream { $0.finish() })
        }
        let info = AppleHTTPResponseInfo(
            status: 206,
            contentRange: "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(range.upperBound + 100)",
            location: nil,
            contentType: "application/octet-stream"
        )
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(payload)
            continuation.finish()
        }
        return AppleRangeStreamResponse(info: info, body: stream)
    }
}
