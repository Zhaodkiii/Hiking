import Charts
import MapKit
import SwiftUI

let jade = Color(
  uiColor: UIColor { traits in
    traits.userInterfaceStyle == .dark
      ? UIColor(red: 0.19, green: 0.84, blue: 0.65, alpha: 1)
      : UIColor(red: 0.01, green: 0.46, blue: 0.33, alpha: 1)
  })
let bg = Color(uiColor: .systemGroupedBackground)
let paper = Color(uiColor: .secondarySystemGroupedBackground)
let page = Int(UserDefaults.standard.string(forKey: "page") ?? "1") ?? 1
let path = [
  (117.283, 31.856), (117.284, 31.8562), (117.2854, 31.8563), (117.2864, 31.85615),
  (117.288, 31.85635), (117.289, 31.85655), (117.290, 31.8569), (117.291, 31.85695),
  (117.292, 31.8574), (117.293, 31.85785), (117.294, 31.85805), (117.295, 31.85845),
  (117.296, 31.8586), (117.297, 31.85895), (117.298, 31.8592), (117.299, 31.8598),
  (117.2998, 31.8605), (117.3005, 31.8609), (117.301, 31.86175), (117.3015, 31.8622),
  (117.3018, 31.8631), (117.30185, 31.8639), (117.3015, 31.8646), (117.301, 31.865),
  (117.3001, 31.86565), (117.2992, 31.866), (117.298, 31.8664), (117.297, 31.86665),
  (117.296, 31.8672),
].map { CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0) }
struct Trail: View {
  var cut = 0
  var editing = false
  var body: some View {
    let pts = Array(path.dropFirst(cut).dropLast(cut))
    Map(
      initialPosition: .region(
        .init(
          center: .init(latitude: 31.861, longitude: 117.293),
          span: .init(latitudeDelta: 0.018, longitudeDelta: 0.027))), interactionModes: []
    ) {
      if editing {
        MapPolyline(coordinates: path).stroke(
          .gray, style: .init(lineWidth: 5, lineCap: .round, dash: [3, 8]))
      }
      MapPolyline(coordinates: pts).stroke(
        .white, style: .init(lineWidth: 9, lineCap: .round, lineJoin: .round))
      MapPolyline(coordinates: pts).stroke(
        jade, style: .init(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
      ForEach([0, 1], id: \.self) { i in
        Annotation("", coordinate: i == 0 ? pts.first! : pts.last!) {
          Image(systemName: i == 0 ? "figure.walk" : "flag.checkered").font(
            .system(size: 14, weight: .bold)
          ).foregroundStyle(.white).frame(width: 29, height: 29).background(
            i == 0 ? jade : Color.black, in: Circle()
          ).overlay(Circle().stroke(.white, lineWidth: 2.5)).shadow(radius: 3, y: 1)
        }
      }
    }.mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
      .mapControls {}
  }
}
@main struct Demo: App {
  var body: some Scene {
    WindowGroup { Content().tint(jade).environment(\.locale, Locale(identifier: "zh_CN")) }
  }
}
extension View {
  func panel() -> some View { padding(16).background(paper, in: .rect(cornerRadius: 23)) }
  func primaryStyle() -> some View { font(.headline).frame(maxWidth: .infinity).frame(height: 36) }
}
struct Content: View {
  @State var sheet = [2, 3, 10, 11, 12, 14, 15, 19, 20].contains(page)
  @State var live = [4, 7, 8].contains(page)
  @State var manage = [7, 8].contains(page)
  @State var confirm = false
  @State var tab = [5, 6, 18].contains(page) ? 0 : 1
  @State var missing = page == 9
  @State var failed = page == 10
  @State var cut = 2
  @State var title = "包公园至逍遥津"
  @State var place = "合肥市包河区"
  @State var saved = false
  @State var relation = [5, 18].contains(page) ? 1 : 0
  @State var publicDetail = page == 6
  @State var privacy = page == 3
  @State var edit = page == 12
  @State var sending = false
  @State var success = page == 4
  @State var library = [13, 14, 16, 17].contains(page)
  @State var destPicker = page == 15
  @State var extras = page == 19
  @State var gpx = page == 14
  @State var chosen = false
  @State var marked = false
  @State var search = ""
  @State var segment = 1
  var collection: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Picker("类型", selection: $segment) {
          Text("我的活动").tag(0)
          Text("公开线路").tag(1)
        }.pickerStyle(.segmented)
        if page == 16 {
          VStack(alignment: .leading, spacing: 10) {
            Label("正在确认发布结果", systemImage: "clock.arrow.circlepath").font(.headline)
            Text("还没收到服务器回执。可先离开，回来后继续查询，无需重复提交。").font(.subheadline).foregroundStyle(.secondary)
            Button("查询发布结果") {
              live = true
              success = true
              library = false
            }.buttonStyle(.bordered)
          }.panel()
        }
        if segment == 1 {
          HStack {
            Text("我的线路").font(.title2.bold())
            Spacer()
            Button {
              gpx = true
              sheet = true
            } label: {
              Label("导入 GPX", systemImage: "plus").font(.subheadline.bold())
            }.buttonStyle(.glass)
          }
        }
        VStack(alignment: .leading, spacing: 12) {
          Trail(cut: segment == 1 ? 2 : 0).frame(height: 208).clipShape(.rect(cornerRadius: 16))
          HStack {
            Text(segment == 1 ? title : "包公园徒步").font(.headline)
            Spacer()
            Text(segment == 0 ? "私密" : page == 17 ? "已下架" : page == 16 ? "待确认" : "已公开").font(
              .subheadline
            ).foregroundStyle(page == 17 ? Color.secondary : jade)
          }
          Text("合肥市包河区  ·  " + (segment == 1 ? publicDistance : "3.28") + " km  ·  简单")
            .foregroundStyle(.secondary).font(.subheadline)
          Divider()
          Button {
            if segment == 0 {
              library = false
            } else if page == 17 {
              sheet = true
            } else {
              manage = true
            }
          } label: {
            row(
              segment == 0 ? "figure.walk" : "slider.horizontal.3",
              segment == 0 ? "查看活动" : page == 17 ? "编辑并重新发布" : "管理线路", "")
          }.buttonStyle(.plain)
        }.panel()
        if page == 17 {
          Label("线路已从地点页移除。你的原始活动仍保留在「我的活动」中。", systemImage: "checkmark.circle.fill").font(
            .subheadline
          ).foregroundStyle(.secondary)
        } else if page != 16 && segment == 1 {
          Text("草稿").font(.title2.bold())
          Button {
            sheet = true
          } label: {
            row("doc.text", "环城公园晨间散步", "继续编辑").panel()
          }.buttonStyle(.plain)
        }
      }.padding(16)
    }.background(bg).navigationTitle("徒步记录").navigationBarTitleDisplayMode(.inline)
  }
  var places: some View {
    List {
      Section("按公开路段匹配") {
        ForEach(["合肥市包河区", "合肥市庐阳区"].filter { search.isEmpty || $0.contains(search) }, id: \.self) {
          n in
          Button {
            place = n
            destPicker = false
          } label: {
            HStack(spacing: 12) {
              Image(systemName: n.contains("包河") ? "figure.walk" : "flag.checkered")
                .foregroundStyle(jade).frame(width: 34, height: 34).background(
                  jade.opacity(0.1), in: Circle())
              VStack(alignment: .leading, spacing: 5) {
                Text(n).foregroundStyle(Color.primary)
                Text(n.contains("包河") ? "起点 · 途经" : "途经 · 终点").font(.subheadline).foregroundStyle(
                  .secondary)
              }
              Spacer()
              if n == place { Image(systemName: "checkmark").bold() }
            }.padding(.vertical, 6)
          }
        }
      }
      Section {
        Trail(cut: cut).frame(height: 235).listRowInsets(EdgeInsets())
      } footer: {
        Text("选择一个主要地点。线路经过的其他地点会自动关联，不必重复发布。")
      }
    }.searchable(text: $search, prompt: "搜索地点").navigationTitle("所属地点")
      .navigationBarTitleDisplayMode(.inline)
  }
  var sharing: some View {
    Form {
      Section {
        Trail(cut: cut).frame(height: 215).listRowInsets(EdgeInsets())
      } footer: {
        Text("只有保留路段内的标记可以公开。")
      }
      Section("沿途标记") {
        Toggle("包公园北门", isOn: $marked)
        Toggle("沿河观景台", isOn: $chosen)
      }
      Section("活动照片") {
        Label("本次活动没有可选照片", systemImage: "photo").foregroundStyle(.secondary)
      }
      Section {
        Label("原始运动时间和私人笔记始终保密", systemImage: "lock").font(.subheadline).foregroundStyle(.secondary)
      }
    }.navigationTitle("标记与照片").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("完成", systemImage: "checkmark") { extras = false }.buttonStyle(.glassProminent)
      }
    }
  }
  var warning: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Trail(cut: cut).frame(height: 252).clipShape(.rect(cornerRadius: 22))
        Text("包公园徒步").font(.title.bold())
        VStack(alignment: .leading, spacing: 12) {
          Label("还需同步完整轨迹", systemImage: "icloud.and.arrow.up").font(.headline)
          Text("这次活动目前仅保存在本机。同步后，只有你的账号能查看原始记录。").font(.body).foregroundStyle(.secondary)
          Button {
            synced = false
          } label: {
            Text("私密同步并继续").primaryStyle()
          }.buttonStyle(.glassProminent)
        }.panel()
        Label("同步完成后仍需你确认公开", systemImage: "lock").font(.subheadline).foregroundStyle(.secondary)
      }.padding(16)
    }.background(bg).navigationTitle("准备线路").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("取消", systemImage: "xmark") { sheet = false }
      }
    }
  }
  @State var synced = page == 20
  var publicDistance: String { ["3.28", "3.08", "2.88", "2.68", "2.48", "2.28"][cut] }
  var body: some View {
    TabView(selection: $tab) {
      Tab("首页", systemImage: "house.fill", value: 0) {
        NavigationStack {
          discovery.navigationDestination(isPresented: $publicDetail) { detail(true) }
        }
      }
      Tab("徒步记录", systemImage: "figure.walk", value: 1) {
        NavigationStack { if library { collection } else { detail(false) } }
      }
      Tab("消息", systemImage: "bubble.left.and.bubble.right.fill", value: 2) { Text("消息") }
      Tab("设置", systemImage: "gearshape.fill", value: 3) { Text("设置") }
    }
    .sheet(isPresented: $sheet) {
      if synced && (missing || page == 20) { NavigationStack { warning } } else { publication }
    }
    .sheet(isPresented: $manage) { management }
    .preferredColorScheme(page == 11 ? .dark : .light)
  }
  func stat(_ n: String, _ unit: String, _ name: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(name).font(.subheadline).foregroundStyle(.secondary)
      HStack(alignment: .firstTextBaseline, spacing: 3) {
        Text(n).font(.system(size: 26, weight: .semibold, design: .rounded))
        Text(unit).font(.subheadline).foregroundStyle(.secondary)
      }.lineLimit(1).minimumScaleFactor(0.8)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  func stats(_ other: Bool) -> some View {
    HStack(spacing: 8) {
      stat(other ? publicDistance : "3.28", "km", "距离")
      stat(other ? "32" : "36", "m", "累计爬升")
      stat(other ? "50" : "56", "分钟", other ? "预计用时" : "有效用时")
    }
  }
  var elevation: some View {
    let samples = [
      14, 16, 14, 20, 22, 23, 20, 26, 24, 25, 28, 27, 30, 33, 31, 30, 25, 22, 21, 24, 20, 23, 21,
      18, 22, 20, 25, 27, 28, 27, 31, 34, 30, 31, 25, 23, 20, 19, 21, 24, 21, 20,
    ]
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("海拔变化").font(.headline)
        Spacer()
        Text("14–34 m").font(.subheadline).foregroundStyle(.secondary)
      }
      Chart(Array(samples.enumerated()), id: \.offset) { i, y in
        AreaMark(x: .value("路程", i), y: .value("海拔", y)).interpolationMethod(.monotone)
          .foregroundStyle(
            .linearGradient(
              colors: [jade.opacity(0.38), jade.opacity(0.03)], startPoint: .top, endPoint: .bottom)
          )
        LineMark(x: .value("路程", i), y: .value("海拔", y)).interpolationMethod(.monotone)
          .foregroundStyle(jade).lineStyle(.init(lineWidth: 2))
      }.chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: 10...36).frame(height: 84)
    }.panel()
  }
  func detail(_ other: Bool) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 15) {
        Trail(cut: other ? cut : 0).frame(height: 258).clipShape(.rect(cornerRadius: 26))
        VStack(alignment: .leading, spacing: 8) {
          if success && !other && live {
            Label("发布成功，原活动仍仅自己可见", systemImage: "checkmark.circle.fill").font(.subheadline)
              .foregroundStyle(jade)
          }
          Text(other ? title : "包公园徒步").font(.title.bold())
          if other {
            Label(place + "  ·  简单  ·  单程", systemImage: "mappin.and.ellipse").foregroundStyle(
              .secondary
            ).font(.subheadline)
          } else {
            Text("12 月 13 日  16:34  ·  合肥市包河区").foregroundStyle(.secondary).font(.subheadline)
          }
          stats(other).padding(.top, 7)
        }.padding(.horizontal, 5)
        if other {
          Button {
            saved.toggle()
          } label: {
            Label(saved ? "已收藏" : "收藏线路", systemImage: saved ? "bookmark.fill" : "bookmark")
              .primaryStyle()
          }.buttonStyle(.glassProminent)
          Text(notes).font(.body).padding(.horizontal, 4)
        } else {
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
              Image(
                systemName: live
                  ? "globe.asia.australia.fill" : missing ? "icloud.slash" : "lock.fill"
              ).font(.title3).foregroundStyle(jade).frame(width: 40, height: 40).background(
                jade.opacity(0.10), in: Circle())
              VStack(alignment: .leading, spacing: 4) {
                Text(live ? "线路已公开" : missing ? "活动尚未同步" : "仅自己可见").font(.headline)
                Text(live ? "原活动仍为私密" : missing ? "同步后可发布线路" : "可单独发布一条线路").font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer(minLength: 2)
              Button(live ? "管理" : missing ? "同步" : "发布线路") {
                if live {
                  manage = true
                  success = false
                } else if missing {
                  synced = true
                  sheet = true
                } else {
                  sheet = true
                }
              }.font(.subheadline.bold()).buttonStyle(.glassProminent).controlSize(.large)
            }
          }.panel()
        }
        elevation
      }.padding(.horizontal, 16).padding(.top, 5).padding(.bottom, 40)
    }.background(bg).navigationTitle(other ? "线路详情" : "活动详情").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !other {
          ToolbarItem(placement: .topBarLeading) {
            Button("返回", systemImage: "chevron.left") {
              segment = 0
              library = true
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            Menu {
              Button("发布线路", systemImage: "globe") {
                if live { manage = true } else { sheet = true }
              }
            } label: {
              Image(systemName: "ellipsis")
            }
          }
        }
      }
  }
  var publication: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 15) {
          Trail(cut: cut).frame(height: 222).clipShape(.rect(cornerRadius: 24))
          HStack {
            Text(title).font(.title3.bold()).lineLimit(1)
            Spacer()
            Text(publicDistance + " km").font(.headline).foregroundStyle(jade)
          }.padding(.horizontal, 5)
          VStack(spacing: 0) {
            Button {
              edit = true
            } label: {
              row("pencil", "线路信息", level + " · " + kind)
            }
            Divider().padding(.leading, 34)
            Button {
              destPicker = true
            } label: {
              row("mappin.and.ellipse", "所属地点", place)
            }
            Divider().padding(.leading, 34)
            Button {
              privacy = true
            } label: {
              row("hand.raised", "隐藏起终点", cut == 0 ? "不隐藏" : "各 \(cut*100) m")
            }
            Divider().padding(.leading, 34)
            Button {
              extras = true
            } label: {
              row(
                "mappin.and.ellipse.circle", "标记与照片",
                marked || chosen ? "已选 \((marked ? 1:0)+(chosen ? 1:0)) 项" : "不公开")
            }
          }.padding(.horizontal, 16).background(paper, in: .rect(cornerRadius: 22))
          if failed {
            Label("发布失败，草稿已保留。请检查网络。", systemImage: "exclamationmark.circle").font(.subheadline)
              .foregroundStyle(.red)
          } else {
            VStack(alignment: .leading, spacing: 7) {
              Label("所有人都能查看和下载图中线路", systemImage: "globe").font(.subheadline.weight(.medium))
              Label(gpx ? "原始 GPX 文件不会公开" : "原活动和未勾选的内容保持私密", systemImage: "lock").font(
                .subheadline
              ).foregroundStyle(.secondary)
            }.padding(.horizontal, 5)
          }
        }.padding(16)
      }.background(bg)
        .safeAreaInset(edge: .bottom) {
          Button {
            sending = true
            Task {
              try? await Task.sleep(for: .milliseconds(550))
              sending = false
              live = true
              success = true
              failed = false
              sheet = false
            }
          } label: {
            if sending {
              ProgressView().primaryStyle()
            } else {
              Text(failed ? "重新发布" : live ? "发布新版" : "公开发布").primaryStyle()
            }
          }.buttonStyle(.glassProminent).disabled(sending || title.isEmpty).padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .navigationTitle(gpx ? "从 GPX 发布" : "发布线路").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: "xmark") { sheet = false }
          }
        }
        .navigationDestination(isPresented: $privacy) { privacyView }
        .navigationDestination(isPresented: $destPicker) { places }
        .navigationDestination(isPresented: $extras) { sharing }
        .navigationDestination(isPresented: $edit) { editor }
    }.presentationDragIndicator(.visible).preferredColorScheme(page == 11 ? .dark : .light)
  }
  func row(_ symbol: String, _ name: String, _ value: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).foregroundStyle(jade).frame(width: 24)
      Text(name).foregroundStyle(Color.primary)
      Spacer()
      Text(value).foregroundStyle(Color.secondary).font(.subheadline)
      Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
    }.frame(height: 55).contentShape(Rectangle())
  }
  var privacyView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Trail(cut: cut, editing: true).frame(height: 330).clipShape(.rect(cornerRadius: 25))
        HStack {
          Label("公开 " + publicDistance + " km", systemImage: "line.diagonal").foregroundStyle(jade)
          Spacer()
          Text("┄  隐藏 " + String(cut * 200) + " m").foregroundStyle(.secondary)
        }.font(.subheadline.weight(.medium)).padding(.horizontal, 5)
        VStack(alignment: .leading, spacing: 15) {
          HStack {
            Text("起点和终点各隐藏")
            Spacer()
            Text("\(cut*100) m").foregroundStyle(jade).bold()
          }
          Slider(value: Binding(get: { Double(cut) }, set: { cut = Int($0) }), in: 0...5, step: 1)
          HStack {
            Text("不隐藏")
            Spacer()
            Text("500 m")
          }.font(.caption).foregroundStyle(.secondary)
        }.panel()
        Text("灰色虚线部分不会出现在公开线路中。请检查地图，确保没有露出家或工作地点。").font(.subheadline).foregroundStyle(.secondary)
          .padding(.horizontal, 5)
      }.padding(16)
    }.background(bg).navigationTitle("隐藏起终点").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成", systemImage: "checkmark") { privacy = false }.buttonStyle(.glassProminent)
        }
      }
  }
  @State var notes = "沿环城公园向东，穿过林荫步道，沿河走到逍遥津。"
  @State var level = "简单"
  @State var kind = "单程"
  var editor: some View {
    Form {
      Section("线路名称") { TextField("名称", text: $title) }
      Section("线路说明") { TextField("选填", text: $notes, axis: .vertical).lineLimit(3...6) }
      Section {
        Picker("难度", selection: $level) { ForEach(["简单", "中等", "困难"], id: \.self) { Text($0) } }
        Picker("线路类型", selection: $kind) { ForEach(["单程", "环线", "往返"], id: \.self) { Text($0) } }
      }
      Section("公开预览") { Trail(cut: cut).frame(height: 175).listRowInsets(EdgeInsets()) }
    }.navigationTitle("线路信息").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("完成", systemImage: "checkmark") { edit = false }.buttonStyle(.glassProminent)
      }
    }
  }
  var management: some View {
    VStack(spacing: 16) {
      Text("管理公开线路").font(.headline)
      HStack(spacing: 13) {
        Trail(cut: cut).frame(width: 100, height: 84).clipShape(.rect(cornerRadius: 16))
        VStack(alignment: .leading, spacing: 7) {
          Text(title).font(.headline)
          Text(place + " · " + publicDistance + " km").font(.subheadline).foregroundStyle(
            .secondary)
        }
        Spacer()
      }
      VStack(spacing: 0) {
        Button {
          manage = false
          tab = 0
          publicDetail = true
        } label: {
          row("map", "查看公开线路", "")
        }
        Divider()
        Button {
          manage = false
          sheet = true
        } label: {
          row("pencil", "编辑并发布新版", "")
        }
        Divider()
        Button(role: .destructive) {
          confirm = true
        } label: {
          Label("下架线路", systemImage: "eye.slash").frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 54)
        }
        .confirmationDialog("下架这条线路？", isPresented: $confirm, titleVisibility: .visible) {
          Button("下架线路", role: .destructive) {
            live = false
            success = false
            manage = false
          }
          Button("取消", role: .cancel) {}
        } message: {
          Text("其他人将无法再查看或下载这条线路。已下载的副本不会被删除，你的原始活动也会保留。")
        }
      }.padding(.horizontal, 16).background(paper, in: .rect(cornerRadius: 22))
    }.padding(20).presentationDetents([.height(385)]).presentationDragIndicator(.visible)
      .task {
        if page == 8 {
          try? await Task.sleep(for: .milliseconds(550))
          confirm = true
        }
      }
  }
  var discovery: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Map(
          initialPosition: .region(
            .init(
              center: .init(latitude: 31.815, longitude: 117.307),
              span: .init(latitudeDelta: 0.1, longitudeDelta: 0.15))), interactionModes: []
        ) {
          Marker(
            "合肥市包河区", systemImage: "mountain.2.fill",
            coordinate: .init(latitude: 31.815, longitude: 117.307)
          ).tint(jade)
        }.mapStyle(.standard(pointsOfInterest: .excludingAll)).frame(height: 175).clipShape(
          .rect(cornerRadius: 24))
        HStack {
          Label("现场群聊", systemImage: "bubble.left.and.bubble.right.fill").foregroundStyle(jade)
            .bold()
          Spacer()
          Text("进入现场  ›").font(.subheadline.bold()).foregroundStyle(jade)
        }.panel()
        if page == 18 {
          HStack {
            Text("我的活动").font(.headline)
            Spacer()
            Label("仅自己可见", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
          }
          Button {
            tab = 1
          } label: {
            row("figure.walk", "包公园徒步", "起点 · 途经").panel()
          }.buttonStyle(.plain)
        }
        Text("公开线路").font(.title2.bold())
        Picker("关系", selection: $relation) {
          ForEach(0..<4) { i in Text(["全部", "从这里出发", "途经这里", "到达这里"][i]).tag(i) }
        }.pickerStyle(.segmented)
        if page == 18 {
          Text("暂无公开线路。发布后，其他人才能在这里看到。").foregroundStyle(.secondary).font(.subheadline)
        } else if relation != 3 {
          Button {
            publicDetail = true
          } label: {
            VStack(alignment: .leading, spacing: 12) {
              Trail(cut: cut).frame(height: 144).clipShape(.rect(cornerRadius: 17))
              HStack {
                Text(title).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }
              Text(publicDistance + " km  ·  爬升 32 m  ·  简单").font(.subheadline).foregroundStyle(
                .secondary)
            }.panel()
          }.buttonStyle(.plain)
        } else {
          Text("暂无在这里结束的公开线路").foregroundStyle(.secondary)
        }
      }.padding(16)
    }.background(bg).navigationTitle(place).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("返回", systemImage: "chevron.left") { tab = 1 }
        }
      }
  }
}
