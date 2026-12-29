import SwiftUI
import UIKit

struct NetworkGateView: View {
    @ObservedObject var monitor: NetworkPathMonitor
    var continueOffline: (() -> Void)? = nil
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var pine: Color { Color(red: 0.04, green: 0.36, blue: 0.26) }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Image("LoginDawn")
                        .resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: min(420, proxy.size.height * (typeSize.isAccessibilitySize ? 0.23 : 0.39)))
                        .clipped()
                        .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                        .accessibilityHidden(true)
                    VStack(spacing: 14) {
                        Image(systemName: "wifi.slash")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(scheme == .dark ? .mint : pine)
                            .frame(width: 56, height: 56)
                            .background(.thinMaterial, in: Circle())
                            .accessibilityHidden(true)
                        Text(L10n.text("network.gate.title"))
                            .font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text(L10n.text("network.gate.subtitle"))
                            .font(.body).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, -32)
                    .frame(maxWidth: 360)
                    .padding(.horizontal, 28)

                    Spacer(minLength: 24)
                    VStack(spacing: 8) {
                        if let message = feedback {
                            Text(message).font(.subheadline).foregroundStyle(.secondary)
                                .padding(.bottom, 8)
                                .onAppear { AccessibilityNotification.Announcement(message).post() }
                        }
                        Button {
                            Task { await monitor.check() }
                        } label: {
                            HStack(spacing: 10) {
                                if monitor.isChecking { ProgressView().tint(.white) }
                                else { Image(systemName: "arrow.clockwise") }
                                Text(L10n.text(monitor.isChecking ? "network.gate.checking" : "network.gate.check"))
                            }
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(.white)
                            .background(pine, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(monitor.isChecking)
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        } label: {
                            Label(L10n.text("network.gate.settings"), systemImage: "gearshape")
                                .font(.body.weight(.medium)).frame(minHeight: 44)
                        }
                        .tint(scheme == .dark ? .mint : pine)
                        if let continueOffline {
                            Button(action: continueOffline) {
                                Text(L10n.text("network.gate.continue")).font(.subheadline).frame(minHeight: 44)
                            }.foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 400)
                    .padding(.horizontal, 26)
                    .padding(.bottom, 16)
                }
                .frame(minHeight: proxy.size.height)
                .multilineTextAlignment(.center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private var feedback: String? {
        switch monitor.feedback {
        case .offline: L10n.text("network.gate.retry_failed")
        case .restricted: L10n.text("network.gate.restricted")
        case .inconclusive: L10n.text("network.gate.inconclusive")
        default: nil
        }
    }
}
