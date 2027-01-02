import SwiftUI

struct OutingCalendar: View {
    let api: DestinationAPI
    let place: OutingPlace
    @Environment(\.scenePhase) private var phase
    @State private var lifecycle = AppRefreshLifecycle()
    @State private var showingRoster = false
    @State private var monthly = false
    @State private var selected = OutingClock.today
    @State private var totals: [String: OutingDay] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = 0
    private var first: Date {
        OutingClock.calendar.dateInterval(of: monthly ? .month : .weekOfYear, for: selected)?.start ?? selected
    }
    private var length: Int {
        monthly ? OutingClock.calendar.range(of: .day, in: .month, for: first)?.count ?? 31 : 7
    }
    private var offset: Int { (OutingClock.calendar.component(.weekday, from: first) + 5) % 7 }
    private var heading: String {
        if !monthly && !OutingClock.calendar.isDate(first, equalTo: OutingClock.add(6, to: first), toGranularity: .month) {
            return OutingClock.display("MMMd").string(from: first) + " – " +
                OutingClock.display("MMMd").string(from: OutingClock.add(6, to: first))
        }
        return OutingClock.month.string(from: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(L10n.ui("同行日历")).font(.title2.bold())
                Spacer()
                OutingSegments(first: L10n.ui("周历"), second: L10n.ui("月历"), selection: $monthly).frame(width: 130)
            }
            HStack {
                arrow(-1)
                Spacer()
                Button { selected = OutingClock.today } label: {
                    Text(heading).font(.title3.bold()).foregroundStyle(.primary)
                }.accessibilityHint(L10n.ui("回到今天"))
                Spacer()
                arrow(1)
            }.buttonStyle(.plain)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 6) {
                ForEach(["一","二","三","四","五","六","日"], id: \.self) { Text(L10n.ui($0)).font(.caption).foregroundStyle(.secondary) }
                ForEach(0..<(offset + length), id: \.self) { i in
                    if i < offset { Color.clear.frame(height: 1) }
                    else { cell(OutingClock.add(i-offset, to: first)) }
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                if abs(value.translation.width) > max(50, abs(value.translation.height)*2) {
                    shift(value.translation.width < 0 ? 1 : -1)
                }
            })
            if let error {
                Button { refresh += 1 } label: { Label(error + L10n.ui(" · 重试"), systemImage: "arrow.clockwise").font(.footnote) }
            }
        }
        .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 34)
        .sheet(isPresented: $showingRoster) {
            NavigationStack {
                OutingRoster(api: api, place: place, day: selected) { date in
                    selected = date
                    refresh += 1
                }
                .id(selected)
            }
            .tint(HikingHomeColor.ink)
            .presentationDetents([.fraction(0.66), .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(Color(uiColor: .systemBackground))
        }
        .task(id: "\(first)-\(length)-\(refresh)-\(api.accountID ?? 0)") {
            loading = true
            error = nil
            totals = [:]
            do {
                let result = try await api.outingCalendar(place, first, days: length)
                try Task.checkCancellation()
                totals = Dictionary(uniqueKeysWithValues: result.days.map { ($0.day, $0) })
            } catch {
                guard !Task.isCancelled else { return }
                self.error = outingError(error)
            }
            loading = false
        }
        .onChange(of: phase, initial: true) { previous, new in
            let wasActive = lifecycle.active
            lifecycle.update(new)
            if !wasActive && lifecycle.active && previous != new {
                selected = max(selected, OutingClock.today)
                refresh += 1
            }
        }
    }

    private func shift(_ n: Int) {
        let next = OutingClock.add(n, to: selected, unit: monthly ? .month : .weekOfYear)
        selected = min(max(next, OutingClock.today), OutingClock.last)
    }

    private func arrow(_ n: Int) -> some View {
        Button { shift(n) } label: {
            Image(systemName: n < 0 ? "chevron.left" : "chevron.right")
                .font(.subheadline.bold()).frame(width: 34, height: 34)
                .background(.quaternary, in: Circle()).frame(width: 44, height: 44)
        }
        .disabled(n < 0 ? first <= OutingClock.today : OutingClock.add(length, to: first) > OutingClock.last)
        .accessibilityLabel(n < 0 ? (monthly ? L10n.ui("上个月") : L10n.ui("上一周")) : (monthly ? L10n.ui("下个月") : L10n.ui("下一周")))
    }

    private func cell(_ date: Date) -> some View {
        let key = OutingClock.wire.string(from: date)
        let value = totals[key]
        let active = date == selected
        let past = date < OutingClock.today || date > OutingClock.last
        let count = value?.count ?? 0
        return Button {
            selected = date
            showingRoster = true
        } label: {
            VStack(spacing: 2) {
                Text(date == OutingClock.today ? L10n.ui("今天") : String(OutingClock.calendar.component(.day, from: date)))
                    .font(.subheadline.bold())
                Text(count > 0 && !past ? L10n.ui("{1}人", "\(count)") : (!past && !loading ? "–" : " ")).font(.caption2)
                    .foregroundStyle(active ? Color.white : HikingHomeColor.ink)
                Circle().fill(active ? Color.white : Color.outingGreen).frame(width: 4, height: 4)
                    .opacity(value?.mine == true ? 1 : 0)
            }
            .lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(active ? Color.white : Color.primary)
            .background(active ? Color.outingGreen : Color.outingGreen.opacity(past ? 0 : min(0.17, Double(count)*0.006)),
                        in: RoundedRectangle(cornerRadius: 12))
            .opacity(past ? 0.3 : 1)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(past)
        .accessibilityLabel(L10n.ui("{1}，{2}人预计前往", "\(OutingClock.label.string(from: date))", "\(count)"))
        .accessibilityHint(L10n.ui("查看当天的计划和单人名单"))
        .accessibilityIdentifier("outing.day." + key)
    }
}
