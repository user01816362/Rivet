import Foundation
import RivetChat
import RivetDesignSystem
import SwiftUI

/// Searchable native model picker displaying live discovered models for a `ProviderProfile`,
/// with capability badges (context window, vision, reasoning, local), refresh, and custom model ID entry.
struct ModelPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let profile: ProviderProfile
    let models: [DiscoveredModel]
    let fetchedAt: Date?
    let selectedModelID: String
    let isRefreshing: Bool
    let refreshError: String?
    let onRefresh: () -> Void
    let onSelectModel: (DiscoveredModel) -> Void
    let onSelectCustomID: (String) -> Void

    @State private var searchQuery = ""

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredModels: [DiscoveredModel] {
        guard !trimmedQuery.isEmpty else { return models }
        return models.filter { model in
            model.id.localizedStandardContains(trimmedQuery)
                || model.displayName.localizedStandardContains(trimmedQuery)
        }
    }

    private var hasExactQueryMatch: Bool {
        guard !trimmedQuery.isEmpty else { return true }
        return models.contains { $0.id.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            List {
                metadataSection(palette: palette)

                if !trimmedQuery.isEmpty && !hasExactQueryMatch {
                    Section("Custom Model ID") {
                        Button {
                            onSelectCustomID(trimmedQuery)
                            dismiss()
                        } label: {
                            Label {
                                Text("Use \"\(trimmedQuery)\" as custom model ID")
                                    .foregroundStyle(palette.accent)
                            } icon: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(palette.accent)
                            }
                        }
                    }
                }

                if isRefreshing && models.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Discovering models from \(profile.displayName)…")
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.vertical, 8)
                    }
                } else if filteredModels.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label(
                                models.isEmpty ? "No Discovered Models" : "No Matching Models",
                                systemImage: models.isEmpty ? "cube.transparent" : "magnifyingglass"
                            )
                        } description: {
                            if models.isEmpty {
                                Text("Tap Refresh to query \(profile.displayName), or type any model ID in the search bar to use it directly.")
                            } else {
                                Text("No models matched \"\(trimmedQuery)\". Tap above to use it as a custom model ID.")
                            }
                        }
                    }
                } else {
                    Section("Available Models (\(filteredModels.count))") {
                        ForEach(filteredModels) { model in
                            modelRow(model, palette: palette)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .searchable(text: $searchQuery, prompt: "Search or enter custom model ID")
            .navigationTitle("Select Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        onRefresh()
                    } label: {
                        if isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshing)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
        }
        .tint(palette.accent)
    }

    // MARK: - Sections & Rows

    @ViewBuilder
    private func metadataSection(palette: RivetPalette) -> some View {
        Section {
            HStack(spacing: 8) {
                Text("\(models.count) \(models.count == 1 ? "model" : "models")")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                    .monospacedDigit()

                Spacer(minLength: 4)

                if let fetchedAt {
                    Text("Updated \(fetchedAt, style: .relative) ago")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    Text("Not fetched yet")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
            }

            if let refreshError, !refreshError.isEmpty {
                Label(refreshError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(palette.statusError)
            }
        }
    }

    @ViewBuilder
    private func modelRow(_ model: DiscoveredModel, palette: RivetPalette) -> some View {
        let isSelected = model.id == selectedModelID

        Button {
            onSelectModel(model)
            dismiss()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.displayName)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)

                    if model.displayName != model.id {
                        Text(verbatim: model.id)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }

                    HStack(spacing: 6) {
                        if let ctx = model.contextWindowTokens {
                            capabilityPill(formatContextWindow(ctx), systemImage: nil, tint: palette.secondaryText)
                        }
                        if model.supportsVision {
                            capabilityPill("Vision", systemImage: "eye", tint: .blue)
                        }
                        if model.supportsReasoning {
                            capabilityPill("Reasoning", systemImage: "brain", tint: .purple)
                        }
                        if model.isLoadedLocally {
                            capabilityPill("Loaded", systemImage: "desktopcomputer", tint: palette.statusVerified)
                        }
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .contentShape(.rect)
        }
        .tint(palette.primaryText)
    }

    @ViewBuilder
    private func capabilityPill(_ text: String, systemImage: String?, tint: Color) -> some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background {
            Capsule()
                .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
        }
    }

    private func formatContextWindow(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let millions = Double(tokens) / 1_000_000.0
            return millions.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(millions))M ctx"
                : String(format: "%.1fM ctx", millions)
        }
        if tokens >= 1_000 {
            return "\(tokens / 1_000)K ctx"
        }
        return "\(tokens) ctx"
    }
}

/// Collapsible custom HTTP headers section shared by `ProviderProfileEditorView`.
struct ProviderExtraHeadersSection: View {
    @Binding var headers: [ProviderExtraHeader]
    @Binding var isExpanded: Bool
    let palette: RivetPalette

    var body: some View {
        Section {
            DisclosureGroup("Extra HTTP Headers (\(headers.count))", isExpanded: $isExpanded) {
                ForEach($headers) { $header in
                    HStack(spacing: 8) {
                        TextField("Header Name", text: $header.name)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .rivetTechnicalLTR()
                        TextField("Value", text: $header.value)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .rivetTechnicalLTR()
                        Button(role: .destructive) {
                            headers.removeAll { $0.id == header.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(palette.statusError)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button {
                    headers.append(ProviderExtraHeader(name: "", value: ""))
                } label: {
                    Label("Add Header", systemImage: "plus.circle")
                }
            }
        } footer: {
            Text("Optional custom headers for proxies or gateways (e.g. Cloudflare AI Gateway). Restricted headers are rejected.")
        }
    }
}

/// Inline status banner displaying live provider connection-test results, latency, and probe fallback badge.
struct ProviderConnectionResultBanner: View {
    let result: ProviderConnectionTestResult
    let palette: RivetPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(result.isSuccess ? palette.statusVerified : palette.statusError)
                Text(result.isSuccess ? "Connected" : "Connection Failed")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(result.isSuccess ? palette.statusVerified : palette.statusError)
                Spacer(minLength: 4)
                ProviderStatusPill(text: "\(result.latencyMs) ms", systemImage: nil, tint: palette.secondaryText)
                if result.usedProbeFallback {
                    ProviderStatusPill(text: "Probe Fallback", systemImage: nil, tint: palette.statusWarning)
                }
            }
            Text(result.message)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}

/// Live endpoint classification badge or inline validation error for `EndpointURLValidator`.
struct EndpointClassificationStatusView: View {
    let classification: EndpointClassification
    let palette: RivetPalette

    var body: some View {
        switch classification {
        case .httpsRemote:
            ProviderStatusPill(text: "HTTPS", systemImage: "lock.fill", tint: palette.statusVerified)
        case .loopbackHTTP:
            ProviderStatusPill(text: "Loopback HTTP", systemImage: "desktopcomputer", tint: palette.accent)
        case .localLANHTTP:
            ProviderStatusPill(text: "Local LAN HTTP", systemImage: "wifi", tint: palette.statusWarning)
        case .invalid(let reason):
            Label(reason, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(palette.statusError)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Secret input row with Show/Hide eye toggle for API keys and AWS Secret Access Keys.
struct ProviderSecretInputRow: View {
    let placeholder: String
    @Binding var text: String
    @Binding var isVisible: Bool
    let palette: RivetPalette

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if isVisible {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .font(.subheadline)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)

            Button {
                isVisible.toggle()
            } label: {
                Image(systemName: isVisible ? "eye.slash" : "eye")
                    .foregroundStyle(palette.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isVisible ? "Hide secret" : "Show secret")
        }
    }
}
