import MacteinanceCore
import SwiftUI

extension UpdateSource {
    var symbol: String {
        switch self {
        case .macOS: "apple.logo"
        case .appStore: "bag"
        case .homebrew: "mug"
        case .npm: "shippingbox"
        case .pnpm: "shippingbox.fill"
        }
    }

    var bulkTitle: String {
        switch self {
        case .macOS: "Open Software Update"
        case .appStore: "Open App Store"
        case .homebrew, .npm, .pnpm: "Update All"
        }
    }

    var itemActionTitle: String {
        switch self {
        case .macOS: "Install\u{2026}"
        case .appStore: "View"
        case .homebrew, .npm, .pnpm: "Update"
        }
    }
}

struct UpdatesView: View {
    @Environment(AppModel.self) private var model

    private var updates: UpdatesModel { model.updates }

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(updates.visibleSources) { source in
                    Section {
                        rows(for: source)
                    } header: {
                        header(for: source)
                    }
                }
            }
            .listStyle(.inset)
            if let job = updates.job {
                Divider()
                JobLogView(job: job) { updates.dismissJob() }
            }
        }
        .toolbar {
            ToolbarItem {
                if let lastChecked = updates.lastChecked, !updates.isChecking {
                    Text("Checked \(lastChecked.formatted(date: .omitted, time: .shortened))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            }
            ToolbarItem {
                Button("Check Now", systemImage: "arrow.clockwise") { updates.checkAll() }
                    .disabled(updates.isChecking || updates.isJobRunning)
                    .help("Check every source again")
            }
        }
    }

    private func header(for source: UpdateSource) -> some View {
        let items = updates.items(for: source)
        return HStack(spacing: 8) {
            Label(source.title, systemImage: source.symbol)
                .font(.headline)
                .foregroundStyle(.primary)
            if !items.isEmpty {
                Badge(text: "\(items.count)", tint: .accentColor)
            }
            if case .checking = updates.states[source] {
                ProgressView().controlSize(.small)
            }
            Spacer()
            if let action = UpdatePlanner.bulkAction(for: source, items: items) {
                Button(source.bulkTitle) {
                    updates.perform(action, title: "\(source.title): update all", source: source)
                }
                .controlSize(.small)
                .disabled(updates.isJobRunning && !isLink(action))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func rows(for source: UpdateSource) -> some View {
        switch updates.states[source] {
        case .checking:
            Text("Checking\u{2026}")
                .foregroundStyle(.secondary)
        case .loaded(let items) where items.isEmpty:
            Label("Up to date", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.multicolor)
        case .loaded(let items):
            ForEach(items) { item in
                row(item)
            }
        case .failed(let message):
            HStack {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Retry") { updates.check(source) }
                    .controlSize(.small)
            }
        case .unavailable, nil:
            EmptyView()
        }
    }

    private func row(_ item: UpdateItem) -> some View {
        HStack(spacing: 10) {
            Text(item.name)
                .fontWeight(.medium)
                .lineLimit(1)
            if let note = item.note {
                Badge(text: note, tint: note.hasPrefix("requires") ? .orange : .secondary)
            }
            Spacer(minLength: 12)
            Text(versionLabel(for: item))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let action = item.action {
                Button(item.source.itemActionTitle) {
                    updates.perform(action, title: "\(item.source.title): \(item.name)", source: item.source)
                }
                .controlSize(.small)
                .disabled(updates.isJobRunning && !isLink(action))
                .frame(width: 72, alignment: .trailing)
            } else {
                Color.clear.frame(width: 72, height: 1)
            }
        }
        .padding(.vertical, 2)
    }

    private func versionLabel(for item: UpdateItem) -> String {
        guard let installed = item.installedVersion else { return item.availableVersion }
        return "\(installed) \u{2192} \(item.availableVersion)"
    }

    private func isLink(_ action: UpdateAction) -> Bool {
        if case .open = action { return true }
        return false
    }
}

struct JobLogView: View {
    let job: UpdatesModel.Job
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if job.isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: job.status == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(job.status == 0 ? .green : .red)
                }
                Text(job.title)
                    .fontWeight(.medium)
                if let status = job.status, status != 0 {
                    Text("failed with status \(status)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", systemImage: "xmark") { onDismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(job.isRunning)
                    .help("Close the log")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                Text(job.log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 180)
            .background(.background.secondary)
        }
    }
}
