import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Pre-build configuration inspector, transactional SDK Manager, Milestone 4 RivetMath library proof,
/// honest 6-stage build preflight, `CollapsibleLogView`, and jump-to-line `CompilerDiagnostic` list
/// rebuilt on native `List(.insetGrouped)`.
struct BuildAndSDKInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var sdkToRollback: InstalledSDKRecord? = nil
    @State private var isImportingMathDylib = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var sdkVM: SDKInspectorViewModel { appState.sdkViewModel }
    private var store: WorkspaceStore { appState.workspaceStore }

    private var iosDeviceSDKs: [InstalledSDKRecord] {
        sdkVM.installedSDKs.filter { sdk in
            let combined = "\(sdk.platform) \(sdk.canonicalName) \(sdk.targetTriple)".lowercased()
            return !combined.contains("linux") && !combined.contains("simulator")
        }
    }

    private var activeIOSSDK: InstalledSDKRecord? {
        iosDeviceSDKs.first(where: \.isActive) ?? iosDeviceSDKs.first
    }

    private var availableDeploymentTargets: [String] {
        var targets: [String]
        if let sdk = activeIOSSDK {
            targets = sdk.validDeploymentTargets
            if targets.isEmpty {
                targets = sdk.minimumOS == sdk.version ? [sdk.version] : [sdk.minimumOS, sdk.version]
            } else if !targets.contains(sdk.version) {
                targets.append(sdk.version)
            }
        } else {
            targets = ["27.3", "27.2", "27.0", "26.0"]
        }
        let current = inspector.buildSpec.minimumOS
        if !current.isEmpty, !current.lowercased().contains("linux"), !targets.contains(current) {
            targets.append(current)
        }
        var seen = Set<String>()
        return targets.filter { seen.insert($0).inserted }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        List {
            preBuildConfigurationSection(palette: palette)

            if let result = inspector.lastBuildResult {
                BuildPipelineResultSection(
                    result: result,
                    parsedDiagnostics: inspector.parseCompilerDiagnostics(log: result.logText)
                ) { diagnostic in
                    jumpToDiagnostic(diagnostic)
                }
            }

            mathLibraryProofSection(palette: palette)

            BuildSDKManagerCard(
                appState: appState,
                installedSDKs: sdkVM.installedSDKs,
                onRefresh: {
                    Task {
                        await sdkVM.refreshInstalledSDKs()
                        syncSDKsWithInspector(runPreflight: true)
                    }
                },
                onRequestRollback: { sdk in sdkToRollback = sdk }
            )
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("Build & SDKs")
        .navigationSubtitle(inspector.buildSpec.targetTriple)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await inspector.runBuildPreflight() }
                } label: {
                    Label("Preflight", systemImage: "checkmark.shield")
                }
            }
        }
        .task {
            await sdkVM.refreshInstalledSDKs()
            syncSDKsWithInspector(runPreflight: inspector.lastBuildResult == nil)
        }
        .onChange(of: sdkVM.installedSDKs) { _, _ in
            syncSDKsWithInspector(runPreflight: true)
        }
        .confirmationDialog(
            "Rollback Installed SDK?",
            item: $sdkToRollback
        ) { sdk in
            Button("Rollback \(sdk.name)", role: .destructive) {
                Task {
                    if let restored = await sdkVM.rollbackSDK(id: sdk.id) {
                        syncSDKsWithInspector(runPreflight: true)
                        appState.showToast("Rolled back \(restored.name)")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { sdk in
            Text("Restores the retained .previous copy of '\(sdk.name)' (\(sdk.targetTriple)) if one was archived during the last atomic swap.")
        }
    }

    @ViewBuilder
    private func preBuildConfigurationSection(palette: RivetPalette) -> some View {
        let spec = inspector.buildSpec

        Section {
            Picker("Target Kind", selection: targetKindBinding) {
                ForEach(BuildTargetKind.allCases, id: \.self) { kind in
                    Text(targetKindLabel(kind)).tag(kind)
                }
            }

            Picker("Configuration", selection: configurationBinding) {
                ForEach(BuildConfigurationMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Picker("Execution Location", selection: executionLocationBinding) {
                ForEach(BuildExecutionLocation.allCases, id: \.self) { loc in
                    Text(executionLabel(loc)).tag(loc)
                }
            }

            if spec.executionLocation == .remoteRunner {
                Label(
                    "Remote execution runs on an explicitly approved remote host and is labeled REMOTE. Linux shared objects (.so) never stand in for Apple .dylib targets.",
                    systemImage: "cloud"
                )
                .font(.caption)
                .foregroundStyle(palette.statusWarning)
            }

            if spec.targetKind == .linuxCLI {
                InspectorKeyValueRow(label: "SDK", value: spec.sdkName, isTechnicalLTR: true)
                InspectorKeyValueRow(label: "Minimum OS", value: spec.minimumOS, isTechnicalLTR: true)
            } else {
                if iosDeviceSDKs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            "No matching iOS device SDK is installed. Download an official iOS 27 SDK or import one from your Mac.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(palette.statusWarning)

                        NavigationLink {
                            SDKManagerView(appState: appState)
                        } label: {
                            Label("Install or Import iOS 27 SDK", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .padding(.vertical, 2)
                } else {
                    Picker("Active SDK", selection: activeSDKIDBinding) {
                        ForEach(iosDeviceSDKs) { sdk in
                            Text("\(SDKDisplayFormatting.rowTitle(for: sdk)) (\(sdk.canonicalName))")
                                .tag(sdk.id)
                        }
                    }
                }

                Picker("Deployment Target", selection: deploymentTargetBinding) {
                    ForEach(availableDeploymentTargets, id: \.self) { target in
                        Text("iOS \(target)").tag(target)
                    }
                }
            }

            InspectorKeyValueRow(label: "Languages", value: spec.languages.joined(separator: ", "))
            InspectorKeyValueRow(label: "Architecture", value: spec.architecture, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Target Triple", value: spec.targetTriple, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Signing State", value: spec.signingState)
            InspectorKeyValueRow(
                label: "Dependency Lock",
                value: spec.dependencyLockSummary.isEmpty
                    ? "None"
                    : spec.dependencyLockSummary.joined(separator: ", "),
                isTechnicalLTR: true
            )

            Button {
                Task {
                    await inspector.runBuildPreflight()
                    appState.showToast("Preflight check complete")
                }
            } label: { Label("Run Honest Preflight Check", systemImage: "play.circle").frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
        } header: { Text("Pre-Build Configuration") } footer: {
            Text("Reviewed before any compile, link, package, or sign action.")
        }
    }

    @ViewBuilder
    private func mathLibraryProofSection(palette: RivetPalette) -> some View {
        Section {
            HStack {
                Text("Owned RivetMath .dylib")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: inspector.mathFixtureGenerated ? "Fixture Ready" : "Not Generated",
                    tint: inspector.mathFixtureGenerated ? palette.statusVerified : palette.secondaryText
                )
            }

            if let bundle = inspector.mathFixtureBundle {
                InspectorKeyValueRow(
                    label: "libRivetMath.dylib SHA-256",
                    value: InspectorFormatting.shortDigest(bundle.dylibSHA256, prefixLength: 16),
                    isTechnicalLTR: true
                )
                InspectorKeyValueRow(
                    label: "Version Label Offset",
                    value: "\(bundle.versionLabel) @ \(InspectorFormatting.hex(bundle.versionLabelFileOffset))",
                    isTechnicalLTR: true
                )
            }

            Button {
                Task {
                    await inspector.generateMathLibraryProofFixture()
                    appState.showToast("Generated RivetMath proof")
                }
            } label: {
                Label(inspector.mathFixtureGenerated ? "Regenerate RivetMath Proof" : "Generate RivetMath Proof", systemImage: "function")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)

            if inspector.mathFixtureGenerated {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { mathInspectionButtons() }
                    VStack(spacing: 8) { mathInspectionButtons() }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
        } header: { Text("Math Library Proof") } footer: {
            Text("Generates the owned RivetMath dynamic library (MH_DYLIB, arm64) embedding 'RIVET_MATH_VER=1.0.0' in __DATA,__const plus its Swift Package and harness source.")
        }
    }

    @ViewBuilder
    private func mathInspectionButtons() -> some View {
        Button {
            appState.openInspector(.hexPatch(relativePath: "Builds/MathProof/Builds/libRivetMath.dylib"))
        } label: {
            Label("Hex & Patch Dylib", systemImage: "number.square").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)

        Button {
            Task { await inspectMathDylibInMachO() }
        } label: {
            Label(isImportingMathDylib ? "Indexing…" : "Mach-O Inspect", systemImage: "cpu").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .disabled(isImportingMathDylib)
    }

    // MARK: - Bindings & SDK Sync Helpers

    private var activeSDKIDBinding: Binding<String> {
        Binding(
            get: { activeIOSSDK?.id ?? "" },
            set: { newID in
                guard let selected = iosDeviceSDKs.first(where: { $0.id == newID }) else { return }
                applySelectedIOSSDK(selected)
                Task {
                    _ = await sdkVM.setActiveSDK(id: selected.id)
                    syncSDKsWithInspector(runPreflight: true)
                }
            }
        )
    }

    private var deploymentTargetBinding: Binding<String> {
        Binding(
            get: { inspector.buildSpec.minimumOS },
            set: { newTarget in
                updateBuildSpec(targetTriple: "arm64-apple-ios\(newTarget)", minimumOS: newTarget)
            }
        )
    }

    private var targetKindBinding: Binding<BuildTargetKind> {
        Binding(
            get: { inspector.buildSpec.targetKind },
            set: { newKind in
                let isLinux = newKind == .linuxCLI
                let sdkName = isLinux ? "linux-arm64-sysroot" : (activeIOSSDK?.canonicalName ?? "iphoneos27.0")
                let minOS = isLinux ? "Linux 6.1" : (activeIOSSDK?.version ?? "27.0")
                updateBuildSpec(
                    targetKind: newKind,
                    sdkName: sdkName,
                    architecture: "arm64",
                    targetTriple: isLinux ? "aarch64-unknown-linux-gnu" : "arm64-apple-ios\(minOS)",
                    minimumOS: minOS,
                    signingState: isLinux ? "Not required (Linux ELF)" : "Unsigned (explicit Files handoff to Vela)",
                    executionLocation: isLinux ? .linuxGuest : inspector.buildSpec.executionLocation
                )
            }
        )
    }

    private var configurationBinding: Binding<BuildConfigurationMode> {
        Binding(
            get: { inspector.buildSpec.configuration },
            set: { updateBuildSpec(configuration: $0) }
        )
    }

    private var executionLocationBinding: Binding<BuildExecutionLocation> {
        Binding(
            get: { inspector.buildSpec.executionLocation },
            set: { updateBuildSpec(executionLocation: $0) }
        )
    }

    private func updateBuildSpec(
        targetKind: BuildTargetKind? = nil,
        sdkName: String? = nil,
        architecture: String? = nil,
        targetTriple: String? = nil,
        minimumOS: String? = nil,
        configuration: BuildConfigurationMode? = nil,
        signingState: String? = nil,
        executionLocation: BuildExecutionLocation? = nil,
        runPreflight: Bool = true
    ) {
        let old = inspector.buildSpec
        inspector.buildSpec = BuildConfigurationSpec(
            targetKind: targetKind ?? old.targetKind,
            languages: old.languages,
            sdkName: sdkName ?? old.sdkName,
            architecture: architecture ?? old.architecture,
            targetTriple: targetTriple ?? old.targetTriple,
            minimumOS: minimumOS ?? old.minimumOS,
            configuration: configuration ?? old.configuration,
            signingState: signingState ?? old.signingState,
            executionLocation: executionLocation ?? old.executionLocation,
            dependencyLockSummary: old.dependencyLockSummary
        )
        if runPreflight {
            Task { await inspector.runBuildPreflight() }
        }
    }

    private func syncSDKsWithInspector(runPreflight: Bool) {
        inspector.installedSDKs = sdkVM.installedSDKs
        if inspector.buildSpec.targetKind != .linuxCLI, let active = activeIOSSDK {
            let matchesCurrent = active.canonicalName.caseInsensitiveCompare(inspector.buildSpec.sdkName) == .orderedSame
                || active.name.caseInsensitiveCompare(inspector.buildSpec.sdkName) == .orderedSame
            if !matchesCurrent {
                applySelectedIOSSDK(active)
            }
        }
        if runPreflight {
            Task { await inspector.runBuildPreflight() }
        }
    }

    private func applySelectedIOSSDK(_ sdk: InstalledSDKRecord) {
        let validTargets = sdk.validDeploymentTargets
        let chosenMinOS = validTargets.contains(inspector.buildSpec.minimumOS)
            ? inspector.buildSpec.minimumOS
            : (validTargets.last ?? sdk.version)
        updateBuildSpec(
            sdkName: sdk.canonicalName,
            targetTriple: "arm64-apple-ios\(chosenMinOS)",
            minimumOS: chosenMinOS,
            runPreflight: false
        )
    }

    private func inspectMathDylibInMachO() async {
        guard let layout = store.activeLayout(),
              let dylibURL = try? SafePath.resolve(relativePath: "Builds/MathProof/Builds/libRivetMath.dylib", inside: layout.rootURL) else {
            return
        }
        isImportingMathDylib = true
        defer { isImportingMathDylib = false }
        if let imported = try? await store.importUserArtifact(from: dylibURL, label: "RivetMath Proof") {
            appState.openInspector(.machO(artifactDigest: imported.digest))
        }
    }

    private func jumpToDiagnostic(_ diagnostic: CompilerDiagnostic) {
        let candidatePath = diagnostic.filePath.hasPrefix("Source/")
            ? diagnostic.filePath
            : "Source/\(diagnostic.filePath)"
        if let match = store.projectFiles.first(where: { $0.relativePath == diagnostic.filePath || $0.relativePath == candidatePath || $0.relativePath.hasSuffix(diagnostic.filePath) }) {
            appState.openInspector(.codeEditor(relativePath: match.relativePath))
        } else {
            appState.openInspector(.codeEditor(relativePath: candidatePath))
        }
    }

    private func targetKindLabel(_ kind: BuildTargetKind) -> String {
        switch kind {
        case .swiftUIApp: "SwiftUI App"
        case .staticLibrary: "Static Library"
        case .dynamicLibrary: "Dynamic Library"
        case .framework: "Framework"
        case .linuxCLI: "Linux CLI"
        }
    }

    private func executionLabel(_ location: BuildExecutionLocation) -> String {
        switch location {
        case .localNative: "Local Native"
        case .linuxGuest: "Linux Guest"
        case .remoteRunner: "Remote Runner"
        }
    }
}
