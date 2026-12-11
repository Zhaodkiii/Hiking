import SwiftUI

struct HikingHomeItineraryCard: View {
    let item: HikingHomeItinerary
    let prominent: Bool
    var showsAction = true

    var body: some View {
        let ink = prominent && !item.isUrgent ? Color.white : HikingHomeColor.ink
        let muted = prominent && !item.isUrgent ? HikingHomeColor.cream : HikingHomeColor.muted
        let surface = item.isUrgent ? HikingHomeColor.sand : prominent ? HikingHomeColor.pine : HikingHomeColor.surface
        let statusColor = item.isUrgent ? HikingHomeColor.ochre : muted
        VStack(alignment: .leading, spacing: prominent ? 8 : 5) {
            Label(item.status, systemImage: item.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(statusColor)
            Text(item.title)
                .font(prominent ? .title2.bold() : .headline)
            if prominent, !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(muted)
            }
            if let date = item.date {
                Text(HikingPlanTimeZone.dateLabel(date, timeZone: item.timeZone))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(muted)
            }
            if showsAction {
                Label(item.actionTitle, systemImage: "arrow.right")
                    .font(.footnote.bold())
                    .padding(.top, 3)
            }
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(prominent ? 17 : 13)
        .background(surface, in: .rect(cornerRadius: 17))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct HikingHomePlanShortcut: View {
    let title: String
    let symbol: String

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 11))
            : AnyLayout(VStackLayout(spacing: 7))
        layout {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(HikingHomeColor.ink)
                .frame(width: 36, height: 36)
                .background(HikingHomeColor.moss, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(HikingHomeColor.ink)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: dynamicType.isAccessibilitySize ? .leading : .center)
        .padding(9)
        .background(HikingHomeColor.surface, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(HikingHomeColor.border).allowsHitTesting(false) }
        .contentShape(.rect)
    }
}
