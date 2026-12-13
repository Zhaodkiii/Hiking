import SwiftUI

enum InboxStyle {
    static func categoryTitle(_ value: String) -> String {
        switch value {
        case "destination": "地点"
        case "team": "队伍"
        case "direct": "私聊"
        default: "全部"
        }
    }

    static func timestamp(_ value: String?) -> String {
        guard let date = ChatDate.parse(value) else { return "" }
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDateInToday(date) {
            return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let today = calendar.startOfDay(for: Date())
        if let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day,
           (2..<7).contains(age) {
            return ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][calendar.component(.weekday, from: date) - 1]
        }
        let monthDay = "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
        if calendar.isDate(date, equalTo: today, toGranularity: .year) { return monthDay }
        return "\(calendar.component(.year, from: date))/\(monthDay)"
    }
}

struct InboxPortrait: View {
    let thread: ChatThread

    private var source: String? {
        thread.type == "direct" ? thread.avatarUrl : thread.coverUrl
    }

    var body: some View {
        ZStack {
            if thread.type == "direct" {
                Circle().fill(Color(red: 245/255, green: 229/255, blue: 212/255))
                Text(String(thread.title.trimmingCharacters(in: .whitespacesAndNewlines).suffix(1)))
                    .font(.headline)
                    .foregroundStyle(Color(red: 156/255, green: 83/255, blue: 43/255))
            } else {
                Circle().fill(Color(red: 226/255, green: 238/255, blue: 228/255))
                Image(systemName: "mountain.2").font(.title3)
                    .foregroundStyle(Color(red: 36/255, green: 102/255, blue: 73/255))
            }
            if thread.type == "direct" {
                AvatarPhoto(url: source)
            } else if let source, let url = URL(string: source), url.scheme == "https" {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color.clear }
                .id(url)
            }
        }
        .frame(width: 55, height: 55)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
