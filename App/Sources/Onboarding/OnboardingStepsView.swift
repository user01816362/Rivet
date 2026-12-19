import RivetDesignSystem
import SwiftUI

// MARK: - Step 2: Privacy & Execution Mode

/// Step 2 of onboarding letting users pick between local-first AI or purely manual tools.
struct OnboardingPrivacyModeStep: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var selectedChoice: OnboardingPrivacyChoice
    let onConfigureAPIKeys: () -> Void
    let onContinue: () -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.green.opacity(colorScheme == .dark ? 0.22 : 0.14))

                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)

                    Text("Privacy & AI Mode")
                        .font(.largeTitle.bold())
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("Everything runs on your device by default. Switch modes anytime in Settings.")
                        .font(.title3)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 12)

                VStack(spacing: 14) {
                    modeOptionCard(
                        choice: .onDevice,
                        title: "Offline & On-Device (Recommended)",
                        subtitle: "Uses deterministic analysis tools and Apple on-device intelligence with zero external uploads.",
                        systemImage: "lock.shield.fill",
                        tint: .green,
                        palette: palette
                    )

                    modeOptionCard(
                        choice: .manualOnly,
                        title: "Manual Tools Only (AI Off)",
                        subtitle: "100% deterministic local workbench for diffs, Mach-O inspection, hex, editor, and terminal.",
                        systemImage: "hammer.fill",
                        tint: .orange,
                        palette: palette
                    )
                }

                Button(action: onConfigureAPIKeys) {
                    Label("Configure Cloud API Keys Later in Settings", systemImage: "key.viewfinder")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.accent)
                }
                .buttonStyle(.rivetTactile)
                .padding(.top, 4)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Button(action: onContinue) {
                    Text("Continue")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(palette.accent)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func modeOptionCard(
        choice: OnboardingPrivacyChoice,
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color,
        palette: RivetPalette
    ) -> some View {
        let isSelected = selectedChoice == choice
        let shape = RoundedRectangle(cornerRadius: RivetMetrics.cardCornerRadius, style: .continuous)

        Button {
            selectedChoice = choice
        } label: {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.14))

                    Image(systemName: systemImage)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)

                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? palette.accent : palette.tertiaryText)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(palette.surface)
            }
            .overlay {
                shape.strokeBorder(
                    isSelected ? palette.accent : palette.hairline,
                    lineWidth: isSelected ? 2 : (contrast == .increased ? 1 : 0.5)
                )
            }
            .contentShape(.rect)
        }
        .buttonStyle(.rivetTactile)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Step 3: Ready to Inspect

/// Step 3 of onboarding offering instant launch into Atlas Build 48 → 49 or importing an artifact.
struct OnboardingStartStep: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let selectedChoice: OnboardingPrivacyChoice
    let isPreparingAtlas: Bool
    let onExploreAtlas: () -> Void
    let onImportArtifact: () -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        palette.statusVerified.opacity(colorScheme == .dark ? 0.28 : 0.18),
                                        palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )

                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(palette.statusVerified)
                    }
                    .frame(width: 88, height: 88)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(.quaternary, lineWidth: 0.5)
                    }
                    .accessibilityHidden(true)

                    Text("Ready to Inspect")
                        .font(.largeTitle.bold())
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)

                    Text("Start with the built-in Atlas sample builds to explore diffs and Mach-O symbols, or import your own IPA or binary.")
                        .font(.title3)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 20)

                summaryCard(palette: palette)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button(action: onExploreAtlas) {
                    HStack(spacing: 8) {
                        if isPreparingAtlas {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("Explore Atlas Demo (Build 48 → 49)")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(palette.accent)
                .disabled(isPreparingAtlas)

                Button(action: onImportArtifact) {
                    Text("Import an IPA or Binary…")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(isPreparingAtlas)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func summaryCard(palette: RivetPalette) -> some View {
        let isOnDevice = selectedChoice == .onDevice

        HStack(spacing: 12) {
            Image(systemName: isOnDevice ? "lock.shield.fill" : "hammer.fill")
                .font(.title3)
                .foregroundStyle(isOnDevice ? Color.green : Color.orange)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(isOnDevice ? "Offline & On-Device Active" : "Manual Tools Only Active")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)

                Text(
                    isOnDevice
                        ? "Imported builds stay strictly on your device."
                        : "AI assistant is off. Deterministic tools are ready."
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
            }

            Spacer(minLength: 4)
        }
        .padding(14)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
        .accessibilityElement(children: .combine)
    }
}
