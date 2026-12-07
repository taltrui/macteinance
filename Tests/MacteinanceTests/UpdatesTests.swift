import Foundation
import Testing
@testable import MacteinanceCore

@Suite struct UpdateParserTests {
    @Test func softwareUpdateListsEachLabelWithVersionSizeAndRestart() {
        let output = """
        Software Update Tool

        Finding available software
        Software Update found the following new or updated software:
        * Label: macOS Tahoe 26.7.3-25G342
        \tTitle: macOS Tahoe 26.7.3, Version: 26.7.3, Size: 3879163KiB, Recommended: YES, Action: restart, 
        * Label: Command Line Tools for Xcode-26.6
        \tTitle: Command Line Tools for Xcode, Version: 26.6, Size: 912345KiB, Recommended: YES, 
        """
        let items = SoftwareUpdateParser.parse(output)

        #expect(items.map(\.name) == ["macOS Tahoe 26.7.3", "Command Line Tools for Xcode"])
        #expect(items.map(\.availableVersion) == ["26.7.3", "26.6"])
        #expect(items[0].note?.contains("restart required") == true)
        #expect(items[0].note?.contains("GB") == true)
        #expect(items[1].note?.contains("restart") == false)
        #expect(items.allSatisfy { $0.action == .open(UpdateLinks.softwareUpdateSettings) })
        #expect(SoftwareUpdateParser.parse("Software Update Tool\n\nFinding available software\n").isEmpty)
    }

    @Test func homebrewSeparatesFormulaeCasksAndPinnedPackages() throws {
        let json = """
        {
          "formulae": [
            {"name": "gh", "installed_versions": ["2.94.0", "2.95.0"], "current_version": "2.106.1", "pinned": false, "pinned_version": null},
            {"name": "node", "installed_versions": ["22.1.0"], "current_version": "24.0.0", "pinned": true, "pinned_version": "22.1.0"}
          ],
          "casks": [
            {"name": "ghostty", "installed_versions": "1.2.0", "current_version": "1.3.1"}
          ]
        }
        """
        let items = try HomebrewParser.parse(Data(json.utf8))

        #expect(items.map(\.name) == ["gh", "node", "ghostty"])
        #expect(items[0].installedVersion == "2.95.0")
        #expect(items[0].action == .command(tool: "brew", arguments: ["upgrade", "gh"]))
        #expect(items[1].action == nil)
        #expect(items[1].note == "pinned")
        #expect(items[2].installedVersion == "1.2.0")
        #expect(items[2].action == .command(tool: "brew", arguments: ["upgrade", "--cask", "ghostty"]))
        #expect(throws: (any Error).self) { try HomebrewParser.parse(Data("Error: offline".utf8)) }
    }

    @Test func nodePackagesUseTheLatestVersionAndTheRightTool() {
        let json = """
        {
          "neon": {"current": "8.3.5", "wanted": "9.15.0", "latest": "9.15.0", "dependent": "global"},
          "agent-browser": {"current": "0.39.0", "wanted": "0.45.0", "latest": "0.45.0"},
          "steady": {"current": "1.0.0", "wanted": "1.0.0", "latest": "1.0.0"}
        }
        """
        let npm = NodePackageParser.parse(Data(json.utf8), source: .npm)
        let pnpm = NodePackageParser.parse(Data(json.utf8), source: .pnpm)

        #expect(npm.map(\.name) == ["agent-browser", "neon"])
        #expect(npm[1].installedVersion == "8.3.5")
        #expect(npm[1].availableVersion == "9.15.0")
        #expect(npm[1].action == .command(tool: "npm", arguments: ["install", "--global", "neon@latest"]))
        #expect(pnpm[1].action == .command(tool: "pnpm", arguments: ["add", "--global", "neon@latest"]))
        #expect(NodePackageParser.parse(Data("{}".utf8), source: .npm).isEmpty)
        #expect(NodePackageParser.parse(Data("npm ERR! network".utf8), source: .npm).isEmpty)
    }

    @Test func versionsCompareNumericallyPerComponent() {
        #expect(VersionComparator.isNewer("27.2", than: "26.6"))
        #expect(VersionComparator.isNewer("1.10", than: "1.9"))
        #expect(VersionComparator.isNewer("2.0.1", than: "2.0"))
        #expect(!VersionComparator.isNewer("1.0", than: "1.0.0"))
        #expect(!VersionComparator.isNewer("26.5.1", than: "26.6"))
        #expect(!VersionComparator.isNewer("4.9", than: "4.10"))
    }

    @Test func appStoreListingBecomesAnUpdateOnlyWhenNewer() throws {
        let json = """
        {"resultCount": 1, "results": [{"version": "27.2", "trackId": 497799835, "minimumOsVersion": "26.6", "trackName": "Xcode"}]}
        """
        let listing = try #require(AppStoreCatalog.parseLookup(Data(json.utf8)))
        let xcode = InstalledStoreApp(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", version: "26.6")

        let blocked = try #require(AppStoreCatalog.updateItem(for: xcode, listing: listing, systemVersion: "26.5.1"))
        #expect(blocked.availableVersion == "27.2")
        #expect(blocked.installedVersion == "26.6")
        #expect(blocked.note == "requires macOS 26.6")
        #expect(blocked.action == .open(URL(string: "macappstore://apps.apple.com/app/id497799835")!))

        let installable = try #require(AppStoreCatalog.updateItem(for: xcode, listing: listing, systemVersion: "26.6"))
        #expect(installable.note == nil)

        let current = InstalledStoreApp(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode", version: "27.2")
        #expect(AppStoreCatalog.updateItem(for: current, listing: listing, systemVersion: "26.6") == nil)
        #expect(AppStoreCatalog.parseLookup(Data(#"{"resultCount": 0, "results": []}"#.utf8)) == nil)
    }

    @Test func installedStoreAppsRequireAReceipt() throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.store", "CFBundleShortVersionString": "3.1"]
        for name in ["Store.app", "Sideloaded.app"] {
            let contents = try sandbox.directory("Applications/\(name)/Contents")
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
        }
        try sandbox.file("Applications/Store.app/Contents/_MASReceipt/receipt", bytes: 8)

        let apps = AppStoreCatalog.installedApps(in: [sandbox.path("Applications"), sandbox.path("Missing")])
        #expect(apps == [InstalledStoreApp(name: "Store", bundleIdentifier: "com.example.store", version: "3.1")])
    }

    @Test func bulkActionsCoverOnlyActionableItems() {
        let neon = UpdateItem(
            source: .npm, name: "neon", installedVersion: "8", availableVersion: "9",
            action: .command(tool: "npm", arguments: ["install", "--global", "neon@latest"])
        )
        let pinned = UpdateItem(source: .homebrew, name: "node", installedVersion: "22", availableVersion: "24", action: nil)

        #expect(UpdatePlanner.bulkAction(for: .npm, items: [neon])
            == .command(tool: "npm", arguments: ["install", "--global", "neon@latest"]))
        #expect(UpdatePlanner.bulkAction(for: .homebrew, items: [pinned]) == nil)
        #expect(UpdatePlanner.bulkAction(for: .pnpm, items: []) == nil)
    }
}

@Suite struct ShellTests {
    @Test func capturesOutputStreamsAndExitStatus() async throws {
        let result = try await Shell.run("/bin/sh", ["-c", "printf out; printf err >&2; exit 3"])
        #expect(result.stdout == "out")
        #expect(result.stderr == "err")
        #expect(result.status == 3)
        #expect(!result.succeeded)
        #expect(result.failureMessage == "err")
    }

    @Test func largeOutputOnBothPipesDoesNotDeadlock() async throws {
        let script = "i=0; while [ $i -lt 4000 ]; do echo 0123456789012345678901234567890123456789; echo 0123456789012345678901234567890123456789 >&2; i=$((i+1)); done"
        let result = try await Shell.run("/bin/sh", ["-c", script])
        #expect(result.stdout.utf8.count == 4000 * 41)
        #expect(result.stderr.utf8.count == 4000 * 41)
    }

    @Test func timeoutTerminatesTheProcess() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await Shell.run("/bin/sleep", ["30"], timeout: 0.3)
        #expect(!result.succeeded)
        #expect(clock.now - started < .seconds(10))
    }

    @Test func missingExecutablesThrow() async {
        await #expect(throws: ShellError.self) {
            try await Shell.run("/nonexistent/tool")
        }
        await #expect(throws: ShellError.self) {
            try await noTools.run("git", ["--version"])
        }
    }

    @Test func streamDeliversMergedOutputInOrder() async throws {
        let collected = LockedText()
        let status = try await Shell.stream("/bin/sh", ["-c", "echo one; echo two >&2; echo three; exit 7"]) {
            collected.append($0)
        }
        #expect(status == 7)
        #expect(collected.value == "one\ntwo\nthree\n")
    }

    @Test func toolsAreResolvedFromTheSearchPath() async {
        #expect(await systemTools.locate("ls") == "/bin/ls")
        #expect(await systemTools.locate("definitely-not-a-tool") == nil)
        #expect(await systemTools.environment(adding: ["EXTRA": "1"])["PATH"] == "/usr/bin:/bin")
        #expect(await systemTools.environment(adding: ["EXTRA": "1"])["EXTRA"] == "1")
    }
}

final class LockedText: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    func append(_ chunk: String) {
        lock.withLock { text += chunk }
    }

    var value: String {
        lock.withLock { text }
    }
}
