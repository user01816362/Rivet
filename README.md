# Rivet

Reverse engineering and development studio for iPhone and iPad (**iOS & iPadOS 27.0+**, pure **Swift 6**).

Rivet is completely independent from Vela and Kova. Rivet owns static binary analysis, smart evidence dumps, reversible scratch editing, checkpoints, local Git, SDK/build orchestration, disposable ARM64 Linux environment planning & transactional storage cleanup, multi-session terminal, and evidence-linked AI project chat. Finished artifacts can be handed off explicitly via Files to Vela with a SHA-256 digest and build summary without sharing private keys or runtime dependencies.

## Architecture

| Package | Responsibility |
| --- | --- |
| `Packages/RivetCore` | Safe paths, POSIX `pread(2)` bounded reader, streaming SHA-256, APFS `clonefile` helper, 8-folder workspace layout, Keychain vault, secret redactor, and deterministic owned Atlas fixtures. |
| `Packages/RivetAnalysis` | Magic sniffer, traversal/bomb-safe ZIP reader, 64-bit/FAT/FAT64 Mach-O parser (UUID, cryptid, segments/sections, dylibs, rpaths, symbols, Swift/ObjC sections, code signature/entitlements), SQLite3 FTS5 search index + streaming fallback, build comparison, dSYM/IPS/firmware comparison, and reproducible Markdown/JSONL/Manifest + Vela handoff export. |
| `Packages/RivetWorkbench` | APFS-cloned checkpoint store with hash-verified atomic restore, unified Myers diff, bounded hex viewer + ARM64 instruction summary + reversible scratch binary editor, local Git inspector, staged SDK manager, and build pipeline + math library proof harness. |
| `Packages/RivetEnvironment` | Minimum-environment planner (Native iOS / Disposable ARM64 Linux / Optional Remote), verified ARM64 image catalog, peak storage calculator, retention policies (`Auto-delete OS`, `Save Recipe`, `Keep Offline`, `Keep Until`), 6-step crash-recoverable cleanup transaction, and workspace-scoped multi-session terminal. |
| `Packages/RivetChat` | Streaming GFM Markdown parser (byte-boundary invariant), off-main-thread cancellable syntax highlighter, 3-store Arabic-aware context budget engine, multi-provider capability catalog (Apple FoundationModels, OpenAI, Anthropic, Gemini, Bedrock, Custom) with distinct effort levels, and stream event reconciler. |
| `Packages/RivetAgent` | Deterministic permission policy (`Inspect`, `Build`, `Experiment`), prompt-injection taint defense, durable persist-before-run task store, typed tool registry/executor, and MCP 2026-07-28 loopback policy bridge. |
| `Packages/RivetDesignSystem` | Restrained iOS 27 Liquid Glass neutral Graphite palette (System/Light/Dark live recompute), Dynamic Type (`xSmall`–`AX5`), Arabic RTL with LTR technical token isolation, and evidence/diff/code/table/log UI components. |
| `App` | Universal iPhone & iPad SwiftUI app (compact Chat/Files/Results + full-screen Inspector; regular 3-pane `NavigationSplitView`), iOS 27 App Intents, and full English + Arabic String Catalogs. |

## Building

Rivet builds exclusively on **GitHub Actions** (`xcode-27` runner) to keep local Mac storage clean:

- `.github/workflows/checks.yml` — Lint, EN/AR i18n, Swift 6 package tests, and iOS 27 Debug compile check on PRs.
- `.github/workflows/nightly.yml` — Full verification, Release archive, ad-hoc signed `Rivet.ipa` (1 App ID, thin `arm64`, zero `Extensions/`), and automatic Nightly GitHub Release.

## Specifications & Status

- Product brief: [START-HERE.md](START-HERE.md)
- Agent OS & APFS storage: [AGENT-OS.md](AGENT-OS.md)
- Chat & API contract: [Chat.md](Chat.md)
- Reference notes: [REFERENCES.md](REFERENCES.md)
- Architecture guide: [Docs/ARCHITECTURE.md](Docs/ARCHITECTURE.md)
- Physical-device verification register: [Docs/VERIFICATION-MATRIX.md](Docs/VERIFICATION-MATRIX.md)
