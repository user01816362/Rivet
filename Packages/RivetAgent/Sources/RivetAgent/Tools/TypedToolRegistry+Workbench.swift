import Foundation

extension TypedToolRegistry {
    static let workbenchTools: [RivetToolDefinition] = [
        // Workbench State, Checkpoints, Diff & Source Editing (7)
        RivetToolDefinition(
            name: "workbench.get_state",
            domain: "workbench",
            summary: "Reads current source editor, hex viewer, checkpoints, installed SDKs, local Git status, and build configuration state.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "WorkbenchStateSnapshot JSON"
        ),
        RivetToolDefinition(
            name: "workbench.create_checkpoint",
            domain: "workbench",
            summary: "Creates an APFS-first verified tree checkpoint of a working directory before edits.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "label", type: "string", description: "Human-readable checkpoint label.", isRequired: true),
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative directory to snapshot (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "CheckpointRecord JSON (id, treeSHA256, cloneOutcome, fileCount, logicalBytes)"
        ),
        RivetToolDefinition(
            name: "workbench.list_checkpoints",
            domain: "workbench",
            summary: "Lists persisted checkpoints for the current project newest first.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ checkpoints: [CheckpointRecord] }"
        ),
        RivetToolDefinition(
            name: "workbench.restore_checkpoint",
            domain: "workbench",
            summary: "Atomically restores a checkpoint into a working directory with automatic safety backup and SHA-256 verification.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "checkpointID", type: "string", description: "ID of the checkpoint to restore.", isRequired: true),
                RivetToolParameter(name: "targetPath", type: "string", description: "Workspace-relative working directory target (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "RestoreVerificationReceipt JSON (expectedTreeSHA256, restoredTreeSHA256, isByteIdentical)"
        ),
        RivetToolDefinition(
            name: "workbench.compute_diff",
            domain: "workbench",
            summary: "Computes a bounded Myers unified diff between two text files or strings.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "filePath", type: "string", description: "Display file path for diff header.", isRequired: true),
                RivetToolParameter(name: "oldPath", type: "string", description: "Workspace-relative path for baseline file.", isRequired: false),
                RivetToolParameter(name: "newPath", type: "string", description: "Workspace-relative path for candidate file.", isRequired: false),
                RivetToolParameter(name: "oldText", type: "string", description: "Inline baseline text (if oldPath omitted).", isRequired: false),
                RivetToolParameter(name: "newText", type: "string", description: "Inline candidate text (if newPath omitted).", isRequired: false)
            ],
            resultSchemaSummary: "FileDiffSummary JSON (addedLines, removedLines, hunkLines, unifiedText)"
        ),
        RivetToolDefinition(
            name: "workbench.apply_source_edit",
            domain: "workbench",
            summary: "Applies a verified full UTF-8 text replacement inside a working tree file (never Originals/) and returns a unified diff.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative source file path.", isRequired: true),
                RivetToolParameter(name: "newContent", type: "string", description: "Replacement UTF-8 text content.", isRequired: true),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 guard rejecting stale edits.", isRequired: false),
                RivetToolParameter(name: "promoteToProject", type: "boolean", description: "Marks explicit promotion from Experiment scratch to Source/.", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, originalSHA256, updatedSHA256, diff: FileDiffSummary }"
        ),
        RivetToolDefinition(
            name: "workbench.patch_source_text",
            domain: "workbench",
            summary: "Applies a surgical, SHA-256-guarded exact-match text edit via SourcePatchEditor with ambiguity rejection and unified diff.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative source file path.", isRequired: true),
                RivetToolParameter(name: "oldText", type: "string", description: "Exact literal text snippet to replace.", isRequired: true),
                RivetToolParameter(name: "newText", type: "string", description: "Replacement literal text.", isRequired: true),
                RivetToolParameter(name: "replaceAll", type: "boolean", description: "Replace all occurrences instead of requiring a unique match (default false).", isRequired: false),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 digest guard rejecting stale edits.", isRequired: false),
                RivetToolParameter(name: "promoteToProject", type: "boolean", description: "Marks explicit promotion from Experiment scratch to Source/.", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, originalSHA256, updatedSHA256, appliedCount, diff: FileDiffSummary }"
        ),

        // Local Git Inspector & Snapshots (5)
        RivetToolDefinition(
            name: "workbench.git_inspect",
            domain: "workbench",
            summary: "Inspects local-only Git status, branches, recent commits, and optional diff against HEAD inside Source/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "repositoryPath", type: "string", description: "Workspace-relative repo root (default 'Source').", isRequired: false),
                RivetToolParameter(name: "logLimit", type: "integer", description: "Max commit entries to return (default 20).", isRequired: false),
                RivetToolParameter(name: "diffPath", type: "string", description: "Optional repo-relative file path to diff against HEAD.", isRequired: false)
            ],
            resultSchemaSummary: "{ status: GitStatusReport, branches: [GitBranchInfo], commits: [GitCommitRecord], diff }"
        ),
        RivetToolDefinition(
            name: "workbench.git_init",
            domain: "workbench",
            summary: "Initializes a strictly local Git metadata and snapshot store inside a working directory (zero remote pushes).",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "repositoryPath", type: "string", description: "Workspace-relative repo root (default 'Source').", isRequired: false),
                RivetToolParameter(name: "defaultBranch", type: "string", description: "Initial branch name (default 'main').", isRequired: false)
            ],
            resultSchemaSummary: "{ repositoryPath, defaultBranch, status: GitStatusReport }"
        ),
        RivetToolDefinition(
            name: "workbench.git_stage",
            domain: "workbench",
            summary: "Stages a working-tree file change or deletion into the local Git index.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "File path relative to repository or workspace.", isRequired: true),
                RivetToolParameter(name: "repositoryPath", type: "string", description: "Workspace-relative repo root (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "{ stagedPath, status: GitStatusReport }"
        ),
        RivetToolDefinition(
            name: "workbench.git_commit",
            domain: "workbench",
            summary: "Records a strictly local commit snapshot from staged index entries without touching any remote.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "message", type: "string", description: "Non-empty commit message.", isRequired: true),
                RivetToolParameter(name: "author", type: "string", description: "Commit author name (default 'Rivet Developer').", isRequired: false),
                RivetToolParameter(name: "repositoryPath", type: "string", description: "Workspace-relative repo root (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "GitCommitRecord JSON"
        ),
        RivetToolDefinition(
            name: "workbench.git_create_branch",
            domain: "workbench",
            summary: "Creates a new strictly local Git branch pointer at the current HEAD commit.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "name", type: "string", description: "Valid local Git branch name.", isRequired: true),
                RivetToolParameter(name: "repositoryPath", type: "string", description: "Workspace-relative repo root (default 'Source').", isRequired: false)
            ],
            resultSchemaSummary: "GitBranchInfo JSON"
        ),

        // Hex Viewer & Reversible Scratch Binary Patching (5)
        RivetToolDefinition(
            name: "workbench.hex_page",
            domain: "workbench",
            summary: "Reads a bounded hex/ASCII page (max 4,096 bytes) with optional read-only ARM64 instruction summaries.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative binary path.", isRequired: true),
                RivetToolParameter(name: "offset", type: "integer", description: "File byte offset (default 0).", isRequired: false),
                RivetToolParameter(name: "length", type: "integer", description: "Page length in bytes (1..4096, default 256).", isRequired: false),
                RivetToolParameter(name: "includeARM64", type: "boolean", description: "Include read-only ARM64 summary lines.", isRequired: false)
            ],
            resultSchemaSummary: "HexPage JSON (offset, totalFileSize, formattedLines, arm64Summary)"
        ),
        RivetToolDefinition(
            name: "workbench.find_binary_bytes",
            domain: "workbench",
            summary: "Scans a workspace file in bounded 4 MiB chunks for an exact hex byte sequence and returns ascending file offsets.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative binary path.", isRequired: true),
                RivetToolParameter(name: "hexPattern", type: "string", description: "Even-length hex bytes to search for.", isRequired: true),
                RivetToolParameter(name: "maxMatches", type: "integer", description: "Maximum matching offsets to return (1..500, default 50).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, matchCount, offsets: [UInt64] }"
        ),
        RivetToolDefinition(
            name: "workbench.patch_preview",
            domain: "workbench",
            summary: "Validates a fixed-size binary patch against digest, bounds, expected bytes, and encryption status without mutating bytes.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative binary path.", isRequired: true),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "Target byte offset.", isRequired: true),
                RivetToolParameter(name: "expectedHex", type: "string", description: "Expected hex bytes at offset.", isRequired: true),
                RivetToolParameter(name: "replacementHex", type: "string", description: "Fixed-size replacement hex bytes.", isRequired: true),
                RivetToolParameter(name: "label", type: "string", description: "Patch entry label.", isRequired: false),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 digest guard.", isRequired: false)
            ],
            resultSchemaSummary: "BinaryPatchPreview JSON (isValid, rejectionReason, signatureImpactWarning)"
        ),
        RivetToolDefinition(
            name: "workbench.patch_apply_scratch",
            domain: "workbench",
            summary: "Applies a validated fixed-size binary patch strictly in a scratch copy alongside an immutable .rivet_backup.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative source binary path.", isRequired: true),
                RivetToolParameter(name: "scratchDir", type: "string", description: "Workspace-relative scratch directory (e.g. Changes/BinaryScratch).", isRequired: true),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "Target byte offset.", isRequired: true),
                RivetToolParameter(name: "expectedHex", type: "string", description: "Expected hex bytes at offset.", isRequired: true),
                RivetToolParameter(name: "replacementHex", type: "string", description: "Fixed-size replacement hex bytes.", isRequired: true),
                RivetToolParameter(name: "label", type: "string", description: "Patch entry label.", isRequired: false),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Optional SHA-256 digest guard.", isRequired: false)
            ],
            resultSchemaSummary: "BinaryPatchReceipt JSON (scratchFileURL, backupFileURL, originalSHA256, patchedSHA256)"
        ),
        RivetToolDefinition(
            name: "workbench.patch_restore",
            domain: "workbench",
            summary: "Restores a patched scratch binary from its immutable .rivet_backup and verifies byte-identical SHA-256.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "scratchPath", type: "string", description: "Workspace-relative path to patched scratch file.", isRequired: true),
                RivetToolParameter(name: "backupPath", type: "string", description: "Workspace-relative path to .rivet_backup file.", isRequired: true),
                RivetToolParameter(name: "originalSHA256", type: "string", description: "Expected original SHA-256 hex digest.", isRequired: true)
            ],
            resultSchemaSummary: "{ restoredSHA256, isByteIdentical }"
        ),
        RivetToolDefinition(
            name: "workbench.arm64_patch_preset",
            domain: "workbench",
            summary: "Previews or applies an owned-project ARM64 binary instruction preset (nop, ret, return_0, return_1) with mandatory expected_hex verification, optional expected_lc_uuid check, dry_run default true, and automatic pre-patch CheckpointStore snapshot (strictly blocking Originals/).",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to owned working binary (never Originals/).", isRequired: true),
                RivetToolParameter(name: "fileOffset", type: "integer", description: "4-byte-aligned file byte offset to patch.", isRequired: true),
                RivetToolParameter(name: "preset", type: "string", description: "ARM64 instruction preset.", isRequired: true, enumValues: ["nop", "ret", "return_0", "return_1"]),
                RivetToolParameter(name: "expected_hex", type: "string", description: "Mandatory expected hex bytes currently at fileOffset matching preset byte length.", isRequired: true),
                RivetToolParameter(name: "expected_lc_uuid", type: "string", description: "Optional Mach-O LC_UUID verification guard.", isRequired: false),
                RivetToolParameter(name: "dry_run", type: "boolean", description: "Preview without mutating bytes (default true; pass 'false' to checkpoint and apply).", isRequired: false),
                RivetToolParameter(name: "label", type: "string", description: "Optional patch label for checkpoint and receipt.", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, preset, disassembly, fileOffset, expectedHex, replacementHex, dryRun, applied, originalSHA256, patchedSHA256, verifiedLCUUID, checkpointID, checkpointTargetPath, signatureImpactWarning }"
        ),

        // SDK Manager & Honest Build Pipeline (8)
        RivetToolDefinition(
            name: "workbench.sdk_list",
            domain: "workbench",
            summary: "Lists installed, digest-verified SDK records from SDKManager.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "{ count, sdks: [InstalledSDKRecord] }"
        ),
        RivetToolDefinition(
            name: "workbench.sdk_install",
            domain: "workbench",
            summary: "Stages, symlink/SHA-256 verifies, and atomically installs an authorized imported SDK retaining .previous for rollback.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "sourcePath", type: "string", description: "Workspace-relative SDK archive or directory path.", isRequired: true),
                RivetToolParameter(name: "id", type: "string", description: "Unique safe SDK identifier.", isRequired: true),
                RivetToolParameter(name: "name", type: "string", description: "SDK display name.", isRequired: true),
                RivetToolParameter(name: "platform", type: "string", description: "Target platform label.", isRequired: true),
                RivetToolParameter(name: "version", type: "string", description: "SDK version string.", isRequired: true),
                RivetToolParameter(name: "targetTriple", type: "string", description: "Target triple (e.g. arm64-apple-ios27.0).", isRequired: true),
                RivetToolParameter(name: "minimumOS", type: "string", description: "Minimum OS version.", isRequired: true),
                RivetToolParameter(name: "provenance", type: "string", description: "Import provenance description.", isRequired: true),
                RivetToolParameter(name: "expectedSHA256", type: "string", description: "Expected 64-char SHA-256 hex digest.", isRequired: true),
                RivetToolParameter(name: "compilerPairing", type: "string", description: "Compatible compiler version label.", isRequired: true)
            ],
            resultSchemaSummary: "InstalledSDKRecord JSON"
        ),
        RivetToolDefinition(
            name: "workbench.sdk_rollback",
            domain: "workbench",
            summary: "Rolls back an installed SDK slot atomically to its retained .previous copy.",
            sideEffect: .environmentMutation,
            parameters: [
                RivetToolParameter(name: "sdkID", type: "string", description: "Identifier of the SDK slot to roll back.", isRequired: true)
            ],
            resultSchemaSummary: "{ rolledBack, restoredSDK }"
        ),
        RivetToolDefinition(
            name: "workbench.build_configure",
            domain: "workbench",
            summary: "Configures the active BuildConfigurationSpec in the Build & SDK inspector without executing a build.",
            sideEffect: .uiNavigation,
            parameters: [
                RivetToolParameter(name: "targetKind", type: "string", description: "Build target kind.", isRequired: true, enumValues: ["swiftUIApp", "staticLibrary", "dynamicLibrary", "framework", "linuxCLI"]),
                RivetToolParameter(name: "sdkName", type: "string", description: "Requested SDK name.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Target CPU architecture (e.g. arm64).", isRequired: true),
                RivetToolParameter(name: "targetTriple", type: "string", description: "Target triple.", isRequired: true),
                RivetToolParameter(name: "minimumOS", type: "string", description: "Minimum OS version (default '27.0').", isRequired: false),
                RivetToolParameter(name: "configuration", type: "string", description: "Build configuration.", isRequired: false, enumValues: ["debug", "release"]),
                RivetToolParameter(name: "executionLocation", type: "string", description: "Execution location.", isRequired: false, enumValues: ["localNative", "linuxGuest", "remoteRunner"]),
                RivetToolParameter(name: "languages", type: "string", description: "Comma-separated source languages (default 'Swift').", isRequired: false)
            ],
            resultSchemaSummary: "BuildConfigurationSpec JSON"
        ),
        RivetToolDefinition(
            name: "workbench.build_preflight",
            domain: "workbench",
            summary: "Evaluates SDK, target triple, platform compatibility, and local/remote toolchain prerequisites without faking compilation.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "targetKind", type: "string", description: "Build target kind.", isRequired: true, enumValues: ["swiftUIApp", "staticLibrary", "dynamicLibrary", "framework", "linuxCLI"]),
                RivetToolParameter(name: "sdkName", type: "string", description: "Requested SDK name.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Target CPU architecture (e.g. arm64).", isRequired: true),
                RivetToolParameter(name: "targetTriple", type: "string", description: "Target triple (e.g. arm64-apple-ios27.0).", isRequired: true),
                RivetToolParameter(name: "minimumOS", type: "string", description: "Minimum OS version (e.g. 27.0).", isRequired: false),
                RivetToolParameter(name: "configuration", type: "string", description: "Build configuration.", isRequired: false, enumValues: ["debug", "release"]),
                RivetToolParameter(name: "executionLocation", type: "string", description: "Requested execution backend.", isRequired: false, enumValues: ["localNative", "linuxGuest", "remoteRunner"])
            ],
            resultSchemaSummary: "BuildRunResult JSON with distinct compile/link/package/sign/launch/test stage receipts"
        ),
        RivetToolDefinition(
            name: "workbench.parse_compiler_diagnostics",
            domain: "workbench",
            summary: "Parses Swift (swiftc) and Clang compiler output into structured file/line/column/severity diagnostics.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "log", type: "string", description: "Raw compiler output log text.", isRequired: true)
            ],
            resultSchemaSummary: "{ count, diagnostics: [CompilerDiagnostic] }"
        ),
        RivetToolDefinition(
            name: "workbench.validate_artifact_compat",
            domain: "workbench",
            summary: "Validates artifact platform compatibility (explicitly rejects Linux .so substituting for Apple/iOS .dylib/framework targets).",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "targetKind", type: "string", description: "Build target kind.", isRequired: true, enumValues: ["swiftUIApp", "staticLibrary", "dynamicLibrary", "framework", "linuxCLI"]),
                RivetToolParameter(name: "targetTriple", type: "string", description: "Target triple.", isRequired: true),
                RivetToolParameter(name: "artifactFilename", type: "string", description: "Artifact filename (e.g. libMath.dylib or libMath.so).", isRequired: true)
            ],
            resultSchemaSummary: "{ isCompatible, rejectionReason }"
        ),
        RivetToolDefinition(
            name: "workbench.generate_math_proof",
            domain: "workbench",
            summary: "Generates the deterministic owned RivetMath proof workspace and verified Mach-O .dylib fixture under Builds/.",
            sideEffect: .workspaceMutation,
            parameters: [
                RivetToolParameter(name: "outputPath", type: "string", description: "Workspace-relative destination directory (default 'Builds/MathProof').", isRequired: false)
            ],
            resultSchemaSummary: "{ rootPath, dylibPath, dylibSHA256, versionLabel, versionLabelFileOffset }"
        )
    ]
}
