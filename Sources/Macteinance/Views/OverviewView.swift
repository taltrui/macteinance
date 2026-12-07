import MacteinanceCore
import SwiftUI

struct CapacitySegment: Identifiable {
    enum Style {
        case folder(Int)
        case other
        case purgeable
        case free
    }

    let label: String
    let bytes: Int64
    let style: Style

    var id: String { label }

    var color: Color {
        switch style {
        case .folder(let index): Palette.color(at: index)
        case .other: Color(nsColor: .systemGray)
        case .purgeable: Color(nsColor: .systemGray).opacity(0.45)
        case .free: Color(nsColor: .quaternaryLabelColor)
        }
    }

    static func segments(volume: VolumeInfo, folders: [DiskNode]) -> [CapacitySegment] {
        let threshold = volume.total / 100
        var top = Array(folders.filter { $0.size >= threshold }.prefix(6)).map { (name: $0.name, bytes: $0.size) }
        let scanned = top.reduce(0) { $0 + $1.bytes }
        if scanned > volume.used, scanned > 0 {
            let scale = Double(volume.used) / Double(scanned)
            top = top.map { (name: $0.name, bytes: Int64(Double($0.bytes) * scale)) }
        }
        var segments = top.enumerated().map { CapacitySegment(label: $1.name, bytes: $1.bytes, style: .folder($0)) }
        let other = volume.used - top.reduce(0) { $0 + $1.bytes }
        if other > 0 {
            segments.append(CapacitySegment(label: top.isEmpty ? "Used" : "Everything else", bytes: other, style: .other))
        }
        if volume.purgeable > 0 {
            segments.append(CapacitySegment(label: "Purgeable", bytes: volume.purgeable, style: .purgeable))
        }
        segments.append(CapacitySegment(label: "Free", bytes: volume.free, style: .free))
        return segments
    }
}

struct CapacityBar: View {
    let segments: [CapacitySegment]
    let total: Int64

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 1.5) {
                ForEach(segments) { segment in
                    Rectangle()
                        .fill(segment.color)
                        .frame(width: max(0, proxy.size.width * Double(segment.bytes) / Double(max(total, 1)) - 1.5))
                        .help("\(segment.label): \(segment.bytes.byteString)")
                }
            }
        }
        .frame(height: 24)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.25), value: segments.map(\.bytes))
    }
}

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let volume = model.volume {
                    volumeCard(volume)
                }
                if !model.hasFullDiskAccess {
                    FullDiskAccessBanner()
                }
                HStack(alignment: .top, spacing: 12) {
                    cleanupCard
                    updatesCard
                    worktreesCard
                }
                largestCard
            }
            .padding(20)
        }
        .toolbar {
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                    .help("Rescan everything")
            }
        }
    }

    private var scannedFolders: [DiskNode] {
        model.disk.choice == .home ? model.disk.topLevel : []
    }

    private func volumeCard(_ volume: VolumeInfo) -> some View {
        let segments = CapacitySegment.segments(volume: volume, folders: scannedFolders)
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(volume.name)
                            .font(.title2.weight(.semibold))
                        Text("\(volume.used.byteString) used of \(volume.total.byteString)")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(volume.available.byteString)
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text("available")
                            .foregroundStyle(.secondary)
                    }
                }
                CapacityBar(segments: segments, total: volume.total)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(segments) { segment in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(segment.color)
                                .frame(width: 10, height: 10)
                            Text(segment.label)
                                .lineLimit(1)
                            Text(segment.bytes.byteString)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .font(.callout)
                    }
                }
                if model.disk.isScanning, model.disk.choice == .home {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Scanning home folder, \(model.disk.scannedFiles.compactString) files so far")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private var cleanupCard: some View {
        let cleanup = model.cleanup
        let loading = cleanup.isScanning && !cleanup.hasScanned
        return SummaryCard(
            symbol: AppSection.cleanup.symbol,
            title: "Clean Up",
            value: loading ? nil : cleanup.selectedSize.byteString,
            caption: loading
                ? "Measuring caches"
                : cleanup.selectedSize == 0
                ? "Nothing to clean right now"
                : "safe to delete in \(cleanup.selectedCount) locations"
        ) { model.section = .cleanup }
    }

    private var updatesCard: some View {
        let updates = model.updates
        let loading = updates.isChecking && updates.totalCount == 0
        return SummaryCard(
            symbol: AppSection.updates.symbol,
            title: "Updates",
            value: loading ? nil : "\(updates.totalCount)",
            caption: loading
                ? "Checking for updates"
                : updates.totalCount == 0
                ? "Everything is up to date"
                : updates.isChecking ? "available so far" : "updates available"
        ) { model.section = .updates }
    }

    private var worktreesCard: some View {
        let worktrees = model.worktrees
        let loading = worktrees.isScanning && !worktrees.hasScanned
        let count = worktrees.allLinked.count
        let repositories = worktrees.repositories.count
        return SummaryCard(
            symbol: AppSection.worktrees.symbol,
            title: "Worktrees",
            value: loading ? nil : "\(count)",
            caption: loading
                ? "Looking for repositories"
                : count == 0
                ? "No linked worktrees found"
                : (repositories == 1 ? "in 1 repository" : "in \(repositories) repositories") + sizeCaption(of: worktrees)
        ) { model.section = .worktrees }
    }

    private func sizeCaption(of worktrees: WorktreesModel) -> String {
        let total = worktrees.totalSize
        guard total > 0 else { return "" }
        return worktrees.missingSizes == 0 ? ", \(total.byteString)" : ", at least \(total.byteString)"
    }

    @ViewBuilder private var largestCard: some View {
        let folders = Array(scannedFolders.prefix(8))
        if let largest = folders.first {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Largest in Home")
                            .font(.headline)
                        if model.disk.isRestored, let snapshot = model.disk.snapshot {
                            Text("scanned \(snapshot.date.formatted(.relative(presentation: .named)))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Show All") { model.section = .disk }
                            .buttonStyle(.link)
                    }
                    ForEach(Array(folders.enumerated()), id: \.element.id) { index, node in
                        Button {
                            model.disk.jump(to: node)
                            model.section = .disk
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                                    .foregroundStyle(Palette.color(at: index))
                                    .frame(width: 18)
                                Text(node.name)
                                    .lineLimit(1)
                                    .frame(width: 180, alignment: .leading)
                                SizeBar(fraction: Double(node.size) / Double(max(largest.size, 1)), color: Palette.color(at: index))
                                Text(node.size.byteString)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 84, alignment: .trailing)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct SummaryCard: View {
    let symbol: String
    let title: String
    let value: String?
    let caption: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(title, systemImage: symbol)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    if let value {
                        Text(value)
                            .font(.system(size: 28, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(height: 34)
                    }
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
