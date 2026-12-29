import SwiftUI

/// A page with a more specific offline explanation takes precedence over the
/// generic connection strip. The recording tab can keep an old page mounted.
struct PageOfflineStatus: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

/// Keep transient feedback clear of fixed page controls, including route guidance.
struct FeedbackTopBoundary: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    func reserveFeedbackSpace(below padding: CGFloat = 8) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: FeedbackTopBoundary.self,
                                       value: geometry.frame(in: .global).maxY + padding)
            }
        }
    }
}

struct OfflineStatusInset: ViewModifier {
    let offline: Bool
    var recording = false
    @State private var confirmed = false
    @State private var pageHasStatus = false

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(PageOfflineStatus.self) { pageHasStatus = $0 }
            .safeAreaInset(edge: .top, spacing: 0) {
                if offline && confirmed && (recording || !pageHasStatus) {
                    Label(L10n.text("network.offline_notice"), systemImage: "wifi.slash")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .accessibilityIdentifier("network.offlineStatus")
                        .reserveFeedbackSpace(below: 60)
                }
            }
            .task(id: offline) {
                confirmed = false
                guard offline else { return }
                // Ignore brief handovers without timing out a real disconnection.
                do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
                if !Task.isCancelled { confirmed = true }
            }
    }
}
