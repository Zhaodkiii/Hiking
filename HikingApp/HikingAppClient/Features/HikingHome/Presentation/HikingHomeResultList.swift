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
