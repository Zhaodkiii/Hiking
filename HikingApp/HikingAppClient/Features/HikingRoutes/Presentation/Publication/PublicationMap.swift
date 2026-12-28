import MapKit
import SwiftUI

/// Keep the private segment offsets in the same coordinate system as crop_track.
/// Neither recording gaps nor a jump across the date line contributes distance.
nonisolated struct PublicationPath: Sendable {
  let lines: [[CLLocationCoordinate2D]]
  private let offsets: [[Double]]
  private let ranges: [String: ClosedRange<Double>]
  let length: Double

  init(_ segments: [[CLLocationCoordinate2D]], segmentIDs: [String] = []) {
    var pieces: [[CLLocationCoordinate2D]] = []
    var distances: [[Double]] = []
    var bounds: [String: ClosedRange<Double>] = [:]
    var sum = 0.0
    for (index, segment) in segments.enumerated() {
      let start = sum
      var line: [CLLocationCoordinate2D] = []
      var values: [Double] = []
      func finishPart() {
        if line.count > 1, let first = values.first, let last = values.last, last > first {
          pieces.append(line)
          distances.append(values)
        }
        line = []
        values = []
      }
      for point in segment {
        if let last = line.last {
          if abs(point.longitude - last.longitude) > 180 { finishPart() }
          else { sum += Self.meters(last, point) }
        }
        line.append(point)
        values.append(sum)
      }
      finishPart()
      if segmentIDs.count == segments.count {
        bounds[segmentIDs[index]] = start...sum
      }
    }
    lines = pieces
    offsets = distances
    ranges = bounds
    length = sum
  }

  static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
    let radians = Double.pi / 180
    let latA = a.latitude * radians
    let latB = b.latitude * radians
    let x = sin((latB - latA) / 2)
    let y = sin((b.longitude * radians - a.longitude * radians) / 2)
    let h = x * x + cos(latA) * cos(latB) * y * y
    return 2 * 6_371_008.8 * asin(sqrt(min(1, h)))
  }

  func position(segment: String, offsetMM: Int) -> Double? {
    guard let range = ranges[segment],
          includes(segment: segment, offsetMM: offsetMM, start: 0, end: 0) == true else { return nil }
    return min(range.upperBound, range.lowerBound + Double(offsetMM) / 1000)
  }

  /// nil means that the position cannot be verified. Never silently drop that photo.
  func includes(segment: String, offsetMM: Int, start: Int, end: Int) -> Bool? {
    guard let part = ranges[segment], offsetMM >= 0,
          offsetMM <= Int(((part.upperBound - part.lowerBound) * 1_000).rounded()) else { return nil }
    let low = max(Double(start), part.lowerBound)
    let high = min(length - Double(end), part.upperBound)
    guard high > low else { return false }
    let first = Int(((low - part.lowerBound) * 1_000).rounded())
    let last = Int(((high - part.lowerBound) * 1_000).rounded())
    return (first...last).contains(offsetMM)
  }

  // Same nearest longitude/latitude projection and great-circle distance as public_waypoint.
  func distance(to point: CLLocationCoordinate2D) -> Double {
    var best = Double.infinity
    for line in lines {
      var nearest = Double.infinity
      var candidate = line[0]
      for (a, b) in zip(line, line.dropFirst()) {
        let dx = b.longitude - a.longitude
        let dy = b.latitude - a.latitude
        let d2 = dx * dx + dy * dy
        guard d2 > 0 else { continue }
        let px = point.longitude - a.longitude
        let py = point.latitude - a.latitude
        let t = min(1, max(0, (px * dx + py * dy) / d2))
        let x = px - t * dx
        let y = py - t * dy
        let squared = x * x + y * y
        if squared < nearest {
          nearest = squared
          candidate = .init(latitude: a.latitude + t * dy, longitude: a.longitude + t * dx)
        }
      }
      best = min(best, Self.meters(candidate, point))
    }
    return best
  }

  func cropped(start: Int, end: Int) -> [[CLLocationCoordinate2D]] {
    let low = Double(max(0, start))
    let high = length - Double(max(0, end))
    guard high > low else { return [] }
    return zip(lines, offsets).compactMap { line, distances in
      var kept: [CLLocationCoordinate2D] = []
      for i in 1..<line.count {
        let a = distances[i - 1]
        let b = distances[i]
        if b <= low || a >= high || a == b { continue }
        func point(_ value: Double) -> CLLocationCoordinate2D {
          if value == a { return line[i - 1] }
          if value == b { return line[i] }
          let t = (value - a) / (b - a)
          let p = line[i - 1]
          let q = line[i]
          return .init(
            latitude: p.latitude + (q.latitude - p.latitude) * t,
            longitude: p.longitude + (q.longitude - p.longitude) * t)
        }
        if kept.isEmpty { kept.append(point(max(low, a))) }
        kept.append(point(min(high, b)))
      }
      return kept.count > 1 ? kept : nil
    }
  }
}

struct PublicationMap: View {
  let lines: [[CLLocationCoordinate2D]]
  var original: [[CLLocationCoordinate2D]] = []
  var points: [HikingRoutePublicationPreview.Waypoint] = []
  var interactive = false
  var body: some View {
    Map(interactionModes: interactive ? [.pan, .zoom] : []) {
      ForEach(original.indices, id: \.self) { i in
        MapPolyline(coordinates: original[i]).stroke(
          .gray, style: .init(lineWidth: 5, lineCap: .round, dash: [3, 7]))
      }
      ForEach(lines.indices, id: \.self) { i in
        MapPolyline(coordinates: lines[i]).stroke(
          .white, style: .init(lineWidth: 8, lineCap: .round, lineJoin: .round))
        MapPolyline(coordinates: lines[i]).stroke(
          Color(red: 0.02, green: 0.48, blue: 0.35),
          style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
      }
      if let first = lines.first?.first {
        Annotation(L10n.ui("起点"), coordinate: first) { pin("figure.walk", .teal) }.annotationTitles(.hidden)
      }
      if let last = lines.last?.last {
        Annotation(L10n.ui("终点"), coordinate: last) { pin("flag.checkered", .black) }.annotationTitles(
          .hidden)
      }
      ForEach(points) { point in
        Marker(point.name, coordinate: .init(latitude: point.lat, longitude: point.lon))
      }
    }.mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
      .mapControls { if interactive { MapCompass() } }
      .clipShape(.rect(cornerRadius: 22))
  }

  private func pin(_ symbol: String, _ color: Color) -> some View {
    Image(systemName: symbol).font(.subheadline.bold()).foregroundStyle(.white)
      .frame(width: 30, height: 30).background(color, in: Circle())
      .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 2, y: 1)
  }
}

struct PublicationPrivacy: View {
  let path: PublicationPath
  @Binding var input: HikingRoutePublicationInput
  @Environment(\.dismiss) private var dismiss
  @State private var start = 0.0
  @State private var end = 0.0
  @State private var linked = true
  private var valid: Bool { start + end < path.length }
  var body: some View {
    Form {
      Section {
        PublicationMap(
          lines: path.cropped(start: Int(start), end: Int(end)), original: path.lines,
          interactive: true
        )
        .frame(height: 280).listRowInsets(EdgeInsets())
        LabeledContent(
          L10n.ui("预计公开"), value: String(format: "%.2f km", max(0, path.length - start - end) / 1000))
        Label(L10n.ui("虚线部分仅自己可见"), systemImage: "line.diagonal").foregroundStyle(.secondary)
      }
      Section {
        if start > 0 || end > 0 {
          Button(L10n.ui("取消隐藏，显示完整线路")) { start = 0; end = 0 }
        }
        Toggle(L10n.ui("两端隐藏相同距离"), isOn: $linked).onChange(of: linked) { _, on in if on { end = start } }
        slider(linked ? L10n.ui("起点与终点各隐藏") : L10n.ui("起点隐藏"), $start)
          .onChange(of: start) { _, value in if linked { end = value } }
        if !linked { slider(L10n.ui("终点隐藏"), $end) }
        if !valid { Text(L10n.ui("请缩短隐藏距离，至少保留一段线路。")).foregroundStyle(.red) }
      } footer: {
        Text(L10n.ui("检查住宅和工作地点是否仍可辨认。最终公开内容以发布页上的预览为准。"))
      }
    }.navigationTitle(L10n.ui("隐藏起终点")).navigationBarTitleDisplayMode(.inline)
      .onAppear {
        start = Double(input.trimStartM ?? 0)
        end = Double(input.trimEndM ?? 0)
        linked = start == end
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(L10n.ui("完成"), systemImage: "checkmark") {
            if Int(start) != input.trimStartM || Int(end) != input.trimEndM {
              input.confirmedUnlocatedPhotoIds = nil
            }
            input.trimStartM = Int(start)
            input.trimEndM = Int(end)
            dismiss()
          }.disabled(!valid)
        }
      }
  }

  private func slider(_ name: String, _ value: Binding<Double>) -> some View {
    VStack {
      LabeledContent(name, value: "\(Int(value.wrappedValue)) m")
      let maxValue = min(1_000_000, max(1, floor(path.length * (linked ? 0.49 : 0.99))))
      Slider(value: value, in: 0...max(1, min(maxValue, max(1000, value.wrappedValue))), step: 1)
        .accessibilityLabel(name)
      Stepper(L10n.ui("调整距离"), value: value, in: 0...maxValue, step: 1)
    }
  }
}
