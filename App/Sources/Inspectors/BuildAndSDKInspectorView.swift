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
    private var store: WorkspaceStore { appState.workspaceStore }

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
                installedSDKs: inspector.installedSDKs,
                onRefresh: { Task { await inspector.refreshInstalledSDKs() } },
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
            await inspector.refreshInstalledSDKs()
            if inspector.lastBuildResult == nil {
                await inspector.runBuildPreflight()
            }
        }
        .confirmationDialog(
            "Rollback Installed SDK?",
            item: $sdkToRollback
        ) { sdk in
            Button("Rollback \(sdk.name)", role: .destructive) {
                Task { await inspector.rollbackSDK(id: sdk.id) }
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

            InspectorKeyValueRow(label: "Languages", value: spec.languages.joined(separator: ", "))
            InspectorKeyValueRow(label: "SDK", value: spec.sdkName, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Architecture", value: spec.architecture, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Target Triple", value: spec.targetTriple, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Minimum OS", value: spec.minimumOS, isTechnicalLTR: true)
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
            } label: {
                Label("Run Honest Preflight Check", systemImage: "play.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
        } header: {
            Text("Pre-Build Configuration")
        } footer: {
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
                Label(
                    inspector.mathFixtureGenerated ? "Regenerate RivetMath Proof" : "Generate RivetMath Proof",
                    systemImage: "function"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)

            if inspector.mathFixtureGenerated {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        mathInspectionButtons()
                    }
                    VStack(spacing: 8) {
                        mathInspectionButtons()
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
        } header: {
            Text("Math Library Proof")
        } footer: {
            Text("Generates the owned RivetMath dynamic library (MH_DYLIB, arm64) embedding 'RIVET_MATH_VER=1.0.0' in __DATA,__const plus its Swift Package and harness source.")
        }
    }

    @ViewBuilder
    private func mathInspectionButtons() -> some View {
        Button {
            appState.openInspector(.hexPatch(relativePath: "Builds/MathProof/Builds/libRivetMath.dylib"))
        } label: {
            Label("Hex & Patch Dylib", systemImage: "number.square")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)

        Button {
            Task { await inspectMathDylibInMachO() }
        } label: {
            Label(isImportingMathDylib ? "Indexing…" : "Mach-O Inspect", systemImage: "cpu")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .disabled(isImportingMathDylib)
    }

    // MARK: - Bindings & Helpers

    private var targetKindBinding: Binding<BuildTargetKind> {
        Binding(
            get: { inspector.buildSpec.targetKind },
            set: { newKind in
                let old = inspector.buildSpec
                let isLinux = newKind == .linuxCLI
                inspector.buildSpec = BuildConfigurationSpec(
                    targetKind: newKind,
                    languages: old.languages,
                    sdkName: isLinux ? "linux-arm64-sysroot" : "iPhoneOS27.0",
                    architecture: "arm64",
                    targetTriple: isLinux ? "aarch64-unknown-linux-gnu" : "arm64-apple-ios27.0",
                    minimumOS: isLinux ? "Linux 6.1" : "27.0",
                    configuration: old.configuration,
                    signingState: isLinux ? "Not required (Linux ELF)" : "Unsigned (explicit Files handoff to Vela)",
                    executionLocation: isLinux ? .linuxGuest : old.executionLocation,
                    dependencyLockSummary: old.dependencyLockSummary
                )
                Task { await inspector.runBuildPreflight() }
            }
        )
    }

    private var configurationBinding: Binding<BuildConfigurationMode> {
        Binding(
            get: { inspector.buildSpec.configuration },
            set: { newConfig in
                let old = inspector.buildSpec
                inspector.buildSpec = BuildConfigurationSpec(
                    targetKind: old.targetKind,
                    languages: old.languages,
                    sdkName: old.sdkName,
                    architecture: old.architecture,
                    targetTriple: old.targetTriple,
                    minimumOS: old.minimumOS,
                    configuration: newConfig,
                    signingState: old.signingState,
                    executionLocation: old.executionLocation,
                    dependencyLockSummary: old.dependencyLockSummary
                )
                Task { await inspector.runBuildPreflight() }
            }
        )
    }

    private var executionLocationBinding: Binding<BuildExecutionLocation> {
        Binding(
            get: { inspector.buildSpec.executionLocation },
            set: { newLoc in
                let old = inspector.buildSpec
                inspector.buildSpec = BuildConfigurationSpec(
                    targetKind: old.targetKind,
                    languages: old.languages,
                    sdkName: old.sdkName,
                    architecture: old.architecture,
                    targetTriple: old.targetTriple,
                    minimumOS: old.minimumOS,
                    configuration: old.configuration,
                    signingState: old.signingState,
                    executionLocation: newLoc,
                    dependencyLockSummary: old.dependencyLockSummary
                )
                Task { await inspector.runBuildPreflight() }
            }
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
        case .swiftUIApp: return "SwiftUI App"
        case .staticLibrary: return "Static Library"
        case .dynamicLibrary: return "Dynamic Library"
        case .framework: return "Framework"
        case .linuxCLI: return "Linux CLI"
        }
    }

    private func executionLabel(_ location: BuildExecutionLocation) -> String {
        switch location {
        case .localNative: return "Local Native"
        case .linuxGuest: return "Linux Guest"
        case .remoteRunner: return "Remote Runner"
        }
    }
}
