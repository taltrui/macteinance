import AppKit
import MacteinanceCore
import SwiftUI

struct CleanupView: View {
    private static let visibleEntryLimit = 100

    @Environment(AppModel.self) private var model
    @State private var expanded: Set<String> = []
    @State private var isConfirming = false

    private var cleanup: CleanupModel { model.cleanup }

    var body: some View {
        VStack(spacing: 0) {
            summary
            if let outcome = cleanup.lastOutcome {
                outcomeBanner(outcome)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            Divider()
            content
        }
        .toolbar {
            ToolbarItem {
                Button("Rescan", systemImage: "arrow.clockwise") { cleanup.scan() }
                    .disabled(cleanup.isBusy)
                    .help("Measure everything again")
            }
        }
        .confirmationDialog(confirmationTitle, isPresented: $isConfirming) {
            Button(cleanup.selectedSize > 0 ? "Delete \(cleanup.selectedSize.byteString)" : "Clean Up", role: .destructive) {
                cleanup.clean()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(selectedItemCount.formatted()) items in \(cleanup.selectedCount) locations are deleted immediately, without going to the Trash. This cannot be undone.")
        }
    }

    private var selectedItemCount: Int {
        cleanup.requests.reduce(0) { $0 + max($1.entries.count, 1) }
    }

    private var confirmationTitle: String {
        cleanup.selectedSize > 0
            ? "Permanently delete \(cleanup.selectedSize.byteString)?"
            : "Run the selected cleanups?"
    }

    private var summary: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(cleanup.selectedSize.byteString)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(summaryCaption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            if cleanup.isCleaning {
                ProgressView().controlSize(.small)
                Text("Cleaning \(cleanup.progressTitle ?? "")")
                    .foregroundStyle(.secondary)
            } else if cleanup.isScanning {
                ProgressView().controlSize(.small)
                Text("Measuring")
                    .foregroundStyle(.secondary)
            }
            Button("Clean Up\u{2026}") { isConfirming = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(cleanup.isBusy || cleanup.selectedCount == 0)
        }
        .padding(16)
    }

    private var summaryCaption: String {
        var caption = "selected of \(cleanup.totalSize.byteString) found in \(cleanup.results.count) locations"
        if cleanup.hasUnsizedSelection { caption += ", plus cleanups whose size is unknown" }
        return caption
    }

    @ViewBuilder private func outcomeBanner(_ outcome: CleanupOutcome) -> some View {
        VStack(spacing: 8) {
            if outcome.removedCount > 0 || outcome.failures.isEmpty {
                Banner(
                    symbol: "checkmark.circle.fill",
                    tint: .green,
                    title: "Freed \(outcome.freedBytes.byteString)",
                    message: "\(outcome.removedCount.formatted()) items removed."
                ) {
                    Button("Dismiss") { cleanup.dismissOutcome() }
                }
            }
            if !outcome.failures.isEmpty {
                Banner(
                    symbol: "exclamationmark.triangle.fill",
                    tint: .orange,
                    title: "\(outcome.failures.count.formatted()) items could not be removed",
                    message: outcome.failures.prefix(3).map { "\(($0.subject as NSString).lastPathComponent): \($0.message)" }
                        .joined(separator: "\n")
                ) {
                    Button("Dismiss") { cleanup.dismissOutcome() }
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if cleanup.results.isEmpty {
            if cleanup.hasScanned {
                ContentUnavailableView(
                    "Nothing to Clean",
                    systemImage: "sparkles",
                    description: Text("No caches, logs or leftovers were found.")
                )
            } else {
                ProgressView("Measuring caches")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List {
                ForEach(CleanupGroup.allCases) { group in
                    let results = cleanup.results(in: group)
                    if !results.isEmpty {
                        Section(group.rawValue) {
                            ForEach(results) { result in
                                row(result)
                                if expanded.contains(result.id) { entries(of: result) }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ result: CleanupScanResult) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle(
                result.target.title,
                isOn: Binding(get: { cleanup.isEnabled(result) }, set: { cleanup.setEnabled($0, for: result) })
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!cleanup.isSelectable(result) || cleanup.isBusy)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(result.target.title)
                        .fontWeight(.medium)
                    if result.target.safety == .review {
                        Badge(text: "Review first", tint: .orange)
                    }
                    if result.needsFullDiskAccess {
                        Badge(text: "Needs Full Disk Access", symbol: "lock.fill", tint: .orange)
                    }
                }
                Text(result.target.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Text(sizeLabel(for: result))
                .monospacedDigit()
                .foregroundStyle(cleanup.isEnabled(result) ? .primary : .secondary)
            Button {
                if !expanded.insert(result.id).inserted { expanded.remove(result.id) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(expanded.contains(result.id) ? 90 : 0))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(result.entries.isEmpty ? 0 : 1)
            .disabled(result.entries.isEmpty)
            .accessibilityLabel("Show items in \(result.target.title)")
        }
        .padding(.vertical, 3)
    }

    private func sizeLabel(for result: CleanupScanResult) -> String {
        guard let total = result.estimatedSize else { return "Size unknown" }
        let selected = cleanup.selectedSize(of: result)
        if cleanup.isEnabled(result), selected != total {
            return "\(selected.byteString) of \(total.byteString)"
        }
        return total.byteString
    }

    @ViewBuilder private func entries(of result: CleanupScanResult) -> some View {
        ForEach(result.entries.prefix(Self.visibleEntryLimit)) { entry in
            HStack(spacing: 10) {
                Toggle(
                    entry.name,
                    isOn: Binding(get: { cleanup.isIncluded(entry) }, set: { cleanup.setIncluded($0, for: entry) })
                )
                .labelsHidden()
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .disabled(!cleanup.isEnabled(result) || cleanup.isBusy)
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Text(entry.size.byteString)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Color.clear.frame(width: 16)
            }
            .font(.callout)
            .padding(.leading, 28)
            .contextMenu {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            }
        }
        if result.entries.count > Self.visibleEntryLimit {
            Text("and \((result.entries.count - Self.visibleEntryLimit).formatted()) smaller items")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.leading, 56)
        }
    }
}
