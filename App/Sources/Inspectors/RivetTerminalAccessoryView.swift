import RivetEnvironment
import UIKit

/// Sticky modifier state matching Swipterm's one-shot (armed) and locked modifier behavior.
enum TerminalStickyModifierState: Equatable, Hashable, Sendable {
    case off
    case armed
    case locked
}

/// Two-row Swipterm-grade CLI keyboard accessory bar (`UIInputView`, `.keyboard` style):
/// - Row 1: `ESC`, `TAB`, sticky `CTRL`/`ALT` (single tap = armed, double tap = locked),
///   hold-to-repeat arrows (`← ↑ ↓ →`, 0.35s delay / 0.05s repeat), `^C`, `^D`, `^L`, Paste, Dismiss.
/// - Row 2: Shell/RE symbols (`| / ~ - _ > < $ " ' \ ; & * [ ]`) + custom `TerminalShortcut` chips.
final class RivetTerminalAccessoryView: UIInputView {
    private static let accessoryHeight: CGFloat = 86
    private static let symbols: [String] = [
        "|", "/", "~", "-", "_", ">", "<", "$", "\"", "'", "\\", ";", "&", "*", "[", "]"
    ]

    var onSendBytes: ((Data) -> Void)?
    var onPaste: (() -> Void)?
    var onDismissKeyboard: (() -> Void)?
    var onRunShortcut: ((TerminalShortcut) -> Void)?

    private(set) var ctrlState: TerminalStickyModifierState = .off
    private(set) var altState: TerminalStickyModifierState = .off

    var hasActiveModifier: Bool {
        ctrlState != .off || altState != .off
    }

    private let primaryStack = UIStackView()
    private let secondaryStack = UIStackView()
    private let shortcutDivider = UIView()
    private var shortcutButtons: [UIButton] = []
    private var displayedShortcuts: [TerminalShortcut] = []

    private weak var ctrlButton: UIButton?
    private weak var altButton: UIButton?
    private var lastCtrlTapDate: Date = .distantPast
    private var lastAltTapDate: Date = .distantPast

    private var arrowRepeatTask: Task<Void, Never>?
    private var arrowDidRepeat = false
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    init(frame: CGRect = CGRect(x: 0, y: 0, width: 390, height: RivetTerminalAccessoryView.accessoryHeight)) {
        super.init(frame: frame, inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = [.flexibleWidth]
        buildLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.accessoryHeight)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            cancelArrowRepeat()
        }
        super.willMove(toWindow: newWindow)
    }

    // MARK: - Sticky Modifier Translation

    /// Applies active sticky `CTRL` and/or `ALT` modifiers to typed text and resets any `.armed`
    /// one-shot modifiers while preserving `.locked` modifiers.
    func consumeModifiersForText(_ text: String) -> Data? {
        guard hasActiveModifier, !text.isEmpty else { return nil }
        let applyCtrl = ctrlState != .off
        let applyAlt = altState != .off
        resetArmedModifiers()

        var result = Data()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            var bytes: [UInt8]
            if applyCtrl, value < 128, let ctrlByte = Self.controlByte(forASCII: UInt8(value)) {
                bytes = [ctrlByte]
            } else {
                bytes = Array(String(scalar).utf8)
            }
            if applyAlt {
                result.append(0x1B)
            }
            result.append(contentsOf: bytes)
        }
        return result
    }

    func resetArmedModifiers() {
        var changed = false
        if ctrlState == .armed {
            ctrlState = .off
            changed = true
        }
        if altState == .armed {
            altState = .off
            changed = true
        }
        if changed { updateModifierStyles() }
    }

    func updateShortcuts(_ shortcuts: [TerminalShortcut]) {
        guard shortcuts != displayedShortcuts else { return }
        displayedShortcuts = shortcuts

        for button in shortcutButtons {
            secondaryStack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        shortcutButtons.removeAll()

        shortcutDivider.isHidden = shortcuts.isEmpty
        for shortcut in shortcuts {
            let button = makeShortcutChip(for: shortcut)
            secondaryStack.addArrangedSubview(button)
            shortcutButtons.append(button)
        }
    }

    // MARK: - Layout Construction

    private func buildLayout() {
        let rootStack = UIStackView()
        rootStack.axis = .vertical
        rootStack.spacing = 6
        rootStack.distribution = .fill
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6),
            rootStack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6),
            rootStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])

        let primaryScroll = makeHorizontalScroll(containing: primaryStack, height: 38)
        let secondaryScroll = makeHorizontalScroll(containing: secondaryStack, height: 30)
        rootStack.addArrangedSubview(primaryScroll)
        rootStack.addArrangedSubview(secondaryScroll)

        populatePrimaryRow()
        populateSecondaryRow()
    }

    private func makeHorizontalScroll(containing stack: UIStackView, height: CGFloat) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])
        return scroll
    }

    private func populatePrimaryRow() {
        primaryStack.addArrangedSubview(makeKeyButton(title: "ESC", accessibility: "Escape") { [weak self] in
            self?.emitDirect(Data([0x1B]))
        })
        primaryStack.addArrangedSubview(makeKeyButton(title: "TAB", accessibility: "Tab") { [weak self] in
            self?.emitDirect(Data([0x09]))
        })

        let ctrl = makeModifierButton(title: "CTRL", accessibility: "Control modifier") { [weak self] in
            self?.toggleCtrl()
        }
        ctrlButton = ctrl
        primaryStack.addArrangedSubview(ctrl)

        let alt = makeModifierButton(title: "ALT", accessibility: "Alt modifier") { [weak self] in
            self?.toggleAlt()
        }
        altButton = alt
        primaryStack.addArrangedSubview(alt)

        primaryStack.addArrangedSubview(makeArrowButton(title: "←", code: "D", accessibility: "Left Arrow"))
        primaryStack.addArrangedSubview(makeArrowButton(title: "↑", code: "A", accessibility: "Up Arrow"))
        primaryStack.addArrangedSubview(makeArrowButton(title: "↓", code: "B", accessibility: "Down Arrow"))
        primaryStack.addArrangedSubview(makeArrowButton(title: "→", code: "C", accessibility: "Right Arrow"))

        primaryStack.addArrangedSubview(makeKeyButton(title: "^C", accessibility: "Interrupt Ctrl-C") { [weak self] in
            self?.emitDirect(Data([0x03]))
        })
        primaryStack.addArrangedSubview(makeKeyButton(title: "^D", accessibility: "EOF Ctrl-D") { [weak self] in
            self?.emitDirect(Data([0x04]))
        })
        primaryStack.addArrangedSubview(makeKeyButton(title: "^L", accessibility: "Clear Screen Ctrl-L") { [weak self] in
            self?.emitDirect(Data([0x0C]))
        })

        primaryStack.addArrangedSubview(makeIconButton(systemName: "doc.on.clipboard", accessibility: "Paste") { [weak self] in
            self?.feedback.impactOccurred()
            self?.resetArmedModifiers()
            self?.onPaste?()
        })
        primaryStack.addArrangedSubview(makeIconButton(systemName: "keyboard.chevron.compact.down", accessibility: "Dismiss Keyboard") { [weak self] in
            self?.feedback.impactOccurred()
            self?.onDismissKeyboard?()
        })
    }

    private func populateSecondaryRow() {
        for symbol in Self.symbols {
            let button = makeSymbolButton(symbol)
            secondaryStack.addArrangedSubview(button)
        }

        shortcutDivider.backgroundColor = .separator
        shortcutDivider.translatesAutoresizingMaskIntoConstraints = false
        shortcutDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        shortcutDivider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        shortcutDivider.isHidden = true
        secondaryStack.addArrangedSubview(shortcutDivider)
    }

    // MARK: - Button Factories

    private func makeKeyButton(title: String, accessibility: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        config.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold)])
        )
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = accessibility
        return button
    }

    private func makeModifierButton(title: String, accessibility: String, action: @escaping () -> Void) -> UIButton {
        let button = makeKeyButton(title: title, accessibility: accessibility, action: action)
        return button
    }

    private func makeIconButton(systemName: String, accessibility: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .secondarySystemBackground
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 9, bottom: 6, trailing: 9)
        config.image = UIImage(systemName: systemName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = accessibility
        return button
    }

    private func makeArrowButton(title: String, code: String, accessibility: String) -> UIButton {
        let button = makeKeyButton(title: title, accessibility: accessibility) {}
        button.addAction(UIAction { [weak self, weak button] _ in
            guard let self, let button else { return }
            self.beginArrowRepeat(code: code, button: button)
        }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let sendSingle = !self.arrowDidRepeat
            self.cancelArrowRepeat()
            if sendSingle {
                self.sendArrowSequence(code: code, consumeArmed: true)
            }
        }, for: .touchUpInside)
        button.addAction(UIAction { [weak self] _ in
            self?.cancelArrowRepeat()
        }, for: [.touchDragExit, .touchUpOutside, .touchCancel])
        return button
    }

    private func makeSymbolButton(_ symbol: String) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = .tertiarySystemFill
        config.baseForegroundColor = .label
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
        config.attributedTitle = AttributedString(
            symbol,
            attributes: AttributeContainer([.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .medium)])
        )
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.feedback.impactOccurred()
            if let modified = self.consumeModifiersForText(symbol) {
                self.onSendBytes?(modified)
            } else {
                self.onSendBytes?(Data(symbol.utf8))
            }
        })
        button.accessibilityLabel = "Symbol \(symbol)"
        return button
    }

    private func makeShortcutChip(for shortcut: TerminalShortcut) -> UIButton {
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.imagePadding = 4
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
        config.image = UIImage(systemName: shortcut.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        config.attributedTitle = AttributedString(
            shortcut.name,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 12, weight: .semibold)])
        )
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.feedback.impactOccurred()
            self?.resetArmedModifiers()
            self?.onRunShortcut?(shortcut)
        })
        button.accessibilityLabel = "Shortcut \(shortcut.name)"
        return button
    }

    // MARK: - Hold-to-Repeat Arrows & Sticky Modifier Actions

    private func beginArrowRepeat(code: String, button: UIButton) {
        cancelArrowRepeat()
        arrowDidRepeat = false
        arrowRepeatTask = Task { [weak self, weak button] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let button,
                  button.isTracking, button.isTouchInside, self.window != nil else { return }
            self.arrowDidRepeat = true
            while !Task.isCancelled, button.isTracking, button.isTouchInside, self.window != nil {
                self.sendArrowSequence(code: code, consumeArmed: false)
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func cancelArrowRepeat() {
        arrowRepeatTask?.cancel()
        arrowRepeatTask = nil
        arrowDidRepeat = false
    }

    private func sendArrowSequence(code: String, consumeArmed: Bool) {
        feedback.impactOccurred()
        let seq: String
        if ctrlState != .off && altState != .off {
            seq = "\u{1B}[1;7\(code)"
        } else if ctrlState != .off {
            seq = "\u{1B}[1;5\(code)"
        } else if altState != .off {
            seq = "\u{1B}[1;3\(code)"
        } else {
            seq = "\u{1B}[\(code)"
        }
        if consumeArmed { resetArmedModifiers() }
        onSendBytes?(Data(seq.utf8))
    }

    private func emitDirect(_ bytes: Data) {
        feedback.impactOccurred()
        resetArmedModifiers()
        onSendBytes?(bytes)
    }

    private func toggleCtrl() {
        feedback.impactOccurred()
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastCtrlTapDate) < 0.35
        lastCtrlTapDate = now
        ctrlState = nextModifierState(current: ctrlState, isDoubleTap: isDoubleTap)
        updateModifierStyles()
    }

    private func toggleAlt() {
        feedback.impactOccurred()
        let now = Date()
        let isDoubleTap = now.timeIntervalSince(lastAltTapDate) < 0.35
        lastAltTapDate = now
        altState = nextModifierState(current: altState, isDoubleTap: isDoubleTap)
        updateModifierStyles()
    }

    private func nextModifierState(current: TerminalStickyModifierState, isDoubleTap: Bool) -> TerminalStickyModifierState {
        switch current {
        case .off: return .armed
        case .armed: return isDoubleTap ? .locked : .off
        case .locked: return .off
        }
    }

    private func updateModifierStyles() {
        applyModifierStyle(to: ctrlButton, baseTitle: "CTRL", state: ctrlState)
        applyModifierStyle(to: altButton, baseTitle: "ALT", state: altState)
    }

    private func applyModifierStyle(to button: UIButton?, baseTitle: String, state: TerminalStickyModifierState) {
        guard let button, var config = button.configuration else { return }
        let title = state == .locked ? "\(baseTitle)•" : baseTitle
        config.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold)])
        )
        switch state {
        case .off:
            config.baseBackgroundColor = .secondarySystemBackground
            config.baseForegroundColor = .label
        case .armed:
            config.baseBackgroundColor = tintColor.withAlphaComponent(0.24)
            config.baseForegroundColor = tintColor
        case .locked:
            config.baseBackgroundColor = tintColor
            config.baseForegroundColor = .white
        }
        button.configuration = config
    }

    private static func controlByte(forASCII ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x40...0x5F: return ascii - 0x40
        case 0x61...0x7A: return ascii - 0x60
        case 0x3F: return 0x7F
        default: return nil
        }
    }
}
