import GameController
import RivetEnvironment
@preconcurrency import SwiftTerm
import SwiftUI
import UIKit

/// `SwiftTerm.TerminalView` host subclass integrating Rivet's two-row CLI accessory bar,
/// hardware keyboard auto-hide (`GCKeyboard`), sticky `CTRL`/`ALT` translation, hardware `Cmd+V`/`Cmd+K`,
/// and Light/Dark native color palettes.
final class RivetHostTerminalView: TerminalView {
    let customAccessoryView: RivetTerminalAccessoryView
    var onClearScreenCommand: (() -> Void)?

    private var appliedColorScheme: ColorScheme?
    private var lastReportedBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        self.customAccessoryView = RivetTerminalAccessoryView()
        super.init(frame: frame)
        configureTerminalDefaults()
        wireAccessoryCallbacks()
        observeHardwareKeyboard()
        syncHardwareKeyboardVisibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Appearance & Hardware Keyboard

    func applyTheme(colorScheme: ColorScheme) {
        guard appliedColorScheme != colorScheme else { return }
        appliedColorScheme = colorScheme

        let baseFont = UIFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        let scaled = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: baseFont, maximumPointSize: 20)
        font = scaled
        optionAsMetaKey = true

        switch colorScheme {
        case .dark:
            nativeForegroundColor = UIColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 1.0)
            nativeBackgroundColor = UIColor(red: 0.08, green: 0.09, blue: 0.10, alpha: 1.0)
            caretColor = UIColor.systemBlue
            backgroundColor = nativeBackgroundColor
        case .light:
            nativeForegroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            nativeBackgroundColor = UIColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1.0)
            caretColor = UIColor.systemBlue
            backgroundColor = nativeBackgroundColor
        @unknown default:
            nativeForegroundColor = .label
            nativeBackgroundColor = .systemBackground
            caretColor = .tintColor
            backgroundColor = nativeBackgroundColor
        }
    }

    func syncHardwareKeyboardVisibility() {
        let shouldShowAccessory = (GCKeyboard.coalesced == nil)
        let targetAccessory: UIView? = shouldShowAccessory ? customAccessoryView : nil
        guard inputAccessoryView !== targetAccessory else { return }
        inputAccessoryView = targetAccessory
        reloadInputViews()
    }

    func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return }
        emitTerminalBytes(Data(text.utf8))
    }

    // MARK: - Text & Hardware Key Overrides

    override func insertText(_ text: String) {
        if customAccessoryView.hasActiveModifier,
           let translated = customAccessoryView.consumeModifiersForText(text),
           !translated.isEmpty {
            emitTerminalBytes(translated)
            return
        }
        super.insertText(text)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var remaining = presses
        for press in presses {
            guard let key = press.key else { continue }
            let mods = key.modifierFlags.intersection([.command, .control, .alternate, .shift])
            guard mods == .command else { continue }
            let ch = key.charactersIgnoringModifiers.lowercased()
            if ch == "v" {
                pasteFromClipboard()
                remaining.remove(press)
            } else if ch == "k" {
                onClearScreenCommand?()
                remaining.remove(press)
            }
        }
        if !remaining.isEmpty {
            super.pressesBegan(remaining, with: event)
        }
    }

    override func layoutSubviews() {
        let size = bounds.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return
        }
        super.layoutSubviews()
        if size != lastReportedBoundsSize {
            lastReportedBoundsSize = size
        }
    }

    // MARK: - Private Setup

    private func configureTerminalDefaults() {
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardDismissMode = .interactive
        contentInsetAdjustmentBehavior = .never
    }

    private func emitTerminalBytes(_ data: Data) {
        guard !data.isEmpty else { return }
        let bytes = Array(data)
        terminalDelegate?.send(source: self, data: bytes[...])
    }

    private func wireAccessoryCallbacks() {
        customAccessoryView.onSendBytes = { [weak self] data in
            self?.emitTerminalBytes(data)
        }
        customAccessoryView.onPaste = { [weak self] in
            self?.pasteFromClipboard()
        }
        customAccessoryView.onDismissKeyboard = { [weak self] in
            _ = self?.resignFirstResponder()
        }
    }

    private func observeHardwareKeyboard() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHardwareKeyboardChange),
            name: .GCKeyboardDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleHardwareKeyboardChange),
            name: .GCKeyboardDidDisconnect,
            object: nil
        )
    }

    @objc private func handleHardwareKeyboardChange() {
        syncHardwareKeyboardVisibility()
    }
}

/// SwiftUI `UIViewRepresentable` bridging `RivetHostTerminalView` (`SwiftTerm.TerminalView`)
/// to `TerminalRuntimeController` with live byte streaming and 256 KiB replay restoration.
struct RivetTerminalSurfaceView: UIViewRepresentable {
    let tabID: UUID
    let controller: TerminalRuntimeController
    let shortcuts: [TerminalShortcut]
    let colorScheme: ColorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIView(context: Context) -> RivetHostTerminalView {
        let view = RivetHostTerminalView(frame: .zero)
        view.terminalDelegate = context.coordinator
        view.applyTheme(colorScheme: colorScheme)
        view.customAccessoryView.updateShortcuts(shortcuts)
        view.customAccessoryView.onRunShortcut = { [weak controller] shortcut in
            controller?.runShortcut(shortcut)
        }
        view.onClearScreenCommand = { [weak coordinator = context.coordinator] in
            coordinator?.handleClearScreen()
        }
        context.coordinator.bind(tabID: tabID, terminalView: view)
        return view
    }

    func updateUIView(_ uiView: RivetHostTerminalView, context: Context) {
        uiView.applyTheme(colorScheme: colorScheme)
        uiView.customAccessoryView.updateShortcuts(shortcuts)
        uiView.syncHardwareKeyboardVisibility()
        context.coordinator.bind(tabID: tabID, terminalView: uiView)
    }

    static func dismantleUIView(_ uiView: RivetHostTerminalView, coordinator: Coordinator) {
        coordinator.detach()
        uiView.terminalDelegate = nil
    }

    // MARK: - SwiftTerm Delegate Coordinator (Strict Swift 6 Concurrency Safe)

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        private let controller: TerminalRuntimeController
        private var attachedTabID: UUID?
        private weak var terminalView: RivetHostTerminalView?

        init(controller: TerminalRuntimeController) {
            self.controller = controller
            super.init()
        }

        func bind(tabID: UUID, terminalView: RivetHostTerminalView) {
            self.terminalView = terminalView
            guard attachedTabID != tabID else { return }

            if let previous = attachedTabID {
                controller.attachOutputSink(tabID: previous, sink: nil)
            }
            attachedTabID = tabID

            // Reset VT100 screen cleanly before replaying the target tab's bounded history buffer.
            terminalView.feed(text: "\u{1B}c")
            controller.attachOutputSink(tabID: tabID) { [weak terminalView] data in
                guard let terminalView, !data.isEmpty else { return }
                let bytes = Array(data)
                terminalView.feed(byteArray: bytes[...])
            }

            let terminal = terminalView.getTerminal()
            if terminal.cols > 0, terminal.rows > 0 {
                controller.resize(columns: terminal.cols, rows: terminal.rows, tabID: tabID)
            }
        }

        func detach() {
            if let attachedTabID {
                controller.attachOutputSink(tabID: attachedTabID, sink: nil)
            }
            attachedTabID = nil
            terminalView = nil
        }

        func handleClearScreen() {
            guard let tabID = attachedTabID else { return }
            controller.sendSignal(.clearScreen, tabID: tabID)
        }

        // MARK: - TerminalViewDelegate (nonisolated for Swift 5 SwiftTerm interop)

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            Task { @MainActor [weak self] in
                guard let self, let tabID = self.attachedTabID else { return }
                self.controller.resize(columns: newCols, rows: newRows, tabID: tabID)
            }
        }

        nonisolated func setTerminalTitle(source: TerminalView, title: String) {
            Task { @MainActor [weak self] in
                guard let self, let tabID = self.attachedTabID else { return }
                self.controller.updateTabTitle(title, for: tabID)
            }
        }

        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let payload = Data(data)
            Task { @MainActor [weak self] in
                guard let self, let tabID = self.attachedTabID else { return }
                self.controller.sendInput(payload, tabID: tabID)
            }
        }

        nonisolated func scrolled(source: TerminalView, position: Double) {}

        nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return }
            Task { @MainActor in
                _ = await UIApplication.shared.open(url)
            }
        }

        nonisolated func bell(source: TerminalView) {
            Task { @MainActor in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }

        nonisolated func clipboardCopy(source: TerminalView, content: Data) {
            let text = String(decoding: content, as: UTF8.self)
            Task { @MainActor in
                UIPasteboard.general.string = text
            }
        }

        nonisolated func clipboardRead(source: TerminalView) -> Data? {
            guard Thread.isMainThread else { return nil }
            return MainActor.assumeIsolated {
                UIPasteboard.general.string.flatMap { Data($0.utf8) }
            }
        }

        nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
