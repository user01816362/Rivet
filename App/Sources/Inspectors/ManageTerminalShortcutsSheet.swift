import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Native `List(.insetGrouped)` sheet for adding, editing, deleting, and resetting CLI shortcuts
/// displayed in `RivetTerminalAccessoryView`, plus one-tap suggestions from SSH hosts and RE tools.
struct ManageTerminalShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let runtime: TerminalRuntimeController

    @State private var isAddingShortcut: Bool = false
    @State private var editingShortcut: TerminalShortcut? = nil
    @State private var isConfirmingReset: Bool = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            List {
                activeShortcutsSection(palette: palette)

                if !runtime.suggestedShortcuts.isEmpty {
                    suggestedShortcutsSection(palette: palette)
                }

                Section {
                    Button(role: .destructive) {
                        isConfirmingReset = true
                    } label: {
                        Label("Reset Built-In Defaults", systemImage: "arrow.counterclockwise")
                    }
                } footer: {
                    Text("Commands ending with a trailing space (such as \"macho \") are inserted ready for a file argument; complete commands execute immediately.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("CLI Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isAddingShortcut = true
                    } label: {
                        Label("Add Shortcut", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $isAddingShortcut) {
                ShortcutEditorSheet(runtime: runtime, existing: nil)
            }
            .sheet(item: $editingShortcut) { shortcut in
                ShortcutEditorSheet(runtime: runtime, existing: shortcut)
            }
            .confirmationDialog(
                "Reset Default Shortcuts?",
                isPresented: $isConfirmingReset,
                titleVisibility: .visible
            ) {
                Button("Restore Defaults", role: .destructive) {
                    Task { await runtime.resetShortcuts() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Restores all built-in reverse-engineering shortcuts and removes custom overrides.")
            }
            .task {
                await runtime.refreshShortcuts()
            }
        }
    }

    @ViewBuilder
    private func activeShortcutsSection(palette: RivetPalette) -> some View {
        Section {
            if runtime.shortcuts.isEmpty {
                Text("No active terminal shortcuts. Tap + to create one or restore built-in defaults.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(runtime.shortcuts) { shortcut in
                    Button {
                        editingShortcut = shortcut
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: shortcut.symbolName)
                                .foregroundStyle(palette.accent)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(shortcut.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.primaryText)
                                    if shortcut.isBuiltIn {
                                        InspectorBadgePill(text: "Built-in", tint: palette.secondaryText)
                                    }
                                }
                                Text(verbatim: shortcut.command)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { runtime.shortcuts[$0].id }
                    Task {
                        for id in ids { await runtime.deleteShortcut(id: id) }
                    }
                }
            }
        } header: {
            Text("Accessory Bar Shortcuts (\(runtime.shortcuts.count))")
        }
    }

    @ViewBuilder
    private func suggestedShortcutsSection(palette: RivetPalette) -> some View {
        Section {
            ForEach(runtime.suggestedShortcuts) { suggestion in
                HStack(spacing: 10) {
                    Image(systemName: suggestion.symbolName)
                        .foregroundStyle(palette.accent)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                        Text(verbatim: suggestion.command)
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }
                    Spacer(minLength: 4)
                    Button {
                        Task {
                            await runtime.addShortcut(
                                name: suggestion.name,
                                command: suggestion.command,
                                symbolName: suggestion.symbolName
                            )
                        }
                    } label: {
                        Label("Add", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        } header: {
            Text("Suggested RE & SSH Shortcuts")
        }
    }
}

// MARK: - Add / Edit Shortcut Sheet

private struct ShortcutEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let runtime: TerminalRuntimeController
    let existing: TerminalShortcut?

    @State private var name: String = ""
    @State private var command: String = ""
    @State private var symbolName: String = "terminal"

    private let symbolOptions: [(id: String, label: String)] = [
        ("terminal", "Terminal"),
        ("cpu", "CPU / Mach-O"),
        ("text.magnifyingglass", "Strings"),
        ("number.square", "Hex"),
        ("arrow.triangle.branch", "Git"),
        ("server.rack", "Server"),
        ("desktopcomputer", "Mac Host"),
        ("link", "Libraries"),
        ("doc.text", "Plist / Text"),
        ("eraser", "Clear")
    ]

    var body: some View {
        let canSave = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !command.trimmingCharacters(in: .whitespaces).isEmpty

        NavigationStack {
            Form {
                Section("Shortcut Details") {
                    TextField("Chip Label (e.g. otool -L)", text: $name)
                    TextField("Command (trailing space pauses for argument)", text: $command)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()
                }

                Section("Icon") {
                    Picker("Symbol", selection: $symbolName) {
                        ForEach(symbolOptions, id: \.id) { option in
                            Label(option.label, systemImage: option.id).tag(option.id)
                        }
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle(existing == nil ? "New Shortcut" : "Edit Shortcut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        Task {
                            if var updated = existing {
                                updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                                updated.command = command
                                updated.symbolName = symbolName
                                await runtime.updateShortcut(updated)
                            } else {
                                await runtime.addShortcut(name: name, command: command, symbolName: symbolName)
                            }
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    command = existing.command
                    symbolName = existing.symbolName
                }
            }
        }
    }
}
