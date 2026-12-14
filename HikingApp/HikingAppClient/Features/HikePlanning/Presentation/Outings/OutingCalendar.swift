import SwiftUI

struct OutingCalendar: View {
    let api: DestinationAPI
    let place: OutingPlace
    @Environment(\.scenePhase) private var phase
    @Environment(\.hikingPlanningActions) private var planning
    @State private var monthly = false
    @State private var selected = OutingClock.today
    @State private var totals: [String: OutingDay] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var refresh = 0
    @State private var panel: Panel?
    private enum Panel: String, Identifiable {
        case people, register
        var id: String { rawValue }
    }
    private var first: Date {
        OutingClock.calendar.dateInterval(of: monthly ? .month : .weekOfYear, for: selected)?.start ?? selected
    }
    private var length: Int {
        monthly ? OutingClock.calendar.range(of: .day, in: .month, for: first)?.count ?? 31 : 7
    }
    private var offset: Int { (OutingClock.calendar.component(.weekday, from: first) + 5) % 7 }
    private var stats: OutingDay? { totals[OutingClock.wire.string(from: selected)] }
    private var heading: String {
        if !monthly && !OutingClock.calendar.isDate(first, equalTo: OutingClock.add(6, to: first), toGranularity: .month) {
            return OutingClock.formatter("M月d日").string(from: first) + " – " +
                OutingClock.formatter("M月d日").string(from: OutingClock.add(6, to: first))
        }
        return OutingClock.month.string(from: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("同行日历").font(.title2.bold())
                Spacer()
                OutingSegments(first: "周历", second: "月历", selection: $monthly).frame(width: 130)
            }
            HStack {
                arrow(-1)
                Spacer()
                Button { selected = OutingClock.today } label: {
                    Text(heading).font(.title3.bold()).foregroundStyle(.primary)
                }.accessibilityHint("回到今天")
                Spacer()
                arrow(1)
            }.buttonStyle(.plain)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 6) {
                ForEach(["一","二","三","四","五","六","日"], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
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
            Divider()
            if let error {
                Button { refresh += 1 } label: { Label(error + " · 重试", systemImage: "arrow.clockwise").font(.footnote) }
            } else if loading {
                ProgressView("正在读取同行人数")
            } else {
                Button { panel = .people } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(OutingClock.label.string(from: selected)).font(.title3.bold())
                            Text("\(stats?.count ?? 0) 人预计前往").font(.subheadline)
                            if let faces = stats?.faces, !faces.isEmpty {
                                HStack(spacing: -6) {
                                    ForEach(faces.indices, id: \.self) { index in
                                        let face = faces[index]
                                        AsyncImage(url: face.avatarUrl.flatMap(URL.init(string:))) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Text(face.initial).font(.caption.bold()).frame(width: 34, height: 34)
                                                .background(HikingHomeColor.moss)
                                        }.frame(width: 34, height: 34).clipShape(Circle())
                                            .overlay(Circle().stroke(.background, lineWidth: 2))
                                    }
                                }
                            }
                            Text("\(stats?.teams ?? 0) 支队伍 · \(stats?.singles ?? 0) 位单人")
                                .foregroundStyle(.secondary).font(.footnote)
                        }
                        Spacer()
                        Text("查看同行 ›").font(.subheadline.bold()).foregroundStyle(HikingHomeColor.ink)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let stats, stats.myTeams?.isEmpty == false {
                    Divider()
                    Text("我的同行").font(.title3.bold())
                    ForEach(stats.myTeams ?? []) { team in
                        NavigationLink {
                            HikingPlanDetailView(api: api, planID: team.id, onStart: planning.start, onSignIn: planning.signIn)
                        } label: {
                            HStack {
                                Image(systemName: "person.3.fill").foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(team.title).font(.headline).lineLimit(2)
                                    Text("队伍 · \(team.size) 人").font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(team.organizer ? "已发起" : "已报名").font(.caption.bold()).foregroundStyle(.tint)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                        }.buttonStyle(.plain)
                    }
                }
            }
            Button {
                if api.accountID == nil { planning.signIn() }
                else { panel = stats?.mine == true ? .people : .register }
            } label: {
                Label(stats?.mine == true ? "查看我的登记" : "我也要去", systemImage: stats?.mine == true ? "checkmark.circle" : "plus")
            }.buttonStyle(OutingButton()).accessibilityIdentifier("outing.register")
        }
        .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 34)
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
        .onChange(of: phase) { _, new in
            if new == .active {
                selected = max(selected, OutingClock.today)
                refresh += 1
            }
        }
        .sheet(item: $panel, onDismiss: { refresh += 1 }) { page in
            NavigationStack {
                if page == .register {
                    OutingEditor(api: api, place: place, day: selected)
                } else {
                    OutingRoster(api: api, place: place, day: selected)
                }
            }
            .tint(HikingHomeColor.ink)
            .presentationDetents([.fraction(0.66), .large])
            .presentationBackground(Color(uiColor: .systemBackground))
            .presentationDragIndicator(.visible)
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
        .accessibilityLabel(n < 0 ? (monthly ? "上个月" : "上一周") : (monthly ? "下个月" : "下一周"))
    }

    private func cell(_ date: Date) -> some View {
        let key = OutingClock.wire.string(from: date)
        let value = totals[key]
        let active = date == selected
        let past = date < OutingClock.today || date > OutingClock.last
        let count = value?.count ?? 0
        return Button {
            selected = date
            panel = .people
        } label: {
            VStack(spacing: 2) {
                Text(date == OutingClock.today ? "今天" : String(OutingClock.calendar.component(.day, from: date)))
                    .font(.subheadline.bold())
                Text(count > 0 && !past ? "\(count)人" : (!past && !loading ? "–" : " ")).font(.caption2)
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
        .accessibilityLabel("\(OutingClock.label.string(from: date))，\(count)人预计前往")
        .accessibilityIdentifier("outing.day." + key)
    }
}
