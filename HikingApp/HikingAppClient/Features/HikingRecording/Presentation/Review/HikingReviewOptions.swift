import SwiftUI

enum HikingReviewOptions {
    static func reasons(for rating: Int) -> [String] {
        switch rating {
        case 1, 2: ["步道封闭", "私人领地", "路况差", "指引错误", "无卫生间"]
        case 3: ["拥挤", "停车难", "路况一般", "无卫生间"]
        case 4, 5: ["路况好", "风景好", "易停车", "人少", "有卫生间", "适合带狗"]
        default: []
        }
    }

    static let conditions = [
        ("昆虫多", "ant"), ("无昆虫", "ant.circle"), ("干燥", "sun.max"),
        ("泥泞", "drop"), ("尘土", "wind"), ("冰面", "thermometer.snowflake"),
        ("积雪", "snowflake"), ("杂草", "leaf"), ("障碍", "exclamationmark.triangle"),
        ("空气差", "aqi.medium"), ("垃圾", "trash"), ("有毒植物", "allergens"),
        ("野花", "camera.macro"), ("维护良好", "sparkles")
    ]

    static let difficulties: [(String, String, Color)] = [
        ("简单", "circle.fill", .green), ("中等", "square.fill", .orange),
        ("困难", "triangle.fill", .red), ("高强度", "diamond.fill", .brown)
    ]
}

/// Preserve each tag's natural width, wrapping at the form's current width or Dynamic Type size.
struct ReviewTagLayout: Layout {
    let spacing: CGFloat = 8

    private func arrangement(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for view in views {
            let size = view.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            usedWidth = max(usedWidth, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return (points, CGSize(width: width.isFinite ? width : usedWidth, height: y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrangement(subviews, width: bounds.width).points
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + points[index].x, y: bounds.minY + points[index].y),
                       anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
