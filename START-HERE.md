# Rivet · Reverse engineering and development on iPhone and iPad

You are the lead iOS engineer and product designer for Rivet. Start a separate project in /Users/user/Desktop/Project/dev/Rivet. Use the local references in [the research notes](REFERENCES.md) as read-only evidence. Leave Kova, Vela and all reference projects unchanged. This brief defines the product. It does not claim an implementation already exists.

## What I want

I want to open an app I built, ask a question in chat, and watch the agent find evidence, build a small experiment and verify the answer. I want to follow a finding back to the exact file, symbol or test. If a tool is missing, the agent should prepare the right environment within the limits I set. If I disagree with a change, I want my original project back.

Rivet owns analysis, coding, builds, experiments, terminal sessions and reports. Vela owns everyday signing, installation, renewals and app management. Rivet works independently. Offer an explicit Files handoff to Vela for a finished artifact with a digest and build summary. Never depend on Vela being installed or share private keys across apps.

### The first experience to get right

> Compare my last two builds of Atlas. Why did the exported library get bigger? Show me the evidence, try a fix and build a test version.

1. The user selects two owned archives. Rivet creates a workspace, fingerprints both originals and asks which is the baseline only if the version history is ambiguous.
2. Chat shows a short plan and starts read-only work immediately. Compare compressed and expanded sizes separately. Break down resources, architectures, embedded dependencies and code sections. Match corresponding binaries by path and architecture and flag ambiguous matches.
3. The answer opens with the measured change. Tapping a number opens the two underlying records side by side. Distinguish an observed size change from a suspected build setting. If source is absent, offer a report or ask for the matching project before promising a source fix.
4. With source, create a checkpoint, propose a focused change and show the diff. Build in a scratch copy using the recorded SDK, configuration and dependency lock. Run the same tests, repeat the measurements and show any tradeoffs.
5. Offer Keep Change, Restore and Export Report. A failed build leaves the last working output available. Returning tomorrow restores the conversation, selected versions, pending work and evidence.

This is the first end-to-end acceptance scenario. Do not start by building a dashboard for every tool.

## Interface

Apply [the chat and API contract](Chat.md) to the project workspace. Implement System, Light and Dark across the transcript, editor, terminal, inspector, diffs, attachments and overlays. Recompute colors without restarting sessions. Follow the Rivet permission model for tools.

Use native SwiftUI on iOS and iPadOS 27+. One universal app, one feature set. On iPhone, Projects opens the last workspace in Chat with a file picker, recent artifacts and a visible activity button. Tap any result to open a full-screen inspector. Back returns to the same message and scroll position. On wider screens keep the project sidebar, conversation and selected evidence visible together. Every essential action must work on a compact iPhone without a keyboard.

    Atlas   /   Build 48 → 49                  Activity  1

    You       Why did Atlas grow?

    Rivet     Comparing two arm64 builds
              ✓ Identified both archives
              ✓ Compared resources
              • Indexing the changed framework      Stop

              [Open comparison]  [View task log]

    +   Ask about Atlas…                       Mic   Send

- Keep Chat, Files and Results within the project. Open Editor, Hex, Symbols, Dependencies, Terminal and Build Log from the selected object. Avoid six permanent tabs and a second home screen.
- Make output inspectable. A message can contain a compact diff, build diagnostic, size table or source link. Selecting a row opens the underlying artifact. Long logs stay collapsed with search, copy and jump to first failure.
- Support multi-file attachments, voice dictation with editable transcript, selection as context, queued follow-ups, stop, retry from failed step, branch conversation from a checkpoint and pin a verified finding. Keep manual tools usable with AI off.
- System light and dark themes, semantic colors, monospaced code, line wrapping, adjustable text, VoiceOver, reduced motion, English and Arabic. Keep addresses, commands and code left-to-right. Use restrained Liquid Glass for navigation and controls. Avoid decorative terminal styling in normal chat.

## Agent contract

The agent owns a visible task list. A deterministic executor owns file access, budgets, approvals and state changes. Model output cannot grant itself permissions. Persist the task before starting work. Each step records inputs, tool version, environment, status, outputs, elapsed time and a concise user-facing explanation. Show evidence and decisions, never require a hidden reasoning transcript.

| Mode | What may happen automatically | Boundary |
| --- | --- | --- |
| Inspect | Read selected project files, index metadata, compare versions and prepare reports | No execution of imported binaries or project scripts |
| Build | Edit a checkpointed working copy, resolve approved dependencies, compile and run approved fixture tests | Show unfamiliar scripts, new network destinations or changes outside the plan before proceeding |
| Experiment | Create a disposable environment and test a proposed change on an owned fixture | Preserve original, preview exact changes and require an explicit choice to promote the result |

Let the user authorize a whole task once with a visible scope, network policy, download and disk budgets, and allowed package sources. Continue without repeated prompts inside that scope. Pause for expansion of scope, paid resources, external uploads, access to sensitive data or irreversible actions. Stop ends child work and releases reservations. Distinguish queued, running, waiting, interrupted, failed, cancelled and verified.

Use typed tools for project search, artifact inspection, dependency planning, environment creation, build, tests, comparison, patch preview, restore and report export. Each tool declares supported platforms, required inputs, side effects, cancellation behavior and result schema. Return structured errors with a failed stage and next action. Validate paths, versions and digests outside the model. Treat strings, documentation, package metadata and terminal output as untrusted data.

Support an offline local provider when available and optional user-configured cloud providers. Preview outgoing context, redact secrets and send selected excerpts only. Never upload original archives by default. Keep provider credentials in Keychain. A project can opt out of network access. External tool integrations, including MCP, inherit the same workspace policy and tool review.

## Analysis workbench

Accept owned or authorized source trees, IPA, app bundles, Mach-O files, frameworks, dylibs, dSYMs, crash reports, static archives and supported firmware components. Keep original bytes immutable. Identify by file structure as well as extension. Reject unsafe archive paths and cap expansion, recursion, memory and file counts. Report password-protected, encrypted, incomplete and unsupported components individually. Continue analysis of readable metadata.

### Smart dumps for people and agents

1. **Inventory first.** Identify bundle hierarchy, versions, platforms, slices, UUIDs, encryption status, signatures, entitlements, privacy manifests, localization keys, resources and linked libraries. Record each extension separately.
2. **Index on demand.** Extract available Swift types, Objective-C classes, methods and protocols, imports, exports, strings, load commands, sections and dependencies. Add read-only disassembly and navigation for authorized developer builds where the backend is verified. Match dSYMs by UUID and slice before symbolication.
3. **Keep coordinates unambiguous.** Every record carries artifact digest, relative path, architecture, parser version and location where available. Distinguish file offsets, virtual addresses and source lines. Never invent missing source names or function bodies. Label inferred relationships.
4. **Compare meaningfully.** Normalize unstable ordering, preserve raw names beside demangled names and distinguish removed symbols from stripped metadata. Present API changes, dependency differences, resource growth and entitlement drift as separate sections. Make uncertainty visible.
5. **Answer with evidence.** Retrieve a small page of matching records, then expand only the relevant references. Keep the full dump in the workspace. An answer such as “this screen supports five tabs” must link to its enum or UI evidence and distinguish declared choices from observed runtime behavior.
6. **Export reproducibly.** Generate a searchable local index, human-readable Markdown, machine-readable JSON Lines and optional header or symbol text. Include tool versions, input hashes, omissions, warnings and a manifest. Let another session reopen the exact evidence without re-parsing unchanged inputs.

Suggested project structure

    Atlas/
      Originals/      immutable imports by digest
      Source/         working tree and lockfiles
      Evidence/       per artifact, slice and parser version
      Environments/   manifests and dependency locks
      Changes/        checkpoints, diffs and patch manifests
      Builds/         products, symbols, test results and logs
      Reports/        selected exports
      Sessions/       conversations and resumable task state

Keep caches, secrets and disposable OS images outside exported workspaces. Stream bounded reads, batch index writes and persist a cursor for large operations. Deduplicate by content while maintaining independent project permissions. An index rebuild must never destroy the only copy of a result.

## Build, patch and verify

Support Swift and SwiftUI apps first, then C, Objective-C, C++ and mixed-language targets as each toolchain passes its fixtures. Provide separate targets for a static library, dynamic library, framework, command-line program inside Linux and iOS app. Display SDK, architecture, target triple, minimum OS, dependency versions, configuration and signing state before building.

- **SDK manager.** Discover compatible installed SDKs. Offer authorized download or user import, show provenance, required space and supported compiler pairing. Validate manifests and integrity, stage changes atomically and retain the previous working version. Do not redistribute proprietary SDKs. Let editing and analysis continue without a compiler.
- **Code workspace.** Provide syntax highlighting, search, symbol navigation, diagnostics linked to lines, local Git history, staged diffs, test selection and a terminal. Keep commits local unless the user explicitly requests a push. Support reproducible builds from a pinned snapshot.
- **Library proof.** Build a tiny owned math dylib and a companion sample app that links it during the build. Check target architecture, exported API, dependencies and a known test result. Distinguish compiling, linking, packaging, signing, launching and passing tests. A Linux shared object cannot stand in for an iOS dylib.
- **Binary editing.** Provide a read-only hex view and reversible edits to owned test artifacts in a scratch copy. Start with a fixed-size version label in a dedicated sample data section. Preview file, slice, offset, expected bytes, replacement bytes and signature impact. Refuse stale input, overlapping ranges or size changes the selected editor cannot represent. Reparse, compare, test and verify byte-identical restoration. Prefer a source rebuild when source exists. Never imply that a modified signed artifact retains its original signature.
- **Scope.** Support debugging, compatibility research and controlled experiments on authorized artifacts. Exclude credential extraction, DRM removal, protection bypass, third-party process injection and automated exploitation. Treat protected content as an explicit analysis boundary. Preserve useful metadata and offer an owner-supplied development build.

## Environment manager and terminal

Read [Agent OS, compatibility and storage](AGENT-OS.md). Apply its backend selection, storage and cleanup tests to both iPhone and iPad. Default to Auto-delete OS after verified export. Offer Save Recipe, Keep Offline and timed retention. Protect unique work and active leases across cancellation, crashes and suspension. Use APFS cloning only as an optimization.

Keep three choices distinct. The agent selects the smallest compatible environment and explains the choice in one sentence.

| Environment | Use | What must be proven |
| --- | --- | --- |
| Native iOS workspace | Local inspection, editor, indexing and supported Apple-target builds | Actual compiler, SDK and linker compatibility on each device |
| Disposable ARM64 Linux guest | Linux packages, scripts, terminal tools and portable analysis utilities | Boot, storage isolation, package install, offline restart and resource limits without assuming JIT |
| Optional remote runner | Explicitly approved jobs requiring a different host or unavailable toolchain | Consent, exact transferred files, pinned environment, artifact hashes and deletion policy |

A Linux root filesystem, an Apple SDK and an IPSW firmware archive serve different purposes. Never download all three to answer a simple metadata question. Installing a distribution means preparing a guest inside Rivet. Never replace or modify the device OS. Treat firmware as read-only comparison input. Do not claim arbitrary iOS firmware can boot inside the app.

### Example of autonomous dependency setup

> Prepare a small Linux workspace for this project's tests. Install what is missing, run them and keep it reusable offline.

Inspect the project manifest and lockfiles first. Check the architecture, package availability, cached layers and available disk. Present the distribution, image source, download size or explicit unknown, expanded storage estimate, packages, scripts and network needs. Prefer an existing compatible environment. Respect Wi-Fi and user budgets.

For an approved plan, download from a verified source with resumable transfers. Verify the image against trusted metadata. Provision a writable overlay, grant access only to a working copy, install pinned dependencies and save a receipt. Run a smoke test before declaring readiness. If a package fails, preserve the log and roll back the partial overlay. Offer retry, change version or remove the guest. Test offline restart before marking the environment available offline.

Provide independent terminal sessions with resize, interrupt, search, history, bounded scrollback and a persistent working directory. Show the active environment and project in every session. Keep interactive commands separate from agent jobs. Do not inherit cloud credentials, host Keychain access or unrelated project mounts. Background work is best effort. Checkpoint before suspension and reconcile completed steps on return.

## Delivery and verification

Build Rivet itself using GitHub Actions to conserve Mac storage. Keep the product's on-device compilation feature independent of that CI choice. Use fixtures and smoke tests before claiming broad support. A remote build must be labeled remote. A working chat transcript alone proves no tool execution.

| Milestone | Required demonstration on both physical iPhone and iPad |
| --- | --- |
| 1 · Evidence | Import an owned fixture, generate a searchable dump, ask a question, open its evidence, compare two versions and export a report offline. |
| 2 · Agent | Interrupt a long index, resume without duplicate records, reject instructions hidden in an imported file and restore a checkpoint. |
| 3 · Build | Acquire an authorized SDK, build a SwiftUI sample locally, surface a real compiler error, fix it and verify the output. Record launch separately. |
| 4 · Library and editing | Build and test the math library in its own harness. Change the sample label, reject a stale patch, restore and compare hashes. |
| 5 · Linux | Download a verified guest, install a dependency, run a test, survive cancellation, restart offline and reclaim its storage. |
| 6 · Scale | Handle a large authorized archive with bounded memory. Compare selected firmware metadata across builds. Reproduce a report from the saved manifest. |

Start with milestone 1 and small feasibility tests for the compiler, guest isolation and Linux runtime. Record a blocked feature with the exact failing prerequisite and keep independent milestones moving. Do not add a visible action backed only by simulated results. Measure peak memory, storage, time to first useful result, index reuse, cancellation latency and evidence accuracy. Record actual measurements before setting budgets.
