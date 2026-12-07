import MacteinanceCore
import SwiftUI

struct TreemapView: View {
    private struct Cell {
        let node: DiskNode?
        let index: Int
        let rect: CGRect
        let inner: [(name: String, rect: CGRect)]
    }

    private static let maximumCells = 120
    private static let maximumInnerCells = 40
    private static let headerHeight: CGFloat = 18

    let nodes: [DiskNode]
    let smallerSize: Int64
    @Binding var hovered: DiskNode.ID?
    let onOpen: (DiskNode) -> Void

    var body: some View {
        GeometryReader { proxy in
            let cells = layout(in: proxy.size)
            Canvas { context, _ in
                for cell in cells { draw(cell, in: &context) }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hovered = cells.first { $0.rect.contains(location) }?.node?.id
                case .ended: hovered = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                if let node = cells.first(where: { $0.rect.contains(tap.location) })?.node { onOpen(node) }
            })
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Treemap of the current folder")
    }

    private func layout(in size: CGSize) -> [Cell] {
        let shown = Array(nodes.prefix(Self.maximumCells))
        let remainder = nodes.dropFirst(Self.maximumCells).reduce(smallerSize) { $0 + $1.size }
        var weights = shown.map { Double($0.size) }
        if remainder > 0 { weights.append(Double(remainder)) }
        let rects = Treemap.layout(weights: weights, in: TreemapRect(x: 0, y: 0, width: size.width, height: size.height))
        return rects.enumerated().map { index, rect in
            let frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            guard index < shown.count else { return Cell(node: nil, index: index, rect: frame, inner: []) }
            return Cell(node: shown[index], index: index, rect: frame, inner: innerLayout(of: shown[index], in: frame))
        }
    }

    private func innerLayout(of node: DiskNode, in frame: CGRect) -> [(name: String, rect: CGRect)] {
        guard node.isDirectory, frame.width > 90, frame.height > 60 else { return [] }
        let children = Array(node.children.prefix(Self.maximumInnerCells))
        let remainder = node.size - children.reduce(0) { $0 + $1.size }
        var weights = children.map { Double($0.size) }
        if remainder > 0 { weights.append(Double(remainder)) }
        let bounds = TreemapRect(
            x: frame.minX + 2,
            y: frame.minY + Self.headerHeight,
            width: frame.width - 4,
            height: frame.height - Self.headerHeight - 2
        )
        return Treemap.layout(weights: weights, in: bounds).enumerated().map { index, rect in
            (
                name: index < children.count ? children[index].name : "",
                rect: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            )
        }
    }

    private func draw(_ cell: Cell, in context: inout GraphicsContext) {
        let color = cell.node == nil ? Color(nsColor: .systemGray) : Palette.color(at: cell.index)
        let frame = cell.rect.insetBy(dx: 0.75, dy: 0.75)
        guard frame.width > 0, frame.height > 0 else { return }
        let isHovered = cell.node != nil && cell.node?.id == hovered
        context.fill(Path(roundedRect: frame, cornerRadius: 3), with: .color(color.opacity(cell.inner.isEmpty ? 0.85 : 0.45)))

        for (position, inner) in cell.inner.enumerated() {
            let rect = inner.rect.insetBy(dx: 0.5, dy: 0.5)
            guard rect.width > 0.5, rect.height > 0.5 else { continue }
            let shade = 0.95 - 0.4 * Double(position) / Double(max(cell.inner.count - 1, 1))
            context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(shade)))
            if !inner.name.isEmpty, rect.width > 64, rect.height > 20 {
                label(inner.name, at: CGPoint(x: rect.minX + 4, y: rect.minY + 3), clippedTo: rect, font: .caption2, in: context)
            }
        }

        if frame.width > 44, frame.height > 16 {
            let title = cell.node?.name ?? "Smaller items"
            label(title, at: CGPoint(x: frame.minX + 5, y: frame.minY + 2), clippedTo: frame, font: .caption.weight(.semibold), in: context)
            if cell.inner.isEmpty, frame.height > 34, let node = cell.node {
                label(node.size.byteString, at: CGPoint(x: frame.minX + 5, y: frame.minY + 17), clippedTo: frame, font: .caption2, in: context)
            }
        }
        if isHovered {
            context.stroke(Path(roundedRect: frame.insetBy(dx: 1, dy: 1), cornerRadius: 3), with: .color(.white), lineWidth: 2)
        }
    }

    private func label(_ text: String, at point: CGPoint, clippedTo rect: CGRect, font: Font, in context: GraphicsContext) {
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 3, dy: 0)))
        clipped.draw(Text(text).font(font).foregroundStyle(.white), at: point, anchor: .topLeading)
    }
}
