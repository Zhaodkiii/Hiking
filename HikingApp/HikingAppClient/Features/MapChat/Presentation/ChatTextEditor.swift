import SwiftUI
import UIKit

/// Carries an NSRange only within the lifetime of a given composer.
/// The editor delegate updates the range without invalidating SwiftUI on each selection change.
@MainActor
final class ChatDraftSelection {
    var range: NSRange?
    var pending: NSRange?
    func restore(_ newValue: NSRange) {
        range = newValue
        pending = newValue
    }
}

/// Both input modes use the same first responder, selection and undo context.
struct ChatTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let placeholder: String
    let canSubmit: Bool
    var selection: ChatDraftSelection?
    var accountID: Int64?
    var onTool: ((String) -> Void)?
    var canSchedule = false
    let submit: () -> Bool

    func makeUIView(context: Context) -> ChatInputBar { ChatInputBar() }

    func updateUIView(_ bar: ChatInputBar, context: Context) {
        bar.feedback = context.environment.appFeedback
        bar.onEdit = { text = $0 }
        bar.onFocus = { focused = $0 }
        bar.onSubmit = submit
        bar.selection = selection
        bar.onTool = onTool
        bar.accountID = accountID
        bar.canSchedule = canSchedule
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
        command.discoverabilityTitle = L10n.ui("发送")
        command.wantsPriorityOverSystemBehavior = true
        return [command]
    }
    @objc private func sendCommand() { send?() }
}

final class ChatInputBar: UIView, UITextViewDelegate {
    var feedback = AppFeedback()
    private let editor = ChatTextView()
    private let prompt = UILabel()
    private let mode = UIButton(type: .system)
    private let send = UIButton(type: .custom)
    private let expand = UIButton(type: .system)
    private let microphone = UIButton(type: .system)
    private let search = UISearchTextField()
    private let finishSearch = UIButton(type: .system)
    private let matches = ChatEmojiMatches()
    private var searching = false
    private var savedRange: NSRange?
    private var activeEmojiPanel: ChatEmojiKeyboard?
    private var lastSubmission = Date.distantPast
    var onTool: ((String) -> Void)?
    var accountID: Int64?
    var canSchedule = false
    weak var selection: ChatDraftSelection?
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
        editor.accessibilityLabel = L10n.ui("发消息")
        editor.accessibilityHint = L10n.ui("回车换行，点发送或按 Command 加回车发送")
        editor.send = { [weak self] in self?.sendTapped() }
        prompt.font = editor.font
        prompt.adjustsFontForContentSizeCategory = true
        prompt.textColor = .placeholderText
        prompt.isAccessibilityElement = false
        mode.tintColor = .label
        mode.addTarget(self, action: #selector(toggleInput), for: .touchUpInside)
        updateMode()
        send.accessibilityLabel = L10n.ui("发送")
        send.accessibilityIdentifier = "chat.send"
        send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        let config = UIImage.SymbolConfiguration(pointSize: 30, weight: .regular)
        send.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: config), for: .normal)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(schedule(_:)))
        hold.cancelsTouchesInView = true
        send.addGestureRecognizer(hold)
        microphone.accessibilityIdentifier = "chat.speech"
        microphone.accessibilityLabel = L10n.ui("语音转文字")
        microphone.setImage(UIImage(systemName: "mic", withConfiguration: UIImage.SymbolConfiguration(pointSize: 21)), for: .normal)
        microphone.tintColor = .label
        microphone.addAction(UIAction { [weak self] _ in
            // Send and microphone share a hit area. A double tap on Send must not open a sheet.
            guard let self, Date().timeIntervalSince(lastSubmission) > 0.32 else { return }
            presentTool("语音转文字")
        }, for: .touchUpInside)
        expand.accessibilityIdentifier = "chat.expand"
        expand.accessibilityLabel = L10n.ui("展开编辑")
        expand.setImage(UIImage(systemName: "arrow.up.right.and.arrow.down.left"), for: .normal)
        expand.tintColor = .secondaryLabel
        expand.addAction(UIAction { [weak self] _ in self?.presentTool("展开编辑") }, for: .touchUpInside)
        search.placeholder = L10n.ui("搜索表情")
        search.returnKeyType = .search
        search.inputAccessoryView = matches
        search.accessibilityIdentifier = "chat.emoji.search"
        search.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        search.addTarget(self, action: #selector(searchEnded), for: .editingDidEnd)
        finishSearch.setTitle(L10n.ui("取消"), for: .normal)
        finishSearch.addAction(UIAction { [weak self] _ in self?.endSearch(nil) }, for: .touchUpInside)
        matches.onPick = { [weak self] symbol in self?.endSearch(symbol) }
        for child in [editor, prompt, mode, send, microphone, expand, search, finishSearch] { addSubview(child) }
        updateButtons()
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
        if let range = selection?.pending {
            selection?.pending = nil
            if Range(range, in: draft) != nil, editor.markedTextRange == nil {
                editor.selectedRange = range
            }
        }
        updateButtons()
        if requestedFocus != focus {
            requestedFocus = focus
            // Defer focus requests originating in a SwiftUI reply/mention action.
            Task { @MainActor [weak self] in
                guard let self, requestedFocus == focus, window != nil else { return }
                if focus { editor.becomeFirstResponder() }
                else {
                    if searching { search.resignFirstResponder() }
                    editor.resignFirstResponder()
                }
            }
        }
    }

    private func updateButtons() {
        let voice = !editor.hasText && onTool != nil
        microphone.isHidden = !voice || searching
        microphone.isEnabled = enabled
        send.isHidden = voice || searching
        search.isHidden = !searching
        finishSearch.isHidden = !searching
        editor.isHidden = searching
        mode.isHidden = searching
        prompt.isHidden = editor.hasText || searching
        send.accessibilityCustomActions = canSchedule ? [
            UIAccessibilityCustomAction(name: L10n.ui("定时发送")) { [weak self] _ in
                self?.presentTool("定时发送")
                return true
            }
        ] : nil
        send.isEnabled = enabled && !editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        send.tintColor = send.isEnabled ? .systemBlue : .tertiaryLabel
        setNeedsLayout()
    }

    private func presentTool(_ name: String) {
        guard editor.markedTextRange == nil else {
            feedback.warning(L10n.ui("请先完成选词"), source: "chat.composer")
            return
        }
        selection?.range = editor.selectedRange
        onTool?(name)
    }

    @objc private func schedule(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, send.isEnabled else { return }
        send.cancelTracking(with: nil)
        guard canSchedule else {
            feedback.warning(L10n.ui("当前消息不支持定时发送"), source: "chat.composer")
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        presentTool("定时发送")
    }

    private func beginSearch() {
        savedRange = editor.selectedRange
        searching = true
        search.text = nil
        searchChanged()
        // Transfer focus before hiding the old responder, otherwise UIKit can dismiss
        // the entire input window between the emoji panel and the search keyboard.
        search.isHidden = false
        guard search.becomeFirstResponder() else {
            searching = false
            search.isHidden = true
            return
        }
        updateButtons()
    }

    @objc private func searchChanged() {
        matches.display(ChatEmojiIndex.filter(search.text ?? ""))
    }

    @objc private func searchEnded() {
        guard searching else { return }
        searching = false
        editor.inputView = nil
        requestedFocus = false
        updateMode()
        updateButtons()
        onFocus?(false)
    }

    private func endSearch(_ symbol: String?) {
        guard searching else { return }
        searching = false
        editor.isHidden = false
        editor.becomeFirstResponder()
        updateButtons()
        if let range = savedRange, Range(range, in: editor.text) != nil { editor.selectedRange = range }
        if let symbol {
            activeEmojiPanel?.remember(symbol)
            editor.insertText(symbol)
        }
        savedRange = nil
    }

    private func updateMode() {
        let emoji = editor.inputView != nil
        mode.accessibilityLabel = emoji ? L10n.ui("键盘") : L10n.ui("表情")
        mode.accessibilityIdentifier = emoji ? "chat.keyboard" : "chat.emoji"
        mode.setImage(UIImage(systemName: emoji ? "keyboard" : "face.smiling",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)), for: .normal)
    }

    @objc private func sendTapped() {
        guard send.isEnabled else { return }
        guard editor.markedTextRange == nil else {
            feedback.warning(L10n.ui("请先完成选词"), source: "chat.composer")
            return
        }
        if onSubmit?() == true {
            lastSubmission = Date()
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
            let panel: ChatEmojiKeyboard
            if let existing = activeEmojiPanel, existing.canReuse(height: height, accountID: accountID) {
                panel = existing
                panel.refreshRecentsIfNeeded()
            } else {
                panel = ChatEmojiKeyboard(width: width, height: height, accountID: accountID)
                activeEmojiPanel = panel
            }
            panel.search = { [weak self] in self?.beginSearch() }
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

    func textViewDidChangeSelection(_ textView: UITextView) {
        if textView.markedTextRange == nil, !searching { selection?.range = textView.selectedRange }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        guard !searching else { return }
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
        microphone.frame = send.frame
        expand.frame = CGRect(x: bounds.width - 46, y: 0, width: 44, height: 44)
        expand.isHidden = searching || onTool == nil || bounds.height < (lineHeight * 3.5 + 22)
        search.frame = CGRect(x: 8, y: bounds.height - 41, width: max(0, bounds.width - 70), height: 36)
        finishSearch.frame = CGRect(x: bounds.width - 60, y: bounds.height - 45, width: 58, height: 44)
    }
}

enum ChatEmojiIndex {
    static let outdoor = [
        ("🥾","徒步 登山鞋 hiking"), ("🏕️","露营 帐篷 山 camp"), ("⛰️","山 山峰 mountain"), ("🎒","背包"), ("🧭","指南针 方向"),
        ("🌄","山 日出"), ("🏔️","雪山"), ("🌋","火山"), ("⛺️","露营 帐篷"), ("🗻","富士山"), ("🌳","树"),
        ("🌲","松树"), ("🌱","发芽"), ("☀️","太阳 晴天"), ("🌧️","雨天"), ("❄️","下雪"), ("🌈","彩虹"), ("⛅️","多云"),
        ("🌻","花"), ("🍃","叶子"), ("🧗","攀岩 登山"), ("🚴","骑车"), ("🚶","走路 徒步"), ("🚣","划船"),
        ("🐿️","松鼠"), ("🦌","鹿"), ("🦊","狐狸"), ("🐻","熊"), ("🐰","兔子"), ("📷","拍照 相机"), ("🔭","望远镜")
    ]
    static let faces = [
        ("😀","笑脸"), ("😂","笑哭"), ("😍","喜爱"), ("👍","赞 好"), ("❤️","爱 心"), ("🙏","感谢 谢谢"),
        ("💪","加油"), ("😊","微笑"), ("🤝","握手"), ("🎉","庆祝"), ("👏","鼓掌"), ("👌","好的 ok"), ("👋","再见"),
        ("🥳","庆祝"), ("🥶","冷"), ("😅","汗"), ("😮","惊讶"), ("🤔","思考"), ("🙌","举手"), ("🫶","爱心"),
        ("🔥","火"), ("😁","开心"), ("🤣","大笑"), ("🥰","喜爱"), ("👨‍👩‍👧‍👦","家庭 家人"), ("👍🏽","赞")
    ]
    static func filter(_ query: String) -> [String] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (outdoor + faces).filter {
            keyword.isEmpty || $0.0 == keyword || $0.1.localizedCaseInsensitiveContains(keyword) || L10n.ui($0.1).localizedCaseInsensitiveContains(keyword)
        }.map { $0.0 }
    }
}

private final class ChatEmojiMatches: UIInputView {
    var onPick: ((String) -> Void)?
    private let scroll = UIScrollView()
    private let empty = UILabel()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 54), inputViewStyle: .keyboard)
        autoresizingMask = .flexibleWidth
        empty.text = L10n.ui("未找到表情")
        empty.textAlignment = .center
        empty.textColor = .secondaryLabel
        scroll.scrollsToTop = false
        addSubview(scroll)
        addSubview(empty)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds.inset(by: safeAreaInsets)
        empty.frame = scroll.frame
    }

    func display(_ symbols: [String]) {
        scroll.subviews.compactMap { $0 as? UIButton }.forEach { $0.removeFromSuperview() }
        empty.isHidden = !symbols.isEmpty
        scroll.setContentOffset(.zero, animated: false)
        for (index, symbol) in symbols.enumerated() {
            let button = UIButton(type: .system)
            button.frame = CGRect(x: 8 + index * 52, y: 2, width: 52, height: 50)
            button.setTitle(symbol, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 30)
            button.addAction(UIAction { [weak self] _ in self?.onPick?(symbol) }, for: .touchUpInside)
            scroll.addSubview(button)
        }
        scroll.contentSize = CGSize(width: symbols.count * 52 + 16, height: 54)
    }
}

/// UIKit replaces the keyboard inside the existing input window. The composer never moves
/// into a separate accessory view, even when a search field takes temporary focus.
final class ChatEmojiKeyboard: UIInputView {
    var insert: ((String) -> Void)?
    var delete: (() -> Void)?
    var keyboard: (() -> Void)?
    var search: (() -> Void)?
    private let preferredHeight: CGFloat
    private let accountID: Int64?
    private let scroll = UIScrollView()
    private let searchButton = UIButton(type: .system)
    private let erase = UIButton(type: .system)
    private let abc = UIButton(type: .system)
    private let sections = UISegmentedControl(items: ["最近", "表情", "户外"])
    private var keys: [UIButton] = []
    private var recent: [String] = []
    private var recentsChanged = false

    func canReuse(height: CGFloat, accountID: Int64?) -> Bool {
        self.accountID == accountID && abs(height - preferredHeight) < 0.5
    }

    func refreshRecentsIfNeeded() {
        guard sections.selectedSegmentIndex == 0, recentsChanged else { return }
        showSection()
    }
    private var storageKey: String? { accountID.map { "hiking.chat.emoji.\($0)" } }

    init(width: CGFloat, height: CGFloat, accountID: Int64? = nil) {
        self.accountID = accountID
        preferredHeight = height
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        accessibilityIdentifier = "chat.emojiPanel"
        scroll.scrollsToTop = false
        addSubview(scroll)
        searchButton.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        searchButton.setTitle(L10n.ui(" 搜索表情"), for: .normal)
        searchButton.contentHorizontalAlignment = .leading
        searchButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        searchButton.tintColor = .secondaryLabel
        searchButton.backgroundColor = .tertiarySystemFill
        searchButton.layer.cornerRadius = 14
        searchButton.addAction(UIAction { [weak self] _ in self?.search?() }, for: .touchUpInside)
        addSubview(searchButton)
        sections.selectedSegmentIndex = 0
        sections.addTarget(self, action: #selector(showSection), for: .valueChanged)
        addSubview(sections)
        if let storageKey { recent = UserDefaults.standard.stringArray(forKey: storageKey) ?? [] }
        showSection()
        abc.setImage(UIImage(systemName: "keyboard"), for: .normal)
        abc.accessibilityLabel = L10n.ui("切换到键盘")
        abc.addAction(UIAction { [weak self] _ in self?.keyboard?() }, for: .touchUpInside)
        erase.setImage(UIImage(systemName: "delete.left"), for: .normal)
        erase.accessibilityLabel = L10n.ui("删除")
        erase.addAction(UIAction { [weak self] _ in self?.delete?() }, for: .touchUpInside)
        for key in [abc, erase] {
            key.tintColor = .label
            addSubview(key)
        }
    }

    func remember(_ symbol: String) {
        recent.removeAll { $0 == symbol }
        recent.insert(symbol, at: 0)
        recentsChanged = true
        recent = Array(recent.prefix(32))
        if let storageKey { UserDefaults.standard.set(recent, forKey: storageKey) }
    }

    @objc private func showSection() {
        let symbols: [String]
        switch sections.selectedSegmentIndex {
        case 1: symbols = ChatEmojiIndex.faces.map { $0.0 }
        case 2: symbols = ChatEmojiIndex.outdoor.map { $0.0 }
        default:
            recentsChanged = false
            let defaults = ["😀","😂","😍","👍","❤️","⛰️","⛺️","☀️","🌲","🥾","🎒","🧭","📷","🦌","👏","💪","🙏","👨‍👩‍👧‍👦","🤔","🥳","🌄","🌈","👌","🔥","❄️","🥶","😊","🏕️"]
            symbols = recent + defaults.filter { !recent.contains($0) }
        }
        keys.forEach { $0.removeFromSuperview() }
        keys.removeAll()
        for symbol in symbols {
            let key = UIButton(type: .system)
            key.setTitle(symbol, for: .normal)
            key.accessibilityIdentifier = "chat.emoji." + symbol
            key.titleLabel?.font = .systemFont(ofSize: 29)
            key.addAction(UIAction { [weak self] _ in
                self?.remember(symbol)
                self?.insert?(symbol)
            }, for: .touchUpInside)
            keys.append(key)
            scroll.addSubview(key)
        }
        scroll.contentOffset = .zero
        setNeedsLayout()
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: preferredHeight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let safe = bounds.inset(by: safeAreaInsets)
        let width = min(608, max(1, safe.width - 16))
        let x = safe.midX - width / 2
        searchButton.frame = CGRect(x: x + 8, y: safe.minY + 4, width: max(0, width - 16), height: 44)
        scroll.frame = CGRect(x: x, y: safe.minY + 49, width: width, height: max(0, safe.height - 100))
        let columns = max(1, min(10, Int(width / 46)))
        let cell = width / CGFloat(columns)
        let rows = CGFloat(max(1, (keys.count + columns - 1) / columns))
        let height = max(44, scroll.bounds.height / rows)
        for (index, button) in keys.enumerated() {
            button.frame = CGRect(x: CGFloat(index % columns) * cell, y: CGFloat(index / columns) * height,
                                  width: cell, height: height)
        }
        scroll.contentSize = CGSize(width: width, height: height * rows)
        abc.frame = CGRect(x: x, y: safe.maxY - 49, width: 48, height: 44)
        sections.frame = CGRect(x: x + 54, y: safe.maxY - 44, width: max(0, width - 108), height: 34)
        erase.frame = CGRect(x: x + width - 48, y: safe.maxY - 49, width: 48, height: 44)
    }
}
