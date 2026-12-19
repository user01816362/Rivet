import Foundation

extension TypedToolRegistry {
    static let analysisTools: [RivetToolDefinition] = [
        // Artifact & Deep Reverse Engineering domain (18)
        RivetToolDefinition(
            name: "artifact.sniff",
            domain: "artifact",
            summary: "Identifies file structure via magic bytes and headers (IPA, ZIP, Mach-O thin/FAT, static .a archive, plist, .ips, firmware manifest).",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to inspect.", isRequired: true)
            ],
            resultSchemaSummary: "{ relativePath, kind, detail, certainty, byteSize, staticArchiveMemberCount }"
        ),
        RivetToolDefinition(
            name: "artifact.list_archive_entries",
            domain: "artifact",
            summary: "Safely lists entries inside an IPA/ZIP archive or BSD .a static library without decompressing payloads.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the archive.", isRequired: true),
                RivetToolParameter(name: "prefix", type: "string", description: "Optional entry path prefix filter.", isRequired: false),
                RivetToolParameter(name: "limit", type: "integer", description: "Maximum entries to return (1..1000, default 200).", isRequired: false)
            ],
            resultSchemaSummary: "{ archiveKind, totalEntries, totalCompressedBytes, totalUncompressedBytes, entries, warnings }"
        ),
        RivetToolDefinition(
            name: "artifact.read_archive_entry",
            domain: "artifact",
            summary: "Reads a bounded entry from a ZIP/IPA archive with zip-bomb and CRC checks, returning taint-inspected UTF-8 or hex.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the ZIP/IPA archive.", isRequired: true),
                RivetToolParameter(name: "entryPath", type: "string", description: "Exact archive-relative path of the entry.", isRequired: true),
                RivetToolParameter(name: "maxBytes", type: "integer", description: "Maximum bytes to read (default 65536, cap 1048576).", isRequired: false),
                RivetToolParameter(name: "asHex", type: "boolean", description: "Return uppercase hex dump instead of UTF-8 text.", isRequired: false)
            ],
            resultSchemaSummary: "{ entryPath, byteCount, sha256, content, taintInspection }"
        ),
        RivetToolDefinition(
            name: "artifact.inventory",
            domain: "artifact",
            summary: "Performs inventory-first inspection of an IPA, ZIP, .app bundle, or Mach-O binary.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the artifact.", isRequired: true)
            ],
            resultSchemaSummary: "ArtifactInventory JSON (sizes, bundle metadata, frameworks, extensions, Mach-O slices, warnings)"
        ),
        RivetToolDefinition(
            name: "artifact.get_macho_detail",
            domain: "artifact",
            summary: "Extracts deep 64-bit Mach-O slice metadata: hardening posture, chained fixups, exports trie, function starts, load commands, segments, and libraries.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to a Mach-O binary, .a archive, or IPA/app.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional architecture slice filter (e.g. arm64).", isRequired: false),
                RivetToolParameter(name: "includeSymbols", type: "boolean", description: "Include bounded symbol list (default false).", isRequired: false),
                RivetToolParameter(name: "includeStrings", type: "boolean", description: "Include bounded extracted strings (default false).", isRequired: false),
                RivetToolParameter(name: "maxItems", type: "integer", description: "Max symbols/strings/functions returned per slice (default 100).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, isUniversalFat, slices: [{ architecture, uuid, hardening, chainedFixups, segments, linkedLibraries, loadCommands, counts }] }"
        ),
        RivetToolDefinition(
            name: "artifact.dump_objc_headers",
            domain: "artifact",
            summary: "Renders Objective-C @interface, @protocol, and @category headers with IMP addresses from a Mach-O binary or IPA.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to Mach-O binary or IPA.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional slice architecture filter.", isRequired: false),
                RivetToolParameter(name: "classFilter", type: "string", description: "Optional case-insensitive class/protocol name substring filter.", isRequired: false),
                RivetToolParameter(name: "maxChars", type: "integer", description: "Maximum output characters (default 32768).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, classCount, protocolCount, categoryCount, headerText, truncated }"
        ),
        RivetToolDefinition(
            name: "artifact.dump_swift_types",
            domain: "artifact",
            summary: "Recovers Swift 5/6 nominal types, fields, protocols, and conformances from __swift5_* sections and renders Swift declarations.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to Mach-O binary or IPA.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional slice architecture filter.", isRequired: false),
                RivetToolParameter(name: "typeFilter", type: "string", description: "Optional case-insensitive type/protocol name substring filter.", isRequired: false),
                RivetToolParameter(name: "maxChars", type: "integer", description: "Maximum output characters (default 32768).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, typeCount, protocolCount, conformanceCount, swiftText, truncated }"
        ),
        RivetToolDefinition(
            name: "artifact.find_hex_pattern",
            domain: "artifact",
            summary: "Runs a bounded 4 MiB chunked hex + '??' wildcard scan across Mach-O segments/sections via pread(2).",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to a Mach-O binary.", isRequired: true),
                RivetToolParameter(name: "pattern", type: "string", description: "Hex pattern with optional '??' wildcard bytes (e.g. 'FD 7B ?? A9').", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional slice architecture filter.", isRequired: false),
                RivetToolParameter(name: "segmentName", type: "string", description: "Mach-O segment to scan (default '__TEXT', or '*' for all).", isRequired: false),
                RivetToolParameter(name: "sectionName", type: "string", description: "Optional Mach-O section name (e.g. '__text').", isRequired: false),
                RivetToolParameter(name: "maxMatches", type: "integer", description: "Maximum matches to return (1..512, default 100).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, architecture, pattern, matchCount, matches: [BinaryPatternMatch] }"
        ),
        RivetToolDefinition(
            name: "artifact.find_arm64_xrefs",
            domain: "artifact",
            summary: "Scans ARM64 __TEXT,__text in bounded chunks for BL/B callers and ADRP+ADD/LDR references to target virtual addresses.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to an ARM64 Mach-O binary.", isRequired: true),
                RivetToolParameter(name: "targetAddresses", type: "string", description: "Comma-separated target VM addresses in hex (0x...) or decimal.", isRequired: true),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional slice architecture filter (default arm64).", isRequired: false),
                RivetToolParameter(name: "maxMatches", type: "integer", description: "Maximum xrefs to return (1..512, default 100).", isRequired: false)
            ],
            resultSchemaSummary: "{ relativePath, architecture, matchCount, matches: [ARM64XRefMatch] }"
        ),
        RivetToolDefinition(
            name: "artifact.export_smart_dump",
            domain: "artifact",
            summary: "Atomically builds an organized reverse-engineering dump tree under Evidence/<digest>/<parser>/ with SKILL.md, manifest.json, headers, symbols, and strings.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the artifact.", isRequired: true),
                RivetToolParameter(name: "profile", type: "string", description: "Dump detail profile (default 'standard').", isRequired: false, enumValues: ["quickTriage", "standard", "fullBundle"]),
                RivetToolParameter(name: "exportZipPath", type: "string", description: "Optional workspace-relative .zip destination under Reports/ or Evidence/.", isRequired: false)
            ],
            resultSchemaSummary: "{ rootPath, skillMarkdownPath, manifestPath, zipExportPath, manifest }"
        ),
        RivetToolDefinition(
            name: "artifact.index_evidence",
            domain: "artifact",
            summary: "Extracts evidence records from an artifact and writes a searchable FTS5 + canonical JSONL index under Evidence/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to the artifact.", isRequired: true)
            ],
            resultSchemaSummary: "{ artifactDigest, recordCount, indexRelativePath }"
        ),
        RivetToolDefinition(
            name: "artifact.rebuild_evidence_index",
            domain: "artifact",
            summary: "Atomically rebuilds search.sqlite FTS5 from canonical all.jsonl under Evidence/<digest>/ without losing evidence.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "artifactDigest", type: "string", description: "64-char SHA-256 artifact digest under Evidence/.", isRequired: true)
            ],
            resultSchemaSummary: "{ artifactDigest, indexRelativePath, rebuilt: true }"
        ),
        RivetToolDefinition(
            name: "artifact.search_evidence",
            domain: "artifact",
            summary: "Queries a previously indexed FTS5/JSONL evidence store with scope, architecture, and pagination filters.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "artifactDigest", type: "string", description: "64-char SHA-256 artifact digest under Evidence/.", isRequired: true),
                RivetToolParameter(name: "query", type: "string", description: "Search query text.", isRequired: false),
                RivetToolParameter(name: "scope", type: "string", description: "Optional EvidenceScope filter.", isRequired: false, enumValues: ["symbol", "string", "section", "dependency", "entitlement", "resource", "plist", "localization"]),
                RivetToolParameter(name: "architecture", type: "string", description: "Optional architecture slice filter (e.g. arm64).", isRequired: false),
                RivetToolParameter(name: "limit", type: "integer", description: "Page size (default 25).", isRequired: false),
                RivetToolParameter(name: "offset", type: "integer", description: "Pagination offset (default 0).", isRequired: false)
            ],
            resultSchemaSummary: "{ totalMatches, usedJSONLFallback, records: [EvidenceRecord] }"
        ),
        RivetToolDefinition(
            name: "artifact.compare_builds",
            domain: "artifact",
            summary: "Compares baseline and candidate builds across compressed/expanded sizes, resources, sections, dependencies, symbols, ObjC/Swift APIs, and entitlements.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "baselinePath", type: "string", description: "Workspace-relative path to the baseline artifact.", isRequired: true),
                RivetToolParameter(name: "candidatePath", type: "string", description: "Workspace-relative path to the candidate artifact.", isRequired: true)
            ],
            resultSchemaSummary: "BuildComparisonReport JSON with observed size deltas and EvidenceCoordinate links"
        ),
        RivetToolDefinition(
            name: "artifact.compare_selected_builds",
            domain: "artifact",
            summary: "Compares the project's currently selected activeBaselineDigest and activeCandidateDigest builds from Originals/.",
            sideEffect: .readOnly,
            parameters: [],
            resultSchemaSummary: "BuildComparisonReport JSON"
        ),
        RivetToolDefinition(
            name: "analysis.correlate_crash_report",
            domain: "analysis",
            summary: "Correlates an Apple .ips crash report's binary image UUIDs and symbolicates crashing stack frames against workspace Mach-O/dSYM slices.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "ipsPath", type: "string", description: "Workspace-relative path to the .ips crash report.", isRequired: true),
                RivetToolParameter(name: "binaryPaths", type: "string", description: "Optional comma-separated workspace-relative paths to Mach-O/IPA/dSYM artifacts (defaults to scanning Originals/).", isRequired: false)
            ],
            resultSchemaSummary: "{ correlation: CrashCorrelationReport, symbolication: CrashSymbolicationReport }"
        ),
        RivetToolDefinition(
            name: "analysis.compare_firmware_manifests",
            domain: "analysis",
            summary: "Compares two read-only IPSW BuildManifest.plist files across product types, board configs, and component identities.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "baselinePath", type: "string", description: "Workspace-relative path to baseline BuildManifest.plist.", isRequired: true),
                RivetToolParameter(name: "candidatePath", type: "string", description: "Workspace-relative path to candidate BuildManifest.plist.", isRequired: true)
            ],
            resultSchemaSummary: "FirmwareManifestComparison JSON"
        ),
        RivetToolDefinition(
            name: "analysis.run_atlas_investigation",
            domain: "analysis",
            summary: "Runs a strictly read-only deterministic Atlas build comparison investigation without mutating Source/.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "baselinePath", type: "string", description: "Optional workspace-relative baseline archive path (defaults to active baseline original).", isRequired: false),
                RivetToolParameter(name: "candidatePath", type: "string", description: "Optional workspace-relative candidate archive path (defaults to active candidate original).", isRequired: false)
            ],
            resultSchemaSummary: "{ taskID, sizeDelta, keyEvidenceCount, reportDirectoryPath, summaryMarkdown }"
        ),
        RivetToolDefinition(
            name: "analysis.sqlite_query",
            domain: "analysis",
            summary: "Inspects workspace .sqlite/.sqlite3/.db files strictly read-only (SQLITE_OPEN_READONLY): lists tables, reads schema DDL, or executes validated read-only SELECT/PRAGMA/EXPLAIN queries with bounded rows, cell length, and BLOB hex previews.",
            sideEffect: .readOnly,
            parameters: [
                RivetToolParameter(name: "relativePath", type: "string", description: "Workspace-relative path to a .sqlite, .sqlite3, or .db file.", isRequired: true),
                RivetToolParameter(name: "action", type: "string", description: "Read-only inspection action.", isRequired: true, enumValues: ["tables", "schema", "query"]),
                RivetToolParameter(name: "table", type: "string", description: "Optional table name filter when action == 'schema'.", isRequired: false),
                RivetToolParameter(name: "sql", type: "string", description: "Single read-only SELECT/PRAGMA/EXPLAIN statement when action == 'query' (no semicolons or DDL/DML).", isRequired: false),
                RivetToolParameter(name: "maxRows", type: "integer", description: "Maximum rows to return (1..200, default 50).", isRequired: false)
            ],
            resultSchemaSummary: "SQLite tables/schema list or SQLiteQueryResult JSON ({ columns, rows, rowCount, truncated, taintInspection })"
        ),
        RivetToolDefinition(
            name: "docs.apple_lookup",
            domain: "docs",
            summary: "Fetches official Apple Developer DocC JSON documentation (developer.apple.com) and converts it into bounded <= 8 KB Markdown; strictly refused when project networkOptOut is enabled.",
            sideEffect: .networkAccess,
            parameters: [
                RivetToolParameter(name: "path", type: "string", description: "Apple documentation symbol/topic path (e.g. 'swiftui/view' or 'foundation/urlsession').", isRequired: true),
                RivetToolParameter(name: "maxBytes", type: "integer", description: "Maximum UTF-8 Markdown bytes returned (512..8192, default 8192).", isRequired: false)
            ],
            resultSchemaSummary: "AppleDocsLookupResult JSON ({ normalizedPath, sourceURL, title, markdown, byteCount, truncated, taintInspection })"
        )
    ]
}
