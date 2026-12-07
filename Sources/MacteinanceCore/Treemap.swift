import Foundation

public struct TreemapRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var area: Double { width * height }

    public static let zero = TreemapRect(x: 0, y: 0, width: 0, height: 0)
}

public enum Treemap {
    public static func layout(weights: [Double], in bounds: TreemapRect) -> [TreemapRect] {
        var rects = [TreemapRect](repeating: .zero, count: weights.count)
        let order = weights.indices.filter { weights[$0] > 0 }.sorted { weights[$0] > weights[$1] }
        let total = order.reduce(0) { $0 + weights[$1] }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return rects }

        let scale = bounds.area / total
        var remaining = bounds
        var row: [Int] = []
        var rowArea = 0.0

        func worstRatio(_ areas: [Double], sum: Double, side: Double) -> Double {
            guard let largest = areas.max(), let smallest = areas.min(), sum > 0, side > 0 else { return .infinity }
            let sideSquared = side * side
            let sumSquared = sum * sum
            return max(sideSquared * largest / sumSquared, sumSquared / (sideSquared * smallest))
        }

        func flush() {
            guard !row.isEmpty, rowArea > 0 else { return }
            if remaining.width >= remaining.height {
                let columnWidth = min(remaining.width, rowArea / remaining.height)
                var y = remaining.y
                for index in row {
                    let height = weights[index] * scale / columnWidth
                    rects[index] = TreemapRect(x: remaining.x, y: y, width: columnWidth, height: height)
                    y += height
                }
                remaining.x += columnWidth
                remaining.width -= columnWidth
            } else {
                let rowHeight = min(remaining.height, rowArea / remaining.width)
                var x = remaining.x
                for index in row {
                    let width = weights[index] * scale / rowHeight
                    rects[index] = TreemapRect(x: x, y: remaining.y, width: width, height: rowHeight)
                    x += width
                }
                remaining.y += rowHeight
                remaining.height -= rowHeight
            }
            row.removeAll(keepingCapacity: true)
            rowArea = 0
        }

        for index in order {
            let area = weights[index] * scale
            let side = min(remaining.width, remaining.height)
            let current = row.map { weights[$0] * scale }
            if row.isEmpty
                || worstRatio(current + [area], sum: rowArea + area, side: side)
                <= worstRatio(current, sum: rowArea, side: side)
            {
                row.append(index)
                rowArea += area
            } else {
                flush()
                row.append(index)
                rowArea = area
            }
        }
        flush()
        return rects
    }
}
