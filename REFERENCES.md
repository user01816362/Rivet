# Rivet research notes

Read alongside [the project brief](START-HERE.md). All paths below are relative to /Users/user/Desktop/Project/dev/projects. This was a targeted review of the supplied local files. It did not run the reference apps, verify third-party claims on hardware or establish permission to redistribute dependencies. Review licenses before reuse.

## LiveContainer customization

- `LiveContainer/LiveContainerSwiftUI/Views/Studio/LCAgentChatView.swift` and `LiveContainer/LiveContainerSwiftUI/Utilities/Agent/LCAgentSessionManager.swift` are the starting points for project-scoped chat. The local Agent folder also has streaming, voice, Keychain and provider components. Separate presentation, provider requests and execution so a model switch cannot lose a task.
- `LiveContainer/LiveContainerSwiftUI/Utilities/Agent/LCAgentCheckpointStore.swift` exposes create, list, restore and unified diff operations. Compare recovery on copied and cloned files. Verify rollback by hash.
- `LiveContainer/LiveContainerSwiftUI/Utilities/BinaryInspector/LCDumpSearchIndex.swift` contains batched writes and FTS5 query handling. Pair with `LiveContainer/LiveContainerSwiftUI/Utilities/BinaryInspector/LCBoundedFileReader.swift` for a large-file prototype. Add provenance, paging and saved comparison queries.
- `LiveContainer/LiveContainerSwiftUI/Utilities/Agent/LCAgentBinaryPatchTools.swift` exposes separate inspection, patch and backup restoration operations. Use the reversible workflow as a reference for controlled fixture edits. Require independent integrity checks before accepting results.

## Appwright

- `appwright/host/EditRunKit/Sources/EditRunKit/Agent/AgentTools.swift` models file and build actions as typed calls. Register read and write capabilities separately and test failures at the executor boundary.
- `appwright/host/EditRunKit/Sources/EditRunKit/SDK/Install/SDKInstaller.swift` defines download and installation phases, import, pause, cancellation and cleanup. Use this distinction to recover a partial SDK installation without discarding a working SDK.
- `appwright/host/EditRunKit/Sources/EditRunKit/Build/BuildReuse.swift` and `appwright/host/EditRunKit/Sources/EditRunKit/Build/IPAExporter.swift` are useful separation points for cache and export tests. The README describes an iPhone SwiftUI workflow with SDK and signing prerequisites. A general mixed-language dylib toolchain remains a separate proof.

## Swipterm and Nyxian

- `Swipterm/Swipterm/Setup/LinuxDistributionCatalog.swift` and `Swipterm/Swipterm/Setup/ContainerSoftware.swift` separate distribution and software choices. `Swipterm/README.md` attributes ARM64 emulation to SwiptermKit. A catalog does not prove the runtime is available for reuse. Evaluate cost, licensing and no-JIT performance before committing.
- `Nyxian/Nyxian/LindChain/ProcEnvironment/Surface` separates filesystem, process and other runtime concerns. `Nyxian/README.md` describes multiple languages and limitations. Treat these as research leads for a compiler matrix. A userspace process model alone gives no assurance of OS-enforced isolation.

## ipsw and ipadecrypt

- `ipsw/skills/ipsw/references` groups references by operation, including metadata, symbolication, firmware and comparison. Adopt a small capability index that loads one tool description at a time. Check backend availability and supported versions before scheduling work.
- `ipsw/cmd/ipsw/cmd/class_dump.go` and `ipsw/cmd/ipsw/cmd/swift_dump.go` are desktop reference points. Compare the native parser's classes, protocols, type names and omissions with desktop outputs from identical owned fixtures. Save disagreements for inspection. Do not assume a desktop CLI ships on iPhone.
- `ipadecrypt/README.md` describes a computer workflow with separate device prerequisites. Its project layout distinguishes acquisition, store records, Mach-O handling and presentation. Borrow the separation of concerns. Keep protected payloads intact and record which metadata could be inspected.

## Evidence status

Read [Agent OS, compatibility and storage](AGENT-OS.md). Apply its backend selection, storage and cleanup tests to both iPhone and iPad. Default to Auto-delete OS after verified export. Offer Save Recipe, Keep Offline and timed retention. Protect unique work and active leases across cancellation, crashes and suspension. Use APFS cloning only as an optimization.

All Rivet device tests are pending. For each run record device family, OS build, toolchain, fixture digest, expected outcome, observed outcome and a local evidence link. Keep source observations, upstream claims, design proposals and verified behavior distinct in future updates. Before implementation check current Apple documentation for each proposed platform API and distribution route.
