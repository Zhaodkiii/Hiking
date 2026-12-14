import MapKit
import SwiftUI

/// Keep recorder gaps separate. This calculation drives the editing overlay only.
/// Publication always uses the geometry returned by the server.
struct PublicationPath {
  let lines: [[CLLocationCoordinate2D]]
  private let offsets: [[Double]]
  let length: Double

  init(_ segments: [[CLLocationCoordinate2D]]) {
    lines = segments.filter { $0.count > 1 }
    var sum = 0.0
    offsets = lines.map { line in
      var values = [sum]
      for (a, b) in zip(line, line.dropFirst()) {
        sum += MKMapPoint(a).distance(to: MKMapPoint(b))
        values.append(sum)
      }
      return values
    }
    length = sum
  }

  var defaultCrop: Int { min(200, Int(length / 10)) }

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
        Annotation("起点", coordinate: first) { pin("figure.walk", .teal) }.annotationTitles(.hidden)
      }
      if let last = lines.last?.last {
        Annotation("终点", coordinate: last) { pin("flag.checkered", .black) }.annotationTitles(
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
          "预计公开", value: String(format: "%.2f km", max(0, path.length - start - end) / 1000))
        Label("虚线部分仅自己可见", systemImage: "line.diagonal").foregroundStyle(.secondary)
      }
      Section {
        Toggle("两端隐藏相同距离", isOn: $linked).onChange(of: linked) { _, on in if on { end = start } }
        slider(linked ? "起点与终点各隐藏" : "起点隐藏", $start)
          .onChange(of: start) { _, value in if linked { end = value } }
        if !linked { slider("终点隐藏", $end) }
        if !valid { Text("请缩短隐藏距离，至少保留一段线路。").foregroundStyle(.red) }
      } footer: {
        Text("检查住宅和工作地点是否仍可辨认。最终公开内容以发布页上的预览为准。")
      }
    }.navigationTitle("隐藏起终点").navigationBarTitleDisplayMode(.inline)
      .onAppear {
        start = Double(input.trimStartM ?? 0)
        end = Double(input.trimEndM ?? 0)
        linked = start == end
      }
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成", systemImage: "checkmark") {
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
      Stepper("调整距离", value: value, in: 0...maxValue, step: 1)
    }
  }
}

struct PublicationSyncStep: View {
  @ObservedObject var cloud: HikingActivityCloudSync
  let record: HikingSavedRecord
  let reload: () -> Void
  @State private var waiting = false

  var body: some View {
    if cloud.isWorking {
      ProgressView("正在私密同步…")
    } else if cloud.activityState(for: record)?.hasConflict == true {
      Text("云端活动有更新，请先在徒步记录中处理冲突。")
    } else {
      Button(cloud.isEnabled ? "私密同步并继续" : "开启同步并继续") {
        waiting = true
        if cloud.activityState(for: record) == nil || !cloud.isEnabled {
          cloud.enroll(record)
        } else {
          cloud.retry()
        }
      }
      if !cloud.isEnabled {
        Text("开启后，后续活动也会私密同步到当前账号。").font(.footnote).foregroundStyle(.secondary)
      }
    }
    if let message = cloud.message { Text(message).font(.footnote) }
    Color.clear.frame(height: 0).onChange(of: cloud.isWorking) { _, working in
      if !working && waiting {
        waiting = false
        reload()
      }
    }
  }
}
