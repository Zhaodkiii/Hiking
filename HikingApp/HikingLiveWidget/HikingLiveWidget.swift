#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct HikingLiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        HikingLiveWidget()
        HikingCameraControl()
    }
}

private struct HikingCameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "cn.zhaodk.DreamHua.camera") {
            ControlWidgetButton(action: HikingCameraIntent()) {
                Label(String(localized: "徒步相机"), systemImage: "camera.fill")
            }
        }.displayName("徒步相机")
    }
}

private struct HikingLiveWidget: Widget {
    private let recordingURL = URL(string: "hiking://recording")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HikingLiveAttributes.self) { context in
            RecordingCard(state: context.state)
                .activityBackgroundTint(Palette.background)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(recordingURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusLabel(running: state.running)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    BrandLabel()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HikeMetrics(state: state)
                        .padding(.top, 2)
                }
            } compactLeading: {
                ActivityIcon(running: state.running)
                    .frame(width: 24)
            } compactTrailing: {
                ElapsedTime(state: state)
                    .font(.caption2.weight(.semibold))
                    .frame(maxWidth: state.elapsedSeconds >= 3600 ? 60 : 48, alignment: .trailing)
            } minimal: {
                ActivityIcon(running: state.running)
            }
            .widgetURL(recordingURL)
            .keylineTint(Palette.status(state.running))
        }
    }
}

private enum Palette {
    static let background = Color(red: 0.085, green: 0.102, blue: 0.128)
    static let tile = Color(red: 0.091, green: 0.111, blue: 0.136)
    static let border = Color(red: 0.17, green: 0.21, blue: 0.26)
    static let secondaryText = Color(white: 0.72)

    static func status(_ running: Bool) -> Color { running ? .green : .orange }
}

private struct RecordingCard: View {
    let state: HikingLiveAttributes.ContentState

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                StatusLabel(running: state.running)
                Spacer()
                BrandLabel()
            }
            HikeMetrics(state: state)
        }
        .padding(.horizontal, 15).padding(.vertical, 14)
        .background(LinearGradient(colors: [Color(red: 0.115, green: 0.138, blue: 0.17), Palette.background],
                                   startPoint: .top, endPoint: .bottom))
    }
}

private struct ActivityIcon: View {
    let running: Bool

    var body: some View {
        Image(systemName: running ? "figure.hiking" : "pause.fill")
            .font(.system(.caption, weight: .semibold))
            .foregroundStyle(Palette.status(running))
            .frame(width: 24, height: 24)
            .overlay(Circle().strokeBorder(Palette.status(running).opacity(0.48)))
            .accessibilityLabel(running ? String(localized: "徒步记录中") : String(localized: "徒步已暂停"))
    }
}

private struct StatusLabel: View {
    let running: Bool

    var body: some View {
        HStack(spacing: 7) {
            ActivityIcon(running: running)
                .accessibilityHidden(true)
            Circle().fill(Palette.status(running)).frame(width: 5, height: 5)
            Text(running ? String(localized: "记录中…") : String(localized: "已暂停"))
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BrandLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Text("Hiking").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondaryText)
            Image(systemName: "mountain.2.fill").font(.caption2.bold())
                .foregroundStyle(.orange).frame(width: 20, height: 20)
                .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }.accessibilityHidden(true)
    }
}

private struct HikeMetrics: View {
    let state: HikingLiveAttributes.ContentState
    private var distance: Double {
        state.distanceMeters.isFinite ? max(0, state.distanceMeters) : 0
    }

    var body: some View {
        HStack(spacing: 6) {
            metric(String(localized: "耗时")) { ElapsedTime(state: state) }
            metric(String(localized: "距离")) {
                if distance < 1000 {
                    value(distance, unit: "m", digits: 0)
                } else {
                    value(distance / 1000, unit: "km", digits: 2)
                }
            }
            metric(String(localized: "爬升")) {
                value(state.ascentMeters.isFinite ? max(0, state.ascentMeters) : 0, unit: "m", digits: 0)
            }
        }
    }

    private func metric(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(Palette.secondaryText)
            content().font(.system(.title2, design: .rounded, weight: .bold)).fontWidth(.condensed)
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 10)
        .background(Palette.tile, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func value(_ number: Double, unit: String, digits: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(number, format: .number.precision(.fractionLength(digits))).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(Palette.secondaryText)
        }
    }
}

private struct ElapsedTime: View {
    let state: HikingLiveAttributes.ContentState

    var body: some View {
        Group {
            if state.running {
                Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false)
            } else {
                let seconds = max(0, state.elapsedSeconds)
                Text(Duration.seconds(seconds), format: .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }
}
#endif
