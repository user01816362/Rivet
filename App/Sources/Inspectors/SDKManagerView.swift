import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI
import UniformTypeIdentifiers

/// Native iOS 27 SDK Manager for viewing installed iOS SDKs, downloading official pinned
/// Apple iOS 27 SDK slices directly via Apple Sign-In + HTTP Range requests, importing
/// `.zip`/`.tar.xz`/`.sdk` folders from Mac/Files/AirDrop, and browsing `theos/sdks` or HTTPS archives.
struct SDKManagerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var isImportingArchive = false
    @State private var isImportingFolder = false
    @State private var expectedImportSHA256 = ""
    @State private var showSHA256Field = false
    @State private var normalizeTBDsOnImport = true
    @State private var showMacGuide = false
    @State private var showTheosSection = false
    @State private var customHTTPSURLText = ""
    @State private var customHTTPSSHA256 = ""
    @State private var sdkToDelete: InstalledSDKRecord? = nil

    private var sdkVM: SDKInspectorViewModel { appState.sdkViewModel }

    private var archiveContentTypes: [UTType] {
        var types: [UTType] = [.archive, .zip, .gzip]
        for ext in ["xz", "tar", "txz", "tgz"] {
            if let ut = UTType(filenameExtension: ext) { types.append(ut) }
        }
        return types
    }

    private var appleSignInBinding: Binding<Bool> {
        Binding(
            get: { sdkVM.isSigningInToApple && sdkVM.pendingApplePin != nil },
            set: { if !$0 { sdkVM.dismissAppleSignIn() } }
        )
    }

    private var validatedCustomHTTPSURL: URL? {
        let trimmed = customHTTPSURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false else {
            return nil
        }
        return url
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        List {
            if sdkVM.isDownloadingOrImporting || sdkVM.installErrorMessage != nil {
                activeTransferSection(palette: palette)
            }
            installedSDKsSection(palette: palette)
            officialAppleSection(palette: palette)
            localImportSection(palette: palette)
            openSourceAndHTTPSSection(palette: palette)
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("iOS SDK Manager")
        .navigationSubtitle("\(sdkVM.installedSDKs.count) installed")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await sdkVM.refreshInstalledSDKs()
                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task {
            await sdkVM.refreshInstalledSDKs()
            appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
        }
        .onChange(of: sdkVM.installedSDKs) { _, updated in
            appState.inspectorViewModel.installedSDKs = updated
        }
        .sheet(isPresented: appleSignInBinding) {
            if let pin = sdkVM.pendingApplePin {
                AppleSignInSheet(
                    pin: pin,
                    onSignedIn: { sdkVM.handleAppleSignedIn(cookie: $0) },
                    onCancel: { sdkVM.dismissAppleSignIn() }
                )
            }
        }
        .fileImporter(isPresented: $isImportingArchive, allowedContentTypes: archiveContentTypes) {
            handleFileImportResult($0)
        }
        .fileImporter(isPresented: $isImportingFolder, allowedContentTypes: [.folder]) {
            handleFileImportResult($0)
        }
        .confirmationDialog("Delete Installed SDK?", item: $sdkToDelete) { sdk in
            Button("Delete \(sdk.name)", role: .destructive) {
                Task { await deleteConfirmed(sdk, deleteBackup: false) }
            }
            Button("Delete SDK & Backup", role: .destructive) {
                Task { await deleteConfirmed(sdk, deleteBackup: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { sdk in
            Text("Removes '\(sdk.name)' (\(sdk.targetTriple)) from disk and clears its module cache.")
        }
    }

    // MARK: - Active Transfer Card

    @ViewBuilder
    private func activeTransferSection(palette: RivetPalette) -> some View {
        Section(sdkVM.isDownloadingOrImporting ? "Active Transfer" : "Transfer Notice") {
            if sdkVM.isDownloadingOrImporting, let progress = sdkVM.activeInstallProgress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(sdkVM.activeInstallDescription ?? "SDK Transfer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer(minLength: 4)
                        InspectorBadgePill(
                            text: SDKDisplayFormatting.phaseTitle(progress.phase, isAppleXIP: sdkVM.pendingApplePin != nil),
                            tint: palette.accent
                        )
                    }

                    if progress.totalBytes > 0 || progress.totalFiles > 0 {
                        let value = progress.fractionCompleted.isFinite ? min(max(progress.fractionCompleted, 0), 1) : 0
                        ProgressView(value: value, total: 1.0).tint(palette.accent)
                    } else {
                        ProgressView().tint(palette.accent)
                    }

                    HStack(spacing: 12) {
                        if progress.totalBytes > 0 || progress.completedBytes > 0 {
                            Text(bytesSummary(completed: progress.completedBytes, total: progress.totalBytes))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                        if progress.totalFiles > 0 || progress.completedFiles > 0 {
                            Text(progress.totalFiles > 0 ? "\(progress.completedFiles) / \(progress.totalFiles) files" : "\(progress.completedFiles) files")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    if !progress.detail.isEmpty {
                        Text(progress.detail).font(.caption).foregroundStyle(palette.secondaryText)
                    }

                    Button(role: .destructive) {
                        sdkVM.cancelActiveInstall()
                    } label: {
                        Label("Cancel", systemImage: "xmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .padding(.vertical, 2)
            }

            if let errorMessage = sdkVM.installErrorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.statusError)
                    Button("Dismiss") { sdkVM.clearTransferBanner() }
                        .font(.caption.weight(.semibold))
                }
            }
        }
    }

    // MARK: - Section 1: Installed iOS SDKs

    @ViewBuilder
    private func installedSDKsSection(palette: RivetPalette) -> some View {
        Section("Installed iOS SDKs (\(sdkVM.installedSDKs.count))") {
            if sdkVM.installedSDKs.isEmpty {
                ContentUnavailableView(
                    "No iOS SDKs Installed",
                    systemImage: "shippingbox",
                    description: Text("Download an official iOS 27 SDK with your Apple ID below or import iPhoneOS.sdk from your Mac.")
                )
            } else {
                ForEach(sdkVM.installedSDKs) { sdk in
                    NavigationLink {
                        SDKDetailInspectorView(appState: appState, sdk: sdk)
                    } label: {
                        installedSDKRow(sdk: sdk, palette: palette)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if !sdk.isActive {
                            Button {
                                Task {
                                    if let active = await sdkVM.setActiveSDK(id: sdk.id) {
                                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                                        appState.showToast("Activated \(active.name)")
                                    }
                                }
                            } label: {
                                Label("Set Active", systemImage: "checkmark.circle")
                            }
                            .tint(palette.statusVerified)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { sdkToDelete = sdk } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func installedSDKRow(sdk: InstalledSDKRecord, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(SDKDisplayFormatting.rowTitle(for: sdk))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                if sdk.isActive {
                    InspectorBadgePill(text: "Active", tint: palette.statusVerified, systemImage: "checkmark.circle.fill")
                }
            }
            HStack(spacing: 8) {
                Text(verbatim: sdk.targetTriple)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                Text(InspectorFormatting.formatBytes(sdk.byteSize, locale: locale))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }
            Text("Deployment: \(SDKDisplayFormatting.deploymentRange(for: sdk))")
                .font(.caption)
                .foregroundStyle(palette.tertiaryText)
            SDKInstalledBadgeStrip(sdk: sdk, palette: palette)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Section 2: Official Apple Download

    @ViewBuilder
    private func officialAppleSection(palette: RivetPalette) -> some View {
        Section {
            if sdkVM.isNetworkOptOut {
                Label("Offline-Only mode is enabled for this project. Disable Offline-Only to download from Apple.", systemImage: "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(palette.statusWarning)
            }
            ForEach(sdkVM.pinnedAppleSDKs) { pin in
                let isInstalled = sdkVM.installedSDKs.contains { $0.version == pin.sdkVersion }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(pin.displayName) SDK")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            Text("Xcode \(pin.xcodeVersion) · ~\(formatSigned(pin.downloadBytesEstimate)) download · ~\(formatSigned(pin.installedBytesEstimate)) installed")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer(minLength: 4)
                        if isInstalled {
                            InspectorBadgePill(text: "Installed", tint: palette.statusVerified)
                        }
                    }
                    Button {
                        sdkVM.beginAppleOfficialDownload(for: pin)
                    } label: {
                        Label("Sign in with Apple ID & Download", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .disabled(sdkVM.isNetworkOptOut || sdkVM.isDownloadingOrImporting)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Official Apple Download (Direct on Device)")
        } footer: {
            Text("Signs in via Apple's official portal and extracts only the ~300 MB iOS SDK chunks directly from Apple's Xcode_27.x.xip via HTTP Range requests. Zero Apple SDK bytes are bundled in Rivet.")
        }
    }

    // MARK: - Section 3: Import from Mac / Files / AirDrop

    @ViewBuilder
    private func localImportSection(palette: RivetPalette) -> some View {
        Section("Import from Your Mac / Files / AirDrop") {
            Button { isImportingArchive = true } label: {
                Label("Import SDK Archive (.zip / .tar.xz)", systemImage: "doc.zipper").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .disabled(sdkVM.isDownloadingOrImporting)

            Button { isImportingFolder = true } label: {
                Label("Import .sdk Folder", systemImage: "folder.badge.plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .disabled(sdkVM.isDownloadingOrImporting)

            Toggle("Normalize iOS 26/27 .tbd for arm64", isOn: $normalizeTBDsOnImport)

            DisclosureGroup("Expected SHA-256 (Optional)", isExpanded: $showSHA256Field) {
                TextField("64-character lowercase hex digest", text: $expectedImportSHA256)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .rivetTechnicalLTR()
            }

            DisclosureGroup("Extract from Xcode on Mac", isExpanded: $showMacGuide) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Run in Terminal on a Mac with Xcode installed, then AirDrop or copy the .sdk.zip to Files:")
                        .font(.caption).foregroundStyle(palette.secondaryText)
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(verbatim: SDKManager.macXcodeSliceScript)
                            .font(.caption2.monospaced()).foregroundStyle(palette.primaryText)
                            .textSelection(.enabled).rivetTechnicalLTR().padding(10)
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.secondaryText.opacity(colorScheme == .dark ? 0.14 : 0.08))
                    }
                    Button {
                        InspectorFormatting.copyToPasteboard(SDKManager.macXcodeSliceScript)
                        appState.showToast("Copied Mac command")
                    } label: { Label("Copy Mac Command", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                    if let portalURL = URL(string: "https://developer.apple.com/download/all/") {
                        Link(destination: portalURL) { Label("Apple Developer Downloads", systemImage: "arrow.up.right.square") }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Section 4: Open-Source & Custom HTTPS SDKs

    @ViewBuilder
    private func openSourceAndHTTPSSection(palette: RivetPalette) -> some View {
        Section("Open-Source & Custom HTTPS SDKs") {
            DisclosureGroup("Theos Community SDKs (theos/sdks)", isExpanded: $showTheosSection) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Open-source community SDKs hosted on github.com/theos/sdks (independent of Apple).")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Button { Task { await sdkVM.loadTheosReleases() } } label: {
                        Label(sdkVM.theosReleases.isEmpty ? "Fetch Theos Releases" : "Refresh Releases", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.glass).disabled(sdkVM.isNetworkOptOut || sdkVM.isLoadingTheosReleases)
                    if sdkVM.isLoadingTheosReleases { ProgressView("Fetching theos/sdks releases…").font(.caption) }
                    if let err = sdkVM.theosErrorMessage { Text(err).font(.caption).foregroundStyle(palette.statusError) }
                    ForEach(sdkVM.theosReleases) { asset in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: asset.name).font(.caption.weight(.semibold)).rivetTechnicalLTR()
                                Text("\(asset.tagName) · \(formatSigned(asset.byteSize)) · \(asset.attributionLabel)")
                                    .font(.caption2).foregroundStyle(palette.secondaryText)
                            }
                            Spacer(minLength: 4)
                            Button("Download") {
                                sdkVM.downloadHTTPSDK(url: asset.downloadURL, expectedSHA256: nil, provenance: "\(asset.attributionLabel) (\(asset.tagName))", sourceKind: .openSourceRepo, normalizeTBDs: normalizeTBDsOnImport)
                            }
                            .buttonStyle(.glass).controlSize(.small)
                            .disabled(sdkVM.isNetworkOptOut || sdkVM.isDownloadingOrImporting)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Custom HTTPS Archive").font(.subheadline.weight(.medium))
                TextField("https://example.com/iPhoneOS27.sdk.zip", text: $customHTTPSURLText)
                    .font(.footnote.monospaced()).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().rivetTechnicalLTR()
                TextField("Expected SHA-256 (optional)", text: $customHTTPSSHA256)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never).autocorrectionDisabled().rivetTechnicalLTR()
                Button {
                    guard let url = validatedCustomHTTPSURL else { return }
                    sdkVM.downloadHTTPSDK(url: url, expectedSHA256: customHTTPSSHA256, provenance: "HTTPS archive (\(url.host ?? url.absoluteString))", sourceKind: .customHTTPS, normalizeTBDs: normalizeTBDsOnImport)
                } label: { Label("Download & Verify HTTPS SDK", systemImage: "arrow.down.doc").frame(maxWidth: .infinity) }
                .buttonStyle(.glass)
                .disabled(validatedCustomHTTPSURL == nil || sdkVM.isNetworkOptOut || sdkVM.isDownloadingOrImporting)
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Helpers

    private func handleFileImportResult(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            sdkVM.importLocalSDK(from: url, expectedArchiveSHA256: expectedImportSHA256, normalizeTBDs: normalizeTBDsOnImport)
        case .failure(let error):
            sdkVM.installErrorMessage = error.localizedDescription
        }
    }

    private func deleteConfirmed(_ sdk: InstalledSDKRecord, deleteBackup: Bool) async {
        if await sdkVM.deleteSDK(id: sdk.id, deleteBackup: deleteBackup) {
            appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
            appState.showToast(deleteBackup ? "Deleted \(sdk.name) & backup" : "Deleted \(sdk.name)")
        }
    }

    private func formatSigned(_ bytes: Int64) -> String {
        InspectorFormatting.formatBytes(UInt64(max(0, bytes)), locale: locale)
    }

    private func bytesSummary(completed: Int64, total: Int64) -> String {
        let done = formatSigned(completed)
        return total > 0 ? "\(done) / \(formatSigned(total))" : done
    }
}
