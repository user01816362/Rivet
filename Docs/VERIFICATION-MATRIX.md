# Rivet Verification Matrix

CI verifies compilation, static quality gates, EN/AR localization completeness, and pure-Swift 6 unit test suites. Physical-device capabilities remain honestly marked **Pending** until verified independently on both physical iPhone and physical iPad running iOS/iPadOS 27+.

| Milestone | Scope | CI Automated Verification | Physical iPhone 27 | Physical iPad 27 |
| --- | --- | --- | --- | --- |
| 1 · Evidence | Owned Atlas Build 48 vs 49 import, Mach-O + ZIP inventory, FTS5 searchable dump, evidence navigation, size/section/symbol diff, offline report export | Covered by `RivetCoreTests` & `RivetAnalysisTests` | Pending | Pending |
| 2 · Agent | Persist-before-run task store, interrupt & resume without duplicate records, prompt-injection taint defense, checkpoint restore hash verification | Covered by `RivetAgentTests` & `RivetWorkbenchTests` | Pending | Pending |
| 3 · Build | Authorized SDK staging/validation/rollback, target config display, real compiler diagnostic parsing, honest capability check & remote labeling | Covered by `RivetWorkbenchTests` (device toolchain execution pending hardware) | Pending | Pending |
| 4 · Library & Editing | Tiny owned math library + harness fixture, bounded hex view, stale/overlap patch rejection, signature-impact warning, scratch patch & byte-identical restore | Covered by `RivetWorkbenchTests` | Pending | Pending |
| 5 · Linux & Storage | Smallest-environment planner, verified ARM64 image catalog, peak storage calculator, retention policies, 6-step crash-recoverable cleanup transaction, shared-base ref counting | Covered by `RivetEnvironmentTests` (no-JIT guest boot pending hardware) | Pending | Pending |
| 6 · Scale & Chat | Bounded `pread` reads, byte-boundary streaming Markdown, Arabic-aware 3-store context compaction, distinct effort levels, firmware metadata comparison, manifest report reproduction | Covered by `RivetChatTests` & `RivetAnalysisTests` | Pending | Pending |

## Hardware Receipt Template

For every physical-device run, record:
- Device family & model, iOS/iPadOS 27 build number
- Toolchain / engine version & fixture SHA-256 digest
- Expected outcome vs observed outcome
- Peak memory (MiB), storage delta (logical vs allocated), elapsed time
- Redacted screenshots & local evidence report link
