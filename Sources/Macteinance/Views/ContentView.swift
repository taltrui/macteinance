import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(AppSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .badge(badge(for: section))
                        .tag(section)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            detail
                .navigationTitle(model.section.title)
        }
    }

    private var selection: Binding<AppSection?> {
        Binding(
            get: { model.section },
            set: { if let section = $0 { model.section = section } }
        )
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .overview: OverviewView()
        case .disk: DiskView()
        case .cleanup: CleanupView()
        case .updates: UpdatesView()
        case .worktrees: WorktreesView()
        }
    }

    private func badge(for section: AppSection) -> Text? {
        switch section {
        case .overview, .disk:
            nil
        case .cleanup:
            model.cleanup.selectedSize > 0 ? Text(model.cleanup.selectedSize.byteString) : nil
        case .updates:
            model.updates.totalCount > 0 ? Text("\(model.updates.totalCount)") : nil
        case .worktrees:
            model.worktrees.allLinked.isEmpty ? nil : Text("\(model.worktrees.allLinked.count)")
        }
    }
}
