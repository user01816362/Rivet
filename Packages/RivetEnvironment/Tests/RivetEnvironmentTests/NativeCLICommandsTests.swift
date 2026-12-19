import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("Native iOS RE & POSIX CLI Commands and VT100 Transport Tests")
struct NativeCLICommandsTests {
    private func makeWorkspace() throws -> (container: URL, workspace: URL) {
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetEnv-CLI-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workspace = container.appendingPathComponent("workspace", isDirectory: true)
        let layout = ProjectWorkspaceLayout(rootURL: workspace, projectID: "cli-test")
        try layout.ensureStructure()

        // Seed immutable original
        try Data("IMMUTABLE-BYTES".utf8).write(
            to: workspace.appendingPathComponent("Originals/seed.bin")
        )

        // Seed a real 64-bit ARM64 Mach-O fixture binary
        let machoData = MachOFixtureBuilder.buildTinyMachOBinary(versionLabel: "ATLAS_VER=99.1.0")
        try machoData.write(to: workspace.appendingPathComponent("Source/AtlasTest"))

        // Seed binary & XML property lists
        let plistDict: [String: Any] = [
            "CFBundleIdentifier": "com.rivet.atlas",
            "CFBundleVersion": "48",
            "RivetEnabled": true
        ]
        let binPlist = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
        try binPlist.write(to: workspace.appendingPathComponent("Source/Info.plist"))

        try Data("alpha\nbeta\ngamma\n".utf8).write(to: workspace.appendingPathComponent("Source/a.txt"))
        try Data("alpha\nBETA\ngamma\ndelta\n".utf8).write(to: workspace.appendingPathComponent("Source/b.txt"))

        return (container, workspace)
    }

    @Test("POSIX commands support mkdir/touch/cp/mv/rm/tree/diff/sed/sort/uniq/cut/tr/base64 and block Originals/")
    func posixCommandsAndOriginalsProtection() async throws {
        let (container, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "posix-cli",
            title: "POSIX",
            projectID: "cli-test",
            workspaceRoot: workspace
        )

        // mkdir -p, touch, cp, mv, rm
        #expect((try await manager.execute(command: "mkdir -p Scratch/sub", inSession: session.id)).exitCode == 0)
        #expect((try await manager.execute(command: "touch Scratch/sub/file.txt", inSession: session.id)).exitCode == 0)
        #expect((try await manager.execute(command: "echo hello > Scratch/sub/file.txt", inSession: session.id)).exitCode == 0)
        #expect((try await manager.execute(command: "cp -r Scratch ScratchCopy", inSession: session.id)).exitCode == 0)
        #expect((try await manager.execute(command: "mv ScratchCopy/sub/file.txt ScratchCopy/moved.txt", inSession: session.id)).exitCode == 0)
        let catMoved = try await manager.execute(command: "cat ScratchCopy/moved.txt", inSession: session.id)
        #expect(catMoved.stdout == "hello\n")

        let treeRes = try await manager.execute(command: "tree ScratchCopy", inSession: session.id)
        #expect(treeRes.exitCode == 0)
        #expect(treeRes.stdout.contains("moved.txt"))

        #expect((try await manager.execute(command: "rm -rf Scratch ScratchCopy", inSession: session.id)).exitCode == 0)
        #expect(!FileManager.default.fileExists(atPath: workspace.appendingPathComponent("Scratch").path))

        // Originals/ MUST be strictly protected against rm, mv, cp, mkdir, touch
        let rmOrig = try await manager.execute(command: "rm -rf Originals/seed.bin", inSession: session.id)
        #expect(rmOrig.exitCode != 0)
        #expect(rmOrig.stderr.contains("Originals"))
        #expect(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("Originals/seed.bin").path))

        let mvOrig = try await manager.execute(command: "mv Originals/seed.bin Source/stolen.bin", inSession: session.id)
        #expect(mvOrig.exitCode != 0)
        let cpIntoOrig = try await manager.execute(command: "cp Source/a.txt Originals/tamper.txt", inSession: session.id)
        #expect(cpIntoOrig.exitCode != 0)

        // diff
        let diffRes = try await manager.execute(command: "diff Source/a.txt Source/b.txt", inSession: session.id)
        #expect(diffRes.exitCode == 1)
        #expect(diffRes.stdout.contains("-beta"))
        #expect(diffRes.stdout.contains("+BETA"))
        #expect(diffRes.stdout.contains("+delta"))

        // sed, sort, uniq, cut, tr, base64
        let sedRes = try await manager.execute(command: "echo foo bar foo | sed 's/foo/baz/g'", inSession: session.id)
        #expect(sedRes.stdout == "baz bar baz\n")

        let sortUniq = try await manager.execute(command: "cat Source/a.txt Source/a.txt | sort | uniq -c", inSession: session.id)
        #expect(sortUniq.stdout.contains("2 alpha"))
        #expect(sortUniq.stdout.contains("2 gamma"))

        let sortNumeric = try await manager.execute(command: "echo '10\n2\n30' | sort -nr", inSession: session.id)
        #expect(sortNumeric.stdout == "30\n10\n2\n")

        let cutRes = try await manager.execute(command: "echo 'one:two:three' | cut -d : -f 2", inSession: session.id)
        #expect(cutRes.stdout == "two\n")

        let trRes = try await manager.execute(command: "echo 'abc' | tr a-z A-Z", inSession: session.id)
        #expect(trRes.stdout == "ABC\n")

        let b64 = try await manager.execute(command: "echo -n 'rivet' | base64 | base64 -d", inSession: session.id)
        #expect(b64.stdout == "rivet")

        // ls -R and grep -r
        let lsRec = try await manager.execute(command: "ls -R Source", inSession: session.id)
        #expect(lsRec.exitCode == 0)
        #expect(lsRec.stdout.contains("AtlasTest"))

        let grepRec = try await manager.execute(command: "grep -r BETA Source", inSession: session.id)
        #expect(grepRec.exitCode == 0)
        #expect(grepRec.stdout.contains("Source/b.txt:BETA"))
    }

    @Test("Native RE commands analyze Mach-O, otool, nm, disasm, strings, xxd, plist, sha256sum, and swift-demangle")
    func nativeRECommandsEndToEnd() async throws {
        let (container, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let manager = TerminalSessionManager()
        let session = try await manager.createUserSession(
            id: "re-cli",
            title: "RE",
            projectID: "cli-test",
            workspaceRoot: workspace
        )

        // file magic-byte identification
        let fileMachO = try await manager.execute(command: "file Source/AtlasTest", inSession: session.id)
        #expect(fileMachO.exitCode == 0)
        #expect(fileMachO.stdout.contains("macho-thin-64"))

        let filePlist = try await manager.execute(command: "file Source/Info.plist", inSession: session.id)
        #expect(filePlist.exitCode == 0)
        #expect(filePlist.stdout.contains("binary-plist"))

        // macho & otool
        let machoRes = try await manager.execute(command: "macho Source/AtlasTest", inSession: session.id)
        #expect(machoRes.exitCode == 0)
        #expect(machoRes.stdout.contains("arm64"))

        let otoolL = try await manager.execute(command: "otool -L Source/AtlasTest", inSession: session.id)
        #expect(otoolL.exitCode == 0)
        #expect(otoolL.stdout.contains("Foundation.framework"))

        let otoolS = try await manager.execute(command: "otool -S Source/AtlasTest", inSession: session.id)
        #expect(otoolS.exitCode == 0)
        #expect(otoolS.stdout.contains("__TEXT,__text"))

        // nm
        let nmRes = try await manager.execute(command: "nm Source/AtlasTest", inSession: session.id)
        #expect(nmRes.exitCode == 0)
        #expect(nmRes.stdout.contains("_main"))

        // disasm (auto-locates __TEXT,__text and decodes ARM64 nop/ret)
        let disasmRes = try await manager.execute(command: "disasm Source/AtlasTest -n 8", inSession: session.id)
        #expect(disasmRes.exitCode == 0)
        #expect(disasmRes.stdout.contains("nop"))
        #expect(disasmRes.stdout.contains("ret"))

        // strings
        let stringsRes = try await manager.execute(command: "strings Source/AtlasTest", inSession: session.id)
        #expect(stringsRes.exitCode == 0)
        #expect(stringsRes.stdout.contains("ATLAS_VER=99.1.0"))

        // xxd / hexdump
        let xxdRes = try await manager.execute(command: "xxd -s 0 -n 16 Source/AtlasTest", inSession: session.id)
        #expect(xxdRes.exitCode == 0)
        #expect(xxdRes.stdout.contains("00000000:"))
        #expect(xxdRes.stdout.contains("cffa edfe"))

        // sha256sum
        let shaRes = try await manager.execute(command: "sha256sum Source/a.txt", inSession: session.id)
        #expect(shaRes.exitCode == 0)
        let expectedHash = StreamingHasher.sha256Hex(of: Data("alpha\nbeta\ngamma\n".utf8))
        #expect(shaRes.stdout.hasPrefix(expectedHash))

        // plist (binary plist -> pretty JSON)
        let plistRes = try await manager.execute(command: "plist Source/Info.plist", inSession: session.id)
        #expect(plistRes.exitCode == 0)
        #expect(plistRes.stdout.contains("\"CFBundleIdentifier\" : \"com.rivet.atlas\""))

        // swift-demangle
        let demangleRes = try await manager.execute(
            command: "swift-demangle _$s9AtlasCore13VersionBannerV7summarySSvg",
            inSession: session.id
        )
        #expect(demangleRes.exitCode == 0)
        #expect(!demangleRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test("NativeRECLITransport emits honest ANSI banner, supports Tab completion, history, and signals")
    func nativeRECLITransportInteractivePTY() async throws {
        let (container, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: container) }

        let transport = NativeRECLITransport(workspaceRoot: workspace, projectID: "cli-test")
        #expect(transport.method == .nativeRECLI)
        #expect(transport.capabilities.contains(.interactivePTY))
        #expect(transport.capabilities.contains(.ansiColor))
        #expect(transport.capabilities.contains(.tabCompletion))

        let stream = try await transport.start(columns: 100, rows: 30)
        let collector = Task<String, Never> {
            var accumulated = Data()
            for await chunk in stream {
                accumulated.append(chunk)
            }
            return String(decoding: accumulated, as: UTF8.self)
        }

        // Tab-complete "mac" -> "macho "
        try await transport.sendInput(Data("mac\t".utf8))
        #expect(await transport.currentLineBuffer() == "macho ")

        // Tab-complete workspace directory "Sou" -> "Source/"
        try await transport.sendInput(Data("Sou\t".utf8))
        #expect(await transport.currentLineBuffer() == "macho Source/")

        // Finish typing and hit Enter
        try await transport.sendInput(Data("AtlasTest\r".utf8))
        #expect(await transport.commandHistory() == ["macho Source/AtlasTest"])

        // Up arrow recalls command from history
        try await transport.sendInput(Data("\u{1B}[A".utf8))
        #expect(await transport.currentLineBuffer() == "macho Source/AtlasTest")

        // Ctrl+C clears current line
        try await transport.sendSignal(.sigint)
        #expect(await transport.currentLineBuffer().isEmpty)

        // Ctrl+L clears screen
        try await transport.sendSignal(.clearScreen)

        await transport.close()
        let transcript = await collector.value

        #expect(transcript.contains("Native iOS RE CLI (Built-in Swift Tools)"))
        #expect(transcript.contains("\u{1B}[1;36m"))
        #expect(transcript.contains("arm64"))
        #expect(transcript.contains("\u{1B}[2J\u{1B}[H"))
    }
}
