import SwiftUI
import CoreLocation

struct HikingReplayEntry: View {
    let record: HikingSavedRecord
    let title: String
    let lines: [[CLLocationCoordinate2D]]
    let samples: [[HikingMapSample]]
    let start: Int
    let end: Int
    let unavailable: Bool
    @State private var ready: HikingReplayPath?
    @State private var loading = true
    @State private var open = false

    private var key: String {
        "\(record.id):\(lines.count):\(samples.count):\(start):\(end):\(unavailable)"
    }

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "figure.hiking").font(.title3.weight(.medium))
                    .foregroundStyle(.white).frame(width: 40, height: 40)
                    .background(.teal.gradient, in: .circle)
                VStack(alignment: .leading, spacing: 3) {
                    Text("轨迹回放").font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if loading { ProgressView() }
                else { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.teal) }
            }.padding(12).background(.background, in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain).disabled(ready == nil || unavailable || loading)
        .accessibilityIdentifier("activity.replay")
        .task(id: key) {
            ready = nil
            open = false
            loading = true
            guard !unavailable, !lines.isEmpty else { loading = false; return }
            let heights = samples.map { $0.map(\.altitude) }
            let task = Task.detached(priority: .userInitiated) { [lines, start, end] in
                HikingReplayPath(lines: lines, heights: heights, start: start, end: end)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            ready = result
            loading = false
        }
        .fullScreenCover(isPresented: $open) {
            if let ready { HikingReplayView(path: ready, record: record, title: title) }
        }
    }

    private var subtitle: String {
        if unavailable { return "无法核对隐私范围，请重新打开活动" }
        if loading { return "正在整理轨迹…" }
        guard let ready else { return "至少需要两个位置不同的连续轨迹点" }
        return ready.trimmed ? "3D 跟拍 · 仅回放裁剪后路段" : "3D 徒步跟拍 · 海拔剖面"
    }
}

struct HikingReplayView: View {
    let path: HikingReplayPath
    let record: HikingSavedRecord
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var type
    @State private var playhead = 0.0
    private var progress: Double { path.position(at: playhead).progress }
    private var atSummit: Bool { path.position(at: playhead).summit }
    private var arrival: Double { path.duration - path.closingDuration }
    private var closing: Double {
        guard !reduced, !overview else { return 0 }
        let t = min(1, max(0, (playhead - arrival) / path.closingDuration))
        return t * t * (3 - 2 * t)
    }
    private var showSummary: Bool { finished || closing > 0.72 }
    private var routeProgress: Binding<Double> {
        Binding(get: { progress }, set: { value in
            playhead = value >= 1 ? path.duration : path.seconds(at: value)
        })
    }
    @State private var playing = false
    @State private var overview = false
    @State private var satellite = true
    @State private var speed = 1.0
    @State private var resumeAfterDrag = false
    @State private var credits = false
    @State private var started = false
    @State private var scrubbing = false
    private var compact: Bool {
        (playing || (scrubbing && resumeAfterDrag)) && !showSummary && !type.isAccessibilitySize
    }
    private var finished: Bool { playhead >= path.duration }

    var body: some View {
        ZStack {
            HikingReplayMap(path: path, progress: progress, overview: overview || reduced,
                            reduceMotion: reduced, satellite: satellite, resting: !playing || atSummit,
                            pullingBack: closing, scrubbing: scrubbing, opening: min(1, playhead / 1.25),
                            summit: atSummit)
                .ignoresSafeArea()
            ReplayOverview(path: path, satellite: satellite,
                           reveal: overview || reduced ? 0 : max(0, (closing - 0.55) / 0.45))
                .ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                if showSummary {
                    completion
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    readout
                }
                controls
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: 24))
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            .animation(reduced ? nil : .easeOut(duration: 0.35), value: showSummary)
        }
        .background(Color(red: 0.045, green: 0.085, blue: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            guard !started else { return }
            started = true
            playing = !reduced
        }
        .onChange(of: scene) { if scene != .active { playing = false; resumeAfterDrag = false } }
        .onChange(of: reduced) { if reduced { playing = false } }
        .task(id: playing) {
            guard playing else { return }
            let clock = ContinuousClock()
            var last = clock.now
            while playing && !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let now = clock.now
                let delta = last.duration(to: now).components
                last = now
                let seconds = Double(delta.seconds) + Double(delta.attoseconds) * 1e-18
                guard playing, !Task.isCancelled else { return }
                playhead = min(path.duration, playhead + seconds * speed)
                if finished { playing = false }
            }
        }
        .alert("关于轨迹回放", isPresented: $credits) {
            Button("好") {}
        } message: {
            Text("按路程和坡度压缩播放，坡度为局部估算，步频仅为示意。底图及地形细节取决于地图覆盖和网络。\n\nEllie · Sprite Fright © Blender Studio / Blender Foundation · CC BY 4.0\nhttps://studio.blender.org/characters/ellie/v1/\nhttps://creativecommons.org/licenses/by/4.0/\n基于 BadmintonRally 骨骼适配，隐藏球拍并加入徒步动作。")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { playing = false; dismiss() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }.accessibilityLabel("关闭回放")
            Text(title).font(.headline).lineLimit(1)
            Spacer()
            if !reduced && progress < 1 {
                if !overview {
                    Button { satellite.toggle() } label: {
                        Image(systemName: satellite ? "square.3.layers.3d" : "globe.asia.australia.fill")
                            .frame(width: 42, height: 42).background(.black.opacity(0.48), in: .circle)
                    }.accessibilityLabel(satellite ? "切换到标准地图" : "切换到卫星地图")
                }
                Button { overview.toggle() } label: {
                    Label(overview ? "跟拍" : "全线", systemImage: overview ? "figure.hiking" : "map")
                        .font(.subheadline.bold()).padding(.horizontal, 14).frame(height: 42)
                        .background(.black.opacity(0.48), in: .capsule)
                }
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 28)
        .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top))
        .foregroundStyle(.white)
    }

    private var readout: some View {
        let frame = path.frame(at: progress)
        let meters = path.length * progress
        return VStack(alignment: .leading, spacing: 4) {
            if progress >= 1 {
                if let peak = path.peak, peak.distance >= path.length * 0.95 {
                    Label("抵达最高点附近 · \(Int(peak.altitude.rounded())) m", systemImage: "mountain.2.fill")
                        .font(.headline).foregroundStyle(.yellow)
                } else {
                    Label("已抵达终点", systemImage: "flag.checkered").font(.headline)
                }
            } else if atSummit {
                Label("到达本次最高点", systemImage: "mountain.2.fill").font(.headline).foregroundStyle(.yellow)
            } else if let grade = path.grade(at: progress) {
                let state = grade >= 3 ? "上坡" : grade <= -3 ? "下坡" : "平缓路段"
                let icon = grade >= 3 ? "arrow.up.right" : grade <= -3 ? "arrow.down.right" : "arrow.right"
                Label(state + String(format: "  %+.0f%%", grade), systemImage: icon)
                    .font(.subheadline.bold()).padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.black.opacity(0.52), in: .capsule)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(meters < 1000 ? String(format: "%.0f", meters) : String(format: "%.2f", meters / 1000))
                    .font(.system(size: compact ? 30 : 36, weight: .bold, design: .rounded))
                Text(meters < 1000 ? "m" : "km").font(.headline)
                Spacer()
                if let altitude = frame.altitude {
                    Label(String(format: "%.0f m", altitude), systemImage: "mountain.2.fill")
                }
            }.monospacedDigit()
            if !compact, let peak = path.peak {
                Text(String(format: "最高点 %.0f m · 距起点 %.2f km", peak.altitude, peak.distance / 1000))
                    .font(.caption)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12).padding(.top, 26)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .top, endPoint: .bottom))
        .foregroundStyle(.white).allowsHitTesting(false)
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(path.trimmed ? "回放完成 · 原活动统计" : "已抵达终点", systemImage: "flag.checkered")
                .font(.subheadline.bold()).foregroundStyle(.mint)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(String(format: "%.2f", record.distanceMeters / 1000))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                Text("km").font(.headline)
                Spacer()
                Text(Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                    .font(.title3.bold()).monospacedDigit()
            }
            HStack {
                Label("累计爬升 " + record.ascentText, systemImage: "arrow.up.right")
                Spacer()
                if let peak = path.peak {
                    Label((path.trimmed ? "回放最高点 " : "最高点 ") + String(format: "%.0f m", peak.altitude),
                          systemImage: "mountain.2.fill")
                }
            }.font(.caption.bold())
        }
        .foregroundStyle(.white).padding(.horizontal, 22).padding(.bottom, 12).padding(.top, 32)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .top, endPoint: .bottom))
    }

    private var controls: some View {
        VStack(spacing: 3) {
            if !compact && !showSummary {
                if path.trimmed { Text("仅回放裁剪后路段 · 下方为原活动统计").font(.caption).foregroundStyle(.secondary) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: type.isAccessibilitySize ? 2 : 4), spacing: 8) {
                    stat("距离", String(format: "%.2f km", record.distanceMeters / 1000))
                    stat("有效用时", Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                    stat("平均配速 / km", record.formattedPace(record.seconds))
                    stat("累计爬升", record.ascentText)
                }
            }
            if !compact, path.profile.count >= 2 {
                ReplayElevationStrip(path: path, progress: progress)
                    .frame(height: 32)
            }
            Slider(value: routeProgress, in: 0...1, onEditingChanged: { editing in
                scrubbing = editing
                if editing {
                    resumeAfterDrag = playing
                    playing = false
                } else {
                    playing = resumeAfterDrag && !finished && scene == .active
                }
            }).tint(.mint).accessibilityLabel("回放进度")
            HStack {
                Button { playhead = 0; playing = true } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重新播放")
                Button {
                    if finished { playhead = 0 }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .frame(width: 56, height: 48).background(.white, in: .capsule).foregroundStyle(.black)
                }.accessibilityLabel(playing ? "暂停" : finished ? "重播" : "播放")
                Spacer()
                Menu {
                    Picker("播放速度", selection: $speed) {
                        ForEach([0.5, 1.0, 1.5, 2.0, 4.0], id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
                    }
                } label: { Text(String(format: "%g×", speed)).bold().frame(width: 52, height: 44) }
                Button { playing = false; credits = true } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44)
                }.accessibilityLabel("回放说明与角色署名")
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 9)
        .animation(reduced || scrubbing ? nil : .easeInOut(duration: 0.24), value: compact)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}

private struct ReplayElevationStrip: View {
    let path: HikingReplayPath
    let progress: Double

    var body: some View {
        Canvas { context, size in
            var ridge = Path()
            var cursor: CGPoint?
            var previous: CGPoint?
            let x = progress * size.width
            for sample in path.profile {
                let point = CGPoint(x: sample.fraction * size.width, y: 5 + (1 - sample.height) * (size.height - 10))
                if let previous, !sample.startsLine {
                    ridge.addLine(to: point)
                    if previous.x <= x, x <= point.x, point.x > previous.x {
                        cursor = CGPoint(x: x, y: previous.y + (point.y - previous.y) * (x - previous.x) / (point.x - previous.x))
                    }
                } else { ridge.move(to: point) }
                previous = point
            }
            context.stroke(ridge, with: .color(.white.opacity(0.4)), lineWidth: 2)
            var covered = context
            covered.clip(to: Path(CGRect(x: 0, y: 0, width: x, height: size.height)))
            covered.stroke(ridge, with: .color(.mint), lineWidth: 2.5)
            var rule = Path()
            rule.move(to: CGPoint(x: x, y: 0))
            rule.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(rule, with: .color(.white.opacity(0.75)), lineWidth: 1)
            if let cursor {
                context.fill(Path(ellipseIn: CGRect(x: x - 4, y: cursor.y - 4, width: 8, height: 8)), with: .color(.orange))
            }
        }
        .accessibilityLabel("海拔剖面")
    }
}
