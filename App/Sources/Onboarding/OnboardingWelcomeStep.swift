import RivetDesignSystem
import SwiftUI

/// Step 1 of Rivet onboarding highlighting on-device inspection, safe patching, and local-first AI.
struct OnboardingWelcomeStep: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let onContinue: () -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(spacing: 32) {
                heroHeader(palette: palette)

                VStack(alignment: .leading, spacing: 24) {
                    OnboardingFeatureRow(
                        title: "Compare & Inspect Builds",
                        description: "Diff compressed sizes, ObjC/Swift APIs, symbols, and entitlements on-device.",
                        systemImage: "doc.text.magnifyingglass",
                        tint: .blue
                    )
                    OnboardingFeatureRow(
                        title: "Disassemble & Patch Safely",
                        description: "Explore bounded hex and ARM64 disassembly with checkpoints and verified restore.",
                        systemImage: "cpu",
                        tint: .purple
                    )
                    OnboardingFeatureRow(
                        title: "Private, Local-First AI",
                        description: "Runs 100% offline with deterministic tools, or connect Apple Intelligence & your own API keys.",
                        systemImage: "sparkles",
                        tint: .indigo
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 28)
            .padding(.top, 28)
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
    private func heroHeader(palette: RivetPalette) -> some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [
                                palette.accent.opacity(colorScheme == .dark ? 0.36 : 0.24),
                                palette.surface
                            ],
                            center: .topLeading,
                            startRadius: 6,
                            endRadius: 92
                        )
                    )

                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(palette.accent.opacity(0.24), lineWidth: 1)
                    .padding(7)

                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
            .frame(width: 88, height: 88)
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.5)
            }

            VStack(spacing: 8) {
                Text("Welcome to Rivet")
                    .font(.largeTitle.bold())
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text("Inspect iOS builds, diff Mach-O binaries, and debug locally.")
                    .font(.title3)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, dynamicTypeSize.isAccessibilitySize ? 4 : 12)
    }
}

/// Accessible feature row switching from horizontal to vertical layout at accessibility text sizes.
private struct OnboardingFeatureRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let description: String
    let systemImage: String
    let tint: Color

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))

        layout {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))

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

                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
