import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Pre-build configuration inspector, transactional SDK Manager, Milestone 4 RivetMath library proof,
/// honest 6-stage build preflight, `CollapsibleLogView`, and jump-to-line `CompilerDiagnostic` list.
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

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preBuildConfigurationCard(palette: palette)

                if let result = inspector.lastBuildResult {
                    BuildPipelineResultSection(
                        result: result,
                        parsedDiagnostics: inspector.parseCompilerDiagnostics(log: result.logText)
                    ) { diagnostic in
                        jumpToDiagnostic(diagnostic)
                    }
                }

                mathLibraryProofCard(palette: palette)

                BuildSDKManagerCard(
                    installedSDKs: inspector.installedSDKs,
                    onRefresh: { Task { await inspector.refreshInstalledSDKs() } },
                    onRequestRollback: { sdk in sdkToRollback = sdk }
                )
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle("Build & SDKs")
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
    private func preBuildConfigurationCard(palette: RivetPalette) -> some View {
        let spec = inspector.buildSpec

        InspectorSectionCard(
            title: "Pre-Build Configuration",
            subtitle: "Reviewed before any compile, link, package, or sign action"
        ) {
            InspectorBadgePill(
                text: spec.executionLocation == .remoteRunner ? "REMOTE" : executionLabel(spec.executionLocation),
                tint: spec.executionLocation == .remoteRunner ? palette.statusWarning : palette.graphiteAccent,
                systemImage: spec.executionLocation == .remoteRunner ? "cloud" : "desktopcomputer"
            )
        } content: {
            if spec.executionLocation == .remoteRunner {
                Text("Remote execution selected: builds run on an explicitly approved remote host and are labeled REMOTE. Linux shared objects (.so) never stand in for Apple .dylib targets.")
                    .font(.caption2)
                    .foregroundStyle(palette.statusWarning)
            }

            HStack {
                Text("Target Kind")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                Picker("Target Kind", selection: targetKindBinding) {
                    ForEach(BuildTargetKind.allCases, id: \.self) { kind in
                        Text(targetKindLabel(kind)).tag(kind)
                    }
                }
                .pickerStyle(.menu)
            }

            HStack {
                Text("Configuration")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                Picker("Configuration", selection: configurationBinding) {
                    ForEach(BuildConfigurationMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue.capitalized).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
            }

            HStack {
                Text("Execution Location")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                Picker("Execution Location", selection: executionLocationBinding) {
                    ForEach(BuildExecutionLocation.allCases, id: \.self) { loc in
                        Text(executionLabel(loc)).tag(loc)
                    }
                }
                .pickerStyle(.menu)
            }

            Divider().overlay { palette.hairline }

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
                Task { await inspector.runBuildPreflight() }
            } label: {
                Label("Run Honest Preflight Check", systemImage: "play.circle")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.graphiteAccent)
        }
    }

    @ViewBuilder
    private func mathLibraryProofCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Math Library Proof (Milestone 4)",
            subtitle: "Owned RivetMath .dylib + companion harness fixture"
        ) {
            InspectorBadgePill(
                text: inspector.mathFixtureGenerated ? "Fixture Ready" : "Not Generated",
                tint: inspector.mathFixtureGenerated ? palette.statusVerified : palette.secondaryText
            )
        } content: {
            Text("Generates the owned RivetMath dynamic library (MH_DYLIB, arm64) embedding 'RIVET_MATH_VER=1.0.0' in __DATA,__const plus its Swift Package and harness source.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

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
                Task { await inspector.generateMathLibraryProofFixture() }
            } label: {
                Label(
                    inspector.mathFixtureGenerated ? "Regenerate RivetMath Proof" : "Generate RivetMath Proof",
                    systemImage: "function"
                )
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.graphiteAccent)

            if inspector.mathFixtureGenerated {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        mathInspectionButtons()
                    }
                    VStack(spacing: 8) {
                        mathInspectionButtons()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func mathInspectionButtons() -> some View {
        Button {
            appState.openInspector(.hexPatch(relativePath: "Builds/MathProof/Builds/libRivetMath.dylib"))
        } label: {
            Label("Hex & Patch Dylib", systemImage: "number.square")
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            Task { await inspectMathDylibInMachO() }
        } label: {
            Label(isImportingMathDylib ? "Indexing…" : "Mach-O Inspect", systemImage: "cpu")
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(isImportingMathDylib)
    }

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
