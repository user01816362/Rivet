import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI
import WebKit

/// Ephemeral Apple Developer portal sign-in sheet backed by `WKWebsiteDataStore.nonPersistent()`.
/// Opens the pinned Xcode `.xip` URL so the user can authenticate (including 2FA), intercepts
/// Apple's download redirect to cancel the full 12 GB `.xip` download, and harvests only the
/// memory-only `ADCDownloadAuth` cookie into `AppleDownloadCookie`.
struct AppleSignInSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let pin: AppleSDKPin
    let onSignedIn: (AppleDownloadCookie) -> Void
    let onCancel: (() -> Void)?

    @State private var isLoading = true
    @State private var loadErrorMessage: String? = nil

    init(
        pin: AppleSDKPin,
        onSignedIn: @escaping (AppleDownloadCookie) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.pin = pin
        self.onSignedIn = onSignedIn
        self.onCancel = onCancel
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            VStack(spacing: 0) {
                if let loadErrorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.statusWarning)
                            .accessibilityHidden(true)
                        Text(loadErrorMessage)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background {
                        palette.statusWarning.opacity(colorScheme == .dark ? 0.18 : 0.12)
                    }
                }

                AppleSignInWebView(
                    url: pin.xipDownloadURL,
                    isLoading: $isLoading,
                    loadErrorMessage: $loadErrorMessage
                ) { cookie in
                    onSignedIn(cookie)
                    dismiss()
                }
            }
            .safeAreaInset(edge: .bottom) {
                privacyNoticeFooter(palette: palette)
            }
            .navigationTitle("Sign in to Apple")
            .navigationSubtitle("Xcode \(pin.xcodeVersion) · \(pin.displayName) SDK")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isLoading {
                    ToolbarItem(placement: .topBarLeading) {
                        ProgressView()
                            .accessibilityLabel("Loading Apple Developer sign-in")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        onCancel?()
                        dismiss()
                    }
                }
            }
        }
    }

    private func privacyNoticeFooter(palette: RivetPalette) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.subheadline)
                    .foregroundStyle(palette.statusVerified)
                    .accessibilityHidden(true)
                Text("Ephemeral session: Rivet never sees your Apple ID password. Only Apple's temporary download cookie is held strictly in RAM for this transfer and is never saved to disk.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }
}

private struct AppleSignInWebView: UIViewRepresentable {
    static let cookieName = "ADCDownloadAuth"
    static let downloadHost = "download.developer.apple.com"

    let url: URL
    @Binding var isLoading: Bool
    @Binding var loadErrorMessage: String?
    let onSignedIn: (AppleDownloadCookie) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        private let parent: AppleSignInWebView
        private var isDone = false

        init(parent: AppleSignInWebView) {
            self.parent = parent
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            guard navigationResponse.response.url?.host?.lowercased() == AppleSignInWebView.downloadHost else {
                return .allow
            }
            // Cancel the full 12 GB Xcode .xip download and harvest only the auth cookie in memory.
            await harvest(from: webView.configuration.websiteDataStore.httpCookieStore)
            return .cancel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.isLoading = true
            parent.loadErrorMessage = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.isLoading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.isLoading = false
            reportNavigationErrorIfRelevant(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            parent.isLoading = false
            reportNavigationErrorIfRelevant(error)
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor [weak self] in
                await self?.harvest(from: cookieStore)
            }
        }

        private func harvest(from store: WKHTTPCookieStore) async {
            guard !isDone else { return }
            let cookies = await store.allCookies()
            guard let match = cookies.first(where: {
                $0.name == AppleSignInWebView.cookieName && AppleDownloadCookie.isAppleDomain($0.domain)
            }) else {
                return
            }
            let cookie = AppleDownloadCookie(name: match.name, value: match.value)
            guard !cookie.isEmpty else { return }
            isDone = true
            parent.isLoading = false
            parent.onSignedIn(cookie)
        }

        private func reportNavigationErrorIfRelevant(_ error: Error) {
            guard !isDone else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            // WebKitErrorFrameLoadInterruptedByPolicyChange (102) occurs when we cancel the .xip download.
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
                return
            }
            parent.loadErrorMessage = error.localizedDescription
        }
    }
}
