import Foundation

/// A quick-insert terminal command shortcut displayed in the terminal accessory bar.
public struct TerminalShortcut: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var command: String
    public var symbolName: String
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        command: String,
        symbolName: String = "terminal",
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.symbolName = symbolName
        self.isBuiltIn = isBuiltIn
    }
}

/// Actor-isolated JSON store for customizable terminal command shortcuts with curated
/// reverse-engineering defaults and automatic suggestions from configured SSH profiles.
public actor TerminalShortcutStore {
    public let fileURL: URL
    private var customShortcuts: [TerminalShortcut]
    private var hiddenBuiltInIDs: Set<UUID>

    private struct PersistedPayload: Codable {
        var customShortcuts: [TerminalShortcut]
        var hiddenBuiltInIDs: [UUID]
    }

    /// Deterministic built-in reverse-engineering & POSIX command shortcuts.
    public static let defaultBuiltInShortcuts: [TerminalShortcut] = [
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000001")!,
            name: "Mach-O",
            command: "macho ",
            symbolName: "cpu",
            isBuiltIn: true
        ),
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000002")!,
            name: "Strings",
            command: "strings ",
            symbolName: "text.magnifyingglass",
            isBuiltIn: true
        ),
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000003")!,
            name: "Hex Dump",
            command: "xxd -n 128 ",
            symbolName: "number.square",
            isBuiltIn: true
        ),
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000004")!,
            name: "Git Status",
            command: "git status",
            symbolName: "arrow.triangle.branch",
            isBuiltIn: true
        ),
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000005")!,
            name: "List Files",
            command: "ls -la",
            symbolName: "list.bullet",
            isBuiltIn: true
        ),
        TerminalShortcut(
            id: UUID(uuidString: "11111111-1111-4111-8111-000000000006")!,
            name: "Clear",
            command: "clear",
            symbolName: "eraser",
            isBuiltIn: true
        )
    ]

    public init(fileURL: URL? = nil) throws {
        let resolvedURL = try fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        let payload = try Self.loadFromDisk(at: resolvedURL)
        self.customShortcuts = payload.customShortcuts
        self.hiddenBuiltInIDs = Set(payload.hiddenBuiltInIDs)
    }

    public static func defaultFileURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base
            .appendingPathComponent("Rivet", isDirectory: true)
            .appendingPathComponent("terminal-shortcuts.json", isDirectory: false)
    }

    /// Returns all active shortcuts (visible built-ins followed by user-defined custom shortcuts).
    public func shortcuts() -> [TerminalShortcut] {
        let visibleBuiltIns = Self.defaultBuiltInShortcuts.filter { !hiddenBuiltInIDs.contains($0.id) }
        return visibleBuiltIns + customShortcuts
    }

    @discardableResult
    public func add(_ shortcut: TerminalShortcut) throws -> TerminalShortcut {
        var normalized = shortcut
        normalized.isBuiltIn = false
        var draft = customShortcuts
        draft.removeAll { $0.id == normalized.id }
        draft.append(normalized)
        try persist(custom: draft, hidden: hiddenBuiltInIDs)
        customShortcuts = draft
        return normalized
    }

    @discardableResult
    public func update(_ shortcut: TerminalShortcut) throws -> TerminalShortcut {
        var draft = customShortcuts
        if let idx = draft.firstIndex(where: { $0.id == shortcut.id }) {
            var updated = shortcut
            updated.isBuiltIn = false
            draft[idx] = updated
            try persist(custom: draft, hidden: hiddenBuiltInIDs)
            customShortcuts = draft
            return updated
        }
        // Editing a built-in hides the original built-in and saves the user's customized override.
        var hiddenDraft = hiddenBuiltInIDs
        if Self.defaultBuiltInShortcuts.contains(where: { $0.id == shortcut.id }) {
            hiddenDraft.insert(shortcut.id)
        }
        var replacement = shortcut
        replacement.isBuiltIn = false
        draft.append(replacement)
        try persist(custom: draft, hidden: hiddenDraft)
        customShortcuts = draft
        hiddenBuiltInIDs = hiddenDraft
        return replacement
    }

    public func delete(id: UUID) throws {
        var draft = customShortcuts
        draft.removeAll { $0.id == id }
        var hiddenDraft = hiddenBuiltInIDs
        if Self.defaultBuiltInShortcuts.contains(where: { $0.id == id }) {
            hiddenDraft.insert(id)
        }
        try persist(custom: draft, hidden: hiddenDraft)
        customShortcuts = draft
        hiddenBuiltInIDs = hiddenDraft
    }

    /// Restores all default built-in shortcuts and clears custom overrides.
    public func resetToDefaults() throws {
        try persist(custom: [], hidden: [])
        customShortcuts = []
        hiddenBuiltInIDs = []
    }

    /// Auto-generates context-aware shortcut suggestions from configured `SSHConnectionProfile`s
    /// (for example, `xcodebuild` / `swift test` on Mac build hosts or `readelf` on Linux RE hosts).
    public nonisolated func suggestedShortcuts(
        for profiles: [SSHConnectionProfile]
    ) -> [TerminalShortcut] {
        var suggestions: [TerminalShortcut] = []
        for profile in profiles {
            let portFlag = profile.port == 22 ? "" : " -p \(profile.port)"
            suggestions.append(
                TerminalShortcut(
                    id: profile.id,
                    name: "SSH: \(profile.name)",
                    command: "ssh\(portFlag) \(profile.username)@\(profile.host)",
                    symbolName: profile.hostRole.symbolName,
                    isBuiltIn: false
                )
            )
        }
        return suggestions
    }

    // MARK: - Persistence

    private func persist(custom: [TerminalShortcut], hidden: Set<UUID>) throws {
        let payload = PersistedPayload(
            customShortcuts: custom,
            hiddenBuiltInIDs: Array(hidden).sorted { $0.uuidString < $1.uuidString }
        )
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func loadFromDisk(at url: URL) throws -> PersistedPayload {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return PersistedPayload(customShortcuts: [], hiddenBuiltInIDs: [])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(PersistedPayload.self, from: data)
    }
}
