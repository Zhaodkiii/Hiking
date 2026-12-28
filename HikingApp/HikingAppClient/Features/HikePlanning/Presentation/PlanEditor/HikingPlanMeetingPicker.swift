import MapKit
import SwiftUI

struct HikingPlanMeetingPicker: View {
    let initial: CLLocationCoordinate2D?
    let hint: CLLocationCoordinate2D?
    let route: HikingGeometry?
    let onApply: (CLLocationCoordinate2D?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var position: MapCameraPosition = .automatic
    @State private var selection: CLLocationCoordinate2D?
    @State private var center: CLLocationCoordinate2D?

    var body: some View {
        NavigationStack {
            MapReader { proxy in
                Map(position: $position) {
                    if let selection {
                        Marker(L10n.ui("成员集合点"), coordinate: HikingCoordinates.mapPoint(selection))
                            .tint(HikingHomeColor.pine)
                    }
                    if let route {
                        ForEach(Array(HikingCoordinates.project(route.lines).enumerated()), id: \.offset) { _, points in
                            MapPolyline(coordinates: points).stroke(HikingHomeColor.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                .onMapCameraChange(frequency: .onEnd) { center = HikingCoordinates.fromMap($0.region.center) }
                .onTapGesture { location in
                    if let point = proxy.convert(location, from: .local) { selection = HikingCoordinates.fromMap(point) }
                }
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let selection {
                        Text("\(selection.latitude, format: .number.precision(.fractionLength(5))), \(selection.longitude, format: .number.precision(.fractionLength(5)))")
                            .font(.footnote.monospacedDigit())
                            .accessibilityLabel(L10n.ui("已选坐标"))
                            .accessibilityValue("\(selection.latitude)，\(selection.longitude)")
                    } else {
                        Text(L10n.ui("轻点地图或使用当前地图中心。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(L10n.ui("使用地图中心")) {
                        if let center { selection = center }
                    }
                    .disabled(center == nil)
                    .buttonStyle(.bordered)
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(HikingHomeColor.surface)
            }
            .navigationTitle(L10n.ui("设置成员集合点"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.ui("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.ui("应用")) {
                        onApply(selection)
                        dismiss()
                    }
                    .disabled(selection == nil)
                }
            }
            .onAppear {
                selection = initial
                if let focus = initial ?? hint ?? route?.lines.first?.first {
                    center = focus
                    position = .region(MKCoordinateRegion(center: HikingCoordinates.mapPoint(focus), latitudinalMeters: 3_000, longitudinalMeters: 3_000))
                }
            }
        }
    }
}
