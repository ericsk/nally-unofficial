import Testing
import Foundation
@testable import Nally

@Suite("YLKeychain Atomic Update, Guards & Backwards Compatibility Tests", .serialized)
struct KeychainTests {

    @Test("Empty Service and Account Guards Reject Invalid Inputs Safely")
    func testEmptyServiceAndAccountGuards() {
        #expect(throws: YLKeychain.KeychainError.emptyService) {
            try YLKeychain.setPassword("secret", forService: "", account: "alice")
        }
        #expect(throws: YLKeychain.KeychainError.emptyAccount) {
            try YLKeychain.setPassword("secret", forService: "org.yllan.Nally.guard-test", account: "")
        }

        #expect(YLKeychain.password(forService: "", account: "alice") == nil)
        #expect(YLKeychain.password(forService: "org.yllan.Nally.guard-test", account: "") == nil)
        #expect(YLKeychain.accountNames(forService: "").isEmpty)
        #expect(YLKeychain.accounts(forService: "") == nil)

        // deletePassword with empty values must be a safe no-op
        YLKeychain.deletePassword(forService: "", account: "alice")
        YLKeychain.deletePassword(forService: "org.yllan.Nally.guard-test", account: "")
    }

    @Test("Atomic Set, Read, In-Place Update, Multi-Account Listing & Delete Lifecycle")
    func testKeychainCRUDAndAtomicUpdate() throws {
        let service = "org.yllan.Nally.unit-test.\(UUID().uuidString)"
        let account1 = "user-alpha"
        let account2 = "user-beta"

        defer {
            YLKeychain.deletePassword(forService: service, account: account1)
            YLKeychain.deletePassword(forService: service, account: account2)
        }

        // Initially absent
        #expect(YLKeychain.password(forService: service, account: account1) == nil)
        #expect(YLKeychain.accountNames(forService: service).isEmpty)
        #expect(YLKeychain.accounts(forService: service) == nil)

        // 1. Add initial password
        try YLKeychain.setPassword("initial-pass-123", forService: service, account: account1)
        #expect(YLKeychain.password(forService: service, account: account1) == "initial-pass-123")

        // 2. Atomic in-place update (SecItemUpdate) replaces password cleanly
        try YLKeychain.setPassword("updated-pass-🔥-456", forService: service, account: account1)
        #expect(YLKeychain.password(forService: service, account: account1) == "updated-pass-🔥-456")

        // 3. Second account under same service
        try YLKeychain.setPassword("beta-secret", forService: service, account: account2)
        #expect(YLKeychain.password(forService: service, account: account2) == "beta-secret")

        // 4. Typed accountNames and backwards-compatible accounts(forService:)
        let names = Set(YLKeychain.accountNames(forService: service))
        #expect(names == Set([account1, account2]))

        let legacyAccounts = try #require(YLKeychain.accounts(forService: service))
        let legacyNames = Set(legacyAccounts.compactMap { $0["acct"] as? String })
        #expect(legacyNames == Set([account1, account2]))

        // 5. Delete individual account leaves the other intact
        YLKeychain.deletePassword(forService: service, account: account1)
        #expect(YLKeychain.password(forService: service, account: account1) == nil)
        #expect(YLKeychain.password(forService: service, account: account2) == "beta-secret")
        #expect(YLKeychain.accountNames(forService: service) == [account2])

        // 6. Delete remaining account clears service completely
        YLKeychain.deletePassword(forService: service, account: account2)
        #expect(YLKeychain.password(forService: service, account: account2) == nil)
        #expect(YLKeychain.accountNames(forService: service).isEmpty)
        #expect(YLKeychain.accounts(forService: service) == nil)
    }
}
