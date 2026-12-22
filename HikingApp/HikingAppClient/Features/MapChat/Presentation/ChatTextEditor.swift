import SwiftUI
import UIKit

/// Both input modes use the same first responder, selection and undo context.
struct ChatTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let canSubmit: Bool
    let submit: () -> Bool

    func makeUIView(context: Context) -> ChatInputBar { ChatInputBar() }

    func updateUIView(_ bar: ChatInputBar, context: Context) {
        bar.onEdit = { text = $0 }
        bar.onFocus = { focused = $0 }
        bar.onSubmit = submit
        bar.update(draft: text, prompt: placeholder, enabled: canSubmit, focus: focused)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ChatInputBar, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }
}

private final class ChatTextView: UITextView {
    var send: (() -> Void)?
    override var keyCommands: [UIKeyCommand]? {
        let command = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendCommand))
        command.discoverabilityTitle = "发送"
        command.wantsPriorityOverSystemBehavior = true
        return [command]
    }
    @objc private func sendCommand() { send?() }
}

final class ChatInputBar: UIView, UITextViewDelegate {
    private let editor = ChatTextView()
    private let prompt = UILabel()
    private let mode = UIButton(type: .system)
    private let send = UIButton(type: .custom)
    private var keyboardHeight: CGFloat?
    private var keyboardWidth: CGFloat?
    private var enabled = false
    private var requestedFocus = false
    var onEdit: ((String) -> Void)?
    var onFocus: ((Bool) -> Void)?
    var onSubmit: (() -> Bool)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 23
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor
        editor.delegate = self
        editor.backgroundColor = .clear
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainer.lineFragmentPadding = 0
        editor.textContainerInset = UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0)
        editor.contentInsetAdjustmentBehavior = .never
        editor.scrollsToTop = false
        editor.showsVerticalScrollIndicator = false
        editor.accessibilityIdentifier = "chat.composer"
        editor.accessibilityLabel = "发消息"
        editor.accessibilityHint = "回车换行，点发送或按 Command 加回车发送"
        editor.send = { [weak self] in self?.sendTapped() }
        prompt.font = editor.font
        prompt.adjustsFontForContentSizeCategory = true
        prompt.textColor = .placeholderText
        prompt.isAccessibilityElement = false
        mode.tintColor = .label
        mode.addTarget(self, action: #selector(toggleInput), for: .touchUpInside)
        updateMode()
        send.accessibilityLabel = "发送"
        send.accessibilityIdentifier = "chat.send"
        send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        let config = UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        send.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: config), for: .normal)
        for child in [editor, prompt, mode, send] { addSubview(child) }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrame(_:)),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func keyboardFrame(_ note: Notification) {
        guard editor.isFirstResponder, editor.inputView == nil, let window,
              let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let rect = window.convert(end, from: window.screen.coordinateSpace).intersection(window.bounds)
        guard rect.width >= window.bounds.width * 0.9, rect.height > 130 else { return }
        keyboardHeight = rect.height
        keyboardWidth = window.bounds.width
    }

    func update(draft: String, prompt: String, enabled: Bool, focus: Bool) {
        self.prompt.text = prompt
        self.enabled = enabled
        if editor.markedTextRange == nil, editor.text != draft {
            editor.text = draft
            editor.selectedRange = NSRange(location: draft.utf16.count, length: 0)
            invalidateIntrinsicContentSize()
        }
        updateButtons()
        if requestedFocus != focus {
            requestedFocus = focus
            // Defer focus requests originating in a SwiftUI reply/mention action.
            Task { @MainActor [weak self] in
                guard let self, requestedFocus == focus, window != nil else { return }
                if focus { editor.becomeFirstResponder() }
                else { editor.resignFirstResponder() }
            }
        }
    }

    private func updateButtons() {
        prompt.isHidden = editor.hasText
        send.isEnabled = enabled && !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        send.tintColor = send.isEnabled ? .systemBlue : .tertiaryLabel
        setNeedsLayout()
    }

    private func updateMode() {
        let emoji = editor.inputView != nil
        mode.accessibilityLabel = emoji ? "键盘" : "表情"
        mode.accessibilityIdentifier = emoji ? "chat.keyboard" : "chat.emoji"
        mode.setImage(UIImage(systemName: emoji ? "keyboard" : "face.smiling",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)), for: .normal)
    }

    @objc private func sendTapped() {
        guard send.isEnabled else { return }
        guard editor.markedTextRange == nil else {
            UIAccessibility.post(notification: .announcement, argument: "请先完成选词")
            return
        }
        if onSubmit?() == true {
            // A subsequent key event can arrive before the next SwiftUI pass.
            editor.text = ""
            editor.undoManager?.removeAllActions()
            updateButtons()
            invalidateIntrinsicContentSize()
        }
    }

    @objc private func toggleInput() {
        if editor.inputView != nil {
            editor.inputView = nil
        } else {
            editor.unmarkText()
            let width = window?.bounds.width ?? bounds.width
            let height = (keyboardWidth == width ? keyboardHeight : nil) ?? (width > 600 ? 240 : 300)
            let panel = ChatEmojiKeyboard(width: width, height: height)
            panel.insert = { [weak editor] value in editor?.insertText(value) }
            panel.delete = { [weak editor] in editor?.deleteBackward() }
            panel.keyboard = { [weak self] in self?.toggleInput() }
            editor.inputView = panel
        }
        updateMode()
        if editor.isFirstResponder { editor.reloadInputViews() }
        else { editor.becomeFirstResponder() }
    }

    func textViewDidChange(_ textView: UITextView) {
        updateButtons()
        invalidateIntrinsicContentSize()
        onEdit?(textView.text)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        requestedFocus = true
        onFocus?(true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        requestedFocus = false
        editor.inputView = nil
        updateMode()
        onFocus?(false)
    }

    private var lineHeight: CGFloat { ceil(editor.font?.lineHeight ?? 21) }

    func height(for width: CGFloat) -> CGFloat {
        let available = max(1, width - 106)
        let fitted = editor.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude)).height
        return max(46, min(ceil(fitted) + 2, lineHeight * 5 + 24))
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: bounds.width > 106 ? height(for: bounds.width) : 46)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(1, bounds.width - 106)
        editor.frame = CGRect(x: 16, y: 1, width: width, height: max(0, bounds.height - 2))
        prompt.frame = CGRect(x: 16, y: 12, width: width, height: lineHeight)
        mode.frame = CGRect(x: bounds.width - 90, y: bounds.height - 45, width: 44, height: 44)
        send.frame = CGRect(x: bounds.width - 46, y: bounds.height - 45, width: 44, height: 44)
    }
}

/// UIKit replaces the system keyboard inside its existing input window.
/// There is deliberately no second panel in the conversation's view hierarchy.
final class ChatEmojiKeyboard: UIInputView {
    var insert: ((String) -> Void)?
    var delete: (() -> Void)?
    var keyboard: (() -> Void)?
    private let preferredHeight: CGFloat
    private let scroll = UIScrollView()
    private let erase = UIButton(type: .system)
    private let abc = UIButton(type: .system)
    private var keys: [UIButton] = []

    init(width: CGFloat, height: CGFloat) {
        preferredHeight = height
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "chat.emojiPanel"
        scroll.scrollsToTop = false
        addSubview(scroll)
        for symbol in ["👍","❤️","🙏","🥾","🏕️","⛰️","🌄","🧭","☀️","🌧️","❄️","💪","😂","😊","🤝","🎉","👏","👌","👋","🥳","🥶","😅","😮","🤔"] {
            let key = UIButton(type: .system)
            key.setTitle(symbol, for: .normal)
            key.accessibilityIdentifier = "chat.emoji." + symbol
            key.titleLabel?.font = .systemFont(ofSize: 29)
            key.addAction(UIAction { [weak self] _ in self?.insert?(symbol) }, for: .touchUpInside)
            keys.append(key)
            scroll.addSubview(key)
        }
        abc.setImage(UIImage(systemName: "keyboard"), for: .normal)
        abc.accessibilityLabel = "切换到键盘"
        abc.addAction(UIAction { [weak self] _ in self?.keyboard?() }, for: .touchUpInside)
        erase.setImage(UIImage(systemName: "delete.left"), for: .normal)
        erase.accessibilityLabel = "删除"
        erase.addAction(UIAction { [weak self] _ in self?.delete?() }, for: .touchUpInside)
        for key in [abc, erase] {
            key.tintColor = .label
            key.backgroundColor = .secondarySystemBackground
            key.layer.cornerRadius = 12
            addSubview(key)
        }
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: preferredHeight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        let width = min(608, max(1, safe.width - 16))
        let x = safe.midX - width / 2
        scroll.frame = CGRect(x: x, y: safe.minY + 6, width: width, height: max(0, safe.height - 62))
        let columns = width >= 480 ? 8 : 6
        let cell = width / CGFloat(columns)
        let rows = CGFloat((keys.count + columns - 1) / columns)
        let height = max(44, scroll.bounds.height / rows)
        for (index, button) in keys.enumerated() {
            button.frame = CGRect(x: CGFloat(index % columns) * cell, y: CGFloat(index / columns) * height,
                                  width: cell, height: height)
        }
        scroll.contentSize = CGSize(width: width, height: height * rows)
        abc.frame = CGRect(x: x + 6, y: safe.maxY - 50, width: 60, height: 44)
        erase.frame = CGRect(x: x + width - 66, y: safe.maxY - 50, width: 60, height: 44)
    }
}
