import SwiftUI
import MapKit

struct CrewReplayView: View {
    let story: CrewTimeline
    let sync: CrewReplaySync
    let localPhotos: [UUID:URL]
    let safe: EdgeInsets
    let finish: () -> Void
    @State private var elapsed = 0.0
    @State private var focus: UUID?
    @State private var done = false
    @State private var previews = [CrewTimeline.Photo:UIImage]()
    @AppStorage("hike.recap.sound") private var sound = true
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let frame = story.frame(elapsed)
        let upcoming = !done && scene == .active ? story.photoToLoad(at: elapsed) : nil
        let selected = story.tracks.first { $0.id == focus }
        // Camera focus never changes the recording owner's metrics.
        let mine = story.tracks.first { $0.id == sync.id } ?? story.tracks[0]
        let status = mine.state(at: frame.time)
        let finale = elapsed >= story.arrival
        CrewReplayMap(timeline: story, sync: sync, elapsed: elapsed, focus: focus) { id in
            focus = focus == id || id == mine.id ? nil : id
        }
        .overlay {
            if !done {
                VStack(spacing: 12) {
                    HStack {
                        Menu {
                            Button(L10n.ui("我")) { focus = nil }
                            ForEach(story.tracks.filter { $0.id != mine.id }, id: \.id) { track in
                                Button(track.name) { focus = track.id }
                            }
                        } label: {
                            Label(selected?.name ?? L10n.ui("{1} 人同行", String(story.tracks.count)),
                                  systemImage: "person.2.fill").lineLimit(1)
                        }
                        if focus != nil { Button(L10n.ui("我")) { focus = nil } }
                        Spacer()
                        Button { sound.toggle() } label: {
                            Image(systemName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .frame(width: 44, height: 44)
                        }
                        Button(L10n.ui("跳过")) { end() }.accessibilityIdentifier("completed.skipReplay")
                    }
                    .font(.headline).padding(.horizontal,18).frame(minHeight: 48)
                    .background(.regularMaterial, in: Capsule())
                    if let beat = frame.event, let owner = story.tracks.first(where: { $0.id == beat.owner }) {
                        VStack(spacing: 6) {
                            if let photo = beat.marker.photos.first, let image = previews[.init(owner: beat.owner, id: photo)], frame.age >= 0.88 {
                                Image(uiImage: image).resizable().scaledToFill().frame(width: 168,height: 115)
                                    .clipShape(.rect(cornerRadius: 14)).transition(.scale.combined(with: .opacity))
                            }
                            Label(owner.name + " · " + beat.marker.title,
                                  systemImage: beat.hold > 0 ? "camera.fill" : beat.symbol)
                                .lineLimit(1).font(.subheadline.bold())
                        }
                        .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19))
                        .animation(.easeOut(duration: 0.22), value: frame.age >= 0.88)
                    }
                    Spacer()
                    if finale {
                        if let group = story.finalePhoto, let image = previews[group] {
                            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 160)
                                .clipShape(.rect(cornerRadius: 18))
                        }
                        Text(story.tracks.map(\.name).joined(separator: "  ·  "))
                            .lineLimit(2).font(.headline).padding().background(.regularMaterial,in: Capsule())
                    } else {
                        ReplayElevationBar(path: mine.path, distanceMeters: mine.path.length, progress: status.progress)
                            .accessibilityIdentifier("crew.elevation")
                    }
                }
                .padding(.horizontal, 14).padding(.top, max(12, safe.top+6)).padding(.bottom, max(32,safe.bottom+12))
            }
        }
        .foregroundStyle(Color(red: 0.01, green: 0.32, blue: 0.22))
        .environment(\.colorScheme,.light)
        .task(id: scene == .active && !done) {
            guard scene == .active, !done else { return }
            let clock = ReplayClock()
            let link = clock.start()
            defer { link.invalidate() }
            let start = CACurrentMediaTime(), offset = elapsed
            for await tick in clock.ticks {
                guard !Task.isCancelled, !done else { return }
                elapsed = offset + max(0, tick - start)
                if elapsed >= story.duration { end(); return }
            }
        }
        .onChange(of: frame.event?.at) { _, beat in
            if beat != nil && sound { RecapSounds.play("ping") }
        }
        .onChange(of: frame.event != nil && frame.age >= 0.92) { _, active in
            if active && frame.event?.hold != 0 && sound { RecapSounds.play("snap") }
        }
        .task(id: upcoming) {
            guard let photo = upcoming, previews[photo] == nil else { return }
            let image: UIImage?
            if photo.owner == sync.id {
                guard let url = localPhotos[photo.id] else { return }
                image = await HikingImageDecoder.shared.image(at: url, pixels: 600)
            } else {
                guard sync.authorized else { return }
                struct Link: Decodable { let url: URL }
                do {
                    let path = "\(photo.owner.uuidString.lowercased())/\(photo.id.uuidString.lowercased())/"
                    let link: Link = try await sync.api.crew(sync.id, suffix: path)
                    try Task.checkCancellation()
                    let request = try HikingOSSFiles.signedRequest(link.url, method: "GET")
                    let session = HikingOSSFiles.makeTransferSession()
                    defer { session.finishTasksAndInvalidate() }
                    let (file,response) = try await session.download(for: request)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try HikingOSSFiles.check(response)
                    guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size < 4_000_000, sync.authorized else { return }
                    image = await HikingImageDecoder.shared.image(at: file, pixels: 600)
                } catch { return }
            }
            if !Task.isCancelled { previews[photo] = image }
        }
    }

    private func end() {
        guard !done else { return }
        done = true
        elapsed = story.duration
        finish()
    }
}
