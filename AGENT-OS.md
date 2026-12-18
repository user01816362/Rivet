# Rivet agent environments and storage

**Design decision** — Run metadata analysis directly in Rivet. Give an agent a disposable ARM64 Linux environment only when a task needs Linux tools. Keep user work outside it. Default to deleting the task environment after verified success. Offer Keep Offline and Save Recipe as first-class choices. These are proposed product defaults. No Rivet runtime has been tested yet.

## What each reference actually contributes

Local paths are relative to /Users/user/Desktop/Project/dev/projects. See [source notes](REFERENCES.md) for the full file inventory. A README claim describes the reference author's report. Source evidence confirms code structure. Neither establishes Rivet performance or eligibility on a shipping device.

| Reference | Evidence and intended use | What remains unproven or incompatible |
| --- | --- | --- |
| LiveContainer, local fork | In LiveContainerSwiftUI/Utilities, BinaryInspector supplies bounded reads and searchable dumps. Agent/LCAgentCheckpointStore.swift lines 324–337 attempts a filesystem clone then falls back to copying. Use that pattern for frozen project revisions. | Its JIT-less guest path requires compatible signed native code. A checkpoint shares storage initially and cannot isolate guest code from host privileges. See [the local entitlement analysis](../Vela/Research/JITLess.md). |
| Appwright | README describes on-device SwiftUI builds without a separate JIT enabler. AgentTools.swift models edits and builds. Runtime/LaunchStatus.swift under host/EditRunKit/Sources/EditRunKit distinguishes signing rejection, missing certificate, missing extension and launch failure. | Building, signing and running are separate. Its SDK and installation requirements still apply. Its author reports iPhone results. iPad parity, arbitrary mixed-language builds and dylib use require separate tests. |
| Swipterm | Swipterm/Setup/LinuxDistributionCatalog.swift resolves ARM64 root filesystem archives. Swipterm/Provisioning/ContainerProvisioner.swift imports SwiptermKit and constructs guest process configuration. README describes ARM64 emulation without JIT and optional acceleration. | The distribution picker alone cannot execute Linux. Verify the actual engine, license, guest filesystem semantics, shutdown, memory and no-JIT speed. HostClipboard.swift uses cloning for transfers. That does not establish an OS snapshot mechanism. |
| Nyxian | README and Nyxian/LindChain/ProcEnvironment/Surface show a userspace process model with filesystem, process, terminal and mapping responsibilities. Good reference for separating toolchain services. | Its README documents a supervisor-call interception limitation. Do not infer full Linux compatibility, a security boundary or universal JIT-free execution. Test each language and target independently. |
| ipsw | Desktop class and Swift dump sources and skills/ipsw/references show operation-specific metadata analysis, comparison and symbolication. Use known fixtures as an independent comparison baseline. | A desktop CLI, its operating system dependencies and its complete feature set cannot be assumed available on iOS or ARM64 Linux. Implement and verify one parser at a time. |
| ipadecrypt | README describes computer and device dependencies. Its internal layout separates acquisition, storage, metadata and presentation. Retain provenance and version selection. | It supplies no evidence of a standalone iOS guest or general JIT-less runtime. Keep encrypted payloads intact and report inaccessible data. |
| [OpenHands](https://docs.openhands.dev/openhands/usage/agent-canvas/overview) | Separate conversation, agent server and selected workspace. Adopt explicit workspace scope and visible execution location. | Docker and managed cloud environments are different trust domains. A local Swift workspace cannot inherit their isolation guarantees. |
| [E2B](https://e2b.dev/resources/run-ai-generated-code-safely) | Time-limited agent environments and separate command budgets suggest a task lease with time, disk and network limits. | A cloud sandbox timeout cannot guarantee deletion on a suspended iPhone. A remote service stays opt-in and needs its own deletion receipt. |

## Four meanings that must stay separate

1. **Static inspection** reads data without executing the imported program. No guest OS, JIT, Apple account or developer signing identity is needed for Rivet's built-in metadata reader. Confirm this with an offline fixture.
2. **Emulated Linux without JIT** means the engine can execute guest instructions through a non-JIT path. Require a cold boot, package transaction and test on both devices with acceleration disabled. Measure elapsed time, peak memory, battery and temperature. Do not use an ARM64 label as proof that Linux executables run natively on iOS.
3. **JIT-less iOS guest launch** uses precompiled code subject to signing and runtime policy. It is independent of Linux emulation. A guest can still need its own runtime code generation. A successful compile, a compatible certificate and a launched app are three different observations.
4. **Compilation** produces a target artifact. An Apple SDK supplies target definitions. A compiler and linker produce the binary. A Linux package manager prepares Linux dependencies. An IPSW is firmware input for analysis. None of these alone supplies the other capabilities.

[Apple Virtualization](https://developer.apple.com/documentation/virtualization) describes a Mac host. Do not base the phone design on it. [Apple runtime security](https://support.apple.com/guide/security/security-of-runtime-process-sec15bfe098e/web) and [library validation](https://support.apple.com/guide/security/app-code-signing-process-sec7c917bf14/web) explain the different controls on executable memory and signed libraries. [Apple XNU](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_descrip.c#L4290-L4316) delegates library validation to policy. Public kernel source cannot settle every check on a specific iOS 27 build. Do not promise a generic JIT switch or require JIT for the baseline.

## Let the agent pick the minimum environment

| User asks | Preferred route | Stop or switch condition |
| --- | --- | --- |
| Compare two IPA files or search an existing dump | Built-in read-only parser and index | Report unsupported records individually. Avoid a Linux download for a missing symbol. |
| Run Python tests needing Linux packages | Compatible project environment or a clean ARM64 guest | Missing verified image, unsupported package architecture, denied network or inadequate disk. Preserve the plan. |
| Build an iOS library and test it | Proven Apple-target toolchain and owned harness | If only Linux tooling exists, explain the missing target. Offer an explicitly authorized remote build if configured. |
| Compare firmware metadata | Fetch only authorized necessary components when supported | Show the full size before falling back to a complete archive. No firmware boot claim. |

The task card names the backend, required downloads, estimated peak storage, network destinations, output paths and retention choice. Within an already approved budget, resolve the lockfile, verify repository metadata and image authenticity, install into the private working environment, run a smoke test and record the exact versions. Never silently change architecture, switch to a paid runner or upload the workspace. A missing hash or unavailable pinned package is a recorded blocker. Do not replace it with an unverified latest version.

## Storage layout and APFS

Use an app-owned directory tree on the existing filesystem. Avoid privileged APFS volume management, device snapshots and host mounts. APFS cloning is a storage optimization. Process isolation and access control require independent proof.

| Object | Placement and ownership | Retention |
| --- | --- | --- |
| Originals, accepted changes, checkpoints, reports and exported binaries | Durable project storage, with explicit Files export | Never removed by OS cleanup |
| Task journal, recipes, lockfiles and receipts | Application Support, outside the guest | Keep with project unless the user deletes its history |
| Verified reusable base image and package cache | Reconstructible Caches entries keyed by digest and architecture | Evict when unused. Tolerate removal by iOS. |
| Active writable guest | App-private durable working directory, one writer per task | Hold a live lease. Exclude rebuildable bulk data from backup. |
| Kept offline environment | Application Support, locally pinned base and working state | Never rely on Caches for a pin. Separate irreplaceable user edits from rebuildable images. |
| Partial transfers and unpacking | Temporary staging for disposable data, journaled staging for resumable work | Remove abandoned fragments after recovery checks |
| Credentials | Host Keychain with narrow access | Never in a guest image, recipe, checkpoint, log or export |

[Apple's APFS guide](https://developer.apple.com/documentation/foundation/about-apple-file-system) describes same-volume copies sharing blocks until writes diverge. [XNU clone handling](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/vfs_syscalls.c#L9037-L9114) checks the destination, mount and authorization. [Apple copyfile source](https://github.com/apple-oss-distributions/copyfile/blob/main/copyfile.c) distinguishes clone and copy paths. This is implementation evidence, not a guarantee of a particular Foundation copy cost.

- Start with a cleanly shut down, verified base. Prefer a filesystem representation supported by the guest engine. With a disk image, clone the closed backing file. With a directory tree, preserve guest ownership, modes, links and case distinctions using an engine-supported format. Test case-colliding names and symlinks. Never snapshot a live database or open disk by copying arbitrary files.
- Attempt a same-volume clone when supported. If unsupported, budget a full copy before proceeding. If space is insufficient, pause. For authorization, corruption or I/O errors, surface the error. Never retry a permissions failure as an unrestricted copy.
- A cloned writable disk and a guest-native overlay are alternatives. Choose one proven mechanism per backend. Never assume APFS provides an overlay mount or memory snapshot. A saved disk resumes by booting again unless memory restoration has been independently proven.
- Make base images immutable. Share only verified clean objects. Never promote a task-mutated root into a globally shared base. Disallow concurrent writes to the same guest disk. Use a project-specific writable clone for parallel sessions.
- Estimate peak demand as remaining download plus expanded staging plus private copy or write growth plus output staging plus safety reserve. Include overlapping jobs and reserve the full copy if fallback is possible. Example with no existing base, a 300 MiB archive, 900 MiB unpacked base, 900 MiB copy, 200 MiB additional growth, 100 MiB exports and 200 MiB reserve requires 2,600 MiB at worst. These are illustrative values.
- Measure logical size, allocated size and volume free-space change separately. Shared extents make exact per-clone reclaimable bytes uncertain. Deleting a 2 GiB logical clone may free much less. Report observed capacity change as an estimate, never a guaranteed saving. Stop writes safely on a full disk.
- Follow [Apple storage guidance](https://developer.apple.com/documentation/foundation/optimizing-your-app-s-data-for-icloud-backup) and its [capacity API privacy requirements](https://developer.apple.com/documentation/foundation/urlresourcekey/volumeavailablecapacityforimportantusagekey). Review the privacy manifest before using disk-capacity APIs. Exclude only reproducible data from backup. Offer export for unique offline state.

## Retention controls

Show this choice in the task preview and allow changing it before cleanup starts. The project remembers the choice. Show the effect on both private state and shared downloads.

| Choice | On verified success | On failure, cancellation or interruption |
| --- | --- | --- |
| **Auto-delete OS** (default) | Save results and recipe, then remove the task disk, temporary files and task-only downloads. Release the base and remove it if no other lease or pin needs it. | Preserve unexported changes. Offer Resume, Save Changes or Discard. Clean a stopped, verified disposable run with no unique changes. |
| **Save recipe** | Remove private disk. Keep a lockfile and allow verified base and package downloads to remain in the evictable cache. | Keep recovery state until changes are resolved. A recipe may require network access later. |
| **Keep offline** | Shut down cleanly and retain the complete project environment, including required base and packages. | Preserve the last good state plus interrupted work. Mark offline readiness only after a successful network-disabled restart. |

Also offer Keep Until a chosen date and Delete Now. Expiration schedules cleanup at the next safe opportunity. A running task, unresolved edits or a pin prevents automatic removal. Releasing one task cannot remove another project's base. Never claim secure erasure or guaranteed deletion at an exact time.

### Cleanup transaction

1. Persist environment ID, task ID, owner, retention policy, leases and expected outputs before creating files. The host owns the registry. An agent cannot pass a deletion path.
2. Stop new jobs, end child work, flush and close the guest. If shutdown cannot be verified, leave cleanup pending. Identify changes beyond packages and the agreed scratch area. Treat uncertain changes as user work.
3. Stage approved outputs outside the guest. Reject path traversal and links escaping the export root. Verify digests, reopen the outputs and commit the project manifest. An export failure retains the only copy.
4. Mark the run ready for collection in a durable transaction. Recheck cancellation, pins and leases under the same lock. Move only the owned task directory to an app-private deletion queue on that volume. Record the move so recovery can reconcile either side of an interruption.
5. Delete queued data, release base references exactly once, then collect eligible unused bases. Reconcile the registry against disk on relaunch. Repeating any step must be harmless. Unknown directories are quarantined for review.
6. Report saved artifacts, retained dependencies, cleanup outcome and retry reason. If iOS suspends the app, resume on the next launch or granted background opportunity. [Apple's expiration handler documentation](https://developer.apple.com/documentation/backgroundtasks/bgtask/expirationhandler) explains why background time cannot be guaranteed.

## Evidence required before release

All checks below are pending on both physical device families. Keep a per-run receipt with OS build, engine version, image and package digests, test fixture, time, memory, physical storage observations and pass/fail reason. CI can exercise the state machine. It cannot establish device performance.

| Test | Required outcome |
| --- | --- |
| No-JIT cold boot on iPhone and iPad | Verified image boots, installs one pinned package, runs a fixture and stops cleanly without acceleration. |
| Offline pin and cache eviction | Kept environment restarts offline even after purging caches. Recipe-only state explains missing downloads. |
| Two tasks share a base | Changes remain private. First deletion preserves second task. Last eligible release collects the base. |
| No clone support and low disk | Full copy is budgeted before starting. Failed writes preserve originals and the last good state. |
| Suspended at every cleanup step | Relaunch finishes exactly once without losing artifacts, changing pins or double-releasing references. |
| Unexported files and cancelled task | Unique work stays recoverable. A verified disposable run can be collected. |
| Isolation and malformed input | Synthetic host secrets and unrelated projects stay inaccessible. Escaping paths and hostile archive entries cannot redirect writes or deletion. |
| Storage reporting | Compare a clean clone with a heavily modified clone. Show measured estimates and shared references after deletion. |
