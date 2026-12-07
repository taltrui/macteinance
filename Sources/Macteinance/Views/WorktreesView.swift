import MacteinanceCore
import SwiftUI

struct WorktreesView: View {
    @Environment(AppModel.self) private var model
    @State private var pending: [Worktree] = []
    @State private var isConfirming = false
    @State private var isEditingRoots = false
    @State private var isAddingRoot = false

    private var worktrees: WorktreesModel { model.worktrees }

    var body: some View {
        @Bindable var worktrees = model.worktrees
        VStack(spacing: 0) {
            resultBanners
            content
        }
        .task { worktrees.measureMissingSizes() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if worktrees.isDeleting || !worktrees.selection.isEmpty { selectionBar }
        }
        .toolbar {
            ToolbarItem {
                Picker("Sort", selection: $worktrees.sortOrder) {
                    ForEach(WorktreesModel.SortOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                .help("Sort worktrees")
            }
            ToolbarItem {
                Button("Scan Folders", systemImage: "folder.badge.gearshape") { isEditingRoots = true }
                    .help("Choose where to look for repositories")
                    .popover(isPresented: $isEditingRoots, arrowEdge: .bottom) { rootsEditor }
            }
            ToolbarItem {
                Button("Rescan", systemImage: "arrow.clockwise") { worktrees.scan(remeasuring: true) }
                    .disabled(worktrees.isBusy)
                    .help("Look for worktrees again")
            }
        }
        .fileImporter(isPresented: $isAddingRoot, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { worktrees.addRoot(url) }
        }
        .confirmationDialog(confirmationTitle, isPresented: $isConfirming) {
            confirmationButtons
        } message: {
            Text(confirmationMessage)
        }
    }

    private var pendingWithChanges: [Worktree] { pending.filter(worktrees.hasChanges) }
    private var pendingClean: [Worktree] { pending.filter { !worktrees.hasChanges($0) } }
    private var pendingSize: Int64 { pending.reduce(0) { $0 + (worktrees.sizes[$1.path] ?? 0) } }

    private func noun(_ count: Int) -> String {
        count == 1 ? "1 worktree" : "\(count) worktrees"
    }

    private var confirmationTitle: String {
        "Delete \(noun(pending.count))?"
    }

    private var confirmationMessage: String {
        var message = "\(pendingSize.byteString) is removed from disk. Branches and commits are kept."
        if pending.count == 1, !pendingWithChanges.isEmpty {
            message += " It has uncommitted changes that would be lost."
        } else if !pendingWithChanges.isEmpty {
            let verb = pendingWithChanges.count == 1 ? "has" : "have"
            message += " \(pendingWithChanges.count) of them \(verb) uncommitted changes that would be lost."
        }
        return message + " This cannot be undone."
    }

    @ViewBuilder private var confirmationButtons: some View {
        if pendingWithChanges.isEmpty {
            Button("Delete \(noun(pending.count))", role: .destructive) {
                worktrees.delete(pending, force: false)
            }
        } else {
            if !pendingClean.isEmpty {
                Button("Delete Only the \(pendingClean.count) Without Changes") {
                    worktrees.delete(pendingClean, force: false)
                }
            }
            Button(
                pending.count == 1 ? "Delete and Discard Changes" : "Delete All \(pending.count) and Discard Changes",
                role: .destructive
            ) {
                worktrees.delete(pending, force: true)
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func confirm(_ targets: [Worktree]) {
        pending = targets
        isConfirming = !targets.isEmpty
    }

    private var deletionProgress: String {
        worktrees.deletionsTotal == 1
            ? "Deleting 1 worktree"
            : "Deleting \(worktrees.deletionsTotal) worktrees, \(worktrees.deletionsFinished) done"
    }

    private var freeingMessage: String {
        let subject = worktrees.freeing == 1 ? "1 deleted worktree is" : "\(worktrees.freeing) deleted worktrees are"
        return "\(subject) still being removed from disk in the background."
    }

    @ViewBuilder private var resultBanners: some View {
        let removed = worktrees.lastRemovedCount ?? 0
        if removed > 0 || worktrees.freeing > 0 || !worktrees.failures.isEmpty || !worktrees.freeingFailures.isEmpty {
            VStack(spacing: 8) {
                if removed > 0 {
                    Banner(symbol: "checkmark.circle.fill", tint: .green, title: "Deleted \(noun(removed))") {
                        Button("Dismiss") { worktrees.dismissResult() }
                    }
                }
                if worktrees.freeing > 0 {
                    Banner(symbol: "hourglass", tint: .blue, title: "Freeing disk space", message: freeingMessage) {
                        ProgressView().controlSize(.small)
                    }
                }
                if !worktrees.failures.isEmpty {
                    Banner(
                        symbol: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: "\(noun(worktrees.failures.count)) could not be deleted",
                        message: worktrees.failures.prefix(4)
                            .map { "\($0.worktree.name): \($0.error ?? "")" }
                            .joined(separator: "\n")
                    ) {
                        Button("Dismiss") { worktrees.dismissResult() }
                    }
                }
                if !worktrees.freeingFailures.isEmpty {
                    Banner(
                        symbol: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: "\(noun(worktrees.freeingFailures.count)) could not be fully removed from disk",
                        message: worktrees.freeingFailures.prefix(4).joined(separator: "\n")
                    ) {
                        Button("Show in Finder") { worktrees.revealStagedFolders() }
                        Button("Dismiss") { worktrees.dismissFreeingFailures() }
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder private var content: some View {
        if worktrees.repositories.isEmpty {
            if worktrees.hasScanned, !worktrees.isScanning {
                ContentUnavailableView {
                    Label("No Linked Worktrees", systemImage: "arrow.triangle.branch")
                } description: {
                    Text("No repository under \(worktrees.roots.map(\.path.abbreviatingHome).joined(separator: ", ")) has extra worktrees.")
                } actions: {
                    Button("Scan Folders\u{2026}") { isEditingRoots = true }
                }
            } else {
                ProgressView("Looking for repositories")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            List {
                ForEach(worktrees.repositories) { repository in
                    Section {
                        ForEach(worktrees.linked(in: repository)) { worktree in
                            row(worktree)
                        }
                    } header: {
                        header(for: repository)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func header(for repository: GitRepository) -> some View {
        HStack(spacing: 8) {
            Text(repository.name)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(repository.root.abbreviatingHome)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text("\(noun(repository.linked.count)), \(worktrees.size(of: repository).byteString)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button(worktrees.isFullySelected(repository) ? "Deselect All" : "Select All") {
                worktrees.toggleAll(in: repository)
            }
            .controlSize(.small)
            .disabled(worktrees.isDeleting)
        }
        .padding(.vertical, 4)
    }

    private func row(_ worktree: Worktree) -> some View {
        let status = worktrees.statuses[worktree.path]
        return HStack(spacing: 10) {
            Toggle(
                worktree.name,
                isOn: Binding(
                    get: { worktrees.selection.contains(worktree.path) },
                    set: { worktrees.setSelected($0, worktree) }
                )
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(worktrees.isDeleting)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(worktree.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    badges(for: worktree, status: status)
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(worktree.branch ?? "detached at \(worktree.head.prefix(7))")
                        .font(.system(.callout, design: .monospaced))
                    Text(worktree.path.abbreviatingHome)
                        .truncationMode(.middle)
                        .padding(.leading, 6)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 12)
            if worktrees.deleting.contains(worktree.path) {
                ProgressView().controlSize(.small)
            }
            Text(status?.lastCommit?.formatted(.relative(presentation: .named)) ?? "")
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .trailing)
            Text(worktree.isPrunable ? "\u{2014}" : worktrees.sizes[worktree.path]?.byteString ?? "\u{2014}")
                .monospacedDigit()
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button("Reveal in Finder") { worktrees.reveal(worktree) }
            Button("Copy Path") { worktrees.copyPath(worktree) }
            Divider()
            Button("Delete\u{2026}", role: .destructive) { confirm([worktree]) }
                .disabled(worktrees.isBusy)
        }
    }

    @ViewBuilder private func badges(for worktree: Worktree, status: WorktreeStatus?) -> some View {
        if worktree.isPrunable {
            Badge(text: "folder missing", symbol: "questionmark.folder", tint: .red)
        }
        if worktree.isLocked {
            Badge(text: "locked", symbol: "lock.fill", tint: .secondary)
        }
        if let status {
            if status.changedFiles > 0 {
                Badge(text: status.changedFiles == 1 ? "1 change" : "\(status.changedFiles) changes", symbol: "pencil", tint: .orange)
            }
            if status.ahead > 0 {
                Badge(text: "\(status.ahead) unpushed", symbol: "arrow.up", tint: .blue)
            }
            if status.upstream == nil, worktree.branch != nil {
                Badge(text: "no upstream", tint: .secondary)
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            if worktrees.isDeleting {
                ProgressView().controlSize(.small)
                Text(deletionProgress)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            } else {
                Text("\(noun(worktrees.selection.count)) selected, \(worktrees.selectedSize.byteString)")
                    .monospacedDigit()
                Spacer()
                Button("Deselect All") { worktrees.selection.removeAll() }
                Button("Delete\u{2026}", role: .destructive) { confirm(worktrees.selectedWorktrees) }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(worktrees.isBusy)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var rootsEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Folders to scan")
                .font(.headline)
            Text("Repositories up to five levels deep are found. Hidden folders are skipped.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(worktrees.roots, id: \.self) { root in
                HStack {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(root.path.abbreviatingHome)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { worktrees.removeRoot(root) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(worktrees.isBusy)
                }
            }
            Divider()
            HStack {
                Button("Add Folder\u{2026}") { isAddingRoot = true }
                Spacer()
                Button("Reset to Home") { worktrees.resetRoots() }
                    .disabled(worktrees.isBusy)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
