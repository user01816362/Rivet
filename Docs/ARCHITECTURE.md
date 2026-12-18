# Rivet Architecture

## Deep Module Boundaries

Rivet follows a strict layered dependency graph where every domain sits behind a small, testable Swift 6 seam:

```
App (iOS 27.0+ Universal SwiftUI + AppIntents)
 ├── RivetDesignSystem (iOS 27.0+ Neutral Liquid Glass UI)
 ├── RivetAgent        (Permissions, Durable Tasks, Typed Tools, MCP Bridge)
 │    ├── RivetAnalysis
 │    ├── RivetWorkbench
 │    ├── RivetEnvironment
 │    └── RivetChat
 ├── RivetChat         (Streaming Markdown, Highlighter, 3-Store Context, Providers)
 ├── RivetEnvironment  (Planner, ARM64 Catalog, Storage Budget, Cleanup Tx, Terminal)
 ├── RivetWorkbench    (Checkpoints, Diff, Hex/Patch, Local Git, SDKs, Build)
 ├── RivetAnalysis     (ZIP, Mach-O, FTS5 Index, Compare, dSYM/IPS/Firmware, Export)
 └── RivetCore         (SafePath, BoundedFileReader, SHA256, APFS, Layout, Keychain)
```

## Workspace Storage Contract

Every Rivet project uses a deterministic 8-directory layout on disk:

- `Originals/` — Immutable imported artifacts addressed by SHA-256 digest.
- `Source/` — Working source tree and lockfiles.
- `Evidence/` — Smart dumps (`inventory.json`, `all.jsonl`, `search.sqlite`) keyed by artifact digest, slice, and parser version.
- `Environments/` — Pinned environment manifests, recipes, and lockfiles.
- `Changes/` — APFS-cloned (or copied) checkpoints, unified diffs, and patch manifests.
- `Builds/` — Build products, symbols, test receipts, and collapsible logs.
- `Reports/` — Reproducible exports (Markdown, JSONL, `manifest.json`, and Vela Files handoff bundles).
- `Sessions/` — Persisted chat transcripts, task journals, and resumable step receipts.

Caches, Keychain secrets, and disposable Linux overlays stay strictly outside exportable project workspaces.

## Pure Swift 6 & iOS 27 Standards

- `SWIFT_VERSION = 6.0` with `SWIFT_STRICT_CONCURRENCY = complete` across all packages and the App target.
- Deployment target is strictly `iOS 27.0+` — zero legacy `#available(iOS ...)` gates, zero `ObservableObject`, zero `NavigationView`, zero `UIScreen.main` / `userInterfaceIdiom` / `interfaceOrientation`.
- `@State` is used strictly as a single-variable `private` macro declaration per iOS 27 SDK rules.
- Full Dynamic Type (`xSmall`–`AX5`), System/Light/Dark live recomputation, and English + Arabic RTL with explicit LTR isolation on addresses, hex offsets, commands, symbols, and code.
- Scope boundary: Rivet operates exclusively on owned or authorized artifacts. DRM removal, credential extraction, protection bypass, third-party process injection, and automated exploitation are excluded by design.
