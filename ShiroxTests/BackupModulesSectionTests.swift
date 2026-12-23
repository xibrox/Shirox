import XCTest
@testable import Shirox

/// These cover the export shape and the failure reporting. Restoring modules re-fetches
/// each manifest over the network, so the happy path is not unit-tested here — it is
/// exercised by the manual verification in Task 8.
@MainActor
final class BackupModulesSectionTests: XCTestCase {

    private var savedActive: Any?
    private var savedLastUsed: Any?

    override func setUp() {
        super.setUp()
        savedActive = UserDefaults.standard.object(forKey: "activeModuleId")
        savedLastUsed = UserDefaults.standard.object(forKey: "lastUsedModuleId")
    }

    override func tearDown() {
        if let savedActive { UserDefaults.standard.set(savedActive, forKey: "activeModuleId") }
        else { UserDefaults.standard.removeObject(forKey: "activeModuleId") }
        if let savedLastUsed { UserDefaults.standard.set(savedLastUsed, forKey: "lastUsedModuleId") }
        else { UserDefaults.standard.removeObject(forKey: "lastUsedModuleId") }
        super.tearDown()
    }

    func testSectionIdIsModules() {
        XCTAssertEqual(ModulesBackupSection.id, BackupSectionID.modules)
    }

    func testExportRecordsActiveAndLastUsedIds() throws {
        UserDefaults.standard.set("https://example.com/x.js", forKey: "activeModuleId")
        UserDefaults.standard.set("https://example.com/y.js", forKey: "lastUsedModuleId")

        let payload = try XCTUnwrap(ModulesBackupSection().export())

        XCTAssertEqual(payload.activeModuleId, "https://example.com/x.js")
        XCTAssertEqual(payload.lastUsedModuleId, "https://example.com/y.js")
    }

    func testExportOnlyIncludesModulesThatCanBeReinstalled() throws {
        let payload = try XCTUnwrap(ModulesBackupSection().export())
        // Every exported entry must carry a usable manifest URL, or a restore could not
        // reinstall it.
        for entry in payload.modules {
            XCTAssertFalse(entry.jsonUrl.isEmpty)
            XCTAssertNotNil(URL(string: entry.jsonUrl))
        }
        XCTAssertEqual(payload.modules.count,
                       ModuleManager.shared.modules.filter { ($0.jsonUrl ?? "").isEmpty == false }.count)
    }

    func testUnreachableModulesAreReportedAsWarningsNotFailures() async throws {
        let payload = ModulesBackupPayload(
            modules: [.init(jsonUrl: "://not-a-url",
                            sourceName: "Broken",
                            scriptUrl: "https://example.invalid/broken.js")],
            activeModuleId: nil,
            lastUsedModuleId: nil)

        let warnings = try await ModulesBackupSection().apply(payload)

        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("Broken"), "The warning should name the module")
    }

    func testEmptyModuleListAppliesWithoutWarnings() async throws {
        let payload = ModulesBackupPayload(modules: [], activeModuleId: nil, lastUsedModuleId: nil)
        let warnings = try await ModulesBackupSection().apply(payload)
        XCTAssertTrue(warnings.isEmpty)
        XCTAssertTrue(ModuleManager.shared.modules.isEmpty, "Restore replaces the module list")
    }

    private func module(_ name: String, scriptUrl: String, jsonUrl: String? = nil, script: String? = nil) throws -> ModuleDefinition {
        var json: [String: Any] = ["sourceName": name, "version": "1", "type": "anime", "scriptUrl": scriptUrl]
        json["jsonUrl"] = jsonUrl
        json["scriptContent"] = script
        return try JSONDecoder().decode(ModuleDefinition.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testARestoreThatCanFetchNothingKeepsTheInstalledModules() async throws {
        let manager = ModuleManager.shared
        for installed in manager.modules { manager.removeModule(installed) }
        defer { for installed in manager.modules { manager.removeModule(installed) } }
        // Nothing listens on port 1: as without a connection.
        let link = "http://127.0.0.1:1/kept.json"
        await manager.addModule(try module("Kept", scriptUrl: "https://example.com/kept.js", jsonUrl: link, script: "var a;"))
        await manager.addModule(try module("Other", scriptUrl: "https://example.com/other.js", script: "var b;"))

        let failed = await manager.restoreModules(jsonUrls: [link, "http://127.0.0.1:1/new.json"], activeId: nil)
        XCTAssertEqual(manager.modules.map(\.sourceName), ["Kept", "Other"])
        XCTAssertEqual(failed, ["http://127.0.0.1:1/new.json"])
    }

    /// An error page used to be saved as the script, over one that worked.
    func testAnErrorPageIsNotTakenForAModulesScript() async throws {
        let server = try await FixtureHTTPServer.start(requiredHeaders: [:])
        defer { server.stop() }
        let manager = ModuleManager.shared
        for installed in manager.modules { manager.removeModule(installed) }
        defer { for installed in manager.modules { manager.removeModule(installed) } }
        let script = server.url("/m.js").absoluteString, link = server.url("/m.json")
        // The new manifest is out, its script isn't yet.
        server.routes["/m.json"] = (Data(#"{"sourceName":"M","version":"2","type":"anime","scriptUrl":"\#(script)"}"#.utf8), "application/json")
        await manager.addModule(try module("M", scriptUrl: script, jsonUrl: link.absoluteString, script: "var works;"))

        await manager.checkForUpdates()
        XCTAssertEqual(manager.modules.first?.scriptContent, "var works;")
        XCTAssertEqual(manager.modules.first?.version, "1", "so the next check tries again")
        await manager.addModule(from: link)
        XCTAssertNotNil(manager.errorMessage)

        server.routes["/m.js"] = (Data("var newer;".utf8), "text/javascript")
        await manager.checkForUpdates()
        XCTAssertEqual(manager.modules.first?.scriptContent, "var newer;")
        XCTAssertEqual(manager.modules.first?.version, "2")
    }

    func testLastUsedModuleIdIsRestored() async throws {
        UserDefaults.standard.removeObject(forKey: "lastUsedModuleId")
        let payload = ModulesBackupPayload(modules: [],
                                           activeModuleId: nil,
                                           lastUsedModuleId: "https://example.com/z.js")

        _ = try await ModulesBackupSection().apply(payload)

        XCTAssertEqual(UserDefaults.standard.string(forKey: "lastUsedModuleId"),
                       "https://example.com/z.js")
    }
}
