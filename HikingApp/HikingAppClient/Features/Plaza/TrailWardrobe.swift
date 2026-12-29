import SwiftUI

extension TrailLook {
    static func key(_ api: DestinationAPI?) -> String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-plaza-test"), ProcessInfo.processInfo.arguments.contains("-my-outings") {
            return "trail.look.fixture"
        }
        #endif
        guard let api, let id = api.accountID else { return "trail.look.guest" }
        return "trail.look.\(api.baseURL.absoluteString).\(id)"
    }

    static func local(_ api: DestinationAPI?) -> TrailLook {
        cached(api) ?? presets[0]
    }

    static func preferredLocal(_ api: DestinationAPI?) -> Bool {
        let defaults = UserDefaults.standard
        let prefix = key(api)
        return defaults.bool(forKey: prefix + ".unsynced") || defaults.bool(forKey: prefix + ".localCharacter")
    }

    static func cached(_ api: DestinationAPI?) -> TrailLook? {
        guard let bytes = UserDefaults.standard.data(forKey: key(api)),
              var look = try? JSONDecoder().decode(Self.self, from: bytes) else { return nil }
        if look.style == nil { look.style = look.silhouette }
        return look
    }
}

struct TrailWardrobe: View {
    let api: DestinationAPI?
    var sync = false
    @Environment(\.dismiss) private var dismiss
    @State private var look = TrailLook.presets[0]
    @State private var angle: Float = 0
    @GestureState private var drag: CGFloat = 0
    @State private var working = false
    @State private var message: String?
    private struct Response: Decodable { let look: TrailLook? }

    private var customizable: Bool {
        #if DEBUG
        return look.characterIndex == nil || !PlazaScene.charactersAvailable
        #else
        return true
        #endif
    }

    @State private var tab = 0
    @State private var saved = false
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    private let presets = ["远足", "摄影", "向导", "漫游", "星巡", "越野", "雪峰"]
    private let equipment = ["轻装", "相机", "登山杖", "地图"]
    private let tabs = ["搭配", "外观", "装备", "特长"]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 660
            let panel = min(proxy.size.height * 0.57, max(typeSize.isAccessibilitySize ? 400 : 310, proxy.size.height * 0.435))
            let height = max(0, proxy.size.height - panel)
            VStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    Image("TrailMeadow").resizable().accessibilityHidden(true)
                        .frame(height: height + proxy.safeAreaInsets.top + 30)
                        .offset(y: 30)
                    ZStack(alignment: .bottom) {
                        Ellipse().fill(.black.opacity(0.21)).blur(radius: 5)
                            .frame(width: height * 0.36, height: height * 0.059)
                            .padding(.bottom, height * 0.08)
                        TrailCastStage(cast: [look], seed: 0, detail: true, portrait: .wardrobe,
                                       yaw: angle + Float(drag / 92),
                                       animated: visible && phase == .active && !reduceMotion, nod: saved)
                        HStack {
                            Image(systemName: "arrow.uturn.left")
                            Spacer()
                            Image(systemName: "arrow.uturn.right")
                        }
                        .font(.callout.bold()).foregroundStyle(.white).shadow(radius: 2)
                        .frame(width: min(proxy.size.width * 0.8, height * 0.62))
                        .padding(.bottom, height * 0.15)
                    }
                    .frame(height: max(0, height - (compact ? 36 : 44)))
                    .contentShape(Rectangle())
                    .gesture(DragGesture().updating($drag) { value, state, _ in
                        state = value.translation.width
                    }.onEnded { value in
                        angle = (angle + Float(value.translation.width / 92)).truncatingRemainder(dividingBy: 2 * .pi)
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.ui("形象预览，左右拖动旋转"))
                    .accessibilityIdentifier("wardrobe.preview")
                    .accessibilityAdjustableAction { direction in angle += direction == .increment ? .pi/4 : -.pi/4 }
                }
                .frame(width: proxy.size.width, height: height, alignment: .bottom)
                .overlay(alignment: .top) { header }
                .overlay(alignment: .topTrailing) {
                    TrailAvatarImage(look:look)
                        .frame(width: compact ? 48 : 66, height: compact ? 48 : 66)
                        .clipShape(Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(color:.black.opacity(0.12), radius:5,y:2)
                        .padding(.top, 55).padding(.trailing, 20)
                        .allowsHitTesting(false)
                        .accessibilityLabel(L10n.ui("未设置照片时的头像预览"))
                        .accessibilityIdentifier("wardrobe.avatar")
                }
                controls.frame(height: panel)
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar, .tabBar)
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .tint(.hikingPine)
        .task {
            look = TrailLook.local(api)
            if let api, sync, !UserDefaults.standard.bool(forKey: TrailLook.key(api) + ".unsynced") {
                working = true
                defer { working = false }
                do {
                    let result: Response = try await api.send("me/plaza-look/",method:"GET",body:nil as String?,authenticated:true)
                    if var remote = result.look {
                        if remote.style == nil { remote.style = remote.silhouette }
                        #if DEBUG
                        // Older servers ignore the optional character on PUT.
                        let localChoice = look.character
                        look = remote
                        if UserDefaults.standard.bool(forKey: TrailLook.key(api) + ".localCharacter") {
                            look.character = localChoice
                        }
                        #else
                        look = remote
                        #endif
                        try cache()
                    }
                } catch { message = L10n.ui("未能读取云端形象，暂时使用本机搭配。") }
            }
        }
        .disabled(working)
        .alert(L10n.ui("徒步形象"), isPresented: Binding(get:{ message != nil },set:{ if !$0 { message = nil } })) {
            Button(L10n.ui("知道了")) {}
        } message: { Text(message ?? "") }
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.title3.bold()).frame(width: 44, height: 44)
            }.accessibilityLabel(L10n.ui("返回"))
            Spacer()
            Button(L10n.ui("保存")) { Task { await save() } }
                .font(.headline).frame(minHeight: 44).padding(.trailing, 12)
        }
        .overlay { Text(L10n.ui("徒步形象")).font(.headline).foregroundStyle(.black).allowsHitTesting(false) }
        .padding(.horizontal, 10).tint(Color(red: 0.02, green: 0.33, blue: 0.21))
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(tabs.indices, id: \.self) { i in
                    Button {
                        tab = i
                    } label: {
                        Text(L10n.ui(tabs[i])).font(.headline).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .foregroundStyle(i == tab ? Color.hikingPine : .secondary)
                            .overlay(alignment: .bottom) {
                                if i == tab { Capsule().fill(Color.hikingPine).frame(width: 34, height: 3) }
                            }
                    }.accessibilityAddTraits(i == tab ? .isSelected : [])
                        .accessibilityIdentifier("wardrobe.tab.\(i)")
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if tab == 0 {
                        thumbnails(outfits: true)
                        if customizable { coats }
                    } else if tab == 1 {
                        if customizable {
                            coats
                            picker(L10n.ui("头发"), ["卷发","双辫","短发"], $look.hair)
                            picker(L10n.ui("帽子"), ["不戴","棒球帽","渔夫帽"], $look.hat)
                        } else { restoreCustom }
                    } else if tab == 2 {
                        if customizable { thumbnails(outfits: false) } else { restoreCustom }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: 12) {
                            ForEach(TrailLook.skills.indices, id: \.self) { i in
                                Button { look.skill = i } label: {
                                    Text(L10n.ui(TrailLook.skills[i])).frame(maxWidth: .infinity, minHeight: 46)
                                        .foregroundStyle(i == look.skill ? Color.white : .primary)
                                        .background(i == look.skill ? Color.hikingPine : Color.secondary.opacity(0.1), in: .capsule)
                                }.accessibilityAddTraits(i == look.skill ? .isSelected : [])
                            }
                        }
                    }
                    if tab == 3 {
                        Text(sync ? L10n.ui("公开主页开启时，其他人可在公开单人出行和队伍中看到你的形象与特长。") : L10n.ui("当前形象保存在本机。"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    #if DEBUG
                    if tab == 0 && PlazaScene.charactersAvailable {
                        Divider().padding(.top, 42)
                        HStack {
                            Text(L10n.ui("飞屋环游记")).font(.subheadline.bold())
                            Spacer()
                            Image(systemName: "balloon.2.fill").foregroundStyle(Color.outingGreen)
                        }
                        Picker(L10n.ui("人物"), selection: Binding(
                            get: { look.characterIndex ?? -1 },
                            set: { index in
                                look.character = TrailLook.characters.indices.contains(index) ? TrailLook.characters[index] : nil
                                angle = 0
                            }
                        )) {
                            Text(L10n.ui("自定义")).tag(-1)
                            ForEach(TrailLook.characterNames.indices, id: \.self) { i in
                                Text(L10n.ui(TrailLook.characterNames[i])).tag(i)
                            }
                        }.pickerStyle(.segmented).accessibilityIdentifier("wardrobe.character")
                    }
                    #endif
                }.padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 18).padding(.top, 6)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea(edges: .bottom)
            .clipShape(.rect(topLeadingRadius: 28, topTrailingRadius: 28)))
    }

    private var restoreCustom: some View {
        Button(L10n.ui("自定义")) { look = TrailLook.presets[0] }.buttonStyle(.bordered)
    }

    private func candidate(_ index: Int, outfits: Bool) -> TrailLook {
        if outfits { return TrailLook.presets[index] }
        var result = look
        result.style = look.silhouette
        result.gear = index
        return result
    }

    private func thumbnails(outfits: Bool) -> some View {
        let names = outfits ? presets : equipment
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 12) {
            ForEach(names.indices, id: \.self) { i in
                let item = candidate(i, outfits: outfits)
                let selected = customizable && (outfits ? look.silhouette == item.silhouette : look.gear == item.gear)
                Button {
                    look = item
                    angle = 0
                } label: {
                    VStack(spacing: 7) {
                        WardrobeThumbnail(look: item, index: i, outfit: outfits)
                            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 16))
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 16).strokeBorder(Color.hikingPine, lineWidth: 1.5)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if selected {
                                    Image(systemName: "checkmark.circle.fill").font(.caption)
                                        .foregroundStyle(.white, Color.hikingPine).padding(5)
                                }
                            }
                        Text(L10n.ui(names[i])).font(.subheadline.weight(.medium)).minimumScaleFactor(0.65)
                    }
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("wardrobe.item.\(i)")
            }
        }
    }

    private var coats: some View {
        HStack(spacing: 3) {
            Text(L10n.ui("外套")).font(.subheadline.bold())
            ForEach(0..<TrailLook.palette.count,id: \.self) { i in
                Button {
                    look.coat = i
                } label: {
                    Circle().fill(Color(uiColor: TrailLook(coat: i).tint)).frame(width: 32,height: 32)
                        .overlay { if look.coat == i { Image(systemName:"checkmark").bold().foregroundStyle(.white) } }
                        .frame(maxWidth: .infinity,minHeight:44)
                }.accessibilityLabel([L10n.ui("橙"),L10n.ui("蓝"),L10n.ui("杏"),L10n.ui("绿"),L10n.ui("紫"),L10n.ui("红")][i])
            }
        }
    }
    private func picker(_ label: String, _ values: [String], _ binding: Binding<Int>) -> some View {
        HStack {
            Text(label).font(.subheadline.bold())
            Picker(label, selection: binding) {
                ForEach(values.indices,id:\.self) { i in Text(L10n.ui(values[i])).tag(i) }
            }.pickerStyle(.segmented)
        }
    }

    private func cache() throws {
        UserDefaults.standard.set(try JSONEncoder().encode(look), forKey: TrailLook.key(api))
    }

    private func save() async {
        working = true
        defer { working = false }
        do {
            try cache()
            let pendingKey = TrailLook.key(api) + ".unsynced"
            UserDefaults.standard.set(true, forKey: pendingKey)
            #if DEBUG
            UserDefaults.standard.set(true, forKey: TrailLook.key(api) + ".localCharacter")
            #endif
            NotificationCenter.default.post(name: .trailLookSaved, object: TrailLook.key(api))
            if let api, sync {
                let saved: Response = try await api.send("me/plaza-look/",method:"PUT",body:look,authenticated:true)
                #if DEBUG
                UserDefaults.standard.set(saved.look?.character != look.character, forKey: TrailLook.key(api) + ".localCharacter")
                #endif
                UserDefaults.standard.removeObject(forKey: pendingKey)
                NotificationCenter.default.post(name: .trailLookSaved, object: TrailLook.key(api))
            }
            saved = true
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(480)) }
            dismiss()
        } catch { message = L10n.ui("已保存在本机，未能同步。请检查网络后重新保存。") }
    }
}

private struct WardrobeThumbnail: View {
    let look: TrailLook
    let index: Int
    let outfit: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.clear.aspectRatio(outfit ? 0.92 : 0.78, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().scaleEffect(1.14)
                } else { Image(systemName: "figure.hiking").foregroundStyle(.secondary) }
            }
            .accessibilityHidden(true)
            .task(id: look) {
                // Defer GPU snapshots until the zoom finishes and stagger the four renders.
                try? await Task.sleep(for: .milliseconds((outfit ? 520 : 50) + index * 65))
                if !Task.isCancelled { image = PlazaScene.mapMarker(for: look) }
            }
    }
}
