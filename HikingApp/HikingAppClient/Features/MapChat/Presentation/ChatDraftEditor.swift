import Combine
import AVFoundation
@preconcurrency import Speech
import SwiftUI
import UIKit

struct ChatDraftEditor: View {
    let voice: Bool
    @Binding var draft: String
    private let selection: NSRange?
    private let onSelection: (NSRange) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var speech = ChatSpeechDraft()
    @StateObject private var writing = ChatDraftWriting()
    @State private var cancelRecording = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(voice: Bool, draft: Binding<String>, selection: NSRange? = nil, onSelection: @escaping (NSRange) -> Void = { _ in }) {
        self.voice = voice
        self._draft = draft
        self.selection = selection
        self.onSelection = onSelection
    }

    var body: some View {
        NavigationStack {
            Group {
                if voice {
                    speechPanel
                } else {
                    VStack(spacing: 0) {
                        ChatDraftTextView(draft: $draft, initialRange: selection, writing: writing)
                        Divider()
                        HStack {
                            Button { writing.view?.insertText("• ") } label: {
                                Image(systemName: "list.bullet").frame(width: 44, height: 44)
                            }.accessibilityLabel(L10n.ui("插入项目符号"))
                            Spacer()
                            let lines = draft.components(separatedBy: .newlines).count
                            Text(L10n.ui("{1}/8 行　{2}/500", "\(lines)", "\(draft.count)"))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(lines > 8 || draft.count > 500 ? Color.red : Color.secondary)
                        }
                        .padding(.horizontal)
                    }
                }
            }
            .navigationTitle(voice ? L10n.ui("语音转文字") : L10n.ui("编辑消息"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(voice ? L10n.ui("取消") : L10n.ui("收起")) {
                        if let view = writing.view {
                            view.unmarkText()
                            draft = view.text
                            onSelection(view.selectedRange)
                        }
                        speech.cancel()
                        dismiss()
                    }
                }
                if !voice {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { writing.view?.undoManager?.undo() } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }.disabled(!writing.undoable).accessibilityLabel(L10n.ui("撤销"))
                        Button { writing.view?.undoManager?.redo() } label: {
                            Image(systemName: "arrow.uturn.forward")
                        }.disabled(!writing.redoable).accessibilityLabel(L10n.ui("重做"))
                    }
                }
            }
        }
        .interactiveDismissDisabled(!voice || speech.recording)
        .presentationDragIndicator(voice ? .visible : .hidden)
        .presentationDetents(voice ? [.medium, .large] : [.large])
        .preferredColorScheme(speech.recording ? .dark : nil)
        .onAppear { if voice { speech.refreshPermissions() } }
        .onDisappear { speech.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, voice { speech.refreshPermissions() }
            if phase != .active, speech.recording || speech.finalizing { cancelRecording = false; speech.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            if speech.recording || speech.finalizing { speech.cancel() }
        }
    }

    private var speechPanel: some View {
        VStack(spacing: 18) {
            if speech.hasResult {
                Label(L10n.ui("识别结果"), systemImage: "waveform")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $speech.transcript)
                    .font(.title3)
                    .frame(minHeight: 74)
                    .accessibilityLabel(L10n.ui("校对文字"))
                HStack {
                    Button(L10n.ui("重新录音")) { speech.cancel() }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button(L10n.ui("转入输入框")) {
                        let result = Self.replacingSelection(in: draft, range: selection, with: speech.transcript)
                        draft = result.0
                        onSelection(result.1)
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                    .disabled(speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.controlSize(.large)
            } else {
                Spacer(minLength: 0)
                if speech.recording {
                    Text(String(format: "%02d:%02d", speech.seconds / 60, speech.seconds % 60)).font(.title.monospacedDigit())
                    HStack(spacing: 4) {
                        ForEach(speech.levels.indices, id: \.self) { index in
                            Capsule().fill(cancelRecording ? Color.red : Color.green)
                                .frame(width: 3, height: 3 + 46 * speech.levels[index])
                        }
                    }
                    .frame(height: 52).accessibilityHidden(true)
                } else {
                    Text(speech.errorMessage ?? L10n.ui("使用麦克风在本机识别普通话，最多 60 秒。音频不上传，校对后可转入输入框。"))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    if speech.needsSettings {
                        Button(L10n.ui("前往设置")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                }
                if speech.finalizing || speech.authorizing {
                    ProgressView(speech.finalizing ? L10n.ui("正在识别") : L10n.ui("检查权限"))
                } else if !speech.ready {
                    Button(speech.errorMessage == nil ? L10n.ui("允许语音输入") : L10n.ui("重试")) {
                        Task { await speech.authorize() }
                    }.buttonStyle(.borderedProminent)
                } else {
                    Text(voiceOver ? L10n.ui("轻点开始，再次轻点结束") : (cancelRecording ? L10n.ui("松开取消") : L10n.ui("向上滑动取消")))
                        .font(.footnote).foregroundStyle(.secondary)
                    VStack(spacing: 8) {
                        Image(systemName: "mic.fill").font(.title)
                        Text(speech.recording ? L10n.ui("松开转文字") : L10n.ui("按住说话")).font(.footnote)
                    }
                    .foregroundStyle(.white)
                    .frame(width: 114, height: 114)
                    .background(cancelRecording ? Color.red : Color.green, in: Circle())
                    .contentShape(Circle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { event in
                        guard !voiceOver else { return }
                        if !speech.recording { speech.start() }
                        cancelRecording = event.translation.height < -60
                        speech.cancelOnRelease = cancelRecording
                    }.onEnded { _ in
                        if cancelRecording { speech.cancel() } else { speech.stop() }
                        cancelRecording = false
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(speech.recording ? L10n.ui("结束录音") : L10n.ui("开始录音"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { if speech.recording { speech.stop() } else { speech.start() } }
                    .accessibilityAction(named: L10n.ui("取消录音")) { speech.cancel() }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    static func replacingSelection(in draft: String, range: NSRange?, with insertion: String) -> (String, NSRange) {
        var output = draft
        let selection = range.flatMap { Range($0, in: draft) } ?? draft.endIndex..<draft.endIndex
        let end = draft[..<selection.lowerBound].utf16.count + insertion.utf16.count
        output.replaceSubrange(selection, with: insertion)
        return (output, NSRange(location: end, length: 0))
    }
}

@MainActor
private final class ChatDraftWriting: ObservableObject {
    weak var view: UITextView?
    @Published var undoable = false
    @Published var redoable = false
}

private struct ChatDraftTextView: UIViewRepresentable {
    @Binding var draft: String
    let initialRange: NSRange?
    let writing: ChatDraftWriting

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 16, right: 14)
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.keyboardDismissMode = .interactive
        textView.text = draft
        if let initialRange, Range(initialRange, in: draft) != nil {
            textView.selectedRange = initialRange
        } else {
            textView.selectedRange = NSRange(location: draft.utf16.count, length: 0)
        }
        textView.delegate = context.coordinator
        writing.view = textView
        Task { @MainActor [weak textView] in
            guard let textView else { return }
            textView.becomeFirstResponder()
            textView.scrollRangeToVisible(textView.selectedRange)
        }
        return textView
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.owner = self
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: ChatDraftTextView
        init(owner: ChatDraftTextView) { self.owner = owner }
        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            owner.draft = textView.text
            Task { @MainActor [weak self, weak textView] in
                self?.owner.writing.undoable = textView?.undoManager?.canUndo == true
                self?.owner.writing.redoable = textView?.undoManager?.canRedo == true
            }
        }
    }
}

/// The speech task receives buffers directly. No URL-backed recording or network fallback.
@MainActor
private final class ChatSpeechDraft: ObservableObject {
    @Published var transcript = ""
    @Published private(set) var ready = false
    @Published private(set) var recording = false
    @Published private(set) var finalizing = false
    @Published private(set) var authorizing = false
    @Published private(set) var hasResult = false
    @Published private(set) var seconds = 0
    @Published private(set) var levels = [CGFloat](repeating: 0, count: 30)
    @Published private(set) var errorMessage: String?
    @Published private(set) var needsSettings = false

    var cancelOnRelease = false

    func refreshPermissions() {
        guard !recording, !authorizing, !finalizing else { return }
        ready = AVAudioApplication.shared.recordPermission == .granted &&
            SFSpeechRecognizer.authorizationStatus() == .authorized &&
            recognizer?.supportsOnDeviceRecognition == true
        if ready { needsSettings = false; errorMessage = nil }
    }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: L10n.usesChinese ? "zh-CN" : "en-US"))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var deadline: Task<Void, Never>?
    private var generation = UUID()
    private var savedAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func authorize() async {
        guard !authorizing else { return }
        authorizing = true
        defer { authorizing = false }
        needsSettings = false
        let token = generation
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard token == generation else { return }
        let granted = microphone ? await Self.speechPermission() : false
        guard token == generation else { return }
        guard granted else {
            needsSettings = true
            errorMessage = L10n.ui("未获麦克风或语音识别权限，可以继续使用文字输入。")
            return
        }
        guard recognizer?.supportsOnDeviceRecognition == true else {
            errorMessage = L10n.ui("此设备暂无本机普通话识别能力，请改用文字输入。")
            return
        }
        errorMessage = nil
        ready = true
    }

    nonisolated private static func speechPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    func start() {
        guard ready, !recording, !finalizing, UIApplication.shared.applicationState == .active else { return }
        guard let recognizer, recognizer.supportsOnDeviceRecognition,
              SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVAudioApplication.shared.recordPermission == .granted else {
            ready = false
            errorMessage = L10n.ui("本机语音识别暂不可用，请检查权限或改用文字输入。")
            return
        }
        cancel()
        let token = generation
        do {
            let audio = AVAudioSession.sharedInstance()
            savedAudio = (audio.category, audio.mode, audio.categoryOptions)
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                fail(L10n.ui("麦克风不可用，请检查音频设备。"))
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            self.request = request
            recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
                let text = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token else { return }
                    if self.cancelOnRelease {
                        self.cancel()
                        return
                    }
                    if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.cancel()
                        self.transcript = text
                        self.hasResult = true
                    } else if failed || text != nil {
                        self.fail(L10n.ui("未能识别，请重录或改用文字输入。"))
                    }
                }
            }
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable [weak self] buffer, _ in
                request.append(buffer)
                guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
                var power: Float = 0
                for index in 0..<Int(buffer.frameLength) { power += samples[index] * samples[index] }
                let value = CGFloat(min(1, sqrt(power / Float(buffer.frameLength)) * 12))
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.recording else { return }
                    self.levels.removeFirst()
                    self.levels.append(value)
                }
            }
            self.engine = engine
            engine.prepare()
            try engine.start()
            recording = true
            deadline = Task { @MainActor [weak self] in
                for elapsed in 1...60 {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard self?.generation == token else { return }
                    self?.seconds = elapsed
                }
                self?.stop()
            }
        } catch {
            fail(L10n.ui("麦克风启动失败，请重试。"))
        }
    }

    func stop() {
        guard recording else { return }
        if cancelOnRelease { cancel(); return }
        finalizing = true
        stopInput()
        request?.endAudio()
        let token = generation
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard self?.generation == token else { return }
            self?.fail(L10n.ui("识别超时，请重录或改用文字输入。"))
        }
    }

    private func stopInput() {
        deadline?.cancel()
        deadline = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        recording = false
        if let savedAudio {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(savedAudio.0, mode: savedAudio.1, options: savedAudio.2)
            self.savedAudio = nil
        }
    }

    func cancel() {
        generation = UUID()
        cancelOnRelease = false
        stopInput()
        recognition?.cancel()
        request = nil
        recognition = nil
        finalizing = false
        seconds = 0
        levels = [CGFloat](repeating: 0, count: 30)
        transcript = ""
        hasResult = false
        errorMessage = nil
    }

    private func fail(_ message: String) {
        cancel()
        ready = false
        errorMessage = message
    }
}
