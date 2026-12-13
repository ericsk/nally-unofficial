import Testing
import Foundation
import SwiftData
@testable import Nally

@Suite("SwiftData Site Management Tests", .serialized)
@MainActor
struct SiteDataTests {

    @Test("YLSite Model Creation and Defaults Initialization")
    func testSiteInitialization() {
        let site = YLSite(name: "PTT 批踢踢實業坊", address: "ptt.cc")
        #expect(site.name == "PTT 批踢踢實業坊")
        #expect(site.address == "ptt.cc")
        #expect(site.encoding == YLEncoding.YLBig5Encoding)
        #expect(site.ansiColorKey == YLANSIColorKey.YLCtrlUANSIColorKey)
        #expect(site.detectDoubleByte == true)
        #expect(site.account == "")
        #expect(site.password == "")
    }

    @Test("SwiftData VersionedSchema v1 ModelContainer Insertion, Querying, and Deletion")
    @MainActor
    func testModelContainerCRUD() throws {
        let schema = Schema(versionedSchema: YLSiteSchemaV1.self)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: schema,
            migrationPlan: YLSiteMigrationPlan.self,
            configurations: [config]
        )
        let context = container.mainContext

        let ptt = YLSite(name: "PTT", address: "ptt.cc")
        let bs2 = YLSite(name: "BS2", address: "bs2.to")

        context.insert(ptt)
        context.insert(bs2)
        try context.save()

        let descriptor = FetchDescriptor<YLSite>()
        let sites = try context.fetch(descriptor).sorted { $0.name < $1.name }

        #expect(sites.count == 2)
        #expect(sites.map(\.name).contains("PTT"))
        #expect(sites.map(\.name).contains("BS2"))

        context.delete(bs2)
        try context.save()

        let updatedSites = try context.fetch(descriptor)
        #expect(updatedSites.count == 1)
        #expect(updatedSites.first?.name == "PTT")
    }

    @Test("SwiftData Corrupt Store Falls Back to Non-Optional In-Memory Container With Error Message")
    @MainActor
    func testModelContainerFallbackOnDiskFailure() throws {
        let schema = Schema(versionedSchema: YLSiteSchemaV1.self)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nally-corrupt-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let corruptURL = tempDir.appendingPathComponent("corrupt.store")
        try Data("not-a-valid-sqlite-database".utf8).write(to: corruptURL)
        let brokenConfig = ModelConfiguration(schema: schema, url: corruptURL)

        let controller = YLController(modelConfiguration: brokenConfig)
        #expect(controller.storageErrorMessage != nil)

        // Fallback container must still be fully functional for @Query / CRUD without crashing
        let context = controller.modelContainer.mainContext
        let site = YLSite(name: "Fallback Site", address: "fallback.example.org")
        context.insert(site)
        try context.save()

        let fetched = try context.fetch(FetchDescriptor<YLSite>())
        #expect(fetched.count == 1)
        #expect(fetched.first?.name == "Fallback Site")
    }

    @Test("YLSite Copy Method Creates Distinct Instance")
    func testSiteCopy() {
        let original = YLSite(name: "Test Site", address: "test.org", account: "user123")
        let copy = original.copySite()

        #expect(copy.name == original.name)
        #expect(copy.address == original.address)
        #expect(copy.account == original.account)
        #expect(copy.id != original.id)

        copy.name = "Modified Name"
        #expect(original.name == "Test Site")
    }

    @Test("YLSite Transient Password Exclusion from Codable & Persistence")
    func testPasswordExcludedFromSerialization() throws {
        let site = YLSite(
            name: "Secret BBS",
            address: "bbs.secret.org",
            account: "alice",
            password: "SuperSecretPassword123!"
        )
        #expect(site.password == "SuperSecretPassword123!")

        let encodedData = try JSONEncoder().encode(site)
        let jsonString = String(data: encodedData, encoding: .utf8) ?? ""
        #expect(!jsonString.contains("SuperSecretPassword123!"))
        #expect(!jsonString.contains("\"password\""))

        let decoded = try JSONDecoder().decode(YLSite.self, from: encodedData)
        #expect(decoded.name == "Secret BBS")
        #expect(decoded.account == "alice")
        #expect(decoded.password == "")
    }

    @Test("Deleting a Site Suppresses Stale Credential Save & Serializes Keychain Mutations")
    @MainActor
    func testDeletedSiteDoesNotResurrectKeychainAndOperationsAreSerialized() async throws {
        let schema = Schema(versionedSchema: YLSiteSchemaV1.self)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let controller = YLController(modelConfiguration: config)
        let context = controller.modelContainer.mainContext

        let service = "org.yllan.Nally.delete-site-test.\(UUID().uuidString)"
        let account = "test-user"
        defer {
            YLKeychain.deletePassword(forService: service, account: account)
        }

        let site = YLSite(name: "Temp Site", address: service, account: account, password: "secret-password")
        context.insert(site)
        try context.save()

        // Active site can commit save and persists password into Keychain
        #expect(SiteDetailView.canCommitSave(for: site, isSuppressed: false) == true)
        #expect(SiteDetailView.canCommitSave(for: site, isSuppressed: true) == false)
        #expect(controller.saveSiteCredentials(for: site, oldAddress: "", oldAccount: "") == true)
        await controller.waitForPendingKeychainOperations()
        #expect(YLKeychain.password(forService: service, account: account) == "secret-password")

        // Delete site from SwiftData and enqueue Keychain deletion
        let savedAddress = site.address
        let savedAccount = site.account
        context.delete(site)
        try context.save()
        controller.deleteKeychainCredentials(address: savedAddress, account: savedAccount)

        // Simulating SiteDetailView.onDisappear firing after deletion must NOT resurrect credentials
        #expect(SiteDetailView.canCommitSave(for: site, isSuppressed: false) == false)
        #expect(controller.saveSiteCredentials(for: site, oldAddress: savedAddress, oldAccount: savedAccount) == false)
        await controller.waitForPendingKeychainOperations()
        #expect(YLKeychain.password(forService: service, account: account) == nil)

        // Rapid interleaved update -> update -> delete must execute strictly in FIFO order
        controller.updateKeychainCredentials(
            oldAddress: "",
            oldAccount: "",
            newAddress: service,
            newAccount: account,
            newPassword: "first-password"
        )
        controller.updateKeychainCredentials(
            oldAddress: service,
            oldAccount: account,
            newAddress: service,
            newAccount: account,
            newPassword: "second-password"
        )
        controller.deleteKeychainCredentials(address: service, account: account)
        await controller.waitForPendingKeychainOperations()
        #expect(YLKeychain.password(forService: service, account: account) == nil)

        // Delete -> update must end with the newly written password
        controller.deleteKeychainCredentials(address: service, account: account)
        controller.updateKeychainCredentials(
            oldAddress: "",
            oldAccount: "",
            newAddress: service,
            newAccount: account,
            newPassword: "final-password"
        )
        await controller.waitForPendingKeychainOperations()
        #expect(YLKeychain.password(forService: service, account: account) == "final-password")
    }
}
