import SwiftUI

struct HikingHomeResultList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 24, content: content)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
    }
}

struct HikingHomeMapButton: View {
    let action: () -> Void

    var body: some View {
        Button(L10n.ui("地图"), systemImage: "map.fill", action: action)
            .buttonStyle(.glassProminent).controlSize(.large).tint(.green)
            .padding(.bottom, 6)
    }
}

struct HomeResultsPageTrigger: View {
    let enabled: Bool
    let load: () -> Void
    @State private var nearby = false

    var body: some View {
        Color.clear
            .onGeometryChange(for: Bool.self) { proxy in
                // Measure the last card so prefetch can start before the footer appears.
                guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                return viewport.height > 0 && viewport.maxY >= proxy.size.height - 320 && viewport.minY <= proxy.size.height
            } action: { nearby = $0 }
            .onChange(of: nearby && enabled) { _, ready in
                if ready { load() }
            }
    }
}
