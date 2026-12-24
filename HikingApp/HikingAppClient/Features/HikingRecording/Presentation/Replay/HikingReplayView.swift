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
        return ready.trimmed ? "3D 跟拍 · 仅回放裁剪后路段" : "3D 跟拍 · 查看全线"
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
    @State private var progress = 0.0
    @State private var playing = false
    @State private var overview = false
    @State private var speed = 1.0
    @State private var resumeAfterDrag = false
    @State private var credits = false
    @State private var started = false
    @State private var gapNotice = false
    private var finished: Bool { progress >= 1 }

    var body: some View {
        VStack(spacing: 0) {
            HikingReplayMap(path: path, progress: progress, overview: overview || reduced || finished,
                            reduceMotion: reduced)
                .ignoresSafeArea(edges: .top)
                .overlay(alignment: .top) { header }
                .overlay(alignment: .bottomLeading) { readout }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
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
                let next = min(1, progress + min(seconds, 0.12) * speed / path.duration)
                if path.frame(at: next).part != path.frame(at: progress).part { gapNotice = true }
                progress = next
                if finished { playing = false }
            }
        }
        .task(id: gapNotice) {
            if gapNotice {
                do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
                gapNotice = false
            }
        }
        .alert("关于轨迹回放", isPresented: $credits) {
            Button("好") {}
        } message: {
            Text("按有效路程压缩播放，步频仅为示意。底图及地形细节取决于地图覆盖和网络。\n\nEllie · Sprite Fright © Blender Studio / Blender Foundation · CC BY 4.0\nhttps://studio.blender.org/characters/ellie/v1/\nhttps://creativecommons.org/licenses/by/4.0/\n基于 BadmintonRally 骨骼适配，隐藏球拍并加入徒步动作。")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { playing = false; dismiss() } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }.accessibilityLabel("关闭回放")
            Text(title).font(.headline).lineLimit(1)
            Spacer()
            if !reduced && !finished {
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
            if finished {
                Label("已抵达终点", systemImage: "flag.checkered").font(.headline)
            } else if gapNotice {
                Text("已切换到下一段轨迹").font(.footnote.bold())
            }
            HStack(alignment: .firstTextBaseline) {
                Text(meters < 1000 ? String(format: "%.0f", meters) : String(format: "%.2f", meters / 1000))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                Text(meters < 1000 ? "m" : "km").font(.headline)
                Spacer()
                if let altitude = frame.altitude {
                    Label(String(format: "%.0f m", altitude), systemImage: "mountain.2.fill")
                }
            }.monospacedDigit()
            if let peak = path.peak {
                Text(String(format: "最高点 %.0f m · 距起点 %.2f km", peak.altitude, peak.distance / 1000))
                    .font(.caption)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 38).padding(.top, 44)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .top, endPoint: .bottom))
        .foregroundStyle(.white).allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Slider(value: $progress, in: 0...1, onEditingChanged: { editing in
                if editing { resumeAfterDrag = playing; playing = false }
                else { playing = resumeAfterDrag && !finished && scene == .active }
            }).tint(.orange).accessibilityLabel("回放进度")
            HStack {
                Button { playing = false; progress = 0; playing = true } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重新播放")
                Button {
                    if finished { progress = 0 }
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .frame(width: 56, height: 48).background(.white, in: .capsule).foregroundStyle(.black)
                }.accessibilityLabel(playing ? "暂停" : finished ? "重播" : "播放")
                Spacer()
                Menu {
                    Picker("播放速度", selection: $speed) {
                        ForEach([0.5,1.0,2.0,4.0], id: \.self) { Text(String(format: "%g×", $0)).tag($0) }
                    }
                } label: { Text(String(format: "%g×", speed)).bold().frame(width: 52, height: 44) }
                Button { playing = false; credits = true } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44)
                }.accessibilityLabel("回放说明与角色署名")
            }
            Divider()
            if path.trimmed { Text("仅回放裁剪后路段 · 下方为原活动统计").font(.caption).foregroundStyle(.secondary) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: type.isAccessibilitySize ? 2 : 4), spacing: 8) {
                stat("距离", String(format: "%.2f km", record.distanceMeters / 1000))
                stat("有效用时", Duration.seconds(record.seconds).formatted(.time(pattern: .hourMinuteSecond)))
                stat("平均配速 / km", record.formattedPace(record.seconds))
                stat("累计爬升", record.ascentText)
            }
        }.foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 10)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.subheadline.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}
