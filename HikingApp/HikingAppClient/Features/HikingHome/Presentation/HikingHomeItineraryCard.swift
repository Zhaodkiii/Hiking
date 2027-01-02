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
