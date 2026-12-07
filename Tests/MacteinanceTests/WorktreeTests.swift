import Foundation
import Testing
@testable import MacteinanceCore

@Suite struct WorktreeParserTests {
    @Test func listMarksMainDetachedLockedAndPrunableEntries() {
        let porcelain = """
        worktree /repos/api
        HEAD 3bf47cc1bf2d9f0afba5b8883bda0cc535d70bc5
        branch refs/heads/production

        worktree /private/tmp/api-p2
        HEAD 0ce1a98507514044f1490580394f59946445f0e5
        detached
        prunable gitdir file points to non-existent location

        worktree /repos/api feature
        HEAD 05db4d3c37866674f330c5d68794316cd1a23e03
        branch refs/heads/feature/atelier-staging
        locked needed for the demo

        """
        let worktrees = WorktreeParser.parseList(porcelain)

        #expect(worktrees.map(\.path) == ["/repos/api", "/private/tmp/api-p2", "/repos/api feature"])
        #expect(worktrees.map(\.isMain) == [true, false, false])
        #expect(worktrees.map(\.branch) == ["production", nil, "feature/atelier-staging"])
        #expect(worktrees[1].isPrunable)
        #expect(worktrees[1].prunableReason == "gitdir file points to non-existent location")
        #expect(worktrees[2].lockReason == "needed for the demo")
        #expect(!worktrees[0].isLocked)
        #expect(worktrees[2].name == "api feature")
    }

    @Test func bareRepositoriesAreTheMainEntry() {
        let worktrees = WorktreeParser.parseList("worktree /repos/api.git\nbare\n\nworktree /repos/wt\nHEAD abc\nbranch refs/heads/x\nlocked\n")
        #expect(worktrees.map(\.isBare) == [true, false])
        #expect(worktrees[1].isLocked)
        #expect(WorktreeParser.parseList("").isEmpty)
    }

    @Test func statusCountsChangesAndTracksUpstreamDivergence() {
        let output = """
        # branch.oid 3bf47cc1bf2d9f0afba5b8883bda0cc535d70bc5
        # branch.head feature/x
        # branch.upstream origin/feature/x
        # branch.ab +2 -5
        1 .M N... 100644 100644 100644 abc def src/app.ts
        ? notes.txt
        ? scratch/
        """
        let status = WorktreeParser.parseStatus(output, lastCommit: nil)
        #expect(status.changedFiles == 3)
        #expect(status.upstream == "origin/feature/x")
        #expect(status.ahead == 2)
        #expect(status.behind == 5)

        let clean = WorktreeParser.parseStatus("# branch.oid abc\n# branch.head local-only\n", lastCommit: nil)
        #expect(clean.changedFiles == 0)
        #expect(clean.upstream == nil)
        #expect(clean.ahead == 0)
    }
}

@Suite struct GitWorktreeIntegrationTests {
    private func makeRepository(_ sandbox: Sandbox) async throws -> URL {
        let repo = try sandbox.directory("projects/app")
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try sandbox.file("projects/app/README.md", bytes: 16)
        try await git("add", ".", in: repo)
        try await git("commit", "--quiet", "-m", "initial", in: repo)
        try await git("worktree", "add", "--quiet", "-b", "clean", sandbox.path("projects/app-clean").path, in: repo)
        try await git("worktree", "add", "--quiet", "-b", "dirty", sandbox.path("projects/app-dirty").path, in: repo)
        try await git("worktree", "add", "--quiet", "-b", "gone", sandbox.path("elsewhere/app-gone").path, in: repo)
        try sandbox.file("projects/app-dirty/untracked.txt", bytes: 8)
        try FileManager.default.removeItem(at: sandbox.path("elsewhere/app-gone"))
        return repo
    }

    private func worktree(_ name: String, in repository: GitRepository?) throws -> Worktree {
        try #require(repository?.linked.first { $0.name == name })
    }

    @Test func discoversRepositoriesWithEveryLinkedWorktree() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let repo = try await makeRepository(sandbox)
        let solo = try sandbox.directory("projects/nested/solo")
        try await git("init", "--quiet", in: solo)
        try sandbox.directory("projects/node_modules/dep/.git")
        try sandbox.directory("projects/too/deep/for/the/limit/.git")

        let repositories = await GitWorktrees.repositories(roots: [sandbox.path("projects")], maxDepth: 3, environment: systemTools)

        #expect(repositories.map(\.root) == [repo.path, solo.path])
        let app = try #require(repositories.first)
        #expect(app.main?.path == repo.path)
        #expect(app.main?.branch == "main")
        let linked = app.linked.sorted { $0.name < $1.name }
        #expect(linked.map(\.name) == ["app-clean", "app-dirty", "app-gone"])
        #expect(linked.map(\.branch) == ["clean", "dirty", "gone"])
        #expect(linked.map(\.isPrunable) == [false, false, true])
        #expect(repositories.last?.linked.isEmpty == true)
    }

    @Test func aLinkedWorktreeLeadsBackToARepositoryOutsideTheScanRoots() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let repo = try sandbox.directory("hidden/app")
        try await git("init", "--quiet", "--initial-branch=main", in: repo)
        try sandbox.file("hidden/app/README.md", bytes: 16)
        try await git("add", ".", in: repo)
        try await git("commit", "--quiet", "-m", "initial", in: repo)
        try await git("worktree", "add", "--quiet", "-b", "one", sandbox.path("visible/app-one").path, in: repo)
        try await git("worktree", "add", "--quiet", "-b", "two", sandbox.path("visible/app-two").path, in: repo)
        try sandbox.file("visible/orphan/.git", bytes: 0)
        try "gitdir: /nonexistent/.git/worktrees/orphan\n".write(to: sandbox.path("visible/orphan/.git"), atomically: true, encoding: .utf8)

        let repositories = await GitWorktrees.repositories(roots: [sandbox.path("visible")], environment: systemTools)

        #expect(repositories.map(\.root) == [repo.path])
        #expect(repositories.first?.linked.map(\.name).sorted() == ["app-one", "app-two"])
    }

    @Test func statusReflectsUncommittedWorkAndMissingFolders() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        _ = try await makeRepository(sandbox)
        let repositories = await GitWorktrees.repositories(roots: [sandbox.path("projects")], environment: systemTools)
        let repository = repositories.first

        let clean = try #require(await GitWorktrees.status(of: worktree("app-clean", in: repository), environment: systemTools))
        let dirty = try #require(await GitWorktrees.status(of: worktree("app-dirty", in: repository), environment: systemTools))

        #expect(clean.changedFiles == 0)
        #expect(clean.upstream == nil)
        #expect(dirty.changedFiles == 1)
        #expect(abs(try #require(clean.lastCommit).timeIntervalSinceNow) < 300)
        let gone = try worktree("app-gone", in: repository)
        #expect(await GitWorktrees.status(of: gone, environment: systemTools) == nil)
    }

    @Test func removalRespectsUncommittedWorkUnlessForced() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let repo = try await makeRepository(sandbox)
        var repository = try #require(await GitWorktrees.repositories(roots: [sandbox.path("projects")], environment: systemTools).first)
        let main = try #require(repository.main)
        let clean = try worktree("app-clean", in: repository)
        let dirty = try worktree("app-dirty", in: repository)
        let gone = try worktree("app-gone", in: repository)

        #expect(!(await GitWorktrees.remove(main, from: repository, force: true, environment: systemTools)).succeeded)
        #expect(sandbox.exists("projects/app/README.md"))

        let refused = await GitWorktrees.remove(dirty, from: repository, force: false, environment: systemTools)
        #expect(!refused.succeeded)
        #expect(refused.error?.contains("untracked") == true)
        #expect(sandbox.exists("projects/app-dirty/untracked.txt"))

        #expect((await GitWorktrees.remove(clean, from: repository, force: false, environment: systemTools)).succeeded)
        #expect(!sandbox.exists("projects/app-clean"))

        #expect((await GitWorktrees.remove(dirty, from: repository, force: true, environment: systemTools)).succeeded)
        #expect(!sandbox.exists("projects/app-dirty"))

        #expect((await GitWorktrees.remove(gone, from: repository, force: false, environment: systemTools)).succeeded)

        repository = try #require(await GitWorktrees.repositories(roots: [sandbox.path("projects")], environment: systemTools).first)
        #expect(repository.linked.isEmpty)
        #expect(repository.root == repo.path)
        let branches = try await Shell.run("/usr/bin/git", ["-C", repo.path, "branch", "--format=%(refname:short)"])
        #expect(Set(branches.stdout.split(separator: "\n").map(String.init)) == ["main", "clean", "dirty", "gone"])
    }

    @Test func lockedWorktreesNeedForce() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let repo = try await makeRepository(sandbox)
        try await git("worktree", "lock", "--reason", "in use", sandbox.path("projects/app-clean").path, in: repo)
        let repository = try #require(await GitWorktrees.repositories(roots: [sandbox.path("projects")], environment: systemTools).first)
        let locked = try worktree("app-clean", in: repository)

        #expect(locked.lockReason == "in use")
        #expect(!(await GitWorktrees.remove(locked, from: repository, force: false, environment: systemTools)).succeeded)
        #expect(sandbox.exists("projects/app-clean"))
        #expect((await GitWorktrees.remove(locked, from: repository, force: true, environment: systemTools)).succeeded)
        #expect(!sandbox.exists("projects/app-clean"))
    }
}
