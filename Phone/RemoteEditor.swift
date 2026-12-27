import SwiftUI
import UIKit
import NearDeskKit

/// There is no copy of the Mac document on the phone. Keep only the
/// unfinished IME composition, forward a committed edit once and clear it.
struct RemoteEditor: UIViewRepresentable {
    var offline = false
    let send: (KeyboardInput) -> Void
    let close: () -> Void

    func makeUIView(context: Context) -> RemoteTextView {
        let editor = RemoteTextView(frame: .zero, textContainer: nil)
        if offline { editor.useOfflinePrompt() }
        editor.deliver = send
        editor.close = close
        return editor
    }

    func updateUIView(_ view: RemoteTextView, context: Context) {
        // The view is bound to one control grant. Video frames refresh
        // SwiftUI constantly and must never reset or reassign marked text.
    }

    static func dismantleUIView(_ view: RemoteTextView, coordinator: ()) {
        view.discard()
    }
}

final class RemoteTextView: UITextView, UITextViewDelegate {
    var deliver: ((KeyboardInput) -> Void)?
    var close: (() -> Void)?
    private var pending = false
    private var clearing = false
    private let hint = UILabel()
    private var prompt = "输入到 Mac 当前焦点"

    func useOfflinePrompt() {
        prompt = "输入到离线便签"
        accessibilityLabel = prompt
        hint.text = prompt
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        accessibilityIdentifier = "remoteEditor"
        accessibilityLabel = "输入到 Mac 当前焦点"
        backgroundColor = .clear
        font = .systemFont(ofSize: 16)
        textColor = .white
        tintColor = .systemMint
        keyboardAppearance = .dark
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        textContentType = nil
        returnKeyType = .default
        enablesReturnKeyAutomatically = false
        textContainerInset = UIEdgeInsets(top: 9, left: 5, bottom: 7, right: 5)
        isScrollEnabled = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.font = .systemFont(ofSize: 14)
        hint.textColor = .white.withAlphaComponent(0.65)
        hint.text = prompt
        hint.isUserInteractionEnabled = false
        hint.isAccessibilityElement = false
        addSubview(hint)
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError("Use the programmatic initializer") }

    override func layoutSubviews() {
        super.layoutSubviews()
        hint.frame = bounds.insetBy(dx: 10, dy: 0)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.deliver != nil else { return }
            self.becomeFirstResponder()
        }
    }

    private var accepting: Bool {
        deliver != nil && isFirstResponder && window?.windowScene?.activationState == .foregroundActive
    }

    private func scheduleCommit() {
        guard !clearing, deliver != nil else { return }
        hint.isHidden = textStorage.length > 0
        guard !pending else { return }
        pending = true
        // UIKit may update markedTextRange after the change notification.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pending else { return }
            self.pending = false
            self.commitIfReady()
        }
    }

    func commitIfReady() {
        guard accepting, !clearing, markedTextRange == nil, textStorage.length > 0 else { return }
        let events = KeyboardInput.committed(textStorage.string)
        clearing = true
        text = ""
        undoManager?.removeAllActions(withTarget: self)
        clearing = false
        hint.isHidden = false
        hint.text = events == nil ? "请分段输入单行文字" : prompt
        guard let events else { return }
        for event in events { deliver?(event) }
    }

    func textViewDidChange(_ textView: UITextView) { scheduleCommit() }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        scheduleCommit()
    }

    override func unmarkText() {
        super.unmarkText()
        scheduleCommit()
    }

    override func insertText(_ text: String) {
        if (text == "\n" || text == "\r") && markedTextRange == nil {
            guard accepting else { return }
            commitIfReady()
            deliver?(.enter)
            return
        }
        // UIKeyInput.insertText is a completed insertion. Drain it in this
        // call so an immediately following edit cannot race the text view's
        // deferred selection update. Composition goes through setMarkedText.
        super.insertText(text)
        commitIfReady()
        scheduleCommit()
    }

    // The actual document lives on the Mac. UIKit suppresses the keyboard's
    // Delete key for an empty local buffer even when a remote edit is possible.
    override var hasText: Bool { super.hasText || deliver != nil }

    override func deleteBackward() {
        if markedTextRange == nil && textStorage.length == 0 {
            if accepting { deliver?(.backspace) }
            return
        }
        super.deleteBackward()
        scheduleCommit()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        let finish = close
        discard()
        if let finish { DispatchQueue.main.async { finish() } }
    }

    func discard() {
        deliver = nil
        close = nil
        delegate = nil
        pending = false
        if isFirstResponder { resignFirstResponder() }
        text = ""
        undoManager?.removeAllActions(withTarget: self)
    }
}
