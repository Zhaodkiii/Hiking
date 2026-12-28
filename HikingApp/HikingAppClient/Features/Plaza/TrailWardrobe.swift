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
              let look = try? JSONDecoder().decode(Self.self, from: bytes) else { return nil }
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

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                PlazaScene(cast: [[look]], focus: 0, turn: angle+Float(drag/92))
                    .background { PlazaShore(close:true) }
                    .overlay(alignment: .top) {
                        Label(look.specialty, systemImage: "mountain.2.fill")
                            .font(.callout.bold()).padding(10).background(.thinMaterial,in: Capsule()).padding()
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture().updating($drag) { value,state,_ in
                        state = value.translation.width
                    }.onEnded { value in angle += Float(value.translation.width/92) })
                    .accessibilityLabel(L10n.ui("形象预览，左右拖动旋转"))
            }
            .frame(maxHeight: 350)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    #if DEBUG
                    if PlazaScene.charactersAvailable {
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
                    if customizable {
                        choices(L10n.ui("搭配"), [L10n.ui("远足"),L10n.ui("摄影"),L10n.ui("向导"),L10n.ui("漫游")]) { i in look = TrailLook.presets[i] }
                        HStack(spacing: 11) {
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
                        picker(L10n.ui("头发"), [L10n.ui("卷发"),L10n.ui("双辫"),L10n.ui("短发")], $look.hair)
                        picker(L10n.ui("帽子"), [L10n.ui("不戴"),L10n.ui("棒球帽"),L10n.ui("渔夫帽")], $look.hat)
                        picker(L10n.ui("装备"), [L10n.ui("轻装"),L10n.ui("相机"),L10n.ui("登山杖"),L10n.ui("地图")], $look.gear)
                    }
                    picker(L10n.ui("特长"), TrailLook.skills, $look.skill)
                    Text(sync ? L10n.ui("公开主页开启时，其他人可在公开单人出行和队伍中看到你的形象与特长。") : L10n.ui("当前形象保存在本机。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(18)
            }.frame(minHeight: 295)
        }
        .navigationTitle(L10n.ui("徒步形象")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.ui("保存")) { Task { await save() } }.disabled(working)
            }
        }
        .task {
            look = TrailLook.local(api)
            if let api, sync, !UserDefaults.standard.bool(forKey: TrailLook.key(api) + ".unsynced") {
                working = true
                defer { working = false }
                do {
                    let result: Response = try await api.send("me/plaza-look/",method:"GET",body:nil as String?,authenticated:true)
                    if let remote = result.look {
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

    private func choices(_ label: String, _ values: [String], action: @escaping (Int)->Void) -> some View {
        HStack {
            Text(label).font(.subheadline.bold())
            ForEach(values.indices,id:\.self) { i in
                Button(values[i]) { action(i) }.font(.subheadline).buttonStyle(.bordered).tint(.outingGreen)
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
            dismiss()
        } catch { message = L10n.ui("已保存在本机，未能同步。请检查网络后重新保存。") }
    }
}
