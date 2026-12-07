import MacteinanceCore
import SwiftUI

struct DiskView: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: DiskNode.ID?
    @State private var pendingTrash: DiskNode?
    @State private var isChoosingFolder = false

    private var disk: DiskModel { model.disk }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if disk.visibleChildren.isEmpty, disk.visibleSmallerCount == 0 {
                placeholder
            } else {
                TreemapView(
                    nodes: disk.visibleChildren,
                    smallerSize: disk.visibleSmallerSize,
                    hovered: $hovered,
                    onOpen: disk.open
                )
                .frame(minHeight: 180, idealHeight: 260, maxHeight: 300)
                .padding(12)
                Divider()
                list
            }
        }
        .toolbar { toolbar }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { disk.select(.custom(url)) }
        }
        .confirmationDialog(
            "Move \u{201C}\(pendingTrash?.name ?? "")\u{201D} to the Trash?",
            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }),
            presenting: pendingTrash
        ) { node in
            Button("Move to Trash", role: .destructive) { disk.moveToTrash(node) }
            Button("Cancel", role: .cancel) {}
        } message: { node in
            Text("\(node.size.byteString) in \(disk.url(for: node).path.abbreviatingHome). You can restore it from the Trash until the Trash is emptied.")
        }
        .alert(
            "Could not move to the Trash",
            isPresented: Binding(get: { disk.errorMessage != nil }, set: { if !$0 { disk.errorMessage = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(disk.errorMessage ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    crumb(disk.rootTitle, depth: 0)
                    ForEach(Array(disk.path.enumerated()), id: \.element.id) { index, node in
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                        crumb(node.name, depth: index + 1)
                    }
                }
            }
            HStack(spacing: 6) {
                if disk.isScanning {
                    ProgressView().controlSize(.small)
                    Text("\(disk.root == nil ? "Scanning" : "Rescanning"), \(disk.scannedFiles.compactString) files and \(disk.scannedBytes.byteString) so far")
                } else if let snapshot = disk.snapshot {
                    Text(summary(of: snapshot))
                } else {
                    Text("Scan stopped")
                }
                if disk.unreadable > 0 {
                    Text("\(disk.unreadable) folders could not be read")
                        .foregroundStyle(.orange)
                        .help("Grant Full Disk Access in System Settings to include protected folders.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summary(of snapshot: DiskSnapshot) -> String {
        let shown = disk.path.last ?? snapshot.root
        let text = "\(shown.size.byteString) in \(shown.fileCount.compactString) files"
        guard disk.path.isEmpty else { return text }
        if disk.isRestored {
            return text + ", scanned \(snapshot.date.formatted(.relative(presentation: .named)))"
        }
        let elapsed = Duration.seconds(snapshot.seconds)
        return text + ", scanned in \(elapsed.formatted(.units(allowed: [.minutes, .seconds], fractionalPart: .show(length: 1))))"
    }

    private func crumb(_ title: String, depth: Int) -> some View {
        let isCurrent = depth == disk.path.count
        return Button(title) { disk.navigate(toDepth: depth) }
            .buttonStyle(.plain)
            .font(.headline)
            .foregroundStyle(isCurrent ? .primary : .secondary)
            .disabled(isCurrent)
    }

    @ViewBuilder private var placeholder: some View {
        if disk.isScanning {
            ProgressView("Scanning \(disk.rootTitle)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if disk.root == nil {
            ContentUnavailableView {
                Label("No Scan", systemImage: "internaldrive")
            } description: {
                Text("The last scan was stopped before it finished.")
            } actions: {
                Button("Scan \(disk.rootTitle)") { disk.scan() }
            }
        } else {
            ContentUnavailableView("Empty Folder", systemImage: "folder", description: Text("Nothing here takes up space."))
        }
    }

    private var list: some View {
        let children = disk.visibleChildren
        let total = max(disk.visibleTotal, 1)
        return List {
            ForEach(Array(children.enumerated()), id: \.element.id) { index, node in
                row(node, index: index, total: total)
            }
            if disk.visibleSmallerCount > 0 {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(nsColor: .systemGray))
                        .frame(width: 10, height: 10)
                    Image(systemName: "square.stack.3d.up")
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text(disk.visibleSmallerCount == 1 ? "1 item under 1 MB" : "\(disk.visibleSmallerCount.formatted()) items under 1 MB")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(disk.visibleSmallerSize.byteString)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 84, alignment: .trailing)
                    Color.clear.frame(width: 10)
                }
            }
        }
        .listStyle(.inset)
    }

    private func row(_ node: DiskNode, index: Int, total: Int64) -> some View {
        let fraction = Double(node.size) / Double(total)
        return Button {
            disk.open(node)
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Palette.color(at: index))
                    .frame(width: 10, height: 10)
                Image(systemName: node.isDirectory ? "folder.fill" : "doc")
                    .foregroundStyle(node.isDirectory ? Color.accentColor : .secondary)
                    .frame(width: 18)
                Text(node.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                SizeBar(fraction: fraction, color: Palette.color(at: index))
                    .frame(width: 140)
                Text(fraction.formatted(.percent.precision(.fractionLength(1))))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 54, alignment: .trailing)
                Text(node.size.byteString)
                    .monospacedDigit()
                    .frame(width: 84, alignment: .trailing)
                if disk.isPending(node) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 10)
                        .help("Still scanning this folder")
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .opacity(node.isDirectory ? 1 : 0)
                        .frame(width: 10)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(node.name), \(node.size.byteString)")
        .listRowBackground(hovered == node.id ? Color.accentColor.opacity(0.12) : nil)
        .onHover { hovered = $0 ? node.id : (hovered == node.id ? nil : hovered) }
        .contextMenu {
            Button("Reveal in Finder") { disk.reveal(node) }
            Button("Copy Path") { disk.copyPath(node) }
            Divider()
            Button("Move to Trash\u{2026}", role: .destructive) { pendingTrash = node }
                .disabled(disk.isScanning)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem {
            Menu {
                Toggle("Home", isOn: choiceBinding(.home))
                Toggle("Macintosh HD", isOn: choiceBinding(.volume))
                if case .custom(let url) = disk.choice {
                    Toggle(url.lastPathComponent, isOn: .constant(true))
                }
                Divider()
                Button("Choose Folder\u{2026}") { isChoosingFolder = true }
            } label: {
                Label(disk.rootTitle, systemImage: "folder")
                    .labelStyle(.titleAndIcon)
            }
            .help("Choose what to scan")
        }
        ToolbarItem {
            if disk.isScanning {
                Button("Stop", systemImage: "stop.fill") { disk.cancel() }
                    .help("Stop scanning")
            } else {
                Button("Rescan", systemImage: "arrow.clockwise") { disk.scan() }
                    .help("Scan again")
            }
        }
    }

    private func choiceBinding(_ choice: DiskModel.RootChoice) -> Binding<Bool> {
        Binding(get: { disk.choice == choice }, set: { if $0 { disk.select(choice) } })
    }
}
