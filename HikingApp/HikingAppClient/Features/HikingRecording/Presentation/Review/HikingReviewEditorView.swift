import SwiftUI

struct HikingReviewEditorView: View {
    let session: HikingRecordingSession
    let record: HikingSavedRecord
    let onClose: () -> Void
    let onSaved: () -> Void
    var initialPhotoSection = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var composingNotes = false
    @State private var review = HikingReview()
    @State private var baseline = HikingReview()
    @State private var lastDraft: HikingReview?
    @State private var isLoaded = false
    @State private var isClosing = false
    @State private var showExitOptions = false
    @State private var errorMessage: String?
    @State private var isImporting = false

    private let ink = Color(red: 0.09, green: 0.12, blue: 0.08)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isLoaded {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            ratingSection
                            if review.rating > 0 { reasonSection }
                            notesSection
                            VStack(alignment: .leading, spacing: 12) {
                                Text("照片").font(.headline)
                                HikingReviewPhotosView(session: session, record: record, review: $review,
                                                      isImporting: $isImporting,
                                                      onImport: persistDraft)
                            }.id("photos")
                            difficultySection
                            conditionsSection
                            accessSection
                        }
                        .padding(.horizontal, 22).padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .task {
                        if initialPhotoSection {
                            await Task.yield()
                            proxy.scrollTo("photos", anchor: .top)
                        }
                    }
                }
                saveButton
            } else {
                ContentUnavailableView {
                    Label("评价尚未载入", systemImage: "doc.text")
                } actions: {
                    Button("重新载入", action: load)
                }
            }
        }
        .background(.white)
        .foregroundStyle(ink)
        .preferredColorScheme(.light)
        .interactiveDismissDisabled()
        .onAppear { if !isLoaded { load() } }
        .task(id: review) {
            guard isLoaded, !isClosing else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            persistDraft()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { persistDraft() }
        }
        .confirmationDialog("如何处理本次修改？", isPresented: $showExitOptions, titleVisibility: .visible) {
            Button("保留草稿并退出") { if persistDraft() { close() } }
            Button("放弃修改", role: .destructive) {
                do { try session.discardDraft(for: record); close() }
                catch { errorMessage = error.localizedDescription }
            }
            Button("继续编辑", role: .cancel) {}
        }
        .alert("未能完成操作", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text("评价这次徒步").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("记录路线体验与沿途见闻").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                if isLoaded && (review != baseline || lastDraft != nil) { showExitOptions = true }
                else { close() }
            } label: {
                Image(systemName: "xmark").font(.body.weight(.medium)).frame(width: 44, height: 44)
                    .background(Color(uiColor: .secondarySystemBackground), in: Circle())
            }
            .accessibilityLabel("关闭评价").accessibilityIdentifier("review.close")
            .disabled(isImporting)
        }.padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 12)
    }

    private var ratingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("总体评分").font(.headline)
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { score in
                    Button {
                        review.rating = score
                        review.reasons.formIntersection(HikingReviewOptions.reasons(for: score))
                    } label: {
                        Image(systemName: score <= review.rating ? "star.fill" : "star")
                            .font(.title).foregroundStyle(score <= review.rating ? ink : .gray)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("\(score) 星").accessibilityAddTraits(score == review.rating ? .isSelected : [])
                    .accessibilityIdentifier("review.rating.\(score)")
                }
            }
        }
    }

    private var reasonSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(["", "哪些地方不尽人意？", "有哪些地方可以改善？", "这次体验怎么样？",
                  "你喜欢这条路线的哪些地方？", "你喜欢这条路线的哪些地方？"][min(max(review.rating, 0), 5)]).font(.headline)
            ReviewTagLayout {
                ForEach(HikingReviewOptions.reasons(for: review.rating), id: \.self) { value in
                    option(value, selected: review.reasons.contains(value)) { toggle(value, in: &review.reasons) }
                }
            }
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("徒步心得").font(.headline)
            ZStack(alignment: .topLeading) {
                HikingReviewNotesField(text: $review.notes, composing: $composingNotes)
                if review.notes.isEmpty && !composingNotes {
                    Text("写下路线特色、沿途设施，或出发前值得留意的事。")
                        .foregroundStyle(.tertiary).padding(12).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 124)
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(.quaternary).allowsHitTesting(false) }
        }
    }

    private var difficultySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("难度").font(.headline)
            ReviewTagLayout {
                ForEach(HikingReviewOptions.difficulties, id: \.0) { value, symbol, color in
                    option(value, symbol: symbol, color: color, selected: review.difficulty == value) {
                        review.difficulty = review.difficulty == value ? nil : value
                    }
                }
            }
        }
    }

    private var conditionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("步道路况").font(.headline)
            ReviewTagLayout {
                ForEach(HikingReviewOptions.conditions, id: \.0) { value, symbol in
                    option(value, symbol: symbol, selected: review.conditions.contains(value)) {
                        toggle(value, in: &review.conditions)
                        if value == "昆虫多" { review.conditions.remove("无昆虫") }
                        if value == "无昆虫" { review.conditions.remove("昆虫多") }
                    }
                }
            }
        }
    }

    private var accessSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("通行与停车").font(.headline)
            Text("入场要求").font(.subheadline)
            ReviewTagLayout {
                ForEach(["需许可证", "收入场费"], id: \.self) { value in
                    option(value, selected: review.access.contains(value)) { toggle(value, in: &review.access) }
                }
            }
            Text("停车费").font(.subheadline)
            ReviewTagLayout {
                ForEach(["免费", "收费"], id: \.self) { value in
                    option(value, selected: review.parkingCost == value) { review.parkingCost = review.parkingCost == value ? nil : value }
                }
            }
            Text("停车场规模").font(.subheadline)
            HStack(spacing: 0) {
                ForEach(Array(["小型", "中型", "大型"].enumerated()), id: \.offset) { index, value in
                    Button {
                        review.parkingSize = review.parkingSize == value ? nil : value
                    } label: {
                        HStack(spacing: 3) {
                            ForEach(0...index, id: \.self) { _ in Image(systemName: "car") }
                        }.frame(maxWidth: .infinity, minHeight: 44)
                            .overlay { RoundedRectangle(cornerRadius: 7).stroke(review.parkingSize == value ? ink : .gray.opacity(0.28), lineWidth: review.parkingSize == value ? 2 : 1) }
                    }.accessibilityLabel("\(value)停车场").accessibilityAddTraits(review.parkingSize == value ? .isSelected : [])
                }
            }
            if let size = review.parkingSize {
                Text(size == "中型" ? "中型 · 10–30 个车位" : size == "小型" ? "小型 · 少于 10 个车位" : "大型 · 超过 30 个车位")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func option(_ title: String, symbol: String? = nil, color: Color? = nil, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(color ?? ink) }
                Text(title)
            }
            .font(.subheadline.weight(.medium)).padding(.horizontal, 12).frame(minHeight: 44)
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(selected ? ink : .gray.opacity(0.3), lineWidth: selected ? 2 : 1) }
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var saveButton: some View {
        Button {
            var value = review
            value.notes = value.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try session.saveReview(value, for: record)
                isClosing = true
                onSaved()
            } catch { errorMessage = error.localizedDescription }
        } label: {
            Text("保存评价").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(review.rating > 0 ? Color.white : Color.secondary)
                .background(review.rating > 0 ? ink : Color(uiColor: .secondarySystemBackground), in: Capsule())
        }.buttonStyle(.plain).disabled(review.rating == 0 || isImporting || composingNotes || isClosing)
            .accessibilityIdentifier("review.save")
            .padding(.horizontal, 18).padding(.vertical, 8)
    }

    private func toggle(_ value: String, in options: inout Set<String>) {
        if !options.insert(value).inserted { options.remove(value) }
    }

    private func load() {
        do {
            let saved = try session.review(for: record) ?? HikingReview()
            lastDraft = try session.review(for: record, draft: true)
            baseline = saved
            review = lastDraft ?? saved
            isLoaded = true
        } catch { errorMessage = error.localizedDescription }
    }

    @discardableResult private func persistDraft() -> Bool {
        guard isLoaded, !isClosing else { return false }
        guard review != (lastDraft ?? baseline) else { return true }
        do {
            try session.saveReview(review, for: record, draft: true)
            lastDraft = review
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    private func close() {
        isClosing = true
        onClose()
    }
}
