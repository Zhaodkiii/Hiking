import SwiftUI

struct ChatAlbumBubble: View {
    let message: ChatMessage
    let images: [ChatAttachment]
    @State private var expanded = false

    var body: some View {
        let stacked = !expanded && message.presentation == "stack" && images.count > 2
        let rows = message.presentation == "rows"
        let columns = images.count <= 4 ? 2 : 3
        let side: CGFloat = columns == 2 ? 98 : 65
        if stacked {
            VStack(alignment: .trailing, spacing: 4) {
                ZStack(alignment: .bottomTrailing) {
                    ForEach(Array(images.prefix(3).enumerated().reversed()), id: \.offset) { n, photo in
                        ChatImage(attachment: photo, hiddenInitially: false, message: message, tile: ChatPhotoLayout.stack, uploadCover: true)
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.background, lineWidth: 2))
                            .offset(x: CGFloat(n) * 6, y: -CGFloat(n) * 6)
                            .allowsHitTesting(n == 0)
                    }
                    Button { expanded = true } label: {
                        Label(L10n.ui("{1} 张", "\(images.count)"), systemImage: "square.stack.fill")
                            .font(.caption.bold()).padding(10).background(.black.opacity(0.6), in: Capsule())
                    }.foregroundStyle(.white).buttonStyle(.plain).padding(7)
                }.padding(.top, 12).padding(.trailing, 12)
            }
        } else if rows {
            VStack(spacing: 3) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, photo in
                    ChatImage(attachment: photo, hiddenInitially: false, message: message)
                }
            }
        } else {
            VStack(spacing: 4) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 2), count: columns), spacing: 2) {
                    ForEach(Array(images.enumerated()), id: \.offset) { _, photo in
                        ChatImage(attachment: photo, hiddenInitially: false, message: message, tile: side)
                    }
                }.frame(width: (side + 2) * CGFloat(columns) - 2)
                if expanded { Button(L10n.ui("收起图组")) { expanded = false }.font(.caption) }
            }
        }
    }
}
